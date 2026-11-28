// ---------------------------------------------------------------------------
// tomlsv_json.sv : toml-test JSON encoder
//
// Encodes a DOM into the tagged-JSON format used by the official
// toml-lang/toml-test suite:
//   {"key": {"type": "integer", "value": "42"}, ...}
// Types: string, integer, float, bool, datetime, datetime-local,
//        date-local, time-local; arrays/tables nest directly.
// ---------------------------------------------------------------------------

class toml_json;

  // -- string escaping -------------------------------------------------------
  static function string esc(string s);
    string r = "\"";
    for (int i = 0; i < s.len(); i++) begin
      int c = s.getc(i) & 8'hFF;
      case (c)
        8'hFF:   r = {r, "\\u0000"};   // NUL marker (see CH_NULMARK)
        8'h22:   r = {r, "\\\""};
        8'h5C:   r = {r, "\\\\"};
        8'h08:   r = {r, "\\b"};
        8'h09:   r = {r, "\\t"};
        8'h0A:   r = {r, "\\n"};
        8'h0C:   r = {r, "\\f"};
        8'h0D:   r = {r, "\\r"};
        default:
          if (c < 8'h20) r = {r, $sformatf("\\u%04x", c)};
          else           r = {r, ch(c)};
      endcase
    end
    return {r, "\""};
  endfunction

  // -- float value (toml-test spelling: inf / -inf / nan) --------------------
  static function string fval(real f);
    longint b = $realtobits(f);
    bit     neg = b[63];
    longint e   = (b >> 52) & 11'h7FF;
    longint m   = b & 52'hF_FFFF_FFFF_FFFF;
    if (e == 11'h7FF) begin
      if (m != 0) return "nan";
      return neg ? "-inf" : "inf";
    end
    return $sformatf("%.17g", f);
  endfunction

  // -- datetime: normalized RFC3339 from parsed fields -----------------------
  static function string dtval(toml_datetime dt);
    string s, frac = "";
    if (dt.nanosec != 0) begin
      frac = $sformatf(".%09d", dt.nanosec);
      while (frac.len() > 1 && (frac.getc(frac.len()-1) & 8'hFF) == 8'h30)
        frac = frac.substr(0, frac.len()-2);
    end
    case (dt.kind)
      TOML_DT_DATE: s = $sformatf("%04d-%02d-%02d", dt.year, dt.month, dt.day);
      TOML_DT_TIME: s = $sformatf("%02d:%02d:%02d%s",
                                  dt.hour, dt.minute, dt.second, frac);
      default: begin
        s = $sformatf("%04d-%02d-%02dT%02d:%02d:%02d%s",
                      dt.year, dt.month, dt.day,
                      dt.hour, dt.minute, dt.second, frac);
        if (dt.kind == TOML_DT_OFFSET) begin
          if (dt.offset_minutes == 0) s = {s, "Z"};
          else begin
            int a = dt.offset_minutes < 0 ? -dt.offset_minutes : dt.offset_minutes;
            s = {s, $sformatf("%s%02d:%02d",
                              dt.offset_minutes < 0 ? "-" : "+", a/60, a%60)};
          end
        end
      end
    endcase
    return s;
  endfunction

  static function string dt_type(toml_datetime dt);
    case (dt.kind)
      TOML_DT_OFFSET: return "datetime";
      TOML_DT_LOCAL:  return "datetime-local";
      TOML_DT_DATE:   return "date-local";
      TOML_DT_TIME:   return "time-local";
      default:        return "datetime";
    endcase
  endfunction

  // -- node dispatch ----------------------------------------------------------
  static function string enc(toml_node n);
    if (n == null) return "null";
    case (n.ntype)
      TOML_TABLE: begin
        toml_table t;
        string r = "{";
        bit first = 1;
        if (!$cast(t, n)) return "null";
        foreach (t.members[k]) begin
          if (!first) r = {r, ", "};
          first = 0;
          r = {r, esc(k), ": ", enc(t.members[k])};
        end
        return {r, "}"};
      end
      TOML_ARRAY: begin
        toml_array a;
        string r = "[";
        if (!$cast(a, n)) return "null";
        foreach (a.items[i]) begin
          if (i > 0) r = {r, ", "};
          r = {r, enc(a.items[i])};
        end
        return {r, "]"};
      end
      default: begin
        toml_value v;
        string ty, va;
        if (!$cast(v, n)) return "null";
        case (v.ntype)
          TOML_STRING:   begin ty = "string";  va = v.sval; end
          TOML_INTEGER:  begin ty = "integer"; va = $sformatf("%0d", v.ival); end
          TOML_FLOAT:    begin ty = "float";   va = fval(v.fval); end
          TOML_BOOLEAN:  begin ty = "bool";    va = v.bval ? "true" : "false"; end
          TOML_DATETIME: begin ty = dt_type(v.dt); va = dtval(v.dt); end
          default:       begin ty = "unknown"; va = ""; end
        endcase
        return $sformatf("{\"type\": \"%s\", \"value\": %s}", ty, esc(va));
      end
    endcase
  endfunction

  static function string encode(toml_table root);
    return enc(root);
  endfunction

endclass
