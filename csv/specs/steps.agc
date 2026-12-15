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
    BDD.step("csv reads these texts with offsets:", &reads_offsets),
    BDD.step("csv resumes these texts at the offset of each row:", &resumes),
    BDD.step("csv refuses these reader starts:", &refuses_starts),
    BDD.step("csv refuses these texts from an offset at a line:", &refuses_from_offset),
    BDD.step("csv reads these rows after a header as records:", &reads_rows_as),
    BDD.step("csv refuses these rows after a header as records naming a row:", &refuses_rows_as),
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

struct Ints
  rows: List[Int]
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

# Whether the message names exactly that row or line: "row 3" is not in "row 30".
def names?(message: String, phrase: String) -> Bool
  message.end_with?(phrase) or message.include?("#{phrase} ") or message.include?("#{phrase}:")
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
        named = names?(e.message, "line #{row[1]}")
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
        named = names?(e.message, "row #{row[2]}")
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

def ints_of(json: String) -> List[Int] = JSON.decode("{\"rows\": #{json}}", Ints).unwrap!.rows

def reads_offsets(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    text = unescaped(row[0])
    case Csv.parse_offsets(text)
      ok(located) ->
        offsets = located.map { |entry| entry.offset }
        rows = located.map { |entry| entry.fields }
        checked = BDD.assert(checked, offsets == ints_of(row[1]), "#{row[0]} starts rows at #{offsets}")
        checked = BDD.assert(checked, Csv.parse(text) == ok(rows), "#{row[0]} read #{rows}")
      error(e) -> checked = BDD.assert(checked, false, "#{row[0]} gave #{e.kind}: #{e.message}")
    end
  end

  checked
end

def bytes_from(text: String, offset: Int) -> String
  String.from_bytes(text.bytes.slice(offset, text.bytesize - offset)).unwrap!
end

# Reads the text again from the offset of row `index`, in one chunk: the rows and offsets are those of the whole
# read from
# that row on, and the resume offset after the chunk is where the first unfinished row starts.
def resume_at(checked: BDD.Context, text: String, whole: List[Csv.Located], index: Int) -> Result[BDD.Context]
  start = whole[index].offset
  state = try Csv.reader(",", start, 1, true)
  fed = try Csv.feed(state, bytes_from(text, start))
  last = try Csv.finish(fed.reader)
  rest = whole.drop(index)
  rows = rest.map { |entry| entry.fields }
  offsets = rest.map { |entry| entry.offset }
  resume = try Csv.resume_offset(fed.reader)
  expected = text.bytesize
  if fed.rows.size < rest.size
    expected = rest[fed.rows.size].offset
  end

  checked = BDD.assert(checked, fed.rows + last == rows, "from #{start} read #{fed.rows + last}")
  checked = BDD.assert(checked, fed.offsets == offsets.take(fed.rows.size), "from #{start} offsets #{fed.offsets}")
  ok(BDD.assert(checked, resume == expected, "from #{start} the resume offset is #{resume}, not #{expected}"))
end

def resumes(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    text = unescaped(row[0])
    case Csv.parse_offsets(text)
      ok(whole) ->
        for index in 0...whole.size
          case resume_at(checked, text, whole, index)
            ok(next) -> checked = next
            error(e) -> checked = BDD.assert(checked, false, "#{row[0]} from row #{index} gave #{e.message}")
          end
        end

      error(e) -> checked = BDD.assert(checked, false, "#{row[0]} gave #{e.kind}: #{e.message}")
    end
  end

  checked
end

def refuses_starts(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    case Csv.reader(",", row[0].to_i!, row[1].to_i!)
      ok(_) -> checked = BDD.assert(checked, false, "the start #{row[0]} #{row[1]} was accepted")
      error(e) -> checked = BDD.assert(checked, e.kind == INVALID, "gave #{e.kind}")
    end
  end

  checked
end

def reads_rows_as(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    found: Result[List[Person]] = Csv.rows_as(row[0].split(","), rows_of(row[1]), row[2].to_i!)
    case found
      ok(people) -> checked = BDD.assert(checked, people == people_of(row[3]), "#{row[1]} read #{people}")
      error(e) -> checked = BDD.assert(checked, false, "#{row[1]} gave #{e.kind}: #{e.message}")
    end
  end

  checked
end

def refuses_rows_as(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    found: Result[List[Person]] = Csv.rows_as(row[0].split(","), rows_of(row[1]), row[2].to_i!)
    case found
      ok(_) -> checked = BDD.assert(checked, false, "#{row[1]} was read")
      error(e) ->
        named = names?(e.message, "row #{row[3]}")
        checked = BDD.assert(checked, e.kind == MALFORMED and named, "#{row[1]} gave #{e.kind}: #{e.message}")
    end
  end

  checked
end

# A read that starts at a row start fails as the whole text does, with the same kind, and names the line it was given.
def refuses_from_offset(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    text = unescaped(row[0])
    start = row[1].to_i!
    case Csv.parse(text)
      ok(_) -> checked = BDD.assert(checked, false, "#{row[0]} was read whole")
      error(whole) -> checked = BDD.assert(checked, whole.kind == row[3], "#{row[0]} gave #{whole.kind} whole")
    end

    resumed = Csv.reader(",", start, row[2].to_i!).unwrap!
    fed = Csv.feed(resumed, String.from_bytes(text.bytes.slice(start, text.bytesize - start)).unwrap!)
    failed = case fed
      ok(done) -> Csv.finish(done.reader)
      error(e) -> error(e)
    end

    case failed
      ok(rows) -> checked = BDD.assert(checked, false, "#{row[0]} from #{start} read #{rows}")
      error(e) ->
        named = names?(e.message, "line #{row[4]}")
        checked = BDD.assert(
          checked,
          e.kind == row[3] and named,
          "#{row[0]} from #{start} gave #{e.kind}: #{e.message}",
        )
    end
  end

  checked
end
