## The raw HTML of CommonMark 0.31.2 (section 6.6): an open or closing tag, a comment, a processing instruction, a
## declaration or a CDATA section. md2html shows raw HTML as text; this only finds where it ends, so that no bare
## autolink is read inside it.
##
## The scan from each `<` is a small automaton over the characters. A scan from a later `<` may walk the same
## characters in the same state, for instance inside a quoted value of an earlier one; from there both end the same
## way, so each scan records the outcome of every (position, state) it walked, and a scan that reaches one of them
## stops there. Each pair is walked once, so the work grows with the text.

struct Html
  memo: Map[Int, Int] = {}
end

struct Ended
  html: Html
  ## The position after the closing `>`, or -1 when no raw HTML starts at the `<`.
  stop: Int
end

## Where the raw HTML that starts at the `<` at `at` ends.
def ending(html: Html, chars: List[String], at: Int) -> Ended
  state = START
  pos = at + 1
  seen: List[Int] = []
  stop = FAIL
  while pos < chars.size
    key = pos * STATES + state
    case html.memo.get(key)
      some(known) ->
        stop = known
        break
      none -> nil
    end

    seen = seen.push(key)
    state = step(state, chars[pos])
    pos += 1
    if state == ACCEPT
      stop = pos
      break
    end

    break if state == FAIL
  end

  memo = seen.reduce(html.memo) do |m, key| m.put(key, stop) end
  Ended(html: html.with(memo: memo), stop: stop)
end

private

ACCEPT = -2
FAIL = -1
START = 0
# An open tag: its name, whitespace (with no line break yet, or after one), an attribute name and the whitespace
# after it, the whitespace after `=`, a value, the end of a quoted value, and a `/` before the `>`.
TAG_NAME = 1
SPACE = 2
SPACE_LINE = 3
ATTR = 4
ATTR_SPACE = 5
ATTR_SPACE_LINE = 6
VALUE_SPACE = 7
VALUE_SPACE_LINE = 8
DOUBLE = 9
SINGLE = 10
UNQUOTED = 11
QUOTED_END = 12
SLASH = 13
# A closing tag.
CLOSE = 14
CLOSE_NAME = 15
CLOSE_SPACE = 16
CLOSE_SPACE_LINE = 17
# After `<!`: a comment, a declaration or a CDATA section.
BANG = 18
COMMENT_DASH = 19
COMMENT_OPEN = 20
COMMENT_OPEN_DASH = 21
COMMENT = 22
COMMENT_END_DASH = 23
COMMENT_END_DASHES = 24
INSTRUCTION = 25
INSTRUCTION_END = 26
DECLARATION = 27
# `<![` and each letter of `CDATA[` after it, then the section and its `]]>`.
CDATA_START = 28
CDATA = 34
CDATA_END = 35
CDATA_ENDS = 36
STATES = 37
CDATA_WORD = "CDATA["
NAME_START = "_:"
NAME_MORE = "_.:-"
NOT_UNQUOTED = " \t\n\"'=<>`"

