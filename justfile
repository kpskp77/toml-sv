# tomlsv -- pure-SystemVerilog TOML parser
#
#   just                      official toml-test suite (= just tomltest)
#   just --list               list recipes
#   just tomltest             official toml-lang/toml-test suite (TOML v1.1.0 list)
#   just tomltest files-toml-1.0.0
#   just tomltest default_list 16    (list, number of simulator jobs)
#   just api                  self-checking API testbench (sb/accessors/dump)
#   just api tests/api/example.toml  parse a different document
#   just check                tomltest + api
#   just parse tests/my.toml  print the tagged JSON of one file
#   just clean
#
# The official suite lives in tests/toml-test, a git submodule:
#   git submodule update --init --recursive
#
# All build/run artifacts go into build/ (git-ignored).

set shell := ["bash", "-uc"]

build_dir := "build"

srcs := "src/tomlsv_types.sv src/tomlsv_dom.sv src/tomlsv_lexer.sv src/tomlsv_parser.sv src/tomlsv_doc.sv src/tomlsv_json.sv src/tomlsv_pkg.sv"
tb_tomltest := "tests/tb_tomltest.sv"
tb_api      := "tests/tb_api.sv"

suite        := env("TOMLTEST_SUITE", "tests/toml-test")
default_list := env("TOMLTEST_LIST", "files-toml-1.1.0")
default_jobs := env("TOMLTEST_JOBS", "8")

api_toml := env("TOML", "tests/api/example.toml")
api_dir  := "tests/api"

# run the official conformance suite
default: tomltest

# ---------------------------------------------------------------------------
# build
# ---------------------------------------------------------------------------

# compile a testbench into build/<out> (recompiles only when sources changed)
[private]
_build out tbfile:
    #!/usr/bin/env bash
    set -euo pipefail
    bin="{{build_dir}}/{{out}}"
    deps=({{srcs}} {{tbfile}})
    if [ -x "$bin" ]; then
        stale=$(find "${deps[@]}" -newer "$bin" -print -quit)
        if [ -z "$stale" ]; then
            echo "up to date: $bin"
            exit 0
        fi
    fi
    mkdir -p "{{build_dir}}"
    # run from build/ so the launcher script and the .daidir sit together
    cd "{{build_dir}}"
    vcs -full64 -sverilog -timescale=1ns/1ps +incdir+../src \
        ../src/tomlsv_pkg.sv ../{{tbfile}} -o {{out}} \
        -l compile_{{out}}.log
    # warnings are not allowed: fail the build if the compile log has any
    if grep -qE '^(Warning|Error)-' compile_{{out}}.log; then
        echo "compile warnings/errors are not allowed (see {{build_dir}}/compile_{{out}}.log):" >&2
        grep -E '^(Warning|Error)-' compile_{{out}}.log >&2
        rm -f {{out}}
        exit 1
    fi

# ---------------------------------------------------------------------------
# tests
# ---------------------------------------------------------------------------

# build the toml-test runner
simv_tomltest: (_build "simv_tomltest" tb_tomltest)

# build the API testbench
simv_api: (_build "simv_api" tb_api)

# run the official toml-lang/toml-test suite (valid must match reference JSON, invalid must fail)
tomltest list=default_list jobs=default_jobs: simv_tomltest
    #!/usr/bin/env bash
    set -euo pipefail
    if [ ! -f "{{suite}}/{{list}}" ] && [ ! -f "{{suite}}/tests/{{list}}" ]; then
        echo "missing {{suite}}/{{list}} -- fetch the submodule first:" >&2
        echo "  git submodule update --init --recursive" >&2
        exit 1
    fi
    python3 scripts/run_toml_test.py \
        --simv {{build_dir}}/simv_tomltest \
        --suite {{suite}} \
        --list {{list}} \
        --jobs {{jobs}}

# self-checking API testbench: accessors, datetime fields, dump(), error text
api file=api_toml: simv_api
    cd {{build_dir}} && ./simv_api \
        +TOML={{absolute_path(file)}} \
        +TESTDIR={{absolute_path(api_dir)}} -l api.log

# print the tagged JSON of one document (debugging aid)
parse file: simv_tomltest
    cd {{build_dir}} && ./simv_tomltest +TOML={{absolute_path(file)}}

# official suite + API testbench
check: tomltest api

# remove all build artifacts
clean:
    rm -rf {{build_dir}}
