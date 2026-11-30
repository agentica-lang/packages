## A position in one line, counted in characters and in columns. A tab moves to the next multiple of 4, and a tab
## can be consumed in part: `partial` is what is left of the tab at `pos`, read as spaces.
##
## `start` reads the end of the line once, so that "is the rest blank" and "is the rest a thematic break" take
## constant time wherever the cursor is: the parser asks them once for each container that a line opens.

struct Cursor
  text: String
  size: Int
  # The index of the last character that is not a space or a tab, -1 for a blank line.
  last: Int
  # When the line ends with `-`, `*` or `_` mixed with spaces and tabs: that character, the index where that tail
  # starts, and the index of the third of those characters from the end (-1 when there are fewer).
  tail_char: String
  tail_from: Int
  third_last: Int
  pos: Int = 0
  col: Int = 0
  partial: Int = 0
end

def start(text: String) -> Cursor
  size = text.length
  last = size - 1
  while last >= 0 and space?(text.at(last))
    last -= 1
  end

  tail_char = ""
  tail_from = size
  third_last = -1
  if last >= 0 and BREAK_CHARS.include?(text.at(last))
    tail_char = text.at(last)
    count = 0
    i = last
    while i >= 0 and (text.at(i) == tail_char or space?(text.at(i)))
      if text.at(i) == tail_char
        count += 1
        if count == 3
          third_last = i
        end
      end

      i -= 1
    end

    tail_from = i + 1
  end

  Cursor(text: text, size: size, last: last, tail_char: tail_char, tail_from: tail_from, third_last: third_last)
end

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

## The columns of spaces and tabs from the cursor, counted up to `limit` at most, so a long indentation is not read
## to its end.
def indent_upto(c: Cursor, limit: Int) -> Int
  cols = c.partial
  i = c.pos + after_partial(c)
  col = c.col + c.partial
  while cols < limit and i < c.size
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
      take = smaller(partial, left)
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

## The cursor at the first character that is not a space or a tab.
def skip_ws(c: Cursor) -> Cursor = skip_cols(c, indent_upto(c, c.size * 4 + 4))

## The cursor at the end of the line.
def to_end(c: Cursor) -> Cursor = c.with(pos: c.size, partial: 0)

## The cursor after `n` characters that are not spaces or tabs.
def advance(c: Cursor, n: Int) -> Cursor = c.with(pos: c.pos + n, col: c.col + n)

## Only spaces and tabs from the cursor to the end.
def blank?(c: Cursor) -> Bool = c.pos > c.last

## The rest of the line from the cursor is a thematic break: three or more of one of `-`, `*` and `_`, with only spaces
## and tabs between them.
def thematic?(c: Cursor) -> Bool
  return false if c.partial > 0 or c.tail_char.empty? or peek(c) != c.tail_char

  c.pos >= c.tail_from and c.pos <= c.third_last
end

## The text from the cursor, the rest of a partial tab as spaces.
def rest(c: Cursor) -> String
  from = c.pos + after_partial(c)
  return " " * c.partial if from >= c.size

  " " * c.partial + c.text.slice(from, c.size - from)
end

## How many times `ch` repeats from the cursor, counted up to `limit` at most.
def run_of(c: Cursor, ch: String, limit: Int) -> Int
  i = c.pos
  while i - c.pos < limit and i < c.size and c.text.at(i) == ch
    i += 1
  end

  i - c.pos
end

def smaller(a: Int, b: Int) -> Int
  return a if a < b

  b
end

private

BREAK_CHARS = "-*_"

def space?(ch: String) -> Bool = ch == " " or ch == "\t"

def after_partial(c: Cursor) -> Int
  return 1 if c.partial > 0

  0
end
