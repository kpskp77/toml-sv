// ---------------------------------------------------------------------------
// tomlsv_pkg.sv : pure-SystemVerilog TOML 1.1.0 parser package
//
// Usage:
//   import tomlsv_pkg::*;
//   toml_doc doc = toml_doc::parse_file("config.toml");
//   if (!doc.ok) foreach (doc.errors[i]) $display("%s", doc.errors[i]);
// ---------------------------------------------------------------------------

package tomlsv_pkg;

  `include "tomlsv_types.sv"
  `include "tomlsv_dom.sv"
  `include "tomlsv_lexer.sv"
  `include "tomlsv_parser.sv"
  `include "tomlsv_doc.sv"
  `include "tomlsv_json.sv"

endpackage
