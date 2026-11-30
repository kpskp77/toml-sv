# tomlsv — Pure SystemVerilog TOML Parser

A TOML 1.1.0 parser written in pure SystemVerilog (no DPI, no external
dependencies). It builds an in-memory DOM with typed accessors, intended for
configuration loading in testbenches and EDA flows.

TOML 1.1.0 adds `\e` and `\xHH` escapes, optional seconds in date-time/time
values, and newlines + trailing commas inside inline tables. Since 1.1 is a
superset of 1.0, every TOML 1.0.0 document is still parsed identically.

Tested with Synopsys VCS O-2018.09; should also work with Questa/Xcelium.

## Layout

```
src/
  tomlsv_pkg.sv      package + include list (compile this one file)
  tomlsv_types.sv    enums, char helpers, input validation (UTF-8/control)
  tomlsv_dom.sv      toml_node / toml_value / toml_array / toml_table + datetime
  tomlsv_lexer.sv    character cursor over the source text
  tomlsv_parser.sv   recursive-descent parser (collects errors, continues)
  tomlsv_doc.sv      toml_doc: entry points, path accessors, dump()
  tomlsv_json.sv     tagged-JSON encoder (toml-test interop)
scripts/
  run_toml_test.py   drives the official suite (sharded, batch mode)
tests/
  tb_tomltest.sv     toml-test runner: parses one file or a batch list and
                     emits tagged JSON (single file) / INVALID (parse error)
  tb_api.sv          self-checking API testbench: accessors, datetime fields,
                     dump(), error messages (70 checks)
  api/               fixtures for the API testbench (example.toml + 5 invalid)
  toml-test/         git submodule: https://github.com/toml-lang/toml-test
justfile             build/test recipes (just)
```

## Usage

```systemverilog
import tomlsv_pkg::*;

toml_doc doc = toml_doc::parse_file("config.toml");
if (!doc.ok) begin
  foreach (doc.errors[i]) $display("PARSE ERROR: %s", doc.errors[i]);
  $fatal(1);
end

string  name  = doc.get_string("server.host", "localhost");  // with default
longint port  = doc.get_longint("server.port", 8080);
real    ratio = doc.get_real("limits.ratio", 1.0);           // int coerced to real
bit     dbg   = doc.get_bool("debug", 0);

// arrays: numeric path segments index into arrays
longint p0 = doc.get_longint("database.ports.0", -1);

// raw node access
toml_array ports = doc.get_array("database.ports");
foreach (ports.items[i]) $display("%s", ports.items[i].to_string());

doc.dump();  // pretty-print the whole DOM

// any node handed out above is itself a lookup root (see "Reading from a
// subtree"): doc.get_table("database").get_int("connection_max", 0)
```

`parse_string(string content)` is available for in-memory documents.
Accessors never fail: on a missing key / type mismatch they return the given
default. `doc.get(path)` returns the raw `toml_node` (null if absent).

### Reading from a subtree

Every node is its own lookup root: `toml_node` — and therefore
`toml_value`, `toml_array` and `toml_table` — carries the same typed
accessors as `toml_doc`, resolved relative to that node instead of the
document root. Take a handle once and navigate with relative paths; no
`$cast` is needed for typed reads:

```systemverilog
toml_table db       = doc.get_table("database");   // null if absent
toml_array products = doc.get_array("products");

if (db != null) begin
  int  max = db.get_int("connection_max", 1000);
  int  p1  = db.get_int("ports.1", -1);            // array index via path
  real cpu = db.get_table("temp_targets").get_real("cpu", 0.0);

  // raw single-segment access stays available, and lookup() walks paths
  toml_node n = db.lookup("ports.0");              // null if absent
  foreach (db.members[k]) $display("%s = %s", k, db.members[k].to_string());
  $display("%s", toml_json::encode(db));           // any table, root or subtree
end

// array of tables: get_table() with a numeric segment
string name = products.get_table("0").get_string("name", "");
```

Paths are dot-separated and a numeric segment indexes into an array; the
lookup starts at the node the accessor is called on (`doc.` starts at the
root). `toml_table::get(string key)` and `toml_array::get(int idx)` remain
the raw single-segment accessors and return `toml_node` — use them when a
key itself contains a dot (paths cannot address such keys) or when you want
the node without a typed read. `toml_node` also provides `size()`,
`type_name()`, `ntype`, `child(segment)` for one-step navigation, and the
extractors `as_string` / `as_longint` / `as_real` / `as_bool` /
`as_datetime` that the typed accessors are built on. `toml_value` exposes
`sval`, `ival`, `fval`, `bval` and `dt`.

`toml_json::encode()` takes any `toml_table`, root or subtree. Parsing
itself always starts at the document root: there is no "parse into an
existing node" entry point.

## Supported TOML features

