## The blocks of a text, read line by line as the CommonMark algorithm does: each line first continues the open
## containers (block quotes, lists, list items), then may open new ones and a leaf (a paragraph, a heading, a code
## block). The open containers are a stack, so no line is read twice and the work grows with the text.

import Ast from "ast"
import Cursor from "cursor"
import Inlines from "inlines"

## The blocks of `text`.
def parse(text: String, max_depth: Int) -> List[Ast.Block]
  st = State(frames: [Frame(kind: Kind.Document)], leaf: Leaf.Nothing, max_depth: max_depth)
  for line in lines(text)
    st = feed(st, line)
  end

  st = close_leaf(st)
  while st.frames.size > 1
    st = pop(st)
  end

  st.frames[0].blocks
end

private

NUL = String.from_code(0)
REPLACEMENT = String.from_code(0xFFFD)
DIGITS = "0123456789"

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
end

struct State
  frames: List[Frame]
  leaf: Leaf
  max_depth: Int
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

def feed(state: State, line: String) -> State
  st = state
  c = Cursor.start(line)
  matched = 1
  stop = false
  while !stop and matched < st.frames.size
    frame = st.frames[matched]
    case frame.kind
      Kind.Quote ->
        after = quote_marker(c)
        if after.some?
          c = after.unwrap!
          matched += 1
        else
          stop = true
        end

      Kind.Bullets(_), Kind.Numbers(_, _) -> matched += 1
      Kind.Item(width) ->
        if Cursor.blank?(c)
          if has_content?(st, matched)
            c = Cursor.skip_ws(c)
            matched += 1
          else
            stop = true
          end
        elsif Cursor.indent(c) >= width
          c = Cursor.skip_cols(c, width)
          matched += 1
        else
          stop = true
        end

      Kind.Document -> stop = true
    end
  end

  all = matched == st.frames.size
  blank = Cursor.blank?(c)
  if all
    case st.leaf
      Leaf.Fence(ch, size, fence_indent, info, body) ->
        return close_leaf(st) if closing_fence?(c, ch, size)

        inner = Cursor.skip_cols(c, [Cursor.indent(c), fence_indent].min.unwrap!)
        return st.with(leaf: Leaf.Fence(ch, size, fence_indent, info, body.push(Cursor.rest(inner))))
      Leaf.Indented(body) ->
        if Cursor.indent(c) >= 4
          return clear_blanks(
            st.with(leaf: Leaf.Indented(body.push(Cursor.rest(Cursor.skip_cols(c, 4))))),
            matched - 1,
          )
        end

        if blank
          kept = st.with(leaf: Leaf.Indented(body.push(Cursor.rest(Cursor.skip_cols(c, 4)))))
          return mark_blanks(kept, matched - 1)
        end

      _ -> nil
    end
  end

  para_open = case st.leaf
    Leaf.Paragraph(_) -> true
    _ -> false
  end

  opened = false
  while true
    ind = Cursor.indent(c)
    at = Cursor.skip_cols(c, ind)
    first = Cursor.peek(at)
    para_here = para_open and all and !opened
    if ind >= 4
      break if para_open or Cursor.blank?(c)

      st = begin_block(close_to(st, matched))
      return st.with(leaf: Leaf.Indented([Cursor.rest(Cursor.skip_cols(c, 4))]))
    end

    quoted = quote_marker(c)
    if quoted.some? and depth(st, matched) < st.max_depth
      st = begin_block(close_to(st, matched))
      st = st.with(frames: st.frames.push(Frame(kind: Kind.Quote)))
      matched = st.frames.size
      c = quoted.unwrap!
      opened = true
      para_open = false
      next
    end

    heading = atx(at)
    if heading.some?
      level_text = heading.unwrap!
      st = begin_block(close_to(st, matched))
      return add_block(st, Ast.Block.Heading(level_text.level, Inlines.parse(level_text.text)))
    end

    if first == "`" or first == "~"
      size = Cursor.run_of(at, first)
      info = Cursor.rest(Cursor.advance(at, size)).strip
      if size >= 3 and !(first == "`" and info.include?("`"))
        st = begin_block(close_to(st, matched))
        return st.with(leaf: Leaf.Fence(first, size, ind, info, []))
      end
    end

    if para_here and (first == "=" or first == "-") and underline?(at, first)
      level = 1
      if first == "-"
        level = 2
      end

      return setext(st, level)
    end

    if thematic?(at)
      st = begin_block(close_to(st, matched))
      return add_block(st, Ast.Block.ThematicBreak)
    end

    item = list_marker(c, ind)
    if item.some? and depth(st, matched) < st.max_depth
      m = item.unwrap!
      interrupts = !para_here or (!m.empty and starts_at_one?(m.kind))
      if interrupts
        st = open_item(close_to(st, matched), m)
        matched = st.frames.size
        c = m.content
        opened = true
        para_open = false
        next
      end
    end

    break
  end

  return append_paragraph(st, c) if !all and !opened and para_open and !blank

  if matched < st.frames.size
    st = close_to(st, matched)
  end

  if Cursor.blank?(c)
    st = close_leaf(st)
    return st if opened

    return mark_blanks(st, st.frames.size - 1)
  end

  case st.leaf
    Leaf.Paragraph(_) -> append_paragraph(st, c)
    _ ->
      st = begin_block(close_leaf(st))
      st.with(leaf: Leaf.Paragraph([Cursor.rest(Cursor.skip_ws(c))]))
  end
