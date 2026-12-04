## The inline content of a paragraph or a heading, read as CommonMark does: code spans, emphasis and strong emphasis,
## links and images, autolinks, backslash escapes, entities and line breaks.
##
## A grammar of agc-grammy cuts the text into tokens: runs of text, single characters that may start something, runs
## of `*`, `_` or backticks, escapes and entities. Each token rule matches a fixed set of characters or a bounded
## pattern, so the grammar never backtracks over more than a few characters. The rest is the algorithm of the spec,
## in one pass over the tokens: a code span looks for its closing run in a table of the runs, a `]` looks for its link
## destination with the nesting of parentheses held to 32, and emphasis uses the delimiter stack with its "openers
## bottom", so the work grows with the text.

import Ast from "ast"
import Autolinks from "autolinks"
import Entities from "entities"
import Grammy from "pkg/grammy/grammy"
import RawHtml from "raw_html"

## The compiled grammar and the nesting limit.
struct Parser
  grammar: Optional[Grammy.Grammar]
  max_depth: Int
  autolinks: Bool
end

def parser(max_depth: Int, autolinks: Bool) -> Parser
  case COMPILED.get(0)
    ok(g) -> return Parser(grammar: some(g), max_depth: max_depth, autolinks: autolinks)
    error(_) -> nil
  end

  # The grammar is a constant of this file, so it always compiles; without it the text is read as plain text.
  grammar = case Grammy.compile(GRAMMAR)
    ok(g) ->
      _ = COMPILED.put_new(0, g)
      some(g)
    error(_) -> none
  end

  Parser(grammar: grammar, max_depth: max_depth, autolinks: autolinks)
end

def parse(p: Parser, text: String) -> List[Ast.Inline]
  return [] if text.empty?

  case p.grammar
    some(grammar) ->
      case Grammy.run(grammar, "inline", text)
        ok(tree) -> read(text, tree.children, p)
        error(_) -> [Ast.Inline.Text(text)]
      end

    none -> [Ast.Inline.Text(text)]
  end
end

## `text` with its backslash escapes and entities read, as in a link destination, a title or an info string.
def unescape(text: String) -> String
  return text if !text.include?("\\") and !text.include?("&")

  chars = text.split("")
  unescape_range(chars, 0, chars.size)
end

private

