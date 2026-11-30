// ---------------------------------------------------------------------------
// tomlsv_dom.sv : DOM node classes (value / array / table)
//
// Every node is also a lookup root: toml_node carries the dotted-path walker
// (lookup), the typed accessors (get_string / get_longint / ...) and the raw
// scalar extractors (as_string / ...). Containers only implement the virtual
// one-segment hook child(), so a subtree handle is as convenient as toml_doc:
//
//   toml_table db = doc.get_table("database");
//   int max = db.get_int("connection_max", 1000);
//   real cpu = db.get_table("temp_targets").get_real("cpu", 0.0);
// ---------------------------------------------------------------------------

typedef class toml_node;
typedef class toml_value;
typedef class toml_array;
typedef class toml_table;

class toml_node;
  toml_type_e ntype;

  function new(toml_type_e t = TOML_INVALID);
    ntype = t;
  endfunction

  // -------------------------------------------------------------------------
  // navigation : one segment at a time, resolved by the concrete class
  // -------------------------------------------------------------------------
  // a table resolves a member key, an array a decimal index; scalars have no
  // children. This is the only hook the path walker needs.
  virtual function toml_node child(string seg);
    return null;
  endfunction

  // number of children (0 for scalars)
  virtual function int size();
    return 0;
  endfunction

  // raw dotted-path lookup, relative to this node; numeric segments index
  // into arrays ("servers.alpha.ip", "products.0.name")
  function toml_node lookup(string path);
    string parts[$];
    toml_node cur = this;
    split_key_path(path, parts);
    foreach (parts[i]) begin
      if (cur == null) return null;
      cur = cur.child(parts[i]);
    end
    return cur;
  endfunction

  // -------------------------------------------------------------------------
  // scalar extraction; toml_value overrides these, other nodes keep defaults
  // -------------------------------------------------------------------------
  virtual function string as_string(string dflt = "");
    return dflt;
  endfunction

  virtual function longint as_longint(longint dflt = 0);
    return dflt;
  endfunction

  virtual function real as_real(real dflt = 0.0);
    return dflt;
  endfunction

  virtual function bit as_bool(bit dflt = 0);
    return dflt;
  endfunction

  virtual function toml_datetime as_datetime();
    return null;
  endfunction

  // -------------------------------------------------------------------------
  // typed path accessors : same semantics as on toml_doc, but relative to
  // this node. Missing keys / type mismatches return the default.
  // -------------------------------------------------------------------------
  function string get_string(string path, string dflt = "");
    toml_node n = lookup(path);
    if (n == null) return dflt;
    return n.as_string(dflt);
  endfunction

  function longint get_longint(string path, longint dflt = 0);
    toml_node n = lookup(path);
    if (n == null) return dflt;
    return n.as_longint(dflt);
  endfunction

  function int get_int(string path, int dflt = 0);
    return int'(get_longint(path, dflt));
  endfunction

  function real get_real(string path, real dflt = 0.0);
    toml_node n = lookup(path);
    if (n == null) return dflt;
    return n.as_real(dflt);
  endfunction

  function bit get_bool(string path, bit dflt = 0);
    toml_node n = lookup(path);
    if (n == null) return dflt;
    return n.as_bool(dflt);
  endfunction

  function toml_datetime get_datetime(string path);
    toml_node n = lookup(path);
    if (n == null) return null;
    return n.as_datetime();
  endfunction

  function toml_array get_array(string path);
    toml_node n = lookup(path);
    toml_array a;
    if (n != null && n.ntype == TOML_ARRAY) begin
      $cast(a, n);
      return a;
    end
    return null;
  endfunction

  function toml_table get_table(string path);
    toml_node n = lookup(path);
    toml_table t;
    if (n != null && n.ntype == TOML_TABLE) begin
      $cast(t, n);
      return t;
    end
    return null;
  endfunction

  virtual function string type_name();
    case (ntype)
      TOML_STRING:   return "string";
      TOML_INTEGER:  return "integer";
      TOML_FLOAT:    return "float";
      TOML_BOOLEAN:  return "boolean";
      TOML_DATETIME: return "datetime";
      TOML_ARRAY:    return "array";
      TOML_TABLE:    return "table";
      default:       return "invalid";
    endcase
  endfunction

  virtual function string to_string();
    return "<node>";
  endfunction