- Keys: bare, basic-quoted, literal-quoted, dotted
- Strings: basic, literal, multi-line basic (with line-ending backslash
  folding), multi-line literal; `\e`, `\xHH`, `\uXXXX`, `\UXXXXXXXX`
  escapes with UTF-8 encoding; surrogate / out-of-range rejection
- Integers: decimal, hex/oct/bin (with `0x/0o/0b`), underscores; leading-zero
  and sign rules enforced
- Floats: exponents, underscores, `inf`/`nan` (±); special values via bit
  patterns (no `$ln` dependency)
- Booleans
- Datetimes: offset / local / date / time, fractional seconds (nanosecond
  precision), `T` or space separator, numeric offsets, optional seconds
  (`13:37`, `1979-05-27T07:32Z`); kept as raw string + parsed fields
  (`toml_datetime`)
- Arrays (nested, mixed types), inline tables (multi-line, comments,
  trailing comma), tables, array-of-tables, super-tables, dotted-key
  product tables
- Duplicate key / table redefinition / inline-table extension detection

Errors are collected as `"line %0d, col %0d: <msg>"` strings in `doc.errors`
and parsing continues where possible (best-effort DOM on malformed input).

## Running the tests

The build is driven by a [just](https://github.com/casey/just) `justfile`.

```sh
git submodule update --init --recursive   # fetch tests/toml-test (once)

just                     # official suite (= just tomltest)
just --list              # list recipes
just tomltest               # official toml-lang/toml-test suite, 1.1.0 list
just tomltest files-toml-1.0.0     # the older 1.0.0 conformance list
just tomltest default_list 16      # (list, number of simulator jobs)
just api                 # API testbench (ends with "TEST PASSED: 70 checks")
just api tests/api/example.toml    # same, parsing a different document
just parse tests/my.toml # print the tagged JSON of one document
just check               # tomltest + api
just clean
```

`just tomltest` ends with (720 files, 8 jobs):

```
toml-test [files-toml-1.1.0]: 720/720 passed, 0 failed  (0.5s, 8 jobs)
```

`build/simv_tomltest` and `build/simv_api` are rebuilt only when a file in
`src/` or the matching testbench is newer (mtime) than the binary. The
`TOMLTEST_LIST=`, `TOMLTEST_JOBS=`, `TOMLTEST_SUITE=` and `TOML=`
environment variables override the defaults.

### Official conformance suite

`tests/toml-test` is a **git submodule** of
<https://github.com/toml-lang/toml-test>, pinned to the commit recorded in the
parent repository:

```sh
git submodule update --init --recursive   # after cloning / when it is empty
git submodule update --remote --merge     # pull the newest upstream suite
```

Nothing is vendored: the case files, reference `.json`, and the
`files-toml-*` lists all come from the submodule (byte-for-byte upstream).
`just tomltest` parses every case of `files-toml-1.1.0`, compares the emitted
tagged JSON against the reference `.json` (semantically: floats by value,
datetimes by instant), and requires all `invalid/` cases to be rejected.

The suite is sharded across simulator processes (`--jobs`, default 8) and each
shard parses all of its files in a **single** simulator run via
`+LIST=<file>`, so start-up cost is paid N times instead of once per file:
720 files take ~0.5 s instead of ~5 min. Individual files can still be parsed
with `+TOML=<file> [+OUT=<json>]` for debugging.

Current result:

```
toml-test [files-toml-1.1.0]: 720/720 passed, 0 failed
```

The submodule ships the TOML v1.0.0 list as well
(`just tomltest files-toml-1.0.0`):
708/717. The 9 "failures" are all documents that 1.1 makes valid, listed as
`invalid/` in the 1.0 suite — a 1.1 parser must accept them:

| 1.0 `invalid/` case | now valid because |
|---|---|
| `datetime/no-secs`, `local-datetime/no-secs`, `local-time/no-secs` | seconds are optional |
| `inline-table/linebreak-01..04`, `inline-table/trailing-comma` | newlines / trailing commas allowed in inline tables |
| `string/basic-byte-escapes` | `\xHH` is a codepoint escape |

## Known limitations

- Integer overflow is not range-checked against int64 (VCS `%d` sscanf wraps)
- `toml_datetime` stores raw nanoseconds; offset is in minutes
- NUL bytes cannot be stored in an SV string (VCS maps `\u0000` to a space),
  so an escaped `\u0000` is kept as a `CH_NULMARK` (0xFF) marker byte. The
  JSON encoder turns it back into `\u0000`; `get_string()` returns the marker
  verbatim
- Extremely large documents will be slow: the lexer copies substrings per
  token (fine for typical config files of a few KB)

## License

MIT — see [LICENSE](LICENSE). The conformance suite is a submodule of
<https://github.com/toml-lang/toml-test> and carries its own MIT license.
