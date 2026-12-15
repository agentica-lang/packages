## The steps of the features. The fixed cases follow RFC 4180.

import BDD from "std/bdd"
import Csv from "../src/csv"
import Stream from "../src/stream"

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
    BDD.step("csv streams these files as the whole text reads, at these chunk sizes:", &streams_whole),
    BDD.step("csv streams these files from the offset of each row:", &streams_from),
    BDD.step("csv streams the first rows of these files and stops there:", &streams_early),
    BDD.step("csv streams these files up to a bad row, then fails:", &streams_failing),
    BDD.step("csv refuses to stream these files:", &refuses_streams),
    BDD.step("csv streams these records written to files:", &streams_records),
    BDD.step("csv refuses to stream these files as records:", &refuses_stream_records),
    BDD.step("csv streams these files as records, skipping blank lines:", &streams_skipping),
    BDD.step("csv stops streaming when the file is rewritten as:", &stops_when_rewritten),
    BDD.step("csv streams a file of {int} blank lines between two records:", &streams_blank_lines),
  ])
end

private

RAW_MARKS = ["{FF}", "{C3}"]
RAW_BYTES = [255, 195]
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

# A file with the bytes in a folder of its own, which the context that the block returns removes when the
# scenario ends.
def with_file(ctx: BDD.Context, content: Bytes, body: Fn[BDD.Context, String, BDD.Context]) -> BDD.Context
  folder = "stream-#{System.pid()}-#{Time.now.to_us}"
  Dir.mkdir_private(folder).unwrap!
  path = Path.join([folder, "data.csv"]).unwrap!
  file = File.open(path, "write").unwrap!
  File.write_bytes(file, content).unwrap!
  File.close(file).unwrap!
  body.call(BDD.after(ctx) do |_done| Path.remove(folder) end, path)
end

# The bytes of a cell, where {FF} and {C3} are bytes that a String cannot hold (not UTF-8, and the start of
# a character).
def raw_bytes(cell: String) -> Bytes = expanded(cell, 0)

def expanded(cell: String, index: Int) -> Bytes
  return unescaped(cell).bytes if index == RAW_MARKS.size

  parts = cell.split(RAW_MARKS[index])
  pieces: List[Bytes] = []
  for at in 0...parts.size
    pieces = pieces.push(expanded(parts[at], index + 1))
    if at < parts.size - 1
      pieces = pieces.push(Bytes.from_list([RAW_BYTES[index]]).unwrap!)
    end
  end

  Bytes.concat(pieces)
end

def sizes_of(cell: String) -> List[Int] = cell.split(" ").map { |size| size.to_i! }

