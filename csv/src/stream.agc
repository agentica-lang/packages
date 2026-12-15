## The rows of a CSV file as a `Lazy`, read a chunk at a time. Each pull that needs more of the file opens it, seeks to
## where the last one stopped, reads one chunk and closes it, so a stream that stops early holds no handle. This module
## does the file I/O; `pkg/csv/csv` stays pure.
##
## A failure ends the stream, and the terminal (`to_a`, `each`, `first`...) returns it as an error: a malformed row, a
## chunk that is not UTF-8, a file that cannot be read, a bad argument. The rows that came before it are given first, and
## the message ends with `(resume at offset N)`, where the first row that was not given starts.

import Csv from "csv"
import Errors from "errors"

export Csv.Located

## A row of a typed stream and the offset in bytes where it starts.
struct Record[T]
  offset: Int
  value: T
end

## The rows of the file at `path` from the row that starts at byte `from`, each a `Located` with its fields and its offset
## from the start of the file. With `from` 0 they are the rows of `Csv.parse_offsets`. `line` is the line of the row at
## `from` (1 if not known), for the messages. `chunk_bytes`, from 1 to 1048576, is how much one read takes; the bytes of a
## character that a read cuts wait for the next one. Nothing is opened until a terminal runs, so a bad argument is
## `csv.invalid` there. A `from` that is not where a row starts reads the rest as if it were, as `Csv.reader` does. The
## file is not locked: a file that changes while it is read gives rows of both versions.
def lazy(
  path: String,
  from: Int = 0,
  separator: String = ",",
  line: Int = 1,
  chunk_bytes: Int = 65536,
  timeout_ms: Int = 30000,
) -> Lazy[Csv.Located]
  rows(
    Config(
      path: path,
      from: from,
      separator: separator,
      line: line,
      chunk_bytes: chunk_bytes,
      timeout_ms: timeout_ms,
      typed: false,
    ),
  )
end

## The rows after the header of the file at `path` as `Record[T]`, each with the offset where its row starts, read as
## `Csv.rows_as` reads them. The header is the first row of the file, so the stream reads it from offset 0 first and it
## is never an argument; a file with no rows is `csv.malformed`. With `from` 0 the header row is not given. `first` is the
## number of the row at `from` in an error: 2 for the row after the header, which is where a read from 0 starts; give
## the number of the row where a read resumed. The rest is as `lazy`.
def lazy_as[T](
  path: String,
  from: Int = 0,
  separator: String = ",",
  first: Int = 2,
  chunk_bytes: Int = 65536,
  timeout_ms: Int = 30000,
) -> Lazy[Record[T]]
  states = states_of(
    Config(
      path: path,
      from: from,
      separator: separator,
      line: 1,
      chunk_bytes: chunk_bytes,
      timeout_ms: timeout_ms,
      typed: true,
    ),
  )

  skipped = states.drop(1)
  if from == 0
    skipped = skipped.drop(1)
  end

  numbered = skipped.take_while { |state| !state.done }.with_index { |state, index| pending(state, first + index) }
  numbered.flat_map { |item| try records(item) }
end

private

MAX_CHUNK = 1048576

struct Config
  path: String
  from: Int
  separator: String
  line: Int
  chunk_bytes: Int
  timeout_ms: Int
  typed: Bool
end

struct Failure
  kind: String
  message: String
end

## What a pull of the stream knows: the reader, where the next read starts in the file, the bytes of a character that
## the last read cut, the rows read and not given yet (`next` is the first of them), the row given (`row`), the header
## of a typed stream, and a failure that waits until the rows before it are given.
struct State
  reader: Optional[Csv.Reader]
  at: Int
  carry: Bytes
  rows: List[Csv.Located]
  next: Int
  ended: Bool
  failure: Optional[Failure]
  row: Csv.Located
  header: List[String]
  done: Bool
end

struct Pending
  header: List[String]
  row: Csv.Located
  number: Int
end

struct Salvage
  reader: Csv.Reader
  rows: List[Csv.Located]
  failure: Optional[Failure]
end

def rows(config: Config) -> Lazy[Csv.Located]
  states_of(config).drop(1).take_while { |state| !state.done }.map { |state| state.row }
end

# The seed is given first, which is why the callers drop it.
def states_of(config: Config) -> Lazy[State]
  seed = State(
    reader: none,
    at: config.from,
    carry: "".bytes,
    rows: [],
    next: 0,
    ended: false,
    failure: none,
    row: Csv.Located(offset: 0, fields: []),
    header: [],
    done: false,
  )

  Lazy.produce(seed) do |state| try advance(config, state) end
end

def pending(state: State, number: Int) -> Pending = Pending(header: state.header, row: state.row, number: number)

def records[T](item: Pending) -> Result[List[Record[T]]]
  values: List[T] = try Csv.rows_as(item.header, [item.row.fields], item.number)
  ok(values.map { |value| Record(offset: item.row.offset, value: value) })
end

