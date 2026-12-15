## The rows after a header as maps and structs, one row at a time: the rules of `parse_maps`, `parse_as`, `rows_as` and
## the typed stream of a file, so that none of them checks the header again for each row.

import Derive from "std/derive"
import Errors from "errors"

## A header that names a column twice is `csv.malformed`.
def check_header(header: List[String]) -> Result[Void]
  seen: Map[String, Bool] = {}
  for name in header
    return Errors.malformed("the header names #{name} twice") if seen.has_key?(name)

    seen = seen.put(name, true)
  end

  ok()
end

## The row `number` as a map from the names of the header, or `none` for a blank line when the header has more than one
## column. A row of another width than the header is `csv.malformed`.
def row_map(header: List[String], row: List[String], number: Int) -> Result[Optional[Map[String, String]]]
  blank = row.size == 1 and row[0] == "" and header.size > 1
  return ok(none) if blank

  return Errors.malformed("row #{number} has #{row.size} fields, the header #{header.size}") if row.size != header.size

  entry: Map[String, String] = {}
  for column in 0...header.size
    entry = entry.put(header[column], row[column])
  end

  ok(some(entry))
end

## The struct `T` of the map of row `number`; an error names the row.
def typed_row[T](entry: Map[String, String], number: Int) -> Result[T]
  found: Result[T] = Derive.from_map(entry)
  case found
    ok(value) -> ok(value)
    error(e) -> Errors.malformed("row #{number}: #{e.message}")
  end
end