def streams_whole(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    text = unescaped(row[0])
    sizes = sizes_of(row[1])
    checked = with_file(checked, text.bytes) do |kept, path|
      whole = Csv.parse_offsets(text)
      inner = kept
      for size in sizes
        got = Stream.lazy(path, chunk_bytes: size).to_a
        inner = BDD.assert(inner, got == whole, "#{row[0]} in chunks of #{size} read #{got}")
      end

      inner
    end
  end

  checked
end

def streams_from(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    text = unescaped(row[0])
    sizes = sizes_of(row[1])
    checked = with_file(checked, text.bytes) do |kept, path|
      whole = Csv.parse_offsets(text).unwrap!
      inner = kept
      for size in sizes
        for index in 0...whole.size
          got = Stream.lazy(path, from: whole[index].offset, chunk_bytes: size).to_a
          inner = BDD.assert(
            inner,
            got == ok(whole.drop(index)),
            "#{row[0]} from row #{index} in chunks of #{size}: #{got}",
          )
        end
      end

      past = Stream.lazy(path, from: text.bytesize + 10).to_a
      BDD.assert(inner, past == ok([]), "#{row[0]} from past the end read #{past}")
    end
  end

  checked
end

# `first` stops pulling at its count, so it never reaches the bad row that the whole file ends with.
def streams_early(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    content = raw_bytes(row[0])
    size = row[1].to_i!
    count = row[2].to_i!
    checked = with_file(checked, content) do |kept, path|
      good = Csv.parse_offsets(bytes_before(content, row[3].to_i!)).unwrap!
      got = Stream.lazy(path, chunk_bytes: size).first(count)
      inner = BDD.assert(kept, got == ok(good.take(count)), "#{row[0]} first #{count} were #{got}")
      BDD.assert(inner, !Stream.lazy(path, chunk_bytes: size).to_a.ok?, "#{row[0]} was read whole")
    end
  end

  checked
end

# The rows before the bad one come first, then the error, and a read that resumes where it says fails at once.
def streams_failing(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    content = raw_bytes(row[0])
    size = row[1].to_i!
    limit = row[2].to_i!
    resume = row[5].to_i!
    checked = with_file(checked, content) do |kept, path|
      good = Csv.parse_offsets(bytes_before(content, resume)).unwrap!
      got = Stream.lazy(path, chunk_bytes: size, max_row_bytes: limit).first(good.size)
      failed = Stream.lazy(path, chunk_bytes: size, max_row_bytes: limit).to_a
      again = Stream.lazy(path, from: resume, chunk_bytes: size, max_row_bytes: limit).to_a
      inner = BDD.assert(kept, got == ok(good), "#{row[0]} gave #{got} before the bad row")
      inner = BDD.assert(inner, failed_as(again, row[3], ""), "#{row[0]} from #{resume} gave #{again}")
      BDD.assert(
        inner,
        failed_as(failed, row[3], row[4]) and failed.message.end_with?("(resume at offset #{resume})"),
        "#{row[0]} gave #{failed}",
      )
    end
  end

  checked
end

# Whether the result is an error of the kind, with a message that names the phrase (when there is one).
def failed_as(found: Result[List[Csv.Located]], kind: String, phrase: String) -> Bool
  case found
    ok(_) -> false
    error(e) -> e.kind == kind and (phrase == "" or names?(e.message, phrase))
  end
end

def bytes_before(content: Bytes, offset: Int) -> String = String.from_bytes(content.slice(0, offset)).unwrap!

def refuses_streams(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    checked = with_file(checked, "a,b\r\n".bytes) do |kept, path|
      target = path
      if row[0] == "missing"
        target = "#{path}.gone"
      elsif row[0] == "directory"
        target = path.replace("/data.csv", "")
      end

      got = Stream.lazy(
        target,
        from: row[1].to_i!,
        separator: unescaped(row[2]),
        chunk_bytes: row[3].to_i!,
        timeout_ms: row[4].to_i!,
        max_row_bytes: row[5].to_i!,
      ).to_a

      case got
        ok(rows) -> BDD.assert(kept, false, "#{row} read #{rows}")
        error(e) -> BDD.assert(kept, e.kind == row[6], "#{row} gave #{e.kind}: #{e.message}")
      end
    end
  end

  checked
end

def values_of(found: Result[List[Stream.Record[Person]]]) -> Result[List[Person]]
  case found
    ok(items) -> ok(items.map { |item| item.value })
    error(e) -> error(e.message, kind: e.kind)
  end
end

def offsets_of(found: Result[List[Stream.Record[Person]]]) -> Result[List[Int]]
  case found
    ok(items) -> ok(items.map { |item| item.offset })
    error(e) -> error(e.message, kind: e.kind)
  end
end

def streams_records(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    people = people_of(row[0])
    sizes = sizes_of(row[1])
    text = Csv.encode_as(people).unwrap!
    checked = with_file(checked, text.bytes) do |kept, path|
      offsets = Csv.parse_offsets(text).unwrap!.drop(1).map { |entry| entry.offset }
      inner = kept
      for size in sizes
        stream: Lazy[Stream.Record[Person]] = Stream.lazy_as(path, chunk_bytes: size)
        got = stream.to_a
        inner = BDD.assert(inner, values_of(got) == ok(people), "#{row[0]} read #{got}")
        inner = BDD.assert(inner, offsets_of(got) == ok(offsets), "#{row[0]} read #{got}")
        for index in 0...people.size
          resumed: Lazy[Stream.Record[Person]] = Stream.lazy_as(
            path,
            from: offsets[index],
            first: index + 2,
            chunk_bytes: size,
          )

          rest = resumed.to_a
          inner = BDD.assert(
            inner,
            values_of(rest) == ok(people.drop(index)),
            "#{row[0]} from record #{index}: #{rest}",
          )
        end
      end

      inner
    end
  end

  checked
end

def refuses_stream_records(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    text = unescaped(row[0])
    checked = with_file(checked, text.bytes) do |kept, path|
      stream: Lazy[Stream.Record[Person]] = Stream.lazy_as(
        path,
        from: row[1].to_i!,
        first: row[2].to_i!,
        line: row[6].to_i!,
        chunk_bytes: row[3].to_i!,
        max_row_bytes: row[7].to_i!,
      )

      got = stream.to_a
      case got
        ok(rows) -> BDD.assert(kept, false, "#{row[0]} read #{rows}")
        error(e) ->
          named = row[4] == "" or names?(e.message, "row #{row[4]}")
          resumed = row[5] == "" or e.message.end_with?("(resume at offset #{row[5]})")
          lined = row[8] == "" or names?(e.message, row[8])
          BDD.assert(kept, e.kind == row[9] and named and resumed and lined, "#{row[0]} gave #{e.kind}: #{e.message}")
      end
    end
  end

  checked
end

# The file is rewritten when the stream gives its first row, so that its next read finds another file.
def stops_when_rewritten(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    replacement = unescaped(row[0])
    checked = with_file(checked, "a,b\r\nc,d\r\ne,f\r\n".bytes) do |kept, path|
      rewriting = Stream.lazy(path, chunk_bytes: 4).map { |found| rewritten(path, found, replacement) }
      got = rewriting.to_a
      case got
        ok(rows) -> BDD.assert(kept, false, "#{row[0]} still read #{rows}")
        error(e) ->
          ended = e.message.end_with?("(resume at offset 5)")
          BDD.assert(kept, e.kind == "csv.changed" and ended, "#{row[0]} gave #{e.kind}: #{e.message}")
      end
    end
  end

  checked
end

def rewritten(path: String, found: Csv.Located, replacement: String) -> Csv.Located
  if found.offset == 0
    _ = File.write_text(path, replacement)
  end

  found
end

def streams_skipping(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = ctx
  for row in body(ctx)
    text = unescaped(row[0])
    checked = with_file(checked, text.bytes) do |kept, path|
      stream: Lazy[Stream.Record[Person]] = Stream.lazy_as(path, chunk_bytes: 3)
      got = stream.to_a
      inner = BDD.assert(kept, values_of(got) == ok(people_of(row[1])), "#{row[0]} read #{got}")
      BDD.assert(inner, offsets_of(got) == ok(ints_of(row[2])), "#{row[0]} read #{got}")
    end
  end

  checked
end

def streams_blank_lines(ctx: BDD.Context, args: List[String]) -> BDD.Context
  count = args[0].to_i!
  blanks = "".bytes
  for _ in 0...count
    blanks = blanks + "\r\n".bytes
  end

  content = "name,age,nick\r\na,1,x\r\n".bytes + blanks + "b,2,y\r\n".bytes
  with_file(ctx, content) do |kept, path|
    stream: Lazy[Stream.Record[Person]] = Stream.lazy_as(path)
    got = stream.to_a
    nobody: List[Person] = []
    names = values_of(got).unwrap_or(nobody).map { |person| person.name }
    BDD.assert(kept, names == ["a", "b"], "#{count} blank lines gave #{got}")
  end
end
