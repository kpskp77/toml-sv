// ---------------------------------------------------------------------------
// tomlsv_doc.sv : top-level document handle and user API
//
//   toml_doc doc = toml_doc::parse_file("cfg.toml");
//   if (!doc.ok) ...
//   int x = doc.get_int("database.connection_max", 1000);
//
// The accessors below are thin facades over toml_node (see tomlsv_dom.sv):
// any node handed out by get_table()/get_array()/get() carries the same typed
// getters and resolves paths relative to itself.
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
  // lookup : thin facade over toml_node; every node offers the same accessors
  // relative to itself (see tomlsv_dom.sv), so these simply start at root
  // -------------------------------------------------------------------------
  static function void split_path(string path, ref string parts[$]);
    split_key_path(path, parts);
  endfunction

  // dotted-path lookup; numeric segments index into arrays
  // e.g. get("servers.alpha.ip"), get("products.0.name")
  function toml_node get(string path);
    return root.lookup(path);
  endfunction

  function string get_string(string path, string dflt = "");
    return root.get_string(path, dflt);
  endfunction

  function longint get_longint(string path, longint dflt = 0);
    return root.get_longint(path, dflt);
  endfunction

  function int get_int(string path, int dflt = 0);
    return root.get_int(path, dflt);
  endfunction

  function real get_real(string path, real dflt = 0.0);
    return root.get_real(path, dflt);
  endfunction

  function bit get_bool(string path, bit dflt = 0);
    return root.get_bool(path, dflt);
  endfunction

  function toml_datetime get_datetime(string path);
    return root.get_datetime(path);
  endfunction

  function toml_array get_array(string path);
    return root.get_array(path);
  endfunction

  function toml_table get_table(string path);
    return root.get_table(path);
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
