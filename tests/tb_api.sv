// ---------------------------------------------------------------------------
// tb_api.sv : self-checking testbench for the tomlsv public API
//
//   +TOML=<path>   parse a different main file (default tests/api/example.toml)
//   +SKIP_NEG      skip the negative (must-fail) test files
// ---------------------------------------------------------------------------
`timescale 1ns/1ps

module tb_api;
  import tomlsv_pkg::*;

  int n_errors = 0;
  int n_checks = 0;

  function automatic void check(bit cond, string msg);
    n_checks++;
    if (cond) $display("  [ok] %s", msg);
    else begin
      n_errors++;
      $display("  [FAILED] %s", msg);
    end
  endfunction

  // NOTE: module-level functions are static by default; never initialize
  // locals from arguments in the declaration (it would run at time 0).
  function automatic void check_str(toml_doc doc, string path, string exp);
    string got;
    got = doc.get_string(path, "<MISSING>");
    check(got == exp, $sformatf("%s == \"%s\" (got \"%s\")", path, exp, got));
  endfunction

  function automatic void check_int(toml_doc doc, string path, longint exp);
    longint got;
    got = doc.get_longint(path, 64'h7FFF_FFFF_FFFF_FFFF);
    check(got == exp, $sformatf("%s == %0d (got %0d)", path, exp, got));
  endfunction

  function automatic void check_real(toml_doc doc, string path, real exp);
    real got;
    got = doc.get_real(path, -1.0e300);
    check(got == exp, $sformatf("%s == %g (got %g)", path, exp, got));
  endfunction

  task automatic expect_parse_error(string path);
    toml_doc d = toml_doc::parse_file(path);
    if (d.ok) begin
      n_errors++;
      $display("  [FAILED] expected parse error for %s, but parse succeeded", path);
    end else begin
      $display("  [ok] %s correctly rejected:", path);
      foreach (d.errors[i])
        $display("         %s", d.errors[i]);
    end
  endtask

  initial begin
    string path, testdir;
    toml_doc doc;
    toml_datetime dt;
    real f;
    string s;

    if (!$value$plusargs("TOML=%s", path))
      path = "tests/api/example.toml";
    if (!$value$plusargs("TESTDIR=%s", testdir))
      testdir = "tests/api";

    $display("== parsing %s ==", path);
    doc = toml_doc::parse_file(path);
    if (!doc.ok) begin
      foreach (doc.errors[i])
        $display("PARSE ERROR: %s", doc.errors[i]);
      $display("TEST FAILED (parse errors)");
      $fatal(1);
    end

    doc.dump();

    $display("== running checks ==");

    // --- basic values -------------------------------------------------------
    check_str(doc, "title", "TOML Example");
    check_str(doc, "owner.name", "Tom Preston-Werner");
    check(doc.get_bool("database.enabled"), "database.enabled is true");
    check_int(doc, "database.connection_max", 5000);
    check(doc.get_string("no.such.key", "dflt") == "dflt", "missing key returns default");

    // --- datetimes ----------------------------------------------------------
    dt = doc.get_datetime("owner.dob");
    check(dt != null && dt.kind == TOML_DT_OFFSET &&
          dt.year == 1979 && dt.month == 5 && dt.day == 27 &&
          dt.hour == 7 && dt.minute == 32 && dt.second == 0 &&
          dt.offset_minutes == 0, "owner.dob fields");
    dt = doc.get_datetime("datetimes.odt2");
    check(dt != null && dt.offset_minutes == -420, "odt2 offset -07:00");
    dt = doc.get_datetime("datetimes.odt3");
    check(dt != null && dt.offset_minutes == -420 &&
          dt.nanosec == 999999000, "odt3 fraction + offset");
    dt = doc.get_datetime("datetimes.ldt1");
    check(dt != null && dt.kind == TOML_DT_LOCAL && dt.hour == 7,
          "local datetime");
    dt = doc.get_datetime("datetimes.ld1");
    check(dt != null && dt.kind == TOML_DT_DATE && dt.year == 1979,
          "local date");
    dt = doc.get_datetime("datetimes.lt2");
    check(dt != null && dt.kind == TOML_DT_TIME && dt.nanosec == 999999000,
          "local time with fraction");
    dt = doc.get_datetime("datetimes.space_dt");
    check(dt != null && dt.kind == TOML_DT_OFFSET && dt.hour == 7,
          "space-separated datetime");

    // --- TOML 1.1: optional seconds -----------------------------------------
    dt = doc.get_datetime("datetimes.lt3");
    check(dt != null && dt.kind == TOML_DT_TIME && dt.hour == 7 &&
          dt.minute == 32 && dt.second == 0,
          "local time without seconds (07:32)");
    dt = doc.get_datetime("datetimes.odt5");
    check(dt != null && dt.kind == TOML_DT_OFFSET && dt.minute == 32 &&
          dt.second == 0 && dt.offset_minutes == 0,
          "offset datetime without seconds (Z)");
    dt = doc.get_datetime("datetimes.odt6");
    check(dt != null && dt.kind == TOML_DT_OFFSET && dt.second == 0 &&
          dt.offset_minutes == -420,
          "offset datetime without seconds (-07:00)");

    // --- arrays -------------------------------------------------------------
    check(doc.get_array("database.ports") != null &&
          doc.get_array("database.ports").size() == 3, "ports size 3");
    check_int(doc, "database.ports.1", 8001);
    check_str(doc, "database.data.0.1", "phi");
    check_real(doc, "database.data.1.0", 3.14);
    check_str(doc, "clients.hosts.0", "alpha");
    check_int(doc, "nested.arr.1.1", 4);

    // --- subtree handles: every node carries the typed accessors ------------
    begin
      toml_table db;
      toml_array ports;
      toml_table tt;
      toml_table datetimes;
      toml_node  node;
      db        = doc.get_table("database");
      ports     = doc.get_array("database.ports");
      datetimes = doc.get_table("datetimes");
      check(db != null, "subtree: database handle");
      check(db.get_int("connection_max", -1) == 5000,
            "subtree: database.get_int(connection_max)");
      check(db.get_int("ports.1", -1) == 8001,
            "subtree: path continues through an array");
      check(db.get_string("no.such.key", "dflt") == "dflt",
            "subtree: missing path returns default");
      tt = db.get_table("temp_targets");
      check(tt != null && tt.get_real("cpu", 0.0) == 79.5,
            "subtree: table from table, get_real");
      check(ports != null && ports.get_int("2", -1) == 8002,
            "subtree: array handle indexes by numeric path");
      check(ports.get_string("0", "<MISS>") == "<MISS>",
            "subtree: type mismatch returns default");
      node = db.lookup("ports.0");
      check(node != null && node.as_longint(-1) == 8000,
            "subtree: lookup() + as_longint on a raw node");
      check(doc.get_array("products").get_table("0").get_string("name", "") == "Hammer",
            "subtree: get_table(\"0\") into an array of tables");
      check(datetimes.get_datetime("ld1") != null &&
            datetimes.get_datetime("ld1").year == 1979,
            "subtree: get_datetime relative to a subtree");
      node = db;
      check(node.size() == db.size() && node.size() > 0,
            "subtree: size() dispatches through a toml_node handle");
    end

    // --- inline tables ------------------------------------------------------
    check_real(doc, "database.temp_targets.cpu", 79.5);
    check_real(doc, "database.temp_targets.case", 72.0);
    check_int(doc, "point.x", 1);
    check_int(doc, "nested.deep.a.b", 42);

    // --- TOML 1.1: multi-line inline table with trailing comma --------------
    check_int(doc, "ml_inline.val.a", 1);
    check_int(doc, "ml_inline.val.b.c", 2);

    // --- tables / arrays of tables ------------------------------------------
    check_str(doc, "servers.alpha.ip", "10.0.0.1");
    check_str(doc, "servers.beta.role", "backend");
    check(doc.get("products") != null && doc.get("products").ntype == TOML_ARRAY,
          "products is an array of tables");
    check(doc.get_array("products").size() == 3, "products size 3");
    check_str(doc, "products.0.name", "Hammer");
    check_str(doc, "products.2.color", "gray");
    check_int(doc, "products.2.sku", 284758393);

    // --- dotted keys ----------------------------------------------------------
    check_str(doc, "physical.color", "orange");
    check_str(doc, "site.physical.color2", "blue");

    // --- integers -------------------------------------------------------------
    check_int(doc, "integers.answer", 42);
    check_int(doc, "integers.minus", -17);
    check_int(doc, "integers.hex1", 64'hDEADBEEF);
    check_int(doc, "integers.hex2", 64'hDEADBEEF);
    check_int(doc, "integers.oct1", 493);   // 0o755
    check_int(doc, "integers.bin1", 10);
    check_int(doc, "integers.big", 1000000);

    // --- floats ---------------------------------------------------------------
    check_real(doc, "floats.pi", 3.1415);
    check_real(doc, "floats.million", 1.0e6);
    check_real(doc, "floats.neg_exp", 5.0e-3);
    check_real(doc, "floats.plus_exp", 150.0);
    check_real(doc, "floats.underscore", 9224617.445991);
    f = doc.get_real("floats.inf_pos");
    check(f > 1.0e308, "inf_pos is +inf");
    f = doc.get_real("floats.inf_neg");
    check(f < -1.0e308, "inf_neg is -inf");
    f = doc.get_real("floats.not_num");
    check(f != f, "not_num is NaN");

    // --- strings ----------------------------------------------------------------
    check_str(doc, "strings.basic", "I'm a string. \"You can quote me\".");
    check_str(doc, "strings.literal", "C:\\Users\\nodejs\\templates");
    s = doc.get_string("strings.unicode");
    check(s.len() == 5 && s.getc(3) == 8'hC3 && s.getc(4) == 8'hA9,
          "unicode is UTF-8 encoded (caf + U+00E9)");
    check_str(doc, "strings.ml_basic", "Roses are red\nViolets are blue");
    check_str(doc, "strings.ml_literal", "The first newline is\ntrimmed.\n");
    check_str(doc, "strings.ml_line_end", "The quick brown fox jumps.");

    // --- TOML 1.1 strings: \e and \xHH ---------------------------------------
    check_str(doc, "strings.esc", {ch(27), "[0m"});
    s = doc.get_string("strings.hex_esc");
    check(s.len() == 3 && s.getc(0) == 8'h41 &&
          s.getc(1) == 8'hC3 && s.getc(2) == 8'hA9,
          "hex_esc is \\x41\\xE9 -> A + U+00E9 (UTF-8)");

    // --- negative tests: these files must FAIL to parse ------------------------
    if (!$test$plusargs("SKIP_NEG")) begin
      $display("== negative tests ==");
      expect_parse_error({testdir, "/invalid_duplicate.toml"});
      expect_parse_error({testdir, "/invalid_inline_extend.toml"});
      expect_parse_error({testdir, "/invalid_dup_table.toml"});
      expect_parse_error({testdir, "/invalid_syntax.toml"});
      expect_parse_error({testdir, "/invalid_11_frac.toml"});
    end

    // --- summary ---------------------------------------------------------------
    $display("== summary: %0d checks, %0d errors ==", n_checks, n_errors);
    if (n_errors == 0) begin
      $display("TEST PASSED");
      $finish;
    end else begin
      $display("TEST FAILED");
      $fatal(1);
    end
  end

endmodule
