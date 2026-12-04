## The blocks of a text, read line by line as the CommonMark algorithm does: each line first continues the open
## containers (block quotes, lists, list items), then may continue the open leaf (a code block), or open new
## containers and a leaf (a paragraph, a heading, a code block, a table).
##
## The open containers are a stack. A line does work for the containers it continues or opens, and each of those
## takes characters of the line (a `>`, a marker, the indentation of an item), except on a blank line, which
## continues every item down to the next block quote in one step. So the work grows with the text, however deep it
## nests.

import Ast from "ast"
import Cursor from "cursor"
import Inlines from "inlines"

## The blocks of `text`, with block quotes, list items and tables nested `max_depth` deep at most, and GFM tables
## read when `tables` is on.
def parse(text: String, max_depth: Int, tables: Bool) -> List[Ast.Block]
  st = State(
    inlines: Inlines.parser(max_depth),
    frames: [Frame(kind: Kind.Document, depth: 0)],
    count: 1,
    leaf: Leaf.Nothing,
    max_depth: max_depth,
    tables: tables,
    quotes: [],
    quote_count: 0,
    blank_from: -1,
  )

  for line in lines(text)
    st = feed(st, line)
  end

  st = close_leaf(st)
  while st.count > 1
    st = pop(st)
  end

  st.frames[0].blocks
end

private

NUL = String.from_code(0)
REPLACEMENT = String.from_code(0xFFFD)
DIGITS = "0123456789"
DELIMITER_CHARS = "|:-"
NO_BLANKS = -1

enum Kind
  Document
  Quote
  Bullets(String)
  # The delimiter and the start number.
  Numbers(String, Int)
  # The columns its content is indented by.
  Item(Int)
end

struct Frame
  kind: Kind
  # The block quotes and list items from the document down to this frame.
  depth: Int
  blocks: List[Ast.Block] = []
  items: List[List[Ast.Block]] = []
  # A blank line went through this container since its last content.
  blank: Bool = false
  loose: Bool = false
end

enum Leaf
  Nothing
  Paragraph(List[String])
  # The fence character, its length, its indentation, the info string and the lines.
  Fence(String, Int, Int, String, List[String])
  Indented(List[String])
  Table(Table)
end

# The cells are kept as text until the table closes. The empty cells added to short rows stay within the characters
# of the table's lines, so a wide header over many short rows cannot make the tree grow faster than the text.
struct Table
  aligns: List[Ast.Align]
  header: List[String]
  rows: List[List[String]]
  chars: Int
  padded: Int
end

# The open frames are `frames[0...count]`; a closed frame stays in the list until a new one takes its place, so
# closing one copies nothing. `quotes[0...quote_count]` are the indexes of the open block quotes, and the frames from
# `blank_from` up may have `blank` set.
struct State
  inlines: Inlines.Parser
  frames: List[Frame]
  count: Int
  leaf: Leaf
  max_depth: Int
  tables: Bool
  quotes: List[Int]
  quote_count: Int
  blank_from: Int
end

# What the open containers took of a line: the cursor after them and how many of them it continues.
struct Matched
  st: State
  c: Cursor.Cursor
  matched: Int
end

# A list item marker: its width up to the content, and the cursor at the content.
struct Marker
  kind: Kind
  width: Int
  content: Cursor.Cursor
  empty: Bool
end

struct Atx
  level: Int
  text: String
end

def lines(text: String) -> List[String]
  clean = text.replace(NUL, REPLACEMENT).replace("\r\n", "\n").replace("\r", "\n")
  parts = clean.split("\n")
  return parts.take(parts.size - 1) if clean.end_with?("\n")

  parts
end

def feed(st: State, line: String) -> State
  m = match_containers(st, Cursor.start(line))
  case continue_leaf(m)
    some(next_state) -> next_state
    none -> open_blocks(m)
  end
end

