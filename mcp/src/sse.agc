## The reading of server-sent events (`text/event-stream` of the HTML standard), one piece of a body at a time. Pure.
##
## Lines end with CRLF, LF or CR, a blank line ends an event, a line that starts with `:` is a comment, and the fields
## are `event`, `data` and `id` (`retry` and others are skipped). Text that is not UTF-8 is an error, where a browser
## would replace the bad bytes: MCP sends JSON, so bad bytes mean a broken stream.

## The kind of the error of a stream that is not UTF-8.
ENCODING = "mcp.sse.encoding"
## The kind of the error of an event over its limit.
TOO_LARGE = "mcp.sse.too_large"

## One event.
struct Event
  ## `message` when the event names none.
  name: String = "message"
  ## The `data` lines, joined with `\n`.
  data: String = ""
  ## The last `id` of the stream, which carries over to the events after it.
  id: String = ""
end

## What is read so far.
struct Parser
  max_event_bytes: Int

  private

  # The bytes of a character that the last piece cut.
  carry: Bytes
  # The text after the last line end.
  line: String
  after_cr: Bool
  started: Bool
  name: String
  data: List[String]
  data_bytes: Int
  id: String
end

## The parser after a piece, and the events the piece ended.
struct Fed
  parser: Parser
  events: List[Event]
end

## A parser at the start of a stream. An event (its data and the line being read) over `max_event_bytes` is a
## `TOO_LARGE` error.
def parser(max_event_bytes: Int) -> Parser
  Parser(
    max_event_bytes: max_event_bytes,
    carry: "".bytes,
    line: "",
    after_cr: false,
    started: false,
    name: "",
    data: [],
    data_bytes: 0,
    id: "",
  )
end

## Reads the next piece, which may end anywhere, even inside a character or between a CR and its LF.
def feed(parser: Parser, piece: Bytes) -> Result[Fed]
  bytes = parser.carry + piece
  cut = bytes.size - bytes.incomplete_utf8_length
  text = try decoded(bytes.take(cut))
  state = parser.with(carry: bytes.drop(cut))
  return ok(Fed(parser: state, events: [])) if text.empty?

  if not state.started and text.start_with?(BOM)
    text = text.slice(1, text.length - 1)
  end

  # A CRLF cut between two pieces: the LF that starts this one ends no line.
  if state.after_cr and text.start_with?("\n")
    text = text.slice(1, text.length - 1)
  end

  state = state.with(started: true, after_cr: text.end_with?("\r"))
  lines = (state.line + text).replace("\r\n", "\n").replace("\r", "\n").split("\n")
  events: List[Event] = []
  for line in lines.take(lines.size - 1)
    if line.empty?
      events = events + dispatched(state)
      state = state.with(name: "", data: [], data_bytes: 0)
    else
      state = field(state, line)
    end

    try fits(state, 0)
  end

  rest = lines.last
  try fits(state, rest.bytesize)
  ok(Fed(parser: state.with(line: rest), events: events))
end

private

BOM = String.from_code(65_279)
NUL = String.from_code(0)

def fits(state: Parser, line_bytes: Int) -> Result[Void]
  limit = state.max_event_bytes
  return error("mcp: an event over #{limit} bytes", kind: TOO_LARGE) if state.data_bytes + line_bytes > limit

  ok()
end

def decoded(bytes: Bytes) -> Result[String]
  case String.from_bytes(bytes)
    ok(text) -> ok(text)
    error(_) -> error("mcp: the event stream is not UTF-8", kind: ENCODING)
  end
end

def dispatched(state: Parser) -> List[Event]
  return [] if state.data.empty?

  name = state.name
  if name.empty?
    name = "message"
  end

  [Event(name: name, data: state.data.join("\n"), id: state.id)]
end

def field(state: Parser, line: String) -> Parser
  return state if line.start_with?(":")

  name = line
  value = ""
  case line.index_of(":")
    some(colon) ->
      name = line.slice(0, colon)
      value = line.slice(colon + 1, line.length - colon - 1)
      if value.start_with?(" ")
        value = value.slice(1, value.length - 1)
      end

    none -> nil
  end

  case name
    "event" -> state.with(name: value)
    "data" -> state.with(data: state.data.push(value), data_bytes: state.data_bytes + value.bytesize + 1)
    "id" if not value.include?(NUL) -> state.with(id: value)
    _ -> state
  end
end