end

def has_content?(st: State, index: Int) -> Bool
  return true if st.frames[index].blocks.size > 0
  return true if index < st.frames.size - 1

  case st.leaf
    Leaf.Nothing -> false
    _ -> true
  end
end

# The number of block quotes and list items in the first `count` frames.
def depth(st: State, count: Int) -> Int
  st.frames.take(count).count do |f|
    case f.kind
      Kind.Quote, Kind.Item(_) -> true
      _ -> false
    end
  end
end

def quote_marker(c: Cursor.Cursor) -> Optional[Cursor.Cursor]
  ind = Cursor.indent(c)
  return none if ind >= 4

  at = Cursor.skip_cols(c, ind)
  return none if Cursor.peek(at) != ">"

  after = Cursor.advance(at, 1)
  next_char = Cursor.peek(after)
  return some(Cursor.skip_cols(after, 1)) if next_char == " " or next_char == "\t"

  some(after)
end

def atx(at: Cursor.Cursor) -> Optional[Atx]
  level = Cursor.run_of(at, "#")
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
  ind = Cursor.indent(c)
  return false if ind >= 4

  at = Cursor.skip_cols(c, ind)
  run = Cursor.run_of(at, ch)
  run >= size and Cursor.blank?(Cursor.advance(at, run))
end

def underline?(at: Cursor.Cursor, ch: String) -> Bool
  run = Cursor.run_of(at, ch)
  Cursor.blank?(Cursor.advance(at, run))
end

def thematic?(at: Cursor.Cursor) -> Bool
  ch = Cursor.peek(at)
  return false if ch != "-" and ch != "*" and ch != "_"

  count = 0
  i = at.pos
  while i < at.size
    x = at.text.at(i)
    if x == ch
      count += 1
    elsif x != " " and x != "\t"
      return false
    end

    i += 1
  end

  count >= 3
end

def list_marker(c: Cursor.Cursor, ind: Int) -> Optional[Marker]
  at = Cursor.skip_cols(c, ind)
  ch = Cursor.peek(at)
  kind: Kind = Kind.Document
  size = 0
  if ch == "-" or ch == "+" or ch == "*"
    kind = Kind.Bullets(ch)
    size = 1
  else
    digits = 0
    while digits < 10 and digit?(Cursor.peek_at(at, digits))
      digits += 1
    end

    return none if digits == 0 or digits > 9

    delim = Cursor.peek_at(at, digits)
    return none if delim != "." and delim != ")"

    kind = Kind.Numbers(delim, at.text.slice(at.pos, digits).to_i!)
    size = digits + 1
  end

  after = Cursor.advance(at, size)
  next_char = Cursor.peek(after)
  return none if next_char != "" and next_char != " " and next_char != "\t"

  return some(Marker(kind: kind, width: ind + size + 1, content: after, empty: true)) if Cursor.blank?(after)

  spaces = Cursor.indent(after)
  if spaces >= 5
    return some(Marker(kind: kind, width: ind + size + 1, content: Cursor.skip_cols(after, 1), empty: false))
  end

  some(Marker(kind: kind, width: ind + size + spaces, content: Cursor.skip_cols(after, spaces), empty: false))
end

def digit?(ch: String) -> Bool = ch != "" and DIGITS.include?(ch)

def starts_at_one?(kind: Kind) -> Bool
  case kind
    Kind.Numbers(_, start) -> start == 1
    _ -> true
  end
end

def same_list?(a: Kind, b: Kind) -> Bool
  case a
    Kind.Bullets(x) ->
      case b
        Kind.Bullets(y) -> x == y
        _ -> false
      end

    Kind.Numbers(x, _) ->
      case b
        Kind.Numbers(y, _) -> x == y
        _ -> false
      end

    _ -> false
  end
end

