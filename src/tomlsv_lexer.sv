// ---------------------------------------------------------------------------
// tomlsv_lexer.sv : character cursor over the source text
//
// TOML lexing is context-sensitive (keys vs values, table headers), so this
// class deliberately provides only low-level cursor primitives; all grammar
// decisions live in toml_parser.
// ---------------------------------------------------------------------------

class toml_lexer;
  string src;
  int pos  = 0;
  int line = 1;
  int col  = 1;

  function new(string s);
    src = s;
  endfunction

  function bit at_eof();
    return pos >= src.len();
  endfunction

  // peek at char `offs` ahead, -1 if past EOF
  // (getc returns a signed byte; mask to keep UTF-8 bytes positive)
  function int peek(int offs = 0);
    if (pos + offs >= src.len()) return -1;
    return src.getc(pos + offs) & 8'hFF;
  endfunction

  // consume one char, -1 at EOF
  function int get();
    int c;
    if (pos >= src.len()) return -1;
    c = src.getc(pos) & 8'hFF;
    pos++;
    if (c == CH_LF) begin
      line++;
      col = 1;
    end else begin
      col++;
    end
    return c;
  endfunction

  function bit at_eol();
    return at_eof() || peek() == CH_LF;
  endfunction

  function bit is_ws(int c);
    return c == CH_SP || c == CH_TAB;
  endfunction

  // skip spaces/tabs only
  function void skip_ws();
    while (is_ws(peek())) void'(get());
  endfunction

  // skip a '#' comment up to (not including) the newline
  function void skip_comment();
    if (peek() == CH_HASH)
      while (!at_eol()) void'(get());
  endfunction
endclass