## The next state: one more row given, or the end, which is a state with `done`. It reads chunks until a row is ready.
def advance(config: Config, state: State) -> Result[State]
  current = state
  while current.next >= current.rows.size and !current.ended
    current = try fill(config, current)
  end

  return ok(current.with(row: current.rows[current.next], next: current.next + 1)) if current.next < current.rows.size

  case current.failure
    some(failure) -> error(failure.message, kind: failure.kind)
    none -> ok(current.with(done: true))
  end
end

## One more chunk of the file, as rows.
def fill(config: Config, state: State) -> Result[State]
  started = try begin(config, state)
  reader = started.reader.unwrap!
  bytes = try within(reader, read_chunk(config, started.at))

  return finish_file(started, reader) if bytes.empty?

  data = started.carry + bytes
  cut = data.size - data.incomplete_utf8_length
  moved = started.with(at: started.at + bytes.size, carry: data.slice(cut, data.size - cut), rows: [], next: 0)
  return ok(moved) if cut == 0

  decoded = String.from_bytes(data.slice(0, cut))
  text = try within(reader, decoded, "csv: the file is not valid UTF-8 near byte #{started.at}")

  case Csv.feed(reader, text)
    ok(fed) -> ok(moved.with(reader: some(fed.reader), rows: located_rows(fed.rows, fed.offsets)))
    error(_) -> ok(salvaged(moved, salvage(reader, text)))
  end
end

## The first pull: the reader, from the arguments, and the header of a typed stream.
def begin(config: Config, state: State) -> Result[State]
  return ok(state) if state.reader.some?

  if config.chunk_bytes < 1 or config.chunk_bytes > MAX_CHUNK
    return Errors.invalid("chunk_bytes must be from 1 to #{MAX_CHUNK}")
  end

  reader = try Csv.reader(config.separator, config.from, config.line, true)
  header: List[String] = []
  if config.typed
    header = try read_header(config)
  end

  ok(state.with(reader: some(reader), header: header))
end

def read_header(config: Config) -> Result[List[String]]
  found = try rows(config.with(from: 0, line: 1, typed: false)).first(1)
  return Errors.malformed("the file has no header") if found.empty?

  ok(found[0].fields)
end

def read_chunk(config: Config, at: Int) -> Result[Bytes]
  File.open(config.path, "read", config.timeout_ms) do |file|
    if at > 0
      try File.seek(file, at, config.timeout_ms)
    end

    File.read_bytes(file, config.chunk_bytes, config.timeout_ms)
  end
end

## The end of the file: the last row has no line break.
def finish_file(state: State, reader: Csv.Reader) -> Result[State]
  return located(reader, "csv.malformed", "csv: the file ends inside a character") if state.carry.size > 0

  offset = try Csv.resume_offset(reader)
  last = try within(reader, Csv.finish(reader))

  ok(state.with(rows: located_rows(last, last.map { |_row| offset }), next: 0, ended: true))
end

def located_rows(rows: List[List[String]], offsets: List[Int]) -> List[Csv.Located]
  out: List[Csv.Located] = []
  for index in 0...rows.size
    out = out.push(Csv.Located(offset: offsets[index], fields: rows[index]))
  end

  out
end

## A chunk that `feed` refused gives no rows, though the rows before the bad one are good: read it again one line break at
## a time to find them. The reader that carries on from each piece is the same as in one `feed`.
def salvage(reader: Csv.Reader, text: String) -> Salvage
  pieces = text.split("\n")
  current = reader
  rows: List[Csv.Located] = []
  for index in 0...pieces.size
    piece = pieces[index]
    if index < pieces.size - 1
      piece = piece + "\n"
    end

    next if piece.empty?

    case Csv.feed(current, piece)
      ok(fed) ->
        rows = rows + located_rows(fed.rows, fed.offsets)
        current = fed.reader
      error(e) -> return Salvage(reader: current, rows: rows, failure: some(failure_of(current, e.kind, e.message)))
    end
  end

  Salvage(reader: current, rows: rows, failure: none)
end

def salvaged(state: State, found: Salvage) -> State
  state.with(reader: some(found.reader), rows: found.rows, failure: found.failure, ended: found.failure != none)
end

def failure_of(reader: Csv.Reader, kind: String, message: String) -> Failure
  case Csv.resume_offset(reader)
    ok(offset) -> Failure(kind: kind, message: "#{message} (resume at offset #{offset})")
    error(_) -> Failure(kind: kind, message: message)
  end
end

def located[T](reader: Csv.Reader, kind: String, message: String) -> Result[T]
  failure = failure_of(reader, kind, message)
  error(failure.message, kind: failure.kind)
end

## The result, or its error with where to resume; `replaced` is the message of a read that is not a CSV error.
def within[T](reader: Csv.Reader, found: Result[T], replaced: String = "") -> Result[T]
  case found
    ok(value) -> ok(value)
    error(e) ->
      kind = e.kind
      message = e.message
      if !replaced.empty?
        kind = "csv.malformed"
        message = replaced
      end

      located(reader, kind, message)
  end
end
