## The steps of the features. The fixed cases follow RFC 4180.

import BDD from "std/bdd"
import Csv from "../src/csv"

def main() -> Void
  BDD.run([
    BDD.step("csv reads these texts:", &reads),
    BDD.step("csv reads these texts with the separator {string}:", &reads_with),
    BDD.step("csv refuses these texts as {string}:", &refuses),
    BDD.step("csv writes these rows:", &writes),
    BDD.step("csv writes these rows with the separator {string}:", &writes_with),
    BDD.step("csv refuses these separators:", &refuses_separators),
    BDD.step("csv reads these texts as maps:", &reads_maps),
    BDD.step("csv refuses these texts as maps:", &refuses_maps),
    BDD.step("csv writes these maps:", &writes_maps),
    BDD.step("csv reads these texts as records:", &reads_records),
    BDD.step("csv refuses these texts as records naming a row:", &refuses_records),
    BDD.step("csv writes these records:", &writes_records),
    BDD.step("csv writes these records and reads them back:", &round_trips_records),
    BDD.step("csv writes these records and reads them back as these records:", &round_trips_records_as),
  ])
end

private

MALFORMED = "csv.malformed"
INVALID = "csv.invalid"

# The marks of the features: a table cell cannot hold a CR, a tab or a backslash escape.
MARKS = [
  ["{CRLF}", "\r\n", "\\r\\n"],
  ["{CR}", "\r", "\\r"],
  ["{LF}", "\n", "\\n"],
  ["{TAB}", "\t", "\\t"],
  ["{Q}", "\"", "\\\""],
]

struct Table
  rows: List[List[String]]
end

struct Maps
  rows: List[Map[String, String]]
end

struct Person
  name: String
  age: Int
  nick: Optional[String]
end

struct People
  rows: List[Person]
end

# A text or a separator as the feature writes it.
def unescaped(cell: String) -> String
  text = cell.replace("{BOM}", String.from_code(65279))
  for mark in MARKS
    text = text.replace(mark[0], mark[1])
  end

  text
end

# Rows or maps as JSON text: the same marks, as JSON escapes.
def json_text(cell: String) -> String
  text = cell
  for mark in MARKS
    text = text.replace(mark[0], mark[2])
  end

  text.replace("{BOM}", "\\ufeff")
end

def rows_of(json: String) -> List[List[String]] = JSON.decode("{\"rows\": #{json_text(json)}}", Table).unwrap!.rows

def maps_of(json: String) -> List[Map[String, String]]
  JSON.decode("{\"rows\": #{json_text(json)}}", Maps).unwrap!.rows
end

def body(ctx: BDD.Context) -> List[List[String]] = BDD.table(ctx).drop(1)

def read_all(ctx: BDD.Context, separator: String) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    text = unescaped(row[0])
    case Csv.parse(text, separator)
      ok(rows) -> checked = BDD.assert(checked, rows == rows_of(row[1]), "#{row[0]} reads #{rows}")
      error(e) -> checked = BDD.assert(checked, false, "#{row[0]} gave #{e.kind}: #{e.message}")
    end
  end

  checked
end

def reads(ctx: BDD.Context, args: List[String]) -> BDD.Context = read_all(ctx, ",")

def reads_with(ctx: BDD.Context, args: List[String]) -> BDD.Context = read_all(ctx, unescaped(args[0]))

def refuses(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    case Csv.parse(unescaped(row[0]))
      ok(rows) -> checked = BDD.assert(checked, false, "#{row[0]} was read as #{rows}")
      error(e) ->
        named = e.message.include?("line #{row[1]}")
        checked = BDD.assert(checked, e.kind == args[0] and named, "#{row[0]} gave #{e.kind}: #{e.message}")
    end
  end

  checked
end

def write_all(ctx: BDD.Context, separator: String) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    case Csv.encode(rows_of(row[0]), separator)
      ok(text) -> checked = BDD.assert(checked, text == unescaped(row[1]), "#{row[0]} writes #{text}")
      error(e) -> checked = BDD.assert(checked, false, "#{row[0]} gave #{e.kind}")
    end
  end

  checked
end

def writes(ctx: BDD.Context, args: List[String]) -> BDD.Context = write_all(ctx, ",")

def writes_with(ctx: BDD.Context, args: List[String]) -> BDD.Context = write_all(ctx, unescaped(args[0]))

def refuses_separators(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    case Csv.parse("a", unescaped(row[0]))
      ok(_) -> checked = BDD.assert(checked, false, "the separator #{row[0]} was accepted")
      error(e) -> checked = BDD.assert(checked, e.kind == INVALID, "gave #{e.kind}")
    end
  end

  checked
end

def reads_maps(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    case Csv.parse_maps(unescaped(row[0]))
      ok(maps) -> checked = BDD.assert(checked, maps == maps_of(row[1]), "#{row[0]} read #{maps}")
      error(e) -> checked = BDD.assert(checked, false, "#{row[0]} gave #{e.kind}: #{e.message}")
    end
  end

  checked
end

def refuses_maps(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    case Csv.parse_maps(unescaped(row[0]))
      ok(_) -> checked = BDD.assert(checked, false, "#{row[0]} was read")
      error(e) -> checked = BDD.assert(checked, e.kind == row[1], "#{row[0]} gave #{e.kind}")
    end
  end

  checked
end

def writes_maps(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    case Csv.encode_maps(row[0].split(","), maps_of(row[1]))
      ok(text) -> checked = BDD.assert(checked, text == unescaped(row[2]), "wrote #{text}")
      error(e) -> checked = BDD.assert(checked, false, "gave #{e.kind}")
    end
  end

  checked
end

def people_of(json: String) -> List[Person] = JSON.decode("{\"rows\": #{json_text(json)}}", People).unwrap!.rows

def reads_records(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    found: Result[List[Person]] = Csv.parse_as(unescaped(row[0]))
    case found
      ok(people) -> checked = BDD.assert(checked, people == people_of(row[1]), "#{row[0]} read #{people}")
      error(e) -> checked = BDD.assert(checked, false, "#{row[0]} gave #{e.kind}: #{e.message}")
    end
  end

  checked
end

def refuses_records(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    found: Result[List[Person]] = Csv.parse_as(unescaped(row[0]))
    case found
      ok(_) -> checked = BDD.assert(checked, false, "#{row[0]} was read")
      error(e) ->
        named = e.message.include?("row #{row[2]}:")
        checked = BDD.assert(checked, e.kind == row[1] and named, "#{row[0]} gave #{e.kind}: #{e.message}")
    end
  end

  checked
end

def writes_records(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    case Csv.encode_as(people_of(row[0]))
      ok(text) -> checked = BDD.assert(checked, text == unescaped(row[1]), "wrote #{text}")
      error(e) -> checked = BDD.assert(checked, false, "gave #{e.kind}")
    end
  end

  checked
end

def round_trip_all(ctx: BDD.Context, column: Int) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    people = people_of(row[0])
    case Csv.encode_as(people)
      ok(text) ->
        back: Result[List[Person]] = Csv.parse_as(text)
        checked = BDD.assert(checked, back == ok(people_of(row[column])), "#{row[0]} came back as #{back}")
      error(e) -> checked = BDD.assert(checked, false, "gave #{e.kind}")
    end
  end

  checked
end

def round_trips_records(ctx: BDD.Context, args: List[String]) -> BDD.Context = round_trip_all(ctx, 0)

def round_trips_records_as(ctx: BDD.Context, args: List[String]) -> BDD.Context = round_trip_all(ctx, 1)