def list_frame?(f: Frame) -> Bool
  case f.kind
    Kind.Bullets(_), Kind.Numbers(_, _) -> true
    _ -> false
  end
end

def open_item(state: State, m: Marker) -> State
  st = close_leaf(state)
  top = st.frames.last
  if list_frame?(top) and same_list?(top.kind, m.kind)
    k = st.frames.size - 1
    if top.blank
      st = st.with(frames: st.frames.set(k, top.with(loose: true)))
    end

    st = clear_blanks(st, k)
  else
    if list_frame?(top)
      st = pop(st)
    end

    st = begin_block(st)
    st = st.with(frames: st.frames.push(Frame(kind: m.kind)))
  end

  st.with(frames: st.frames.push(Frame(kind: Kind.Item(m.width))))
end

# Closes the leaf and the frames from `keep` on.
def close_to(state: State, keep: Int) -> State
  st = close_leaf(state)
  while st.frames.size > keep
    st = pop(st)
  end

  st
end

# A new block starts in the top frame: lists that cannot hold it close, and a blank line before it in an item makes
# the item's list loose.
def begin_block(state: State) -> State
  st = close_leaf(state)
  while list_frame?(st.frames.last)
    st = pop(st)
  end

  k = st.frames.size - 1
  top = st.frames[k]
  if item_frame?(top) and top.blank and top.blocks.size > 0
    list = st.frames[k - 1]
    st = st.with(frames: st.frames.set(k - 1, list.with(loose: true)))
  end

  clear_blanks(st, k)
end

def clear_blanks(st: State, upto: Int) -> State
  frames = st.frames
  i = 0
  while i <= upto
    if frames[i].blank
      frames = frames.set(i, frames[i].with(blank: false))
    end

    i += 1
  end

  st.with(frames: frames)
end

# A blank line ends in the container at `tip`; the lists and items around it, up to a block quote, count it.
def mark_blanks(st: State, tip: Int) -> State
  frames = st.frames
  i = tip
  while i > 0 and (list_frame?(frames[i]) or item_frame?(frames[i]))
    frames = frames.set(i, frames[i].with(blank: true))
    i -= 1
  end

  st.with(frames: frames)
end

def item_frame?(f: Frame) -> Bool
  case f.kind
    Kind.Item(_) -> true
    _ -> false
  end
end

def add_block(st: State, block: Ast.Block) -> State
  k = st.frames.size - 1
  top = st.frames[k]
  st.with(frames: st.frames.set(k, top.with(blocks: top.blocks.push(block))))
end

def append_paragraph(st: State, c: Cursor.Cursor) -> State
  case st.leaf
    Leaf.Paragraph(body) -> st.with(leaf: Leaf.Paragraph(body.push(Cursor.rest(Cursor.skip_ws(c)))))
    _ -> st
  end
end

def setext(st: State, level: Int) -> State
  case st.leaf
    Leaf.Paragraph(body) ->
      add_block(st.with(leaf: Leaf.Nothing), Ast.Block.Heading(level, Inlines.parse(body.join("\n").strip)))
    _ -> st
  end
end

def close_leaf(st: State) -> State
  case st.leaf
    Leaf.Nothing -> st
    Leaf.Paragraph(body) ->
      add_block(st.with(leaf: Leaf.Nothing), Ast.Block.Paragraph(Inlines.parse(body.join("\n").strip)))
    Leaf.Fence(_, _, _, info, body) -> add_block(st.with(leaf: Leaf.Nothing), Ast.Block.Code(info, code_text(body)))
    Leaf.Indented(body) ->
      kept = body
      while kept.size > 0 and kept.last.strip.empty?
        kept = kept.take(kept.size - 1)
      end

      add_block(st.with(leaf: Leaf.Nothing), Ast.Block.Code("", code_text(kept)))
  end
end

def code_text(body: List[String]) -> String = body.map { |line| line + "\n" }.join("")

# Closes the top frame into a block of the frame under it.
def pop(st: State) -> State
  k = st.frames.size - 1
  top = st.frames[k]
  frames = st.frames.take(k)
  under = frames[k - 1]
  closed = case top.kind
    Kind.Item(_) -> under.with(items: under.items.push(top.blocks))
    Kind.Quote -> under.with(blocks: under.blocks.push(Ast.Block.Quote(top.blocks)))
    Kind.Bullets(_) -> under.with(blocks: under.blocks.push(Ast.Block.BulletList(!top.loose, top.items)))
    Kind.Numbers(_, start) ->
      under.with(blocks: under.blocks.push(Ast.Block.OrderedList(start, !top.loose, top.items)))
    Kind.Document -> under
  end

  st.with(frames: frames.set(k - 1, closed))
end