def match_containers(st: State, start: Cursor.Cursor) -> Matched
  c = start
  matched = 1
  passed_quotes = 0
  while matched < st.count
    if Cursor.blank?(c)
      matched = blank_reach(st, matched, passed_quotes)
      c = Cursor.to_end(c)
      break
    end

    case st.frames[matched].kind
      Kind.Quote ->
        case quote_marker(c)
          some(after) ->
            c = after
            matched += 1
            passed_quotes += 1
          none -> break
        end

      Kind.Bullets(_), Kind.Numbers(_, _) -> matched += 1
      Kind.Item(width) ->
        break if Cursor.indent_upto(c, width) < width

        c = Cursor.skip_cols(c, width)
        matched += 1
      Kind.Document -> break
    end
  end

  Matched(st: st, c: c, matched: matched)
end

# How far a blank rest of a line reaches from frame `from`: through every list and item, as an item with content
# continues on a blank line, up to the next block quote, which needs a `>`. Only the top frame can be an item with no
# content yet, and such an item ends at a blank line.
def blank_reach(st: State, from: Int, passed_quotes: Int) -> Int
  return st.quotes[passed_quotes] if passed_quotes < st.quote_count
  return st.count - 1 if item_frame?(top(st)) and !has_content?(st, st.count - 1)

  st.count
end

# The line continues the open fenced or indented code block, when it reached it.
def continue_leaf(m: Matched) -> Optional[State]
  st = m.st
  c = m.c
  return none if m.matched < st.count

  case st.leaf
    Leaf.Fence(ch, size, fence_indent, info, body) ->
      return some(close_leaf(st)) if closing_fence?(c, ch, size)

      inner = Cursor.skip_cols(c, Cursor.smaller(Cursor.indent_upto(c, fence_indent), fence_indent))
      some(st.with(leaf: Leaf.Fence(ch, size, fence_indent, info, body.push(Cursor.rest(inner)))))
    Leaf.Indented(body) ->
      code = st.with(leaf: Leaf.Indented(body.push(Cursor.rest(Cursor.skip_cols(c, 4)))))
      return some(clear_blanks(code)) if Cursor.indent_upto(c, 4) >= 4
      return some(mark_blanks(code, st.count - 1)) if Cursor.blank?(c)

      none
    Leaf.Nothing, Leaf.Paragraph(_), Leaf.Table(_) -> none
  end
end

# Opens the containers and the leaf that the rest of the line starts, or adds it to the open paragraph.
def open_blocks(m: Matched) -> State
  st = m.st
  c = m.c
  matched = m.matched
  all = matched == st.count
  blank = Cursor.blank?(c)
  para_open = paragraph?(st.leaf)
  opened = false
  while true
    ind = Cursor.indent_upto(c, 4)
    para_here = para_open and all and !opened
    if ind >= 4
      break if para_open or Cursor.blank?(c)

      st = begin_block(close_to(st, matched))
      return st.with(leaf: Leaf.Indented([Cursor.rest(Cursor.skip_cols(c, 4))]))
    end

    at = Cursor.skip_cols(c, ind)
    first = Cursor.peek(at)
    room = st.frames[matched - 1].depth < st.max_depth
    if room and first == ">"
      case quote_marker(c)
        some(after) ->
          st = begin_block(close_to(st, matched))
          st = open_quote(st)
          matched = st.count
          c = after
          opened = true
          para_open = false
          next
        none -> nil
      end
    end

    case atx(at)
      some(heading) ->
        st = begin_block(close_to(st, matched))
        return add_block(st, Ast.Block.Heading(heading.level, Inlines.parse(st.inlines, heading.text)))
      none -> nil
    end

    if first == "`" or first == "~"
      size = Cursor.run_of(at, first, at.size)
      if size >= 3
        raw_info = Cursor.rest(Cursor.advance(at, size)).strip
        if first == "~" or !raw_info.include?("`")
          info = Inlines.unescape(raw_info)
          st = begin_block(close_to(st, matched))
          return st.with(leaf: Leaf.Fence(first, size, ind, info, []))
        end
      end
    end

    if para_here and (first == "=" or first == "-") and underline?(at, first)
      level = 1
      if first == "-"
        level = 2
      end

      return setext(st, level)
    end

    if Cursor.thematic?(at)
      st = begin_block(close_to(st, matched))
      return add_block(st, Ast.Block.ThematicBreak)
    end

    if room
      case list_marker(c, ind)
        some(marker) if !para_here or (!marker.empty and starts_at_one?(marker.kind)) ->
          st = open_item(close_to(st, matched), marker)
          matched = st.count
          c = marker.content
          opened = true
          para_open = false
          next
        some(_) -> nil
        none -> nil
      end
    end

    if para_here and room and st.tables and first != "" and DELIMITER_CHARS.include?(first)
      case table_start(st.leaf, Cursor.rest(at))
        some(table) -> return open_table(st, table)
        none -> nil
      end
    end

    break
  end

  return append_paragraph(st, c) if !all and !opened and para_open and !blank

  if matched < st.count
    st = close_to(st, matched)
  end

  if Cursor.blank?(c)
    st = close_leaf(st)
    return st if opened

    return mark_blanks(st, st.count - 1)
  end

  return append_paragraph(st, c) if paragraph?(st.leaf)

  case st.leaf
    Leaf.Table(table) ->
      line = Cursor.rest(c)
      cells = row_cells(line)
      return st.with(leaf: Leaf.Table(add_row(table, cells, line.length))) if !cells.empty?
    Leaf.Nothing, Leaf.Paragraph(_), Leaf.Fence(_, _, _, _, _), Leaf.Indented(_) -> nil
  end

  st = begin_block(close_leaf(st))
  st.with(leaf: Leaf.Paragraph([Cursor.rest(Cursor.skip_ws(c))]))
