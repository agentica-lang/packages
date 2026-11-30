## A position in one line, counted in characters and in columns. A tab moves to the next multiple of 4, and a tab
## can be consumed in part: `partial` is what is left of the tab at `pos`, read as spaces.

struct Cursor
  text: String
  size: Int
  pos: Int = 0
  col: Int = 0
  partial: Int = 0
end

def start(text: String) -> Cursor = Cursor(text: text, size: text.length)

## The character at the cursor, " " inside a tab, or "" at the end.
def peek(c: Cursor) -> String
  return " " if c.partial > 0
  return "" if c.pos >= c.size

  c.text.at(c.pos)
end

## The character `n` places after the cursor, which must not be inside a tab.
def peek_at(c: Cursor, n: Int) -> String
  i = c.pos + n
  return "" if i >= c.size

  c.text.at(i)
end

## The columns of spaces and tabs from the cursor.
def indent(c: Cursor) -> Int
  if c.partial == 0
    return 0 if c.pos >= c.size

    first = c.text.at(c.pos)
    return 0 if first != " " and first != "\t"
  end

  cols = c.partial
  i = c.pos + after_partial(c)
  col = c.col + c.partial
  while i < c.size
    width = 0
    case c.text.at(i)
      " " -> width = 1
      "\t" -> width = 4 - col % 4
      _ -> break
    end

    cols += width
    col += width

    i += 1
  end

  cols
end

## The cursor after `n` columns of spaces and tabs, or after all of them when there are fewer.
def skip_cols(c: Cursor, n: Int) -> Cursor
  return c if n == 0

  pos = c.pos
  col = c.col
  partial = c.partial
  left = n
  while left > 0
    if partial > 0
      take = [partial, left].min.unwrap!
      partial -= take
      col += take
      left -= take
      if partial == 0
        pos += 1
      end
    elsif pos < c.size and c.text.at(pos) == " "
      pos += 1
      col += 1
      left -= 1
    elsif pos < c.size and c.text.at(pos) == "\t"
      width = 4 - col % 4
      if width <= left
        pos += 1
        col += width
        left -= width
      else
        partial = width - left
        col += left
        left = 0
      end
    else
      break
    end
  end

  c.with(pos: pos, col: col, partial: partial)
end

def skip_ws(c: Cursor) -> Cursor = skip_cols(c, indent(c))

## The cursor after `n` characters that are not spaces or tabs.
def advance(c: Cursor, n: Int) -> Cursor = c.with(pos: c.pos + n, col: c.col + n)

## Only spaces and tabs from the cursor to the end.
def blank?(c: Cursor) -> Bool = skip_ws(c).pos >= c.size

## The text from the cursor, the rest of a partial tab as spaces.
def rest(c: Cursor) -> String
  from = c.pos + after_partial(c)
  return " " * c.partial if from >= c.size

  " " * c.partial + c.text.slice(from, c.size - from)
end

## How many times `ch` repeats from the cursor.
def run_of(c: Cursor, ch: String) -> Int
  i = c.pos
  while i < c.size and c.text.at(i) == ch
    i += 1
  end

  i - c.pos
end

private

def after_partial(c: Cursor) -> Int
  return 1 if c.partial > 0

  0
end