# The compiled grammar, made once for the run: compiling it costs more than reading a short text.
COMPILED: ATS[Int, Grammy.Grammar] = ATS.new()
GRAMMAR = <<~G
  inline = { (text | single | run | other)* }
  text = @{ [^\\\\&`*_!\\[\\]<\n]+ }
  single = @{ [\\\\&\\[\\]<\n!] }
  run = @{ "*"+ | "_"+ | "`"+ }
  other = @{ ANY }
G
PUNCTUATION = "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"
# The deepest nesting of parentheses in a link destination, as cmark has it.
MAX_PARENS = 32
NO_DELIM = -1
REPLACEMENT = 0xFFFD
FORM_FEED = String.from_code(12)
DECIMAL = "0123456789"
HEX = "0123456789abcdefABCDEF"
EMAIL_LOCAL = ".!#$%&'*+/=?^_`{|}~-"

# What a token or a construct adds to the output, in order. A `Delim` and an `Open` are written once the matching
# is known: how much of a run of `*` or `_` became emphasis, and whether a `[` became a link.
enum Piece
  Lit(String)
  Code(String)
  Soft
  Hard
  Delim(Int)
  Open(Int)
  Close(Int)
  Auto(String, String)
  # Text inside raw HTML, which no bare autolink is read in.
  Quiet(String)
end

# A run of `*` or `_` on the delimiter stack, linked to its neighbours by index. `opens` and `closes` are the lengths
# (1 or 2) of the emphasis it opened and closed, in the order they matched.
struct Delim
  piece: Int
  char: String
  count: Int
  orig: Int
  can_open: Bool
  can_close: Bool
  prev: Int
  next: Int
  opens: List[Int] = []
  closes: List[Int] = []
end

struct Target
  dest: String
  title: String
  stop: Int
end

struct Bracket
  image: Bool
  # The top of the delimiter stack when the bracket opened: emphasis inside the link is matched above it.
  bottom: Int
  link: Optional[Target] = none
end

struct State
  chars: List[String]
  size: Int
  pieces: List[Piece]
  delims: List[Delim]
  top: Int
  brackets: List[Bracket]
  # The open brackets (indexes of `brackets`), `open_count` of them, and below `inactive_below` a `[` can no longer
  # make a link, as a link holds no link.
  open: List[Int]
  open_count: Int
  inactive_below: Int
  # The start of each run of backticks of each length, and how far a search for a closing run has gone.
  tick_runs: Map[Int, List[Int]]
  tick_seen: Map[Int, Int]
end

struct Tok
  rule: String
  start: Int
  stop: Int
end

struct Stepped
  st: State
  pos: Int
end

enum Span
  Root
  Em
  Strong
  Link(Int)
end

# An open span of the tree: its finished items and the text that follows them, joined once.
struct Frame
  span: Span
  items: List[Ast.Inline] = []
  texts: List[String] = []
  quiet: List[Bool] = []
end

struct Builder
  frames: List[Frame]
  count: Int
  # The spans opened past the depth limit, as the text that closes each.
  flats: List[String]
  flat_count: Int
  # Bare autolinks are read in a text outside links when `autolinks` is on; `links` counts the open links and images.
  autolinks: Bool
  links: Int = 0
end

def read(text: String, nodes: List[Grammy.Node], parser: Parser) -> List[Ast.Inline]
  chars = text.split("")
  toks = nodes.map do |n| Tok(rule: n.rule, start: n.start, stop: n.stop) end
  st = State(
    chars: chars,
    size: chars.size,
    pieces: [],
    delims: [],
    top: NO_DELIM,
    brackets: [],
    open: [],
    open_count: 0,
    inactive_below: 0,
    tick_runs: tick_runs(chars),
    tick_seen: {},
  )

  bare = parser.autolinks and Autolinks.candidates?(text)
  html = RawHtml.Html()
  quiet_until = 0
  i = 0
  pos = 0
  while pos < st.size
    while toks[i].stop <= pos
      i += 1
    end

    # A construct may end inside a token: what is left of it is read as a token of its own.
    tok = toks[i].with(start: pos)
    if bare and pos >= quiet_until and chars[pos] == "<"
      ended = RawHtml.ending(html, chars, pos)
      html = ended.html
      quiet_until = ended.stop
    end

    quiet = pos < quiet_until
    if quiet and tok.rule == "text" and tok.stop > quiet_until
      tok = tok.with(stop: quiet_until)
    end

    first = st.pieces.size
    stepped = step(st, tok)
    st = stepped.st
    if quiet
      st = hush(st, first)
    end

    pos = stepped.pos
  end

  st = process_emphasis(st, NO_DELIM)
  tree(st, parser.max_depth, bare)
end

# The text pieces from `from` on, read inside raw HTML.
def hush(st: State, from: Int) -> State
  pieces = st.pieces
  for k in from...pieces.size
    case pieces[k]
      Piece.Lit(text) -> pieces = pieces.set(k, Piece.Quiet(text))
      _ -> nil
    end
  end

  st.with(pieces: pieces)
end

def step(st: State, tok: Tok) -> Stepped
  chars = st.chars
  first = chars[tok.start]
  case tok.rule
    "text" -> Stepped(st: lit(st, slice(chars, tok.start, tok.stop)), pos: tok.stop)
    "single" -> single(st, first, tok.start)
    "run" ->
      if first == "`"
        code_span(st, tok)
      else
        Stepped(st: delimiter_run(st, tok, first), pos: tok.stop)
      end

    _ -> Stepped(st: lit(st, first), pos: tok.stop)
  end
end

def single(st: State, ch: String, at: Int) -> Stepped
  case ch
    "\n" -> Stepped(st: line_break(st), pos: at + 1)
    "[" -> Stepped(st: open_bracket(st, false), pos: at + 1)
    "!" ->
      if at + 1 < st.size and st.chars[at + 1] == "["
        Stepped(st: open_bracket(st, true), pos: at + 2)
      else
        Stepped(st: lit(st, "!"), pos: at + 1)
      end

    "]" -> close_bracket(st, at)
    "<" -> autolink(st, at)
    "\\" -> escape(st, at)
    "&" ->
      stop = entity_end(st.chars, at, st.size)
      if stop > at
        Stepped(st: lit(st, entity(slice(st.chars, at, stop))), pos: stop)
      else
        Stepped(st: lit(st, "&"), pos: at + 1)
      end

    _ -> Stepped(st: lit(st, ch), pos: at + 1)
  end
end

# A backslash before a line break is a hard break, before punctuation it makes that character text, and before
# anything else it is text itself.
def escape(st: State, at: Int) -> Stepped
  return Stepped(st: lit(st, "\\"), pos: at + 1) if at + 1 >= st.size

  after = st.chars[at + 1]
  return Stepped(st: hard_break(st), pos: at + 2) if after == "\n"
  return Stepped(st: lit(st, after), pos: at + 2) if PUNCTUATION.include?(after)

  Stepped(st: lit(st, "\\"), pos: at + 1)
end

def add(st: State, piece: Piece) -> State = st.with(pieces: st.pieces.push(piece))

def lit(st: State, text: String) -> State = add(st, Piece.Lit(text))

# The characters `from...to`, read one by one: dropping the head of a long list would copy its tail each time.
def slice(chars: List[String], from: Int, to: Int) -> String = (from...to).map { |i| chars[i] }.join("")

# A line break: hard after two spaces or more, soft otherwise. The spaces at the end of the line go either way.
def line_break(st: State) -> State
  if st.pieces.size > 0
    case st.pieces.last
      Piece.Lit(text) -> return end_line(st, text, Piece.Lit(strip_end(text)))
      Piece.Quiet(text) -> return end_line(st, text, Piece.Quiet(strip_end(text)))
      Piece.Code(_), Piece.Soft, Piece.Hard, Piece.Delim(_), Piece.Open(_), Piece.Close(_), Piece.Auto(_, _) -> nil
    end
  end

  add(st, Piece.Soft)
end

# The last piece, `text`, as `kept` without its spaces at the end, then the break they make.
def end_line(st: State, text: String, kept: Piece) -> State
  pieces = st.pieces.set(st.pieces.size - 1, kept)
  return add(st.with(pieces: pieces), Piece.Hard) if text.length - strip_end(text).length >= 2

  add(st.with(pieces: pieces), Piece.Soft)
end

def hard_break(st: State) -> State = add(st, Piece.Hard)

def strip_end(text: String) -> String
  i = text.length
  while i > 0 and text.at(i - 1) == " "
    i -= 1
  end

  text.slice(0, i)
end

def entity(text: String) -> String
  body = text.slice(1, text.length - 2)
  if body.start_with?("#")
    digits = body.slice(1, body.length - 1)
    code = 0
    if digits.start_with?("x") or digits.start_with?("X")
      code = number(digits.slice(1, digits.length - 1), 16)
    else
      code = number(digits, 10)
    end

    if code == 0 or code > 0x10FFFF or (code >= 0xD800 and code <= 0xDFFF)
      code = REPLACEMENT
    end

    return String.from_code(code)
  end

  Entities.decode(body).unwrap_or(text)
end

# The value of the digits the grammar matched (7 decimal or 6 hexadecimal at most, so it fits).
def number(digits: String, base: Int) -> Int
  digits.split("").reduce(0) do |total, d| total * base + "0123456789abcdef".index_of(d.downcase).unwrap_or(0) end
end

def tick_runs(chars: List[String]) -> Map[Int, List[Int]]
  runs: Map[Int, List[Int]] = {}
  i = 0
  while i < chars.size
    if chars[i] == "`"
      start = i
      while i < chars.size and chars[i] == "`"
        i += 1
      end

      size = i - start
      runs = runs.put(size, runs.get(size, []).push(start))
    else
      i += 1
    end
  end

  runs
end

# A run of backticks opens a code span when a later run has the same length. The search for each length only moves
# forward, as the openers come in order.
def code_span(st: State, tok: Tok) -> Stepped
  size = tok.stop - tok.start
  starts = st.tick_runs.get(size, [])
  k = st.tick_seen.get(size, 0)
  while k < starts.size and starts[k] < tok.stop
    k += 1
  end

  seen = st.tick_seen.put(size, k)
  if k >= starts.size
    return Stepped(st: lit(st.with(tick_seen: seen), slice(st.chars, tok.start, tok.stop)), pos: tok.stop)
  end

  close = starts[k]
  body = slice(st.chars, tok.stop, close).replace("\n", " ")
  if body.length >= 2 and body.start_with?(" ") and body.end_with?(" ") and !body.strip.empty?
    body = body.slice(1, body.length - 2)
  end

  Stepped(st: add(st.with(tick_seen: seen), Piece.Code(body)), pos: close + size)
end

def delimiter_run(st: State, tok: Tok, ch: String) -> State
  before = " "
  if tok.start > 0
    before = st.chars[tok.start - 1]
  end

  after = " "
  if tok.stop < st.size
    after = st.chars[tok.stop]
  end

  left = !space?(after) and (!punct?(after) or space?(before) or punct?(before))
  right = !space?(before) and (!punct?(before) or space?(after) or punct?(after))
  can_open = left
  can_close = right
  if ch == "_"
    can_open = left and (!right or punct?(before))
    can_close = right and (!left or punct?(after))
  end

  count = tok.stop - tok.start
  index = st.delims.size
  d = Delim(
    piece: st.pieces.size,
    char: ch,
    count: count,
    orig: count,
    can_open: can_open,
    can_close: can_close,
    prev: st.top,
    next: NO_DELIM,
  )

  delims = st.delims.push(d)
  if st.top != NO_DELIM
    delims = delims.set(st.top, delims[st.top].with(next: index))
  end

  add(st.with(delims: delims, top: index), Piece.Delim(index))
end

def open_bracket(st: State, image: Bool) -> State
  index = st.brackets.size
  brackets = st.brackets.push(Bracket(image: image, bottom: st.top))
  open = st.open
  if st.open_count < open.size
    open = open.set(st.open_count, index)
  else
    open = open.push(index)
  end

  add(st.with(brackets: brackets, open: open, open_count: st.open_count + 1), Piece.Open(index))
end

def close_bracket(state: State, at: Int) -> Stepped
  st = state
  return Stepped(st: lit(st, "]"), pos: at + 1) if st.open_count == 0

  slot = st.open_count - 1
  index = st.open[slot]
  bracket = st.brackets[index]
  st = st.with(open_count: slot, inactive_below: [st.inactive_below, slot].min.unwrap_or(slot))
  return Stepped(st: lit(st, "]"), pos: at + 1) if !bracket.image and slot < state.inactive_below

  case link_tail(st.chars, at + 1)
    none -> Stepped(st: lit(st, "]"), pos: at + 1)
    some(target) ->
      st = st.with(brackets: st.brackets.set(index, bracket.with(link: some(target))))
      st = add(st, Piece.Close(index))
      st = process_emphasis(st, bracket.bottom)
      if !bracket.image
        st = st.with(inactive_below: slot)
      end

      Stepped(st: st, pos: target.stop)
  end
end

# `(destination "title")` after a `]`, as an inline link has it.
def link_tail(chars: List[String], from: Int) -> Optional[Target]
  size = chars.size
  return none if from >= size or chars[from] != "("

  i = skip_link_space(chars, from + 1)
  return some(Target(dest: "", title: "", stop: i + 1)) if i < size and chars[i] == ")"

  dest_from = i
  dest_to = i
  if i < size and chars[i] == "<"
    i += 1
    while i < size and chars[i] != ">"
      return none if chars[i] == "\n" or chars[i] == "<"

      if chars[i] == "\\" and i + 1 < size and PUNCTUATION.include?(chars[i + 1])
        i += 1
      end

      i += 1
    end

    return none if i >= size

    dest_from += 1
    dest_to = i
    i += 1
  else
    depth = 0
    while i < size and chars[i].code > 0x20 and chars[i].code != 0x7F
      ch = chars[i]
      if ch == "\\" and i + 1 < size and PUNCTUATION.include?(chars[i + 1])
        i += 1
      elsif ch == "("
        depth += 1
        return none if depth > MAX_PARENS
      elsif ch == ")"
        break if depth == 0

        depth -= 1
      end

      i += 1
    end

    return none if depth != 0 or i == dest_from

    dest_to = i
  end

  dest = unescape_range(chars, dest_from, dest_to)
  before_title = i
  i = skip_link_space(chars, i)
  title = ""
  if i < size and i > before_title and (chars[i] == "\"" or chars[i] == "'" or chars[i] == "(")
    closer = chars[i]
    if closer == "("
      closer = ")"
    end

    title_from = i + 1
    i += 1
    while i < size and chars[i] != closer
      return none if closer == ")" and chars[i] == "("

      if chars[i] == "\\" and i + 1 < size
        i += 1
      end

      i += 1
    end

    return none if i >= size

    title = unescape_range(chars, title_from, i)
    i = skip_link_space(chars, i + 1)
  end

  return none if i >= size or chars[i] != ")"

  some(Target(dest: dest, title: title, stop: i + 1))
end

# Spaces and tabs, with one line break at most.
def skip_link_space(chars: List[String], from: Int) -> Int
  i = from
  breaks = 0
  while i < chars.size and (chars[i] == " " or chars[i] == "\t" or (chars[i] == "\n" and breaks == 0))
    if chars[i] == "\n"
      breaks += 1
    end

    i += 1
  end

  i
end

def unescape_range(chars: List[String], from: Int, to: Int) -> String
  parts: List[String] = []
  i = from
  while i < to
    ch = chars[i]
    if ch == "\\" and i + 1 < to and PUNCTUATION.include?(chars[i + 1])
      parts = parts.push(chars[i + 1])
      i += 2
    elsif ch == "&"
      stop = entity_end(chars, i, to)
      if stop > i
        parts = parts.push(entity(slice(chars, i, stop)))
        i = stop
      else
        parts = parts.push(ch)
        i += 1
      end
    else
      parts = parts.push(ch)
      i += 1
    end
  end

  parts.join("")
end

# Where an entity that starts at `from` ends (after its `;`), or `from` when there is none: the same shapes as the
# grammar's `entity`, which are at most 34 characters long.
def entity_end(chars: List[String], from: Int, to: Int) -> Int
  i = from + 1
  limit = [to, from + 34].min.unwrap_or(to)
  while i < limit and chars[i] != ";"
    ch = chars[i]
    return from if !(alnum?(ch) or (ch == "#" and i == from + 1))

    i += 1
  end

  return from if i >= limit or i == from + 1

  body = slice(chars, from + 1, i)
  if body.start_with?("#")
    digits = body.slice(1, body.length - 1)
    hex = digits.start_with?("x") or digits.start_with?("X")
    if hex
      digits = digits.slice(1, digits.length - 1)
    end

    return from if digits.empty? or (hex and digits.length > 6) or (!hex and digits.length > 7)
    return from if !digits.split("").all? { |d| hex_digit?(d) and (hex or DECIMAL.include?(d)) }

    return i + 1
  end

  return from if Entities.decode(body).none?

  i + 1
end

def hex_digit?(ch: String) -> Bool = HEX.include?(ch)

def alnum?(ch: String) -> Bool
  return false if ch.length != 1

  code = ch.code
  (code >= 48 and code <= 57) or (code >= 65 and code <= 90) or (code >= 97 and code <= 122)
end

# `<` starts an autolink when a URI with a scheme, or an email address, runs to a `>` with no space or `<` inside.
def autolink(st: State, at: Int) -> Stepped
  chars = st.chars
  i = at + 1
  while i < st.size and chars[i] != ">" and chars[i] != "<" and chars[i].code > 0x20 and chars[i].code != 0x7F
    i += 1
  end

  return Stepped(st: lit(st, "<"), pos: at + 1) if i >= st.size or chars[i] != ">"

  inner = slice(chars, at + 1, i)
  return Stepped(st: add(st, Piece.Auto(inner, inner)), pos: i + 1) if uri?(inner)

  return Stepped(st: add(st, Piece.Auto("mailto:" + inner, inner)), pos: i + 1) if email?(inner)

  Stepped(st: lit(st, "<"), pos: at + 1)
end

def uri?(text: String) -> Bool
  colon = text.index_of(":")
  return false if colon.none?

  scheme = text.slice(0, colon.unwrap_or(0))
  return false if scheme.length < 2 or scheme.length > 32 or !letter?(scheme.at(0))

  scheme.split("").all? { |ch| alnum?(ch) or ch == "+" or ch == "." or ch == "-" }
end

def email?(text: String) -> Bool
  at = text.index_of("@")
  return false if at.none?

  split = at.unwrap_or(0)
  local = text.slice(0, split)
  domain = text.slice(split + 1, text.length - split - 1)
  return false if local.empty? or domain.empty?
  return false if !local.split("").all? { |ch| alnum?(ch) or EMAIL_LOCAL.include?(ch) }

  domain.split(".").all? { |label| label?(label) }
end

def label?(label: String) -> Bool
  return false if label.empty? or label.length > 63 or label.start_with?("-") or label.end_with?("-")

  label.split("").all? { |ch| alnum?(ch) or ch == "-" }
end

def letter?(ch: String) -> Bool
  code = ch.code
  (code >= 65 and code <= 90) or (code >= 97 and code <= 122)
end

def space?(ch: String) -> Bool
  return true if ch == " " or ch == "\t" or ch == "\n" or ch == "\r" or ch == FORM_FEED

  code = ch.code
  (
    code == 0xA0 or
    code == 0x1680 or
    (code >= 0x2000 and code <= 0x200A) or
    code == 0x202F or
    code == 0x205F or
    code == 0x3000
  )
end

# ASCII punctuation, and the Unicode punctuation and symbols of the Latin-1, general punctuation, currency and CJK
# blocks, which is near the Unicode P and S classes that the spec uses for the text most people write.
def punct?(ch: String) -> Bool
  return PUNCTUATION.include?(ch) if ch.length == 1 and ch.code < 128

  code = ch.code
  (
    (code >= 0xA1 and code <= 0xBF) or
    code == 0xD7 or
    code == 0xF7 or
    (code >= 0x2010 and code <= 0x2027) or
    (code >= 0x2030 and code <= 0x205E) or
    (code >= 0x20A0 and code <= 0x20C0) or
    (code >= 0x3001 and code <= 0x3003) or
    (code >= 0x3008 and code <= 0x3011)
  )
end

# The emphasis of the delimiters above `bottom`, matched as the spec says; they leave the stack.
def process_emphasis(state: State, bottom: Int) -> State
  st = state
  openers_bottom: Map[String, Int] = {}
  closer = first_above(st, bottom)
  while closer != NO_DELIM
    c = st.delims[closer]
    if !c.can_close
      closer = c.next
      next
    end

    key = "#{c.char}#{c.can_open}#{c.orig % 3}"
    floor = openers_bottom.get(key, bottom)
    opener = c.prev
    found = false
    # Delimiters are numbered in the order of the text, so "above the floor" is a comparison of numbers, which
    # holds when the floor itself has left the stack.
    while opener > floor
      o = st.delims[opener]
      odd = (o.can_close or c.can_open) and (o.orig + c.orig) % 3 == 0 and !(o.orig % 3 == 0 and c.orig % 3 == 0)
      if o.char == c.char and o.can_open and !odd
        found = true
        break
      end

      opener = o.prev
    end

    if found
      o = st.delims[opener]
      use = 1
      if o.count >= 2 and c.count >= 2
        use = 2
      end

      o = o.with(count: o.count - use, opens: o.opens.push(use), next: closer)
      c = c.with(count: c.count - use, closes: c.closes.push(use), prev: opener)
      delims = st.delims.set(opener, o).set(closer, c)
      st = st.with(delims: delims)
      if o.count == 0
        st = unlink(st, opener)
      end

      if c.count == 0
        next_closer = st.delims[closer].next
        st = unlink(st, closer)
        closer = next_closer
      end
    else
      openers_bottom = openers_bottom.put(key, c.prev)
      next_closer = c.next
      if !c.can_open
        st = unlink(st, closer)
      end

      closer = next_closer
    end
  end

  # What is left above `bottom` is text.
  st.with(top: bottom).with(delims: cut_after(st.delims, bottom))
end

def first_above(st: State, bottom: Int) -> Int
  return st.delims[bottom].next if bottom != NO_DELIM

  # The first delimiter still on the stack: walk down from the top.
  i = st.top
  first = NO_DELIM
  while i != NO_DELIM
    first = i
    i = st.delims[i].prev
  end

  first
end

def cut_after(delims: List[Delim], bottom: Int) -> List[Delim]
  return delims if bottom == NO_DELIM

  delims.set(bottom, delims[bottom].with(next: NO_DELIM))
end

def unlink(st: State, index: Int) -> State
  d = st.delims[index]
  delims = st.delims
  if d.prev != NO_DELIM
    delims = delims.set(d.prev, delims[d.prev].with(next: d.next))
  end

  if d.next != NO_DELIM
    delims = delims.set(d.next, delims[d.next].with(prev: d.prev))
  end

  top = st.top
  if top == index
    top = d.prev
  end

  st.with(delims: delims, top: top)
end

def tree(st: State, max_depth: Int, autolinks: Bool) -> List[Ast.Inline]
  b = Builder(frames: [Frame(span: Span.Root)], count: 1, flats: [], flat_count: 0, autolinks: autolinks)
  for piece in st.pieces
    case piece
      Piece.Lit(text) -> b = add_text(b, text)
      Piece.Quiet(text) -> b = add_text(b, text, true)
      Piece.Code(text) -> b = add_item(b, Ast.Inline.Code(text))
      Piece.Soft -> b = add_item(b, Ast.Inline.SoftBreak)
      Piece.Hard -> b = add_item(b, Ast.Inline.HardBreak)
      Piece.Auto(url, text) -> b = add_item(b, Ast.Inline.Link(url, "", [Ast.Inline.Text(text)]))
      Piece.Delim(index) ->
        d = st.delims[index]
        for _ in d.closes
          b = close_span(b, st)
        end

        b = add_text(b, d.char * d.count)
        for size in d.opens.reverse
          span = Span.Em
          if size == 2
            span = Span.Strong
          end

          b = open_span(b, span, d.char * size, max_depth)
        end

      Piece.Open(index) ->
        bracket = st.brackets[index]
        case bracket.link
          some(_) -> b = open_span(b, Span.Link(index), "", max_depth)
          none ->
            text = "["
            if bracket.image
              text = "!["
            end

            b = add_text(b, text)
        end

      Piece.Close(_) -> b = close_span(b, st)
    end
  end

  flush(b, b.frames[0]).items
end

def flush(b: Builder, f: Frame) -> Frame
  return f if f.texts.empty?

  done = f.with(texts: [], quiet: [])
  return done.with(items: f.items.push(Ast.Inline.Text(f.texts.join("")))) if !b.autolinks or b.links > 0

  found = Autolinks.inlines(f.texts, f.quiet, lead?(f))
  done.with(items: found.reduce(f.items) do |items, item| items.push(item) end)
end

# Whether the texts of `f` start a line or follow a space or a `*` or `_` of emphasis, as a bare URL needs; after a
# code span, a link or an image they do not.
def lead?(f: Frame) -> Bool
  return true if f.items.empty?

  case f.items.last
    Ast.Inline.SoftBreak, Ast.Inline.HardBreak, Ast.Inline.Emphasis(_), Ast.Inline.Strong(_) -> true
    _ -> false
  end
end

def add_text(b: Builder, text: String, quiet: Bool = false) -> Builder
  return b if text.empty?

  k = b.count - 1
  f = b.frames[k]
  b.with(frames: b.frames.set(k, f.with(texts: f.texts.push(text), quiet: f.quiet.push(quiet))))
end

def add_item(b: Builder, item: Ast.Inline) -> Builder
  k = b.count - 1
  f = flush(b, b.frames[k])
  b.with(frames: b.frames.set(k, f.with(items: f.items.push(item))))
end

def open_span(b: Builder, span: Span, text: String, max_depth: Int) -> Builder
  if b.count - 1 >= max_depth or b.flat_count > 0
    flats = b.flats
    if b.flat_count < flats.size
      flats = flats.set(b.flat_count, text)
    else
      flats = flats.push(text)
    end

    return add_text(b.with(flats: flats, flat_count: b.flat_count + 1), text)
  end

  frame = Frame(span: span)
  links = b.links
  case span
    Span.Link(_) -> links += 1
    _ -> nil
  end

  opened = b.with(links: links, count: b.count + 1)
  return opened.with(frames: b.frames.set(b.count, frame)) if b.count < b.frames.size

  opened.with(frames: b.frames.push(frame))
end

def close_span(b: Builder, st: State) -> Builder
  if b.flat_count > 0
    text = b.flats[b.flat_count - 1]
    return add_text(b.with(flat_count: b.flat_count - 1), text)
  end

  f = flush(b, b.frames[b.count - 1])
  closed = b.with(count: b.count - 1)
  case f.span
    Span.Em -> add_item(closed, Ast.Inline.Emphasis(f.items))
    Span.Strong -> add_item(closed, Ast.Inline.Strong(f.items))
    Span.Link(index) ->
      bracket = st.brackets[index]
      target = bracket.link.unwrap_or(Target(dest: "", title: "", stop: 0))
      closed = closed.with(links: closed.links - 1)
      if bracket.image
        add_item(closed, Ast.Inline.Image(target.dest, target.title, f.items))
      else
        add_item(closed, Ast.Inline.Link(target.dest, target.title, f.items))
      end

    Span.Root -> b
  end
end