end

def paragraph?(leaf: Leaf) -> Bool
  case leaf
    Leaf.Paragraph(_) -> true
    Leaf.Nothing, Leaf.Fence(_, _, _, _, _), Leaf.Indented(_), Leaf.Table(_) -> false
  end
end

def top(st: State) -> Frame = st.frames[st.count - 1]

def has_content?(st: State, index: Int) -> Bool
  return true if st.frames[index].blocks.size > 0
  return true if index < st.count - 1

  case st.leaf
    Leaf.Nothing -> false
    Leaf.Paragraph(_), Leaf.Fence(_, _, _, _, _), Leaf.Indented(_), Leaf.Table(_) -> true
  end
end

def quote_marker(c: Cursor.Cursor) -> Optional[Cursor.Cursor]
  ind = Cursor.indent_upto(c, 4)
  return none if ind >= 4

  at = Cursor.skip_cols(c, ind)
  return none if Cursor.peek(at) != ">"

  after = Cursor.advance(at, 1)
  next_char = Cursor.peek(after)
  return some(Cursor.skip_cols(after, 1)) if next_char == " " or next_char == "\t"

  some(after)
end

def atx(at: Cursor.Cursor) -> Optional[Atx]
  level = Cursor.run_of(at, "#", 7)
  return none if level < 1 or level > 6

  after = Cursor.advance(at, level)
  next_char = Cursor.peek(after)
  return none if next_char != "" and next_char != " " and next_char != "\t"

  text = Cursor.rest(after).strip
  closing = trailing_run(text, "#")
  if closing == text.length
    text = ""
  elsif closing > 0
    before = text.at(text.length - closing - 1)
    if before == " " or before == "\t"
      text = text.slice(0, text.length - closing).strip
    end
  end

  some(Atx(level: level, text: text))
end

def trailing_run(text: String, ch: String) -> Int
  i = text.length
  while i > 0 and text.at(i - 1) == ch
    i -= 1
  end

  text.length - i
end

def closing_fence?(c: Cursor.Cursor, ch: String, size: Int) -> Bool
  ind = Cursor.indent_upto(c, 4)
  return false if ind >= 4

  at = Cursor.skip_cols(c, ind)
  run = Cursor.run_of(at, ch, at.size)
  run >= size and Cursor.blank?(Cursor.advance(at, run))
end

def underline?(at: Cursor.Cursor, ch: String) -> Bool
  run = Cursor.run_of(at, ch, at.size)
  Cursor.blank?(Cursor.advance(at, run))
end