endclass

// ---------------------------------------------------------------------------
// scalar value (string / integer / float / boolean / datetime)
// ---------------------------------------------------------------------------
class toml_value extends toml_node;
  string        sval;
  longint       ival;
  real          fval;
  bit           bval;
  toml_datetime dt;

  function new(toml_type_e t);
    super.new(t);
  endfunction

  static function toml_value mk_string(string s);
    toml_value v = new(TOML_STRING);
    v.sval = s;
    return v;
  endfunction

  static function toml_value mk_int(longint i);
    toml_value v = new(TOML_INTEGER);
    v.ival = i;
    return v;
  endfunction

  static function toml_value mk_float(real f);
    toml_value v = new(TOML_FLOAT);
    v.fval = f;
    return v;
  endfunction

  static function toml_value mk_bool(bit b);
    toml_value v = new(TOML_BOOLEAN);
    v.bval = b;
    return v;
  endfunction

  static function toml_value mk_datetime(toml_datetime d);
    toml_value v = new(TOML_DATETIME);
    v.dt = d;
    return v;
  endfunction

  virtual function string to_string();
    case (ntype)
      TOML_STRING:   return $sformatf("\"%s\"", sval);
      TOML_INTEGER:  return $sformatf("%0d", ival);
      TOML_FLOAT:    return $sformatf("%g", fval);
      TOML_BOOLEAN:  return bval ? "true" : "false";
      TOML_DATETIME: return dt.to_string();
      default:       return "<value>";
    endcase
  endfunction

  // typed extraction: the node type decides, the fields of the other types
  // are simply ignored
  virtual function string as_string(string dflt = "");
    return (ntype == TOML_STRING) ? sval : dflt;
  endfunction

  virtual function longint as_longint(longint dflt = 0);
    return (ntype == TOML_INTEGER) ? ival : dflt;
  endfunction

  virtual function real as_real(real dflt = 0.0);
    if (ntype == TOML_FLOAT)   return fval;
    if (ntype == TOML_INTEGER) return ival;
    return dflt;
  endfunction

  virtual function bit as_bool(bit dflt = 0);
    return (ntype == TOML_BOOLEAN) ? bval : dflt;
  endfunction

  virtual function toml_datetime as_datetime();
    return (ntype == TOML_DATETIME) ? dt : null;
  endfunction
endclass

// ---------------------------------------------------------------------------
// array (regular or array-of-tables)
// ---------------------------------------------------------------------------
class toml_array extends toml_node;
  toml_node items[$];
  bit is_aot = 0;   // 1 if created by [[array.of.tables]] headers

  function new();
    super.new(TOML_ARRAY);
  endfunction

  function void add(toml_node n);
    items.push_back(n);
  endfunction

  function int size();
    return items.size();
  endfunction

  function toml_node get(int idx);
    if (idx < 0 || idx >= items.size()) return null;
    return items[idx];
  endfunction

  // one path segment -> array index
  virtual function toml_node child(string seg);
    if (!is_all_digits(seg)) return null;
    return get(int'(to_int(seg)));
  endfunction

  virtual function string to_string();
    return $sformatf("<array size=%0d>", items.size());
  endfunction
endclass

// ---------------------------------------------------------------------------
// table
// ---------------------------------------------------------------------------
class toml_table extends toml_node;
  toml_node members[string];
  // defined    : table was fully defined (explicit [header], dotted key,
  //              inline table or [[array element]]) -> cannot be redefined
  // from_header: table was introduced by an explicit [header] -> dotted keys
  //              may no longer add members to it (TOML 1.0/1.1 clarification)
  // sealed     : inline table -> no members may be added afterwards
  bit defined     = 0;
  bit from_header = 0;
  bit sealed      = 0;

  function new();
    super.new(TOML_TABLE);
  endfunction

  function bit exists(string k);
    return members.exists(k);
  endfunction

  function toml_node get(string k);
    if (members.exists(k)) return members[k];
    return null;
  endfunction

  function void put(string k, toml_node n);
    members[k] = n;
  endfunction

  function int size();
    return members.num();
  endfunction

  // one path segment -> member lookup (no dot splitting here)
  virtual function toml_node child(string seg);
    return get(seg);
  endfunction

  virtual function string to_string();
    return $sformatf("<table size=%0d>", members.num());
  endfunction
endclass
