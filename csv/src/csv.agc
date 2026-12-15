## CSV (RFC 4180) in pure Agentica: the rows of a text as lists, maps or structs, the rows of a table as text, and a
## reader that takes the text in chunks. Quoted fields may hold the separator, quotes (doubled) and line breaks. A row
## ends with LF or CRLF (a lone CR is data, except right after a closing quote, where it is an error), and a text that
## ends with a line break has no extra row. The reader is strict: a quote inside a field that did not start with one
## (`a"b`) and text after a closing quote (`"a" b`) are errors. A byte order mark at the start of the text is dropped. A
## malformed text is a `csv.malformed` error that names its line, and a bad argument is `csv.invalid`.

import Derive from "std/derive"
import Errors from "errors"
import Rows from "reader"
import Writer from "writer"

export Rows.Reader
export Rows.Feed
export Rows.Located

## The rows of `text`, each a list of fields. Rows may have different widths, and a blank line is a row of one empty field.
def parse(text: String, separator: String = ",") -> Result[List[List[String]]] = Rows.parse(text, separator)

## The rows of `text` as maps from the names in its first row. A row of another width than the header, or a name that
## appears twice in it, is a `csv.malformed` error that names the row (the header is row 1). A blank line is skipped when
## the header has more than one column, as Python's DictReader does.
def parse_maps(text: String, separator: String = ",") -> Result[List[Map[String, String]]]
  read = try read_maps(text, separator)
  ok(read.maps)
end

## The rows as text, each ending with CRLF. A field is quoted only when it has to be. A row with no fields is an empty
## line, which reads back as a row of one empty field.
def encode(rows: List[List[String]], separator: String = ",") -> Result[String] = Writer.encode(rows, separator)

## The header, then the rows as maps read in the order of the header; a name a row lacks is an empty field and a key the
## header does not name is left out.
def encode_maps(header: List[String], rows: List[Map[String, String]], separator: String = ",") -> Result[String]
  table: List[List[String]] = [header]
  for entry in rows
    table = table.push(header.map { |name| entry.get(name).unwrap_or("") })
  end

  Writer.encode(table, separator)
end

## The rows of `text` as a list of `T`, a struct. Each row goes through `parse_maps` and then `Derive.from_map`, so a
## column is read by the name of a field, and a column that is not a field is ignored. A row that does not fit is a
## `csv.malformed` error that names the row and the field. The row is numbered as `parse_maps` numbers it: the header
## is row 1 and a blank line is a row. Give the type of the result, as in
## `people: Result[List[Person]] = Csv.parse_as(text)`. The fields are those that `std/derive` takes: `String`, `Int`,
## `Float`, `Bool` and `Optional` of them. A missing column is an error, a default of the struct is not used, and an
## empty cell of an `Optional[Int]` is an error, not `none`.
def parse_as[T](text: String, separator: String = ",") -> Result[List[T]]
  read = try read_maps(text, separator)
  typed(read)
end

## The rows after a header as a list of `T`, as `parse_as` reads them: `header` names the columns, and `rows` are the rows
## that follow it, such as those that a reader gave. The width, blank line and field rules are those of `parse_maps` and
## `parse_as`. The first of `rows` is row `first` in the messages, 2 when it follows the header; give the number of the
## row where a read resumed; a `first` below 1 or above 2^53 is `csv.invalid`.
def rows_as[T](header: List[String], rows: List[List[String]], first: Int = 2) -> Result[List[T]]
  try Rows.number("the number of the first row", first, 1)
  read = try mapped(header, rows, 0, first)
  typed(read)
end

## The header of the fields of `T`, then each row of `rows` through `Derive.to_map`, as `encode_maps` writes them. The
## header is written for an empty list too. An `Optional` that is `none` is an empty cell, so it reads back as `some("")`
## for a `String` and is an error for an `Int`.
def encode_as[T](rows: List[T], separator: String = ",") -> Result[String]
  header: List[String] = []
  comptime for field in T.members
    header = header.push(field.name)
  end

  encode_maps(header, rows.map { |row| Derive.to_map(row) }, separator)
end

