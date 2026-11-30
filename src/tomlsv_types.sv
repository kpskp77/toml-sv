// ---------------------------------------------------------------------------
// tomlsv_types.sv : common types, character helpers, datetime class
// ---------------------------------------------------------------------------

typedef enum {
  TOML_INVALID,
  TOML_STRING,
  TOML_INTEGER,
  TOML_FLOAT,
  TOML_BOOLEAN,
  TOML_DATETIME,
  TOML_ARRAY,
  TOML_TABLE
} toml_type_e;

typedef enum {
  TOML_DT_OFFSET,   // 1979-05-27T07:32:00Z / with numeric offset
  TOML_DT_LOCAL,    // 1979-05-27T07:32:00
  TOML_DT_DATE,     // 1979-05-27
  TOML_DT_TIME      // 07:32:00
} toml_dt_kind_e;

// character constants (avoid repeating string-literal comparisons)
localparam int CH_LF     = 10;
localparam int CH_CR     = 13;
localparam int CH_TAB    = 9;
localparam int CH_SP     = 32;
localparam int CH_HASH   = 35;  // #
localparam int CH_QUOTE  = 34;  // "
localparam int CH_APOS   = 39;  // '
localparam int CH_LBRK   = 91;  // [
localparam int CH_RBRK   = 93;  // ]
localparam int CH_LBRACE = 123; // {
localparam int CH_RBRACE = 125; // }
localparam int CH_COMMA  = 44;  // ,
localparam int CH_DOT    = 46;  // .
localparam int CH_EQUAL  = 61;  // =
localparam int CH_BSLASH = 92;  // backslash
localparam int CH_UNDER  = 95;  // _
localparam int CH_PLUS   = 43;  // +
localparam int CH_MINUS  = 45;  // -
localparam int CH_COLON  = 58;  // :

// NUL workaround --------------------------------------------------------------
// VCS' $sformatf("%c", 0) yields a space, so an SV string cannot carry a NUL
// byte. Escaped \u0000 values are therefore stored as this marker byte. 0xFF
// never occurs in valid UTF-8, so the marker is unambiguous.
localparam int CH_NULMARK = 8'hFF;

// ---------------------------------------------------------------------------
// character classification helpers
// ---------------------------------------------------------------------------
function automatic bit is_digit(int c);
  return (c >= "0" && c <= "9");
endfunction

function automatic bit is_alpha(int c);
  return (c >= "a" && c <= "z") || (c >= "A" && c <= "Z");
endfunction

function automatic bit is_hex_digit(int c);
  return is_digit(c) || (c >= "a" && c <= "f") || (c >= "A" && c <= "F");
endfunction

function automatic bit is_bare_key_char(int c);
  return is_alpha(c) || is_digit(c) || c == CH_UNDER || c == CH_MINUS;
endfunction

function automatic bit is_base_digit(int c, int base);
  case (base)
    2:       return (c == "0" || c == "1");
    8:       return (c >= "0" && c <= "7");
    10:      return is_digit(c);
    16:      return is_hex_digit(c);
    default: return 0;
  endcase
endfunction

// numeric value of a hex digit character
function automatic int hex_val(int c);
  if (c >= "0" && c <= "9") return c - "0";
  if (c >= "a" && c <= "f") return c - "a" + 10;
  if (c >= "A" && c <= "F") return c - "A" + 10;
  return -1;
endfunction

// single byte -> string (safe wrapper around %c)
function automatic string ch(int c);
  return $sformatf("%c", c);
endfunction

// string -> longint (best effort)
function automatic longint to_int(string s);
  longint v = 0;
  void'($sscanf(s, "%d", v));
  return v;
endfunction

// check that s[i .. i+n-1] are all decimal digits
function automatic bit is_digits_at(string s, int i, int n);
  if (i < 0 || i + n > s.len()) return 0;
  for (int k = i; k < i + n; k++)
    if (!is_digit(s.getc(k))) return 0;
  return 1;
endfunction