def list_marker(c: Cursor.Cursor, ind: Int) -> Optional[Marker]
  at = Cursor.skip_cols(c, ind)
  ch = Cursor.peek(at)
  return marker_after(at, ind, Kind.Bullets(ch), 1) if ch == "-" or ch == "+" or ch == "*"

  digits = 0
  while digits < 10 and digit?(Cursor.peek_at(at, digits))
    digits += 1
  end

  return none if digits == 0 or digits > 9

  delim = Cursor.peek_at(at, digits)
  return none if delim != "." and delim != ")"

  # Nine digits at most, so the number fits an Int.
  number = at.text.slice(at.pos, digits).to_i!
  marker_after(at, ind, Kind.Numbers(delim, number), digits + 1)
end

def marker_after(at: Cursor.Cursor, ind: Int, kind: Kind, size: Int) -> Optional[Marker]
  after = Cursor.advance(at, size)
  next_char = Cursor.peek(after)
  return none if next_char != "" and next_char != " " and next_char != "\t"

  return some(Marker(kind: kind, width: ind + size + 1, content: after, empty: true)) if Cursor.blank?(after)

  # Five spaces or more after the marker start an indented code block in the item, one column after the marker.
  spaces = Cursor.indent_upto(after, 5)
  if spaces >= 5
    return some(Marker(kind: kind, width: ind + size + 1, content: Cursor.skip_cols(after, 1), empty: false))
  end

  some(Marker(kind: kind, width: ind + size + spaces, content: Cursor.skip_cols(after, spaces), empty: false))
end

def digit?(ch: String) -> Bool = ch != "" and DIGITS.include?(ch)

def starts_at_one?(kind: Kind) -> Bool
  case kind
    Kind.Numbers(_, start) -> start == 1
    Kind.Document, Kind.Quote, Kind.Bullets(_), Kind.Item(_) -> true
  end
end

def same_list?(a: Kind, b: Kind) -> Bool
  case a
    Kind.Bullets(x) ->
      case b
        Kind.Bullets(y) -> x == y
        Kind.Document, Kind.Quote, Kind.Numbers(_, _), Kind.Item(_) -> false
      end

    Kind.Numbers(x, _) ->
      case b
        Kind.Numbers(y, _) -> x == y
        Kind.Document, Kind.Quote, Kind.Bullets(_), Kind.Item(_) -> false
      end

    Kind.Document, Kind.Quote, Kind.Item(_) -> false
  end
end

def list_frame?(f: Frame) -> Bool
  case f.kind
    Kind.Bullets(_), Kind.Numbers(_, _) -> true
    Kind.Document, Kind.Quote, Kind.Item(_) -> false
  end
end

def item_frame?(f: Frame) -> Bool
  case f.kind
    Kind.Item(_) -> true
    Kind.Document, Kind.Quote, Kind.Bullets(_), Kind.Numbers(_, _) -> false
  end
end

def push(st: State, f: Frame) -> State
  return st.with(frames: st.frames.set(st.count, f), count: st.count + 1) if st.count < st.frames.size

  st.with(frames: st.frames.push(f), count: st.count + 1)
end

def open_quote(st: State) -> State
  quotes = st.quotes
  if st.quote_count < quotes.size
    quotes = quotes.set(st.quote_count, st.count)
  else
    quotes = quotes.push(st.count)
  end

  pushed = push(st, Frame(kind: Kind.Quote, depth: top(st).depth + 1))
  pushed.with(quotes: quotes, quote_count: st.quote_count + 1)
end

def open_item(state: State, m: Marker) -> State
  st = close_leaf(state)
  last = top(st)
  if list_frame?(last) and same_list?(last.kind, m.kind)
    if last.blank
      st = st.with(frames: st.frames.set(st.count - 1, last.with(loose: true)))
    end

    st = clear_blanks(st)
  else
    if list_frame?(last)
      st = pop(st)
    end

    st = begin_block(st)
    st = push(st, Frame(kind: m.kind, depth: top(st).depth))
  end

  push(st, Frame(kind: Kind.Item(m.width), depth: top(st).depth + 1))
end

# Closes the leaf and the frames from `keep` on.
def close_to(state: State, keep: Int) -> State
  st = close_leaf(state)
  while st.count > keep
    st = pop(st)
  end

  st
end