## The rows of `text` as `parse` gives them, each with the offset in bytes where it starts. The offsets count from the
## start of the input, so a byte order mark makes the first one 3, and a row that holds a quoted line break starts at the
## first byte of the row, not of a line. A text with no rows gives an empty list.
def parse_offsets(text: String, separator: String = ",") -> Result[List[Rows.Located]]
  Rows.parse_offsets(text, separator)
end

## A reader for text that comes in pieces, such as the chunks of a large file. Build it with `reader`, give each piece to
## `feed`, which returns the rows it finished and the reader for the next piece, and call `finish` after the last one.
##
## To resume after a failure, make the reader with `offsets: true`: `feed` then also gives the offset in bytes, from the
## start of the input, where each row it finished starts, and `resume_offset`, which returns a `Result`, says where the
## first unfinished row starts. Without `offsets: true` nothing is counted, `Feed.offsets` is empty and `resume_offset`
## is `csv.invalid`; counting costs the size of each plain line.
##
## To resume, make a new reader with the `offset` and the `line` of a row start that `feed`, `parse_offsets` or
## `resume_offset` gave (the line is 1 when it is not known). A reader with an `offset` above 0 counts offsets, gives
## offsets and lines that count from the start of the input, and reads a byte order mark as data. An offset that is not
## at the start of a row reads the rest as if it were, so a row may come out wrong or be refused as malformed. An
## `offset` or a `line` above 2^53, a negative `offset` and a `line` below 1 are `csv.invalid`.
def reader(separator: String = ",", offset: Int = 0, line: Int = 1, offsets: Bool = false) -> Result[Rows.Reader]
  Rows.new(separator, offset, line, offsets)
end

def feed(state: Rows.Reader, chunk: String) -> Result[Rows.Feed] = Rows.feed(state, chunk)

## Where the first row that `feed` has not finished starts: the offset to read from again to get that row. After the last
## `feed` it is also where the row that `finish` gives starts. A reader made with `offsets: false` and no `offset` does
## not count them, and that is `csv.invalid`.
def resume_offset(state: Rows.Reader) -> Result[Int]
  return Errors.invalid("the reader does not count offsets; make it with offsets: true") if !state.tracked

  ok(state.row_start)
end

def finish(state: Rows.Reader) -> Result[List[List[String]]] = Rows.finish(state)

private

## The maps of `parse_maps`, and the number of the row each one came from.
struct Mapped
  maps: List[Map[String, String]]
  numbers: List[Int]
end

def read_maps(text: String, separator: String) -> Result[Mapped]
  rows = try Rows.parse(text, separator)
  return ok(Mapped(maps: [], numbers: [])) if rows.empty?

  mapped(rows[0], rows, 1, 2)
end

## The maps of the rows from index `from` on, by the names of `header`. The row at `from` is row `first`.
def mapped(header: List[String], rows: List[List[String]], from: Int, first: Int) -> Result[Mapped]
  try distinct(header)
  maps: List[Map[String, String]] = []
  numbers: List[Int] = []
  for index in from...rows.size
    row = rows[index]
    number = first + index - from
    blank = row.size == 1 and row[0] == "" and header.size > 1
    if !blank and row.size != header.size
      return Errors.malformed("row #{number} has #{row.size} fields, the header #{header.size}")
    end

    if !blank
      entry: Map[String, String] = {}
      for column in 0...header.size
        entry = entry.put(header[column], row[column])
      end

      maps = maps.push(entry)
      numbers = numbers.push(number)
    end
  end

  ok(Mapped(maps: maps, numbers: numbers))
end

def typed[T](read: Mapped) -> Result[List[T]]
  out: List[T] = []
  for index in 0...read.maps.size
    found: Result[T] = Derive.from_map(read.maps[index])
    case found
      ok(value) -> out = out.push(value)
      error(e) -> return Errors.malformed("row #{read.numbers[index]}: #{e.message}")
    end
  end

  ok(out)
end

def distinct(header: List[String]) -> Result[Void]
  seen: Map[String, Bool] = {}
  for name in header
    return Errors.malformed("the header names #{name} twice") if seen.has_key?(name)

    seen = seen.put(name, true)
  end

  ok()
end