function automatic bit is_all_digits(string s);
  if (s.len() == 0) return 0;
  return is_digits_at(s, 0, s.len());
endfunction

// split a dotted lookup path into its segments ("a.b.0" -> {"a", "b", "0"})
function automatic void split_key_path(string path, ref string parts[$]);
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

// strip CRLF -> LF so the lexer only deals with '\n'
function automatic string normalize_newlines(string in);
  string out = "";
  for (int i = 0; i < in.len(); i++) begin
    if (in.getc(i) == CH_CR && i + 1 < in.len() && in.getc(i + 1) == CH_LF)
      continue;
    out = {out, ch(in.getc(i))};
  end
  return out;
endfunction

// ---------------------------------------------------------------------------
// input validation (only TAB and LF may appear as raw control
// characters, the document must be valid UTF-8, and a BOM is only allowed
// once at the very start)
// ---------------------------------------------------------------------------

// line/column (1-based) of byte index `idx` inside a byte queue
function automatic string pos_of(int unsigned b[$], int idx);
  int line = 1, col = 1;
  for (int i = 0; i < idx && i < b.size(); i++)
    if (b[i] == CH_LF) begin
      line++;
      col = 1;
    end else
      col++;
  return $sformatf("line %0d, col %0d", line, col);
endfunction