# A new block starts in the top frame: lists that cannot hold it close, and a blank line before it in an item makes
# the item's list loose.
def begin_block(state: State) -> State
  st = close_leaf(state)
  while list_frame?(top(st))
    st = pop(st)
  end

  k = st.count - 1
  last = st.frames[k]
  if item_frame?(last) and last.blank and last.blocks.size > 0
    list = st.frames[k - 1]
    st = st.with(frames: st.frames.set(k - 1, list.with(loose: true)))
  end

  clear_blanks(st)
end

# Content came after the blank lines: no open frame has one before it any more.
def clear_blanks(st: State) -> State
  return st if st.blank_from == NO_BLANKS

  frames = st.frames
  i = st.blank_from
  while i < st.count
    if frames[i].blank
      frames = frames.set(i, frames[i].with(blank: false))
    end

    i += 1
  end

  st.with(frames: frames, blank_from: NO_BLANKS)
end

# A blank line ends in the container at `tip`; the lists and items around it, up to a block quote, count it. When
# the tip already has one, so do the frames under it.
def mark_blanks(st: State, tip: Int) -> State
  frames = st.frames
  return st if frames[tip].blank

  i = tip
  while i > 0 and (list_frame?(frames[i]) or item_frame?(frames[i]))
    frames = frames.set(i, frames[i].with(blank: true))
    i -= 1
  end

  low = i + 1
  if st.blank_from != NO_BLANKS and st.blank_from < low
    low = st.blank_from
  end

  st.with(frames: frames, blank_from: low)
end

def add_block(st: State, block: Ast.Block) -> State
  k = st.count - 1
  last = st.frames[k]
  st.with(frames: st.frames.set(k, last.with(blocks: last.blocks.push(block))))
end

def append_paragraph(st: State, c: Cursor.Cursor) -> State
  case st.leaf
    Leaf.Paragraph(body) -> st.with(leaf: Leaf.Paragraph(body.push(Cursor.rest(Cursor.skip_ws(c)))))
    Leaf.Nothing, Leaf.Fence(_, _, _, _, _), Leaf.Indented(_), Leaf.Table(_) -> st
  end
end

def setext(st: State, level: Int) -> State
  case st.leaf
    Leaf.Paragraph(body) ->
      add_block(
        st.with(leaf: Leaf.Nothing),
        Ast.Block.Heading(level, Inlines.parse(st.inlines, body.join("\n").strip)),
      )
    Leaf.Nothing, Leaf.Fence(_, _, _, _, _), Leaf.Indented(_), Leaf.Table(_) -> st
  end
end

def close_leaf(st: State) -> State
  case st.leaf
    Leaf.Nothing -> st
    Leaf.Paragraph(body) ->
      add_block(st.with(leaf: Leaf.Nothing), Ast.Block.Paragraph(Inlines.parse(st.inlines, body.join("\n").strip)))
    Leaf.Fence(_, _, _, info, body) -> add_block(st.with(leaf: Leaf.Nothing), Ast.Block.Code(info, code_text(body)))
    Leaf.Indented(body) ->
      # The blank lines at the end are not part of the code.
      size = body.size
      while size > 0 and body[size - 1].strip.empty?
        size -= 1
      end

      add_block(st.with(leaf: Leaf.Nothing), Ast.Block.Code("", code_text(body.take(size))))
    Leaf.Table(table) ->
      header = table.header.map { |cell| cell_inlines(st, cell) }
      rows = table.rows.map do |row| row.map { |cell| cell_inlines(st, cell) } end
      add_block(st.with(leaf: Leaf.Nothing), Ast.Block.Table(table.aligns, header, rows))
  end
end

def cell_inlines(st: State, cell: String) -> List[Ast.Inline]
  return [] if cell.empty?

  Inlines.parse(st.inlines, cell)
end

