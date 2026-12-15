## Reading: the whole text at once, or chunks of it. A byte order mark (U+FEFF) at the start of the text is dropped.

import Errors from "errors"
import Scan from "scan"

export Scan.Reader
export Scan.Feed
export Scan.Located

def new(separator: String, offset: Int, line: Int) -> Result[Scan.Reader]
  byte = try Scan.separator_byte(separator)
  return Errors.invalid("the offset cannot be negative") if offset < 0
  return Errors.invalid("the line must be 1 or more") if line < 1

  ok(Scan.start_at(byte, offset, line))
end

## The rows that the chunk finishes, and where each starts. A row may stop in the middle of a chunk and go on in the next.
def feed(reader: Scan.Reader, chunk: String) -> Result[Scan.Feed]
  return Scan.feed(reader, chunk, false, true) if reader.started

  return ok(Scan.Feed(reader: reader, rows: [], offsets: [])) if chunk.empty?

  return Scan.feed(Scan.skip(reader, MARK_BYTES), unmarked(chunk), false, true) if marked?(chunk)

  Scan.feed(reader, chunk, false, true)
end

## The last row, which may have no line break, once the text is over. It starts at the resume offset of the reader.
def finish(reader: Scan.Reader) -> Result[List[List[String]]]
  done = try Scan.feed(reader, "", true, false)
  ok(done.rows)
end

## Every row of the text.
def parse(text: String, separator: String) -> Result[List[List[String]]]
  byte = try Scan.separator_byte(separator)
  done = try Scan.feed(Scan.start(byte), unmarked(text), true, false)
  ok(done.rows)
end

## Every row of the text with the offset where it starts, from the start of the input, byte order mark included.
def parse_offsets(text: String, separator: String) -> Result[List[Scan.Located]]
  byte = try Scan.separator_byte(separator)
  reader = Scan.start(byte)
  if marked?(text)
    reader = Scan.skip(reader, MARK_BYTES)
  end

  done = try Scan.feed(reader, unmarked(text), true, true)
  located: List[Scan.Located] = []
  for index in 0...done.rows.size
    located = located.push(Scan.Located(offset: done.offsets[index], fields: done.rows[index]))
  end

  ok(located)
end

private

MARK = 65279
MARK_BYTES = 3

def marked?(text: String) -> Bool = text.start_with?(String.from_code(MARK))

def unmarked(text: String) -> String
  return text.slice(1, text.length - 1) if marked?(text)

  text
end
