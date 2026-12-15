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

## A reader for text that comes in pieces, such as the chunks of a large file. Build it with `reader`, give each piece to
## `feed`, which returns the rows it finished and the reader for the next piece, and call `finish` after the last one.
def reader(separator: String = ",") -> Result[Rows.Reader] = Rows.new(separator)

def feed(state: Rows.Reader, chunk: String) -> Result[Rows.Feed] = Rows.feed(state, chunk)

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

  header = rows[0]
  try distinct(header)
  maps: List[Map[String, String]] = []
  numbers: List[Int] = []
  for index in 1...rows.size
    row = rows[index]
    blank = row.size == 1 and row[0] == "" and header.size > 1
    if !blank and row.size != header.size
      return Errors.malformed("row #{index + 1} has #{row.size} fields, the header #{header.size}")
    end

    if !blank
      entry: Map[String, String] = {}
      for column in 0...header.size
        entry = entry.put(header[column], row[column])
      end

      maps = maps.push(entry)
      numbers = numbers.push(index + 1)
    end
  end

  ok(Mapped(maps: maps, numbers: numbers))
end

def distinct(header: List[String]) -> Result[Void]
  seen: Map[String, Bool] = {}
  for name in header
    return Errors.malformed("the header names #{name} twice") if seen.has_key?(name)

    seen = seen.put(name, true)
  end

  ok()
end
