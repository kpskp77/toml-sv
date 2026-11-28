// ---------------------------------------------------------------------------
// tomlsv_dom.sv : DOM node classes (value / array / table)
// ---------------------------------------------------------------------------

class toml_node;
  toml_type_e ntype;

  function new(toml_type_e t = TOML_INVALID);
    ntype = t;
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

  virtual function string to_string();
    return $sformatf("<table size=%0d>", members.num());
  endfunction
endclass
