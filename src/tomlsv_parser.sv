// ---------------------------------------------------------------------------
// tomlsv_parser.sv : recursive-descent TOML 1.1.0 parser
//
// Produces a DOM rooted at `root` (a toml_table). Errors are collected in
// `errors` (with line/col) instead of throwing; parsing is best-effort and
// continues after errors where possible.
//
// Supported: comments, bare/quoted/dotted keys, all four string types,
//            integers (dec/hex/oct/bin, underscores), floats (incl. inf/nan),
//            booleans, RFC3339 datetimes, arrays (nested/multiline),
//            inline tables, [table] and [[array-of-tables]] headers,
//            duplicate-definition detection.
//
// TOML 1.1.0 additions: `\e` and `\xHH` escapes, optional seconds in
// date-time/time values, newlines + trailing commas inside inline tables.
// Everything TOML 1.0 accepts is still accepted (1.1 is a superset).
// ---------------------------------------------------------------------------

class toml_parser;
  toml_lexer lex;
  toml_table root;
  toml_table current;          // table that key/value pairs go into
  string     errors[$];

  function new(string text);
    lex     = new(text);
    root    = new();
    current = root;
  endfunction

  function bit ok();
    return errors.size() == 0;
  endfunction

  function void err(string msg);
    errors.push_back($sformatf("line %0d, col %0d: %s", lex.line, lex.col, msg));
  endfunction

  // -------------------------------------------------------------------------
  // top level
  // -------------------------------------------------------------------------
  function void parse();
    while (!lex.at_eof()) begin
      int saved;
      lex.skip_ws();
      if (lex.at_eof()) break;
      case (lex.peek())
        CH_HASH: lex.skip_comment();
        CH_LF:   void'(lex.get());
        CH_LBRK: parse_table_header();
        default: begin
          saved = lex.pos;
          parse_keyval(current);
          lex.skip_ws();
          if (lex.peek() == CH_HASH) lex.skip_comment();
          if (!lex.at_eol())
            err($sformatf("unexpected character '%c' after key/value", lex.peek()));
          else if (!lex.at_eof())
            void'(lex.get());   // consume the newline
          if (lex.pos == saved) sync_to_eol();  // guarantee progress
        end
      endcase
    end
  endfunction

  function void sync_to_eol();
    while (!lex.at_eol()) void'(lex.get());
    if (!lex.at_eof()) void'(lex.get());
  endfunction

  function bit expect_ch(int c);
    if (lex.peek() == c) begin
      void'(lex.get());
      return 1;
    end
    err($sformatf("expected '%c'", c));
    return 0;
  endfunction

  // skip whitespace, comments and newlines (inside multi-line arrays)
  function void skip_ws_comment_nl();
    forever begin
      lex.skip_ws();
      if (lex.peek() == CH_HASH) begin lex.skip_comment(); continue; end
      if (lex.peek() == CH_LF)   begin void'(lex.get());   continue; end
      break;
    end
  endfunction

  // -------------------------------------------------------------------------
  // keys
  // -------------------------------------------------------------------------
  function string parse_simple_key();
    int c = lex.peek();
    if (c == CH_QUOTE) return parse_basic_string();
    if (c == CH_APOS)  return parse_literal_string();
    begin
      string k = "";
      while (is_bare_key_char(lex.peek()))
        k = {k, ch(lex.get())};
      if (k.len() == 0)
        err($sformatf("expected key, found '%c'", c));
      return k;
    end
  endfunction

  function void parse_key_parts(ref string parts[$]);
    parts.delete();
    lex.skip_ws();
    parts.push_back(parse_simple_key());
    forever begin
      lex.skip_ws();
      if (lex.peek() == CH_DOT) begin
        void'(lex.get());
        lex.skip_ws();
        parts.push_back(parse_simple_key());
      end else break;
    end
  endfunction

  // -------------------------------------------------------------------------
  // key = value
  // -------------------------------------------------------------------------
  function void parse_keyval(toml_table ctx);
    string     parts[$];
    toml_node  val;
    toml_table t = ctx;

    parse_key_parts(parts);
    lex.skip_ws();
    if (!expect_ch(CH_EQUAL)) begin
      sync_to_eol();
      return;
    end
    lex.skip_ws();
    val = parse_value();
    if (val == null) return;   // error already recorded

    // navigate dotted-key intermediates
    for (int i = 0; i < parts.size() - 1; i++) begin
      string k = parts[i];
      if (t.sealed) begin
        err("cannot add keys to an inline table");
        return;
      end
      if (!t.exists(k)) begin
        toml_table nt = new();
        nt.defined = 1;   // tables created by dotted keys are fully defined
        t.put(k, nt);
        t = nt;
      end else begin
        toml_node n = t.get(k);
        if (n.ntype == TOML_TABLE) begin
          t = toml_table'(n);
          // dotted keys must not extend a table that was created
          // by an explicit [header]
          if (t.from_header) begin
            err($sformatf("'%s' was defined by a table header and cannot be extended by dotted keys",
                          k));
            return;
          end
        end
        else begin
          err($sformatf("key '%s' is not a table", k));
          return;
        end
      end
    end

    if (t.sealed) begin
      err("cannot add keys to an inline table");
      return;
    end
    if (t.exists(parts[parts.size() - 1])) begin
      err($sformatf("duplicate key '%s'", parts[parts.size() - 1]));
      return;
    end
    t.put(parts[parts.size() - 1], val);
  endfunction

  // -------------------------------------------------------------------------
  // [table] and [[array-of-tables]] headers
  // -------------------------------------------------------------------------
  function void parse_table_header();
    string parts[$];
    bit is_aot = 0;

    void'(lex.get());                      // '['
    if (lex.peek() == CH_LBRK) begin
      is_aot = 1;
      void'(lex.get());                    // second '['
    end
    parse_key_parts(parts);
    lex.skip_ws();
    if (is_aot) begin
      if (!expect_ch(CH_RBRK)) ;
      if (!expect_ch(CH_RBRK)) ;
    end else begin
      if (!expect_ch(CH_RBRK)) ;
    end

    lex.skip_ws();
    if (lex.peek() == CH_HASH) lex.skip_comment();
    if (!lex.at_eol())
      err("expected end of line after table header");
    else if (!lex.at_eof())
      void'(lex.get());

    if (parts.size() == 0) return;
    if (is_aot) current = open_array_table(parts);
    else        current = open_table(parts);
  endfunction

  // navigate/create parent tables of a header path; returns final container.
  // on error records it and returns null.
  function toml_table nav_parents(string parts[$], int upto);
    toml_table t = root;
    for (int i = 0; i < upto; i++) begin
      string k = parts[i];
      toml_node n;
      if (!t.exists(k)) begin
        toml_table nt = new();
        nt.defined = 0;   // implicitly created parent table
        t.put(k, nt);
        t = nt;
      end else begin
        n = t.get(k);
        if (n.ntype == TOML_TABLE) begin
          t = toml_table'(n);
        end else if (n.ntype == TOML_ARRAY) begin
          // parent is an array of tables: descend into its last element
          toml_array a = toml_array'(n);
          toml_node last;
          if (!a.is_aot || a.size() == 0) begin
            err($sformatf("invalid array of tables at key '%s'", k));
            return null;
          end
          last = a.get(a.size() - 1);
          if (last == null || last.ntype != TOML_TABLE) begin
            err($sformatf("invalid array of tables at key '%s'", k));
            return null;
          end
          t = toml_table'(last);
        end else begin
          err($sformatf("key '%s' is not a table", k));
          return null;
        end
      end
    end
    return t;
  endfunction

  function toml_table open_table(string parts[$]);
    toml_table t = nav_parents(parts, parts.size() - 1);
    string k;
    toml_node n;
    if (t == null) return current;
    k = parts[parts.size() - 1];
    if (t.sealed) begin
      err("cannot define a table inside an inline table");
      return current;
    end
    if (!t.exists(k)) begin
      toml_table nt = new();
      nt.defined = 1;
      nt.from_header = 1;
      t.put(k, nt);
      return nt;
    end
    n = t.get(k);
    if (n.ntype == TOML_TABLE) begin
      toml_table nt = toml_table'(n);
      if (nt.defined) begin
        err($sformatf("table '%s' is already defined", k));
        return current;
      end
      nt.defined = 1;     // implicit table now explicitly defined
      nt.from_header = 1;
      return nt;
    end
    err($sformatf("cannot redefine '%s' as a table", k));
    return current;
  endfunction

  function toml_table open_array_table(string parts[$]);
    toml_table t = nav_parents(parts, parts.size() - 1);
    string k;
    toml_node n;
    toml_array a;
    toml_table nt;
    if (t == null) return current;
    k = parts[parts.size() - 1];
    if (t.sealed) begin
      err("cannot define an array of tables inside an inline table");
      return current;
    end
    if (!t.exists(k)) begin
      a = new();
      a.is_aot = 1;
      t.put(k, a);
    end else begin
      n = t.get(k);
      if (n.ntype == TOML_ARRAY) begin
        a = toml_array'(n);
        if (!a.is_aot) begin
          err($sformatf("cannot redefine '%s' as an array of tables", k));
          return current;
        end
      end else begin
        err($sformatf("cannot redefine '%s' as an array of tables", k));
        return current;
      end
    end
    nt = new();
    nt.defined = 1;
    nt.from_header = 1;
    a.add(nt);
    return nt;
  endfunction

  // -------------------------------------------------------------------------
  // values
  // -------------------------------------------------------------------------
  function toml_node parse_value();
    int c = lex.peek();
    case (c)
      CH_QUOTE: begin
        if (lex.peek(1) == CH_QUOTE && lex.peek(2) == CH_QUOTE)
          return toml_value::mk_string(parse_ml_basic_string());
        return toml_value::mk_string(parse_basic_string());
      end
      CH_APOS: begin
        if (lex.peek(1) == CH_APOS && lex.peek(2) == CH_APOS)
          return toml_value::mk_string(parse_ml_literal_string());
        return toml_value::mk_string(parse_literal_string());
      end
      CH_LBRK:   return parse_array();
      CH_LBRACE: return parse_inline_table();
      default: begin
        if (c == "t" || c == "f") return parse_bool();
        if (is_digit(c) || c == CH_PLUS || c == CH_MINUS || c == "i" || c == "n")
          return parse_number_or_datetime();
        err($sformatf("invalid value start '%c'", c));
        return null;
      end
    endcase
  endfunction

  function string read_alpha_word();
    string w = "";
    while (is_alpha(lex.peek()))
      w = {w, ch(lex.get())};
    return w;
  endfunction

  function toml_node parse_bool();
    string w = read_alpha_word();
    if (w == "true")  return toml_value::mk_bool(1);
    if (w == "false") return toml_value::mk_bool(0);
    err($sformatf("invalid value '%s' (did you mean true/false?)", w));
    return null;
  endfunction

  // -------------------------------------------------------------------------
  // strings
  // -------------------------------------------------------------------------
  function string parse_basic_string();
    string s = "";
    void'(lex.get());                        // opening "
    forever begin
      int c = lex.get();
      if (c == -1)     begin err("unterminated string"); break; end
      if (c == CH_QUOTE) break;
      if (c == CH_LF)  begin err("newline in basic string"); break; end
      if (c == CH_BSLASH) s = {s, parse_escape()};
      else if (c < 32 && c != CH_TAB)
        err("control character in string");
      else
        s = {s, ch(c)};
    end
    return s;
  endfunction

  function string parse_literal_string();
    string s = "";
    void'(lex.get());                        // opening '
    forever begin
      int c = lex.get();
      if (c == -1)       begin err("unterminated literal string"); break; end
      if (c == CH_APOS)  break;
      if (c == CH_LF)    begin err("newline in literal string"); break; end
      s = {s, ch(c)};
    end
    return s;
  endfunction

  // is the backslash at peek() a "line-ending backslash" (\ ws* newline)?
  function bit is_line_ending_backslash();
    int i = 1;
    while (lex.is_ws(lex.peek(i))) i++;
    return lex.peek(i) == CH_LF;
  endfunction

  function string parse_ml_basic_string();
    string s = "";
    void'(lex.get()); void'(lex.get()); void'(lex.get());   // opening """
    if (lex.peek() == CH_LF) void'(lex.get());              // trim 1st newline
    forever begin
      int c = lex.peek();
      if (c == -1) begin err("unterminated multiline string"); break; end
      if (c == CH_QUOTE) begin
        int n = 0;
        while (lex.peek(n) == CH_QUOTE) n++;
        if (n >= 3) begin
          if (n > 5) err("too many consecutive quotes in multiline string");
          for (int i = 0; i < n - 3 && i < 2; i++) s = {s, ch(CH_QUOTE)};
          repeat (n) void'(lex.get());
          break;
        end else begin
          repeat (n) begin
            void'(lex.get());
            s = {s, ch(CH_QUOTE)};
          end
        end
      end else if (c == CH_BSLASH) begin
        if (is_line_ending_backslash()) begin
          void'(lex.get());                  // backslash
          lex.skip_ws();
          if (lex.peek() == CH_LF) void'(lex.get());
          // trim all following whitespace/newlines
          while (lex.peek() == CH_LF || lex.is_ws(lex.peek()))
            void'(lex.get());
        end else begin
          void'(lex.get());
          s = {s, parse_escape()};
        end
      end else begin
        void'(lex.get());
        s = {s, ch(c)};
      end
    end
    return s;
  endfunction

  function string parse_ml_literal_string();
    string s = "";
    void'(lex.get()); void'(lex.get()); void'(lex.get());   // opening '''
    if (lex.peek() == CH_LF) void'(lex.get());              // trim 1st newline
    forever begin
      int c = lex.peek();
      if (c == -1) begin err("unterminated multiline literal string"); break; end
      if (c == CH_APOS) begin
        int n = 0;
        while (lex.peek(n) == CH_APOS) n++;
        if (n >= 3) begin
          if (n > 5) err("too many consecutive quotes in multiline literal string");
          for (int i = 0; i < n - 3 && i < 2; i++) s = {s, ch(CH_APOS)};
          repeat (n) void'(lex.get());
          break;
        end else begin
          repeat (n) begin
            void'(lex.get());
            s = {s, ch(CH_APOS)};
          end
        end
      end else begin
        void'(lex.get());
        s = {s, ch(c)};
      end
    end
    return s;
  endfunction

  // parse one escape sequence after a consumed backslash
  function string parse_escape();
    int c = lex.get();
    case (c)
      "b":     return ch(8);
      "t":     return ch(9);
      "n":     return ch(10);
      "f":     return ch(12);
      "r":     return ch(13);
      "e":     return ch(27);                       // TOML 1.1: escape (ESC)
      "\"":    return ch(CH_QUOTE);
      "\\":    return ch(CH_BSLASH);
      "x":     return parse_unicode_escape(2);      // TOML 1.1: U+00HH
      "u":     return parse_unicode_escape(4);
      "U":     return parse_unicode_escape(8);
      default: begin
        err($sformatf("invalid escape sequence '\\%c'", c));
        return "";
      end
    endcase
  endfunction

  function string parse_unicode_escape(int ndigits);
    int cp = 0;
    for (int i = 0; i < ndigits; i++) begin
      int d = lex.get();
      if (!is_hex_digit(d)) begin
        err("invalid unicode escape");
        return "";
      end
      cp = ((cp << 4) | hex_val(d)) & 32'hFFFF_FFFF;
    end
    if (cp >= 32'hD800 && cp <= 32'hDFFF) begin
      err("unicode surrogate code point is not allowed");
      return "";
    end
    if (cp > 32'h10FFFF) begin
      err("unicode code point out of range");
      return "";
    end
    return utf8_enc(cp);
  endfunction

  // encode a unicode code point as UTF-8 bytes in a string
  // NOTE: constants must be 32-bit; a 16-bit literal like 16'h10000 truncates
  //       to 0 and silently breaks the branch selection.
  function string utf8_enc(int cp);
    if (cp == 0)                 // cannot store a NUL byte, use the marker
      return ch(CH_NULMARK);
    if (cp < 32'h80)
      return ch(cp);
    else if (cp < 32'h800)
      return {ch(32'hC0 | (cp >> 6)),
              ch(32'h80 | (cp & 32'h3F))};
    else if (cp < 32'h10000)
      return {ch(32'hE0 | (cp >> 12)),
              ch(32'h80 | ((cp >> 6) & 32'h3F)),
              ch(32'h80 | (cp & 32'h3F))};
    else
      return {ch(32'hF0 | (cp >> 18)),
              ch(32'h80 | ((cp >> 12) & 32'h3F)),
              ch(32'h80 | ((cp >> 6) & 32'h3F)),
              ch(32'h80 | (cp & 32'h3F))};
  endfunction

  // -------------------------------------------------------------------------
  // numbers and datetimes
  // -------------------------------------------------------------------------
  function bit is_numtok_char(int c);
    return is_alpha(c) || is_digit(c) || c == CH_UNDER ||
           c == CH_DOT || c == CH_COLON || c == CH_PLUS || c == CH_MINUS;
  endfunction

  function bit is_date_only(string tok);
    return tok.len() == 10 &&
           is_digits_at(tok, 0, 4) && tok.getc(4) == CH_MINUS &&
           is_digits_at(tok, 5, 2) && tok.getc(7) == CH_MINUS &&
           is_digits_at(tok, 8, 2);
  endfunction

  function toml_node parse_number_or_datetime();
    string tok = "";

    if (lex.peek() == CH_PLUS || lex.peek() == CH_MINUS)
      tok = {tok, ch(lex.get())};

    // inf / nan (with optional sign)
    if (lex.peek() == "i" || lex.peek() == "n") begin
      string w = read_alpha_word();
      tok = {tok, w};
      if (tok == "inf" || tok == "+inf")
        return toml_value::mk_float($bitstoreal(64'h7FF0_0000_0000_0000));
      if (tok == "-inf")
        return toml_value::mk_float($bitstoreal(64'hFFF0_0000_0000_0000));
      if (tok == "nan" || tok == "+nan" || tok == "-nan")
        return toml_value::mk_float($bitstoreal(64'h7FF8_0000_0000_0000));
      err($sformatf("invalid value '%s'", tok));
      return null;
    end

    while (is_numtok_char(lex.peek()))
      tok = {tok, ch(lex.get())};

    // TOML allows a space instead of 'T' between date and time
    if (is_date_only(tok) && lex.peek() == CH_SP &&
        is_digit(lex.peek(1)) && is_digit(lex.peek(2)) &&
        lex.peek(3) == CH_COLON) begin
      tok = {tok, ch(lex.get())};  // consume the space separator
      while (is_numtok_char(lex.peek()))
        tok = {tok, ch(lex.get())};
    end

    return classify_token(tok);
  endfunction

  // remove underscores, validating that each one sits between two base digits
  function bit strip_underscores(string in, ref string out, input int base);
    out = "";
    for (int i = 0; i < in.len(); i++) begin
      int c = in.getc(i);
      if (c == CH_UNDER) begin
        if (i == 0 || i == in.len() - 1 ||
            !is_base_digit(in.getc(i - 1), base) ||
            !is_base_digit(in.getc(i + 1), base)) begin
          err("underscores must be surrounded by digits");
          return 0;
        end
      end else begin
        out = {out, ch(c)};
      end
    end
    return 1;
  endfunction

  function toml_node classify_token(string tok);
    string clean;
    int i;

    if (tok.len() == 0) begin
      err("invalid value");
      return null;
    end

    // datetime?
    if (looks_like_datetime(tok))
      return parse_datetime(tok);

    // hex / oct / bin (sign is NOT allowed on non-decimal integers)
    if (tok.len() >= 2 && tok.getc(0) == "0" &&
        (tok.getc(1) == "x" || tok.getc(1) == "o" || tok.getc(1) == "b")) begin
      int base = tok.getc(1) == "x" ? 16 : (tok.getc(1) == "o" ? 8 : 2);
      string digits = tok.substr(2, tok.len() - 1);
      longint v = 0;
      if (!strip_underscores(digits, clean, base)) return null;
      if (clean.len() == 0) begin
        err("missing digits in integer");
        return null;
      end
      for (i = 0; i < clean.len(); i++) begin
        int d;
        if (!is_base_digit(clean.getc(i), base)) begin
          err($sformatf("invalid digit '%c' in base-%0d integer",
                        clean.getc(i), base));
          return null;
        end
        d = hex_val(clean.getc(i));
        v = v * base + d;
      end
      return toml_value::mk_int(v);
    end

    // float?
    if (contains_float_char(tok))
      return parse_float(tok);

    // decimal integer
    begin
      string body = tok;
      bit neg = 0;
      longint v = 0;
      if (body.getc(0) == CH_PLUS || body.getc(0) == CH_MINUS) begin
        neg = (body.getc(0) == CH_MINUS);
        body = body.substr(1, body.len() - 1);
      end
      if (!strip_underscores(body, clean, 10)) return null;
      if (clean.len() == 0) begin
        err("missing digits in integer");
        return null;
      end
      if (clean.len() > 1 && clean.getc(0) == "0") begin
        err("leading zeros are not allowed in integers");
        return null;
      end
      for (i = 0; i < clean.len(); i++) begin
        if (!is_digit(clean.getc(i))) begin
          err($sformatf("invalid character '%c' in integer", clean.getc(i)));
          return null;
        end
        v = v * 10 + (clean.getc(i) - "0");
      end
      return toml_value::mk_int(neg ? -v : v);
    end
  endfunction

  function bit contains_float_char(string tok);
    for (int i = 0; i < tok.len(); i++) begin
      int c = tok.getc(i);
      if (c == CH_DOT || c == "e" || c == "E") return 1;
    end
    return 0;
  endfunction

  function toml_node parse_float(string tok);
    string body = tok;
    string clean;
    real f = 0.0;
    int i = 0;
    int digits_before = 0, digits_after = 0;

    if (body.getc(0) == CH_PLUS || body.getc(0) == CH_MINUS)
      i = 1;
    if (!strip_underscores(body, clean, 10)) return null;

    // leading zeros are not allowed in the integer part (0.5 is fine)
    if (i < clean.len() && clean.getc(i) == "0" && i + 1 < clean.len() &&
        is_digit(clean.getc(i + 1))) begin
      err($sformatf("leading zero in float '%s'", tok));
      return null;
    end

    while (i < clean.len() && is_digit(clean.getc(i))) begin
      digits_before++;
      i++;
    end
    if (i < clean.len() && clean.getc(i) == CH_DOT) begin
      i++;
      while (i < clean.len() && is_digit(clean.getc(i))) begin
        digits_after++;
        i++;
      end
    end
    if (i < clean.len() && (clean.getc(i) == "e" || clean.getc(i) == "E")) begin
      int exp_digits = 0;
      i++;
      if (i < clean.len() &&
          (clean.getc(i) == CH_PLUS || clean.getc(i) == CH_MINUS))
        i++;
      while (i < clean.len() && is_digit(clean.getc(i))) begin
        exp_digits++;
        i++;
      end
      if (exp_digits == 0) begin
        err("missing exponent digits in float");
        return null;
      end
    end
    if (i != clean.len() || digits_before == 0 ||
        (contains_dot(clean) && digits_after == 0)) begin
      err($sformatf("invalid float '%s'", tok));
      return null;
    end
    void'($sscanf(clean, "%f", f));
    return toml_value::mk_float(f);
  endfunction

  function bit contains_dot(string s);
    for (int i = 0; i < s.len(); i++)
      if (s.getc(i) == CH_DOT) return 1;
    return 0;
  endfunction

  // -------------------------------------------------------------------------
  // datetimes
  // -------------------------------------------------------------------------
  function bit looks_like_datetime(string tok);
    // full-date:  \d{4}-\d{2}-\d{2}...
    if (tok.len() >= 10 &&
        is_digits_at(tok, 0, 4) && tok.getc(4) == CH_MINUS &&
        is_digits_at(tok, 5, 2) && tok.getc(7) == CH_MINUS &&
        is_digits_at(tok, 8, 2))
      return 1;
    // partial-time: \d{2}:\d{2}[:\d{2}]... (seconds optional since 1.1)
    if (tok.len() >= 5 &&
        is_digits_at(tok, 0, 2) && tok.getc(2) == CH_COLON &&
        is_digits_at(tok, 3, 2))
      return 1;
    return 0;
  endfunction

  // number of days in a month (proleptic Gregorian rules)
  function int days_in_month(int y, int m);
    case (m)
      1, 3, 5, 7, 8, 10, 12: return 31;
      4, 6, 9, 11:           return 30;
      2: return ((y % 4 == 0 && y % 100 != 0) || y % 400 == 0) ? 29 : 28;
      default:               return 0;
    endcase
  endfunction

  function toml_node parse_datetime(string tok);
    toml_datetime dt = new();
    int i = 0;
    dt.raw = tok;

    if (tok.len() >= 10 && tok.getc(4) == CH_MINUS) begin
      // date part
      dt.year  = to_int(tok.substr(0, 3));
      dt.month = to_int(tok.substr(5, 6));
      dt.day   = to_int(tok.substr(8, 9));
      if (dt.month < 1 || dt.month > 12) begin
        err($sformatf("month out of range in date '%s'", tok));
        return null;
      end
      if (dt.day < 1 || dt.day > days_in_month(dt.year, dt.month)) begin
        err($sformatf("day out of range in date '%s'", tok));
        return null;
      end
      i = 10;
      if (tok.len() == 10) begin
        dt.kind = TOML_DT_DATE;
        return toml_value::mk_datetime(dt);
      end
      if (tok.getc(10) == "T" || tok.getc(10) == "t" ||
          tok.getc(10) == " ") begin
        dt.kind = TOML_DT_LOCAL;
        i = 11;
        if (!parse_time_part(tok, i, dt)) return null;
      end else begin
        err($sformatf("invalid datetime '%s'", tok));
        return null;
      end
    end else begin
      // local time only
      dt.kind = TOML_DT_TIME;
      if (!parse_time_part(tok, i, dt)) return null;
    end
    return toml_value::mk_datetime(dt);
  endfunction

  // parse hh:mm[:ss][.frac][offset] starting at index i; advances i
  // (TOML 1.1: seconds are optional, ":00" is assumed when omitted)
  function bit parse_time_part(string tok, ref int i, toml_datetime dt);
    bit has_secs = 0;
    if (!is_digits_at(tok, i, 2) || tok.getc(i + 2) != CH_COLON ||
        !is_digits_at(tok, i + 3, 2)) begin
      err($sformatf("invalid time in datetime '%s'", tok));
      return 0;
    end
    dt.hour   = to_int(tok.substr(i, i + 1));
    dt.minute = to_int(tok.substr(i + 3, i + 4));
    dt.second = 0;
    i += 5;

    if (i < tok.len() && tok.getc(i) == CH_COLON) begin
      // seconds are present
      if (!is_digits_at(tok, i + 1, 2)) begin
        err($sformatf("invalid time in datetime '%s'", tok));
        return 0;
      end
      dt.second = to_int(tok.substr(i + 1, i + 2));
      has_secs  = 1;
      i += 3;
    end
    if (dt.hour > 23) begin
      err($sformatf("hour out of range in time '%s'", tok));
      return 0;
    end
    if (dt.minute > 59) begin
      err($sformatf("minute out of range in time '%s'", tok));
      return 0;
    end
    if (dt.second > 60) begin    // 60 allowed for leap seconds
      err($sformatf("second out of range in time '%s'", tok));
      return 0;
    end

    // fractional seconds (only after a seconds field, per the ABNF)
    if (!has_secs && i < tok.len() && tok.getc(i) == CH_DOT) begin
      err($sformatf("fractional seconds require a seconds field in '%s'", tok));
      return 0;
    end
    if (i < tok.len() && tok.getc(i) == CH_DOT) begin
      string fs = "";
      int j = i + 1;
      while (j < tok.len() && is_digit(tok.getc(j))) begin
        fs = {fs, ch(tok.getc(j))};
        j++;
      end
      if (fs.len() == 0) begin
        err("missing fractional second digits");
        return 0;
      end
      // nanosecond resolution: first 9 digits, padded
      begin
        int ns = 0;
        for (int k = 0; k < 9; k++)
          ns = ns * 10 + (k < fs.len() ? (fs.getc(k) - "0") : 0);
        dt.nanosec = ns;
      end
      i = j;
    end

    // offset (not allowed on local time)
    if (dt.kind != TOML_DT_TIME && i < tok.len()) begin
      int c = tok.getc(i);
      if (c == "Z" || c == "z") begin
        dt.kind = TOML_DT_OFFSET;
        dt.offset_minutes = 0;
        i++;
      end else if (c == CH_PLUS || c == CH_MINUS) begin
        int sgn = (c == CH_MINUS) ? -1 : 1;
        if (!is_digits_at(tok, i + 1, 2) || tok.getc(i + 3) != CH_COLON ||
            !is_digits_at(tok, i + 4, 2)) begin
          err($sformatf("invalid offset in datetime '%s'", tok));
          return 0;
        end
        if (to_int(tok.substr(i + 1, i + 2)) > 23 ||
            to_int(tok.substr(i + 4, i + 5)) > 59) begin
          err($sformatf("offset out of range in datetime '%s'", tok));
          return 0;
        end
        dt.offset_minutes = sgn * (to_int(tok.substr(i + 1, i + 2)) * 60 +
                                   to_int(tok.substr(i + 4, i + 5)));
        dt.kind = TOML_DT_OFFSET;
        i += 6;
      end else begin
        err($sformatf("invalid datetime '%s'", tok));
        return 0;
      end
    end

    if (i != tok.len()) begin
      err($sformatf("trailing characters in datetime '%s'", tok));
      return 0;
    end
    if (dt.hour > 23 || dt.minute > 59 || dt.second > 60) begin
      err($sformatf("time out of range in datetime '%s'", tok));
      return 0;
    end
    return 1;
  endfunction

  // -------------------------------------------------------------------------
  // arrays
  // -------------------------------------------------------------------------
  function toml_array parse_array();
    toml_array a = new();
    void'(lex.get());                        // '['
    forever begin
      toml_node v;
      skip_ws_comment_nl();
      if (lex.peek() == CH_RBRK) begin void'(lex.get()); break; end
      if (lex.at_eof()) begin err("unterminated array"); break; end
      v = parse_value();
      if (v != null) a.add(v);
      else sync_in_array();
      skip_ws_comment_nl();
      if (lex.peek() == CH_COMMA) begin void'(lex.get()); continue; end
      if (lex.peek() == CH_RBRK)  begin void'(lex.get()); break;    end
      err("expected ',' or ']' in array");
      sync_in_array();
      if (lex.at_eof()) break;
    end
    return a;
  endfunction

  function void sync_in_array();
    while (!lex.at_eof() &&
           !(lex.peek() == CH_COMMA || lex.peek() == CH_RBRK ||
             lex.peek() == CH_LF))
      void'(lex.get());
  endfunction

  // -------------------------------------------------------------------------
  // inline tables
  // -------------------------------------------------------------------------
  // TOML 1.1: an inline table may span several lines, contain comments, and
  // end with a trailing comma.
  function toml_table parse_inline_table();
    toml_table t = new();
    void'(lex.get());                        // '{'
    skip_ws_comment_nl();
    if (lex.peek() == CH_RBRACE) begin
      void'(lex.get());
      t.sealed = 1;
      return t;
    end
    forever begin
      parse_keyval(t);
      skip_ws_comment_nl();
      if (lex.peek() == CH_COMMA) begin
        void'(lex.get());
        skip_ws_comment_nl();
        if (lex.peek() == CH_RBRACE) begin     // trailing comma (TOML 1.1)
          void'(lex.get());
          break;
        end
        continue;
      end
      if (lex.peek() == CH_RBRACE) begin
        void'(lex.get());
        break;
      end
      err("expected ',' or '}' in inline table");
      if (lex.at_eof()) break;
      void'(lex.get());                      // guarantee progress
    end
    t.sealed = 1;
    return t;
  endfunction
endclass
