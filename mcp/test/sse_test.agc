import SSE from "../src/sse"

# Every line end (CRLF, LF, CR), a BOM, comments, an unknown field, multi-line data, a name, an id that carries over,
# an id with a NUL (ignored), `retry:` (ignored), a field with no colon, a value without its space, and characters of 2
# and 4 bytes.
STREAM = (
  String.from_code(65_279) +
  "data: first\r\n: a comment\r\n\r\n" +
  "event: delta\nid: 7\ndata:{\"a\": \"é\"}\ndata:  two\nfoo: bar\nretry: 3000\nid: 8" +
  String.from_code(0) +
  "\n\n" +
  "event: crlf\r\ndata: 😀\r\rdata\r\n\r\n" +
  "id\nevent: empty\n\n" +
  "data: cut"
)

EVENTS = [
  SSE.Event(data: "first"),
  SSE.Event(name: "delta", data: "{\"a\": \"é\"}\n two", id: "7"),
  SSE.Event(name: "crlf", data: "😀", id: "7"),
  SSE.Event(data: "", id: "7"),
]

LIMIT = 1_048_576

def test_parses_a_stream_in_one_piece() -> Result[Void] = Test.eq(parse([STREAM.bytes]), ok(EVENTS))

def test_parses_a_stream_split_at_every_byte() -> Result[Void]
  bytes = STREAM.bytes
  Test.eq(parse((0...bytes.size).map { |i| bytes.slice(i, 1) }), ok(EVENTS))
end

def test_parses_a_stream_cut_in_two_anywhere() -> Result[Void]
  bytes = STREAM.bytes
  for i in 0..bytes.size
    try Test.eq(parse([bytes.take(i), bytes.drop(i)]), ok(EVENTS))
  end

  ok()
end

def test_empty_pieces_keep_a_cr_and_lf_together() -> Result[Void]
  try Test.eq(parse(["data: x\r".bytes, "".bytes, "\n".bytes]), ok([]))
  Test.eq(parse(["data: x\r".bytes, "".bytes, "\n".bytes, "".bytes, "\r\n".bytes]), ok([SSE.Event(data: "x")]))
end

def test_an_event_over_the_limit_fails() -> Result[Void]
  small = SSE.parser(8)
  try Test.eq(kind_of(SSE.feed(small, "data: 12345\ndata: 6789".bytes)), SSE.TOO_LARGE)
  Test.eq(kind_of(SSE.feed(small, "data: 123456789".bytes)), SSE.TOO_LARGE)
end

def test_the_last_retry_is_kept_and_a_bad_one_skipped() -> Result[Void]
  fresh = SSE.parser(LIMIT)
  try Test.eq(SSE.retry_ms(fresh), none)
  fed = try SSE.feed(fresh, "retry: 250\ndata: x\n\nretry: 1.5\nretry\n".bytes)
  Test.eq(SSE.retry_ms(fed.parser), some(250))
end

def test_text_that_is_not_utf8_fails() -> Result[Void]
  fed = SSE.feed(SSE.parser(LIMIT), Bytes.concat(["data: ".bytes, Bytes.from_list([255]).unwrap!, "\n".bytes]))
  Test.eq(kind_of(fed), SSE.ENCODING)
end

private

def parse(pieces: List[Bytes]) -> Result[List[SSE.Event]]
  state = SSE.parser(LIMIT)
  events: List[SSE.Event] = []
  for piece in pieces
    fed = try SSE.feed(state, piece)
    state = fed.parser
    events = events + fed.events
  end

  ok(events)
end

def kind_of(fed: Result[SSE.Fed]) -> String
  case fed
    ok(_) -> "ok"
    error(e) -> e.kind
  end
end