# A GFM table starts at a delimiter row under a paragraph whose last line, the header row, has a `|` and as many
# cells.
def table_start(leaf: Leaf, line: String) -> Optional[Table]
  header_line = case leaf
    Leaf.Paragraph(body) -> body[body.size - 1]
    Leaf.Nothing, Leaf.Fence(_, _, _, _, _), Leaf.Indented(_), Leaf.Table(_) -> ""
  end

  return none if !header_line.include?("|")

  delimiters = row_cells(line)
  aligns: List[Ast.Align] = []
  for cell in delimiters
    case align_of(cell)
      some(align) -> aligns = aligns.push(align)
      none -> return none
    end
  end

  header = row_cells(header_line)
  return none if aligns.empty? or header.size != aligns.size

  some(Table(aligns: aligns, header: header, rows: [], chars: header_line.length + line.length, padded: 0))
end

# The lines of the paragraph before the header row stay a paragraph.
def open_table(st: State, table: Table) -> State
  case st.leaf
    Leaf.Paragraph(body) ->
      before = st.with(leaf: Leaf.Nothing)
      if body.size > 1
        before = close_leaf(st.with(leaf: Leaf.Paragraph(body.take(body.size - 1))))
      end

      before.with(leaf: Leaf.Table(table))
    Leaf.Nothing, Leaf.Fence(_, _, _, _, _), Leaf.Indented(_), Leaf.Table(_) -> st
  end
end

# A delimiter cell is one or more `-`, with a colon on the side it aligns to, or on both to center.
def align_of(cell: String) -> Optional[Ast.Align]
  left = cell.start_with?(":")
  right = cell.length > 1 and cell.end_with?(":")
  from = 0
  if left
    from = 1
  end

  to = cell.length
  if right
    to -= 1
  end

  dashes = cell.slice(from, to - from)
  return none if dashes.empty? or !dashes.replace("-", "").empty?
  return some(Ast.Align.Center) if left and right
  return some(Ast.Align.Left) if left
  return some(Ast.Align.Right) if right

  some(Ast.Align.Default)
end

# The row with as many cells as the table has columns: the extra cells are dropped, and a short row gets empty ones
# while the table's characters cover them.
def add_row(table: Table, cells: List[String], chars: Int) -> Table
  width = table.aligns.size
  row = cells.take(width)
  total = table.chars + chars
  missing = width - row.size
  padded = table.padded
  if missing > 0 and padded + missing <= total
    row = row + (0...missing).map { |_| "" }
    padded += missing
  end

  table.with(rows: table.rows.push(row), chars: total, padded: padded)
end

# The cells of a table row: the text between the `|` that no backslash comes before, with a leading and a trailing
# `|` left out, and each cell stripped. A backslash before a `|` is dropped, so `\|` is a `|` in the cell, also
# inside a code span.
def row_cells(line: String) -> List[String]
  cells: List[String] = []
  pieces: List[String] = []
  for part in line.strip.split("|")
    if part.end_with?("\\")
      pieces = pieces.push(part.slice(0, part.length - 1))
    else
      cells = cells.push(pieces.push(part).join("|"))
      pieces = []
    end
  end

  if !pieces.empty?
    cells = cells.push(pieces.join("|") + "\\")
  end

  if !cells.empty? and cells[0].empty?
    cells = cells.drop(1)
  end

  if !cells.empty? and cells[cells.size - 1].empty?
    cells = cells.take(cells.size - 1)
  end

  cells.map { |cell| cell.strip }
end

def code_text(body: List[String]) -> String = body.map { |line| line + "\n" }.join("")

# Closes the top frame into a block of the frame under it.
def pop(st: State) -> State
  k = st.count - 1
  last = st.frames[k]
  under = st.frames[k - 1]
  quote_count = st.quote_count
  closed = case last.kind
    Kind.Item(_) -> under.with(items: under.items.push(last.blocks))
    Kind.Quote ->
      quote_count -= 1
      under.with(blocks: under.blocks.push(Ast.Block.Quote(last.blocks)))
    Kind.Bullets(_) -> under.with(blocks: under.blocks.push(Ast.Block.BulletList(!last.loose, last.items)))
    Kind.Numbers(_, start) ->
      under.with(blocks: under.blocks.push(Ast.Block.OrderedList(start, !last.loose, last.items)))
    Kind.Document -> under
  end

  st.with(frames: st.frames.set(k - 1, closed), count: k, quote_count: quote_count)
end
