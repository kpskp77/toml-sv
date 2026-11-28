// ---------------------------------------------------------------------------
// tomlsv_doc.sv : top-level document handle and user API
//
//   toml_doc doc = toml_doc::parse_file("cfg.toml");
//   if (!doc.ok) ...
//   int x = doc.get_int("database.connection_max", 1000);
// ---------------------------------------------------------------------------

class toml_doc;
  toml_table root;
  string     errors[$];
  bit        ok;

  function new();
    root = new();
    ok = 0;
  endfunction

  // -------------------------------------------------------------------------
  // construction
  // -------------------------------------------------------------------------
  static function toml_doc parse_string(string text);
    toml_doc d = new();
    toml_parser p;
    string vmsg = validate_text(text);
    if (vmsg != "") begin
      d.errors.push_back(vmsg);
      d.ok = 0;
      return d;
    end
    p = new(normalize_newlines(text));
    p.parse();
    d.root   = p.root;
    d.errors = p.errors;
    d.ok     = (p.errors.size() == 0);
    return d;
  endfunction

  static function toml_doc parse_file(string path);
    int fd;
    byte unsigned fbuf[8192];
    int unsigned bytes[$];
    string content;
    string vmsg;
    int n;
    toml_doc d;

    content = "";
    d = new();
    fd = $fopen(path, "rb");
    if (fd == 0) begin
      d.errors.push_back($sformatf("cannot open file '%s'", path));
      return d;
    end
    while (!$feof(fd)) begin
      n = $fread(fbuf, fd);
      for (int i = 0; i < n; i++)
        bytes.push_back(fbuf[i]);
    end
    $fclose(fd);

    // validate the raw bytes before any string conversion: NUL bytes do not
    // survive string handling, so this has to happen on the byte queue
    vmsg = validate_bytes(bytes);
    if (vmsg != "") begin
      d.errors.push_back(vmsg);
      d.ok = 0;
      return d;
    end

    // assemble the text in chunks to keep the concatenation cost linear
    for (int base = 0; base < bytes.size(); base += 4096) begin
      string cs;
      int hi;
      cs = "";
      hi = (base + 4096 < bytes.size()) ? base + 4096 : bytes.size();
      for (int i = base; i < hi; i++)
        cs = {cs, ch(bytes[i])};
      content = {content, cs};
    end
    return parse_string(content);
  endfunction

  // -------------------------------------------------------------------------
  // lookup
  // -------------------------------------------------------------------------
  static function void split_path(string path, ref string parts[$]);
    string cur = "";
    parts.delete();
    for (int i = 0; i < path.len(); i++) begin
      if (path.getc(i) == CH_DOT) begin
        parts.push_back(cur);
        cur = "";
      end else begin
        cur = {cur, ch(path.getc(i))};
      end
    end
    parts.push_back(cur);
  endfunction

  // dotted-path lookup; numeric segments index into arrays
  // e.g. get("servers.alpha.ip"), get("products.0.name")
  function toml_node get(string path);
    string parts[$];
    toml_node cur = root;
    split_path(path, parts);
    foreach (parts[i]) begin
      if (cur == null) return null;
      if (cur.ntype == TOML_TABLE) begin
        toml_table t;
        $cast(t, cur);
        cur = t.get(parts[i]);
      end else if (cur.ntype == TOML_ARRAY && is_all_digits(parts[i])) begin
        toml_array a;
        $cast(a, cur);
        cur = a.get(to_int(parts[i]));
      end else begin
        return null;
      end
    end
    return cur;
  endfunction

  function string get_string(string path, string dflt = "");
    toml_node n = get(path);
    if (n != null && n.ntype == TOML_STRING) begin
      toml_value v;
      $cast(v, n);
      return v.sval;
    end
    return dflt;
  endfunction

  function longint get_longint(string path, longint dflt = 0);
    toml_node n = get(path);
    if (n != null && n.ntype == TOML_INTEGER) begin
      toml_value v;
      $cast(v, n);
      return v.ival;
    end
    return dflt;
  endfunction

  function int get_int(string path, int dflt = 0);
    return int'(get_longint(path, dflt));
  endfunction

  function real get_real(string path, real dflt = 0.0);
    toml_node n = get(path);
    toml_value v;
    if (n == null) return dflt;
    $cast(v, n);
    if (n.ntype == TOML_FLOAT)   return v.fval;
    if (n.ntype == TOML_INTEGER) return v.ival;
    return dflt;
  endfunction

  function bit get_bool(string path, bit dflt = 0);
    toml_node n = get(path);
    if (n != null && n.ntype == TOML_BOOLEAN) begin
      toml_value v;
      $cast(v, n);
      return v.bval;
    end
    return dflt;
  endfunction

  function toml_datetime get_datetime(string path);
    toml_node n = get(path);
    if (n != null && n.ntype == TOML_DATETIME) begin
      toml_value v;
      $cast(v, n);
      return v.dt;
    end
    return null;
  endfunction

  function toml_array get_array(string path);
    toml_node n = get(path);
    toml_array a;
    if (n != null && n.ntype == TOML_ARRAY) begin
      $cast(a, n);
      return a;
    end
    return null;
  endfunction

  function toml_table get_table(string path);
    toml_node n = get(path);
    toml_table t;
    if (n != null && n.ntype == TOML_TABLE) begin
      $cast(t, n);
      return t;
    end
    return null;
  endfunction

  // -------------------------------------------------------------------------
  // debug dump
  // -------------------------------------------------------------------------
  function void dump();
    $display("---- TOML document ----");
    dump_node(root, "", 0);
    $display("-----------------------");
  endfunction

  static function void dump_node(toml_node n, string name, int indent);
    string pad = "";
    repeat (indent) pad = {pad, "  "};
    if (n == null) return;
    case (n.ntype)
      TOML_TABLE: begin
        if (name != "") $display("%s%s = {", pad, name);
        begin
          toml_table t;
          $cast(t, n);
          foreach (t.members[k])
            dump_node(t.members[k], k, name == "" ? indent : indent + 1);
        end
        if (name != "") $display("%s}", pad);
      end
      TOML_ARRAY: begin
        toml_array a;
        $cast(a, n);
        $display("%s%s = [  // size %0d", pad, name, a.size());
        for (int i = 0; i < a.size(); i++)
          dump_node(a.get(i), $sformatf("[%0d]", i), indent + 1);
        $display("%s]", pad);
      end
      default:
        $display("%s%s = %s", pad, name, n.to_string());
    endcase
  endfunction
endclass