function automatic bit is_ctrl_byte(int c);
  return (c < 8'h20 && c != CH_TAB && c != CH_LF) || c == 8'h7F;
endfunction

// Strict UTF-8 check over raw bytes. Returns 1 when valid; otherwise 0 with
// `bad` set to the index of the offending byte.
function automatic bit utf8_scan(int unsigned b[$], ref int bad);
  int i = 0;
  int n = b.size();
  int c, c1, c2, c3;
  bad = -1;
  while (i < n) begin
    c = b[i];
    if (c < 8'h80) begin
      i++;
      continue;
    end
    if (c >= 8'hC2 && c <= 8'hDF) begin
      if (i + 2 > n) begin bad = i; return 0; end
      c1 = b[i + 1];
      if (c1 < 8'h80 || c1 > 8'hBF) begin bad = i; return 0; end
      i += 2;
    end
    else if (c == 8'hE0) begin
      if (i + 3 > n) begin bad = i; return 0; end
      c1 = b[i + 1]; c2 = b[i + 2];
      if (c1 < 8'hA0 || c1 > 8'hBF || c2 < 8'h80 || c2 > 8'hBF)
        begin bad = i; return 0; end
      i += 3;
    end
    else if ((c >= 8'hE1 && c <= 8'hEC) || c == 8'hEE || c == 8'hEF) begin
      if (i + 3 > n) begin bad = i; return 0; end
      c1 = b[i + 1]; c2 = b[i + 2];
      if (c1 < 8'h80 || c1 > 8'hBF || c2 < 8'h80 || c2 > 8'hBF)
        begin bad = i; return 0; end
      i += 3;
    end
    else if (c == 8'hED) begin            // exclude UTF-16 surrogates
      if (i + 3 > n) begin bad = i; return 0; end
      c1 = b[i + 1]; c2 = b[i + 2];
      if (c1 < 8'h80 || c1 > 8'h9F || c2 < 8'h80 || c2 > 8'hBF)
        begin bad = i; return 0; end
      i += 3;
    end
    else if (c == 8'hF0) begin
      if (i + 4 > n) begin bad = i; return 0; end
      c1 = b[i + 1]; c2 = b[i + 2]; c3 = b[i + 3];
      if (c1 < 8'h90 || c1 > 8'hBF || c2 < 8'h80 || c2 > 8'hBF ||
          c3 < 8'h80 || c3 > 8'hBF) begin bad = i; return 0; end
      i += 4;
    end
    else if (c >= 8'hF1 && c <= 8'hF3) begin
      if (i + 4 > n) begin bad = i; return 0; end
      c1 = b[i + 1]; c2 = b[i + 2]; c3 = b[i + 3];
      if (c1 < 8'h80 || c1 > 8'hBF || c2 < 8'h80 || c2 > 8'hBF ||
          c3 < 8'h80 || c3 > 8'hBF) begin bad = i; return 0; end
      i += 4;
    end
    else if (c == 8'hF4) begin            // stop at U+10FFFF
      if (i + 4 > n) begin bad = i; return 0; end
      c1 = b[i + 1]; c2 = b[i + 2]; c3 = b[i + 3];
      if (c1 < 8'h80 || c1 > 8'h8F || c2 < 8'h80 || c2 > 8'hBF ||
          c3 < 8'h80 || c3 > 8'hBF) begin bad = i; return 0; end
      i += 4;
    end
    else begin
      bad = i;                            // 0x80-0xC1, 0xF5-0xFF
      return 0;
    end
  end
  return 1;
endfunction

// Validate a raw document given as bytes. Returns "" when acceptable,
// otherwise a "line L, col C: msg" diagnostic.
// Works on bytes (not on a string) so that NUL bytes cannot get lost in
// string handling.
function automatic string validate_bytes(int unsigned b[$]);
  int n = b.size();
  int bad;
  int start = 0;

  // allow exactly one UTF-8 BOM at the start
  if (n >= 3 && b[0] == 8'hEF && b[1] == 8'hBB && b[2] == 8'hBF)
    start = 3;

  for (int i = start; i < n; i++) begin
    int c = b[i];
    if (is_ctrl_byte(c)) begin
      // a CR is fine only as part of CRLF
      if (c == CH_CR && i + 1 < n && b[i + 1] == CH_LF)
        continue;
      return {pos_of(b, i), $sformatf(": control character 0x%02x is not allowed", c)};
    end
    // stray BOM after the first one
    if (c == 8'hEF && i + 3 <= n && b[i + 1] == 8'hBB && b[i + 2] == 8'hBF)
      return {pos_of(b, i), ": byte order mark is only allowed at the start"};
  end

  if (!utf8_scan(b, bad))
    return {pos_of(b, bad), "invalid UTF-8 encoding"};

  return "";
endfunction

// convenience wrapper for callers that already hold the document as a string
function automatic string validate_text(string s);
  int unsigned b[$];
  for (int i = 0; i < s.len(); i++) b.push_back(s.getc(i) & 8'hFF);
  return validate_bytes(b);
endfunction

// ---------------------------------------------------------------------------
// toml_datetime : parsed representation of TOML date/time values
// ---------------------------------------------------------------------------
class toml_datetime;
  toml_dt_kind_e kind;
  int year, month, day;
  int hour, minute, second;
  int nanosec;          // fractional seconds, nanosecond resolution
  int offset_minutes;   // only meaningful for TOML_DT_OFFSET
  string raw;           // original token text

  function new();
    kind = TOML_DT_LOCAL;
    year = 0; month = 0; day = 0;
    hour = 0; minute = 0; second = 0;
    nanosec = 0; offset_minutes = 0;
    raw = "";
  endfunction

  function string to_string();
    string s;
    if (raw != "") return raw;
    case (kind)
      TOML_DT_DATE: s = $sformatf("%04d-%02d-%02d", year, month, day);
      TOML_DT_TIME: s = $sformatf("%02d:%02d:%02d", hour, minute, second);
      default:      s = $sformatf("%04d-%02d-%02dT%02d:%02d:%02d",
                                  year, month, day, hour, minute, second);
    endcase
    if (kind != TOML_DT_DATE && nanosec != 0)
      s = {s, $sformatf(".%09d", nanosec)};
    if (kind == TOML_DT_OFFSET) begin
      if (offset_minutes == 0) s = {s, "Z"};
      else begin
        int a = offset_minutes < 0 ? -offset_minutes : offset_minutes;
        s = {s, $sformatf("%s%02d:%02d",
                          offset_minutes < 0 ? "-" : "+", a / 60, a % 60)};
      end
    end
    return s;
  endfunction
endclass