def step(state: Int, ch: String) -> Int
  case state
    0 ->
      return TAG_NAME if letter?(ch)
      return CLOSE if ch == "/"
      return BANG if ch == "!"
      return INSTRUCTION if ch == "?"

      FAIL
    1 ->
      return TAG_NAME if alnum?(ch) or ch == "-"

      after_attribute(ch, SPACE, SPACE_LINE)
    2, 3 ->
      return space(ch, state, SPACE_LINE) if space?(ch)
      return ATTR if name_start?(ch)

      tag_end(ch)
    4 ->
      return ATTR if name_start?(ch) or digit?(ch) or NAME_MORE.include?(ch)
      return VALUE_SPACE if ch == "="

      after_attribute(ch, ATTR_SPACE, ATTR_SPACE_LINE)
    5, 6 ->
      return space(ch, state, ATTR_SPACE_LINE) if space?(ch)
      return VALUE_SPACE if ch == "="
      return ATTR if name_start?(ch)

      tag_end(ch)
    7, 8 ->
      return space(ch, state, VALUE_SPACE_LINE) if space?(ch)
      return DOUBLE if ch == "\""
      return SINGLE if ch == "'"
      return UNQUOTED if !NOT_UNQUOTED.include?(ch)

      FAIL
    9 -> pick(ch == "\"", QUOTED_END, DOUBLE)
    10 -> pick(ch == "'", QUOTED_END, SINGLE)
    11 ->
      return UNQUOTED if !NOT_UNQUOTED.include?(ch)
      return space(ch, SPACE, SPACE_LINE) if space?(ch)
      return ACCEPT if ch == ">"

      FAIL
    12 -> after_attribute(ch, SPACE, SPACE_LINE)
    13 -> pick(ch == ">", ACCEPT, FAIL)
    14 -> pick(letter?(ch), CLOSE_NAME, FAIL)
    15 ->
      return CLOSE_NAME if alnum?(ch) or ch == "-"
      return space(ch, CLOSE_SPACE, CLOSE_SPACE_LINE) if space?(ch)

      pick(ch == ">", ACCEPT, FAIL)
    16, 17 ->
      return space(ch, state, CLOSE_SPACE_LINE) if space?(ch)

      pick(ch == ">", ACCEPT, FAIL)
    18 ->
      return COMMENT_DASH if ch == "-"
      return CDATA_START if ch == "["
      return DECLARATION if letter?(ch)

      FAIL
    19 -> pick(ch == "-", COMMENT_OPEN, FAIL)
    20 ->
      return ACCEPT if ch == ">"

      pick(ch == "-", COMMENT_OPEN_DASH, COMMENT)
    21 ->
      return ACCEPT if ch == ">"

      pick(ch == "-", COMMENT_END_DASHES, COMMENT)
    22 -> pick(ch == "-", COMMENT_END_DASH, COMMENT)
    23 -> pick(ch == "-", COMMENT_END_DASHES, COMMENT)
    24 ->
      return ACCEPT if ch == ">"

      pick(ch == "-", COMMENT_END_DASHES, COMMENT)
    25 -> pick(ch == "?", INSTRUCTION_END, INSTRUCTION)
    26 ->
      return ACCEPT if ch == ">"

      pick(ch == "?", INSTRUCTION_END, INSTRUCTION)
    27 -> pick(ch == ">", ACCEPT, DECLARATION)
    34 -> pick(ch == "]", CDATA_END, CDATA)
    35 -> pick(ch == "]", CDATA_ENDS, CDATA)
    36 ->
      return ACCEPT if ch == ">"

      pick(ch == "]", CDATA_ENDS, CDATA)
    _ -> pick(ch == CDATA_WORD.at(state - CDATA_START), state + 1, FAIL)
  end
end

# Spaces and tabs, and one line break at most.
def space(ch: String, now: Int, line: Int) -> Int
  return now if ch != "\n"
  return FAIL if now == line

  line
end

def pick(yes: Bool, a: Int, b: Int) -> Int
  return a if yes

  b
end

def after_attribute(ch: String, space_state: Int, line_state: Int) -> Int
  return space(ch, space_state, line_state) if space?(ch)

  tag_end(ch)
end

def tag_end(ch: String) -> Int
  return ACCEPT if ch == ">"
  return SLASH if ch == "/"

  FAIL
end

def space?(ch: String) -> Bool = ch == " " or ch == "\t" or ch == "\n"

def name_start?(ch: String) -> Bool = letter?(ch) or NAME_START.include?(ch)

def alnum?(ch: String) -> Bool = letter?(ch) or digit?(ch)

def digit?(ch: String) -> Bool
  code = ch.code
  code >= 48 and code <= 57
end

def letter?(ch: String) -> Bool
  code = ch.code
  (code >= 65 and code <= 90) or (code >= 97 and code <= 122)
end
