import Content from "../../src/protocol/content"
import Hex from "../support/hex"
import Frames from "../../src/protocol/frames"
import Messages from "../../src/message"
import Connect from "../../src/connect"
import Wire from "../../src/protocol/wire"

# The vectors are worked out from amqp0-9-1.xml (the class basic 60, a weight of 0, a body size of 8 bytes, a
# flags word
# with content-type in the highest bit, then the properties in the order of the specification). The last test checks 60
# more cases against another writer of the header (Python, struct), which shares nothing with the code under test.
struct Vector
  label: String
  header: Content.Header
  wire: String
end

struct Turn
  label: String
  frames: List[Frames.Frame]
end

private

FIXTURES = "test/support/fixtures"
PEER_MS = 20_000
FRAME_MAX = 4_096
ROOM = 4_088
BIG_FRAME_MAX = 131_072
THREE_MIB = 3_145_728

def props(properties: Content.Properties, size: Int = 7) -> Content.Header
  Content.Header(body_size: size, properties: properties)
end

def table() -> Map[String, Frames.Value] = {"k": Frames.Value.Text("v")}

def rich_table() -> Map[String, Frames.Value]
  {
    "flag": Frames.Value.Flag(true),
    "small": Frames.Value.Int32(-5),
    "big": Frames.Value.Int64(1_099_511_627_776),
    "text": Frames.Value.Text("text"),
    "nested": Frames.Value.Table({"a": Frames.Value.Text("b")}),
    "list": Frames.Value.List([Frames.Value.Int32(1), Frames.Value.Text("x")]),
    "when": Frames.Value.Timestamp(1_700_000_000),
    "nothing": Frames.Value.Void,
  }
end

def all_properties() -> Content.Properties
  Content.Properties(
    content_type: some("a/b"),
    content_encoding: some("gzip"),
    headers: some(table()),
    delivery_mode: some(2),
    priority: some(9),
    correlation_id: some("c1"),
    reply_to: some("rq"),
    expiration: some("60000"),
    message_id: some("m1"),
    timestamp: some(1_700_000_000),
    kind: some("t"),
    user_id: some("guest"),
    app_id: some("app"),
    cluster_id: some("cl"),
  )
end

def vectors() -> List[Vector]
  [
    Vector(label: "nothing", header: props(Content.Properties(), 0), wire: "003c 0000 0000000000000000 0000"),
    Vector(
      label: "an empty headers table",
      header: props(Content.Properties(headers: some({})), 0),
      wire: "003c 0000 0000000000000000 2000 00000000",
    ),
  ]
end

def kind_of_decode(wire: String) -> String = Hex.outcome(Content.decode_header(Hex.bytes_of(wire)))

def read_frames(frames: List[Bytes], frame_max: Int) -> Result[List[Frames.Frame]]
  read: List[Frames.Frame] = []
  for bytes in frames
    read = read.push(try Wire.decode(bytes, frame_max))
  end

  ok(read)
end

def command(body: Bytes, properties: Content.Properties) -> Content.Command
  publication = Frames.Publication(exchange: "ex", routing_key: "k", mandatory: false)
  Content.Command(
    method: Frames.Method.BasicPublish(publication),
    content: Content.Content(body: body, properties: properties),
  )
end

# The frames of a command, read back and fed to the assembly one by one: the method frame is the one that starts it.
def reassemble(sent: Content.Command, frame_max: Int) -> Result[Content.Command]
  frames = try Content.command_frames(3, sent.method, sent.content, frame_max)
  read = try read_frames(frames, frame_max)
  pending = Content.begin(sent.method)
  for frame in read.drop(1)
    case try Content.feed(pending, frame)
      Content.Progress.Waiting(next) -> pending = next
      Content.Progress.Complete(done) -> return ok(done)
    end
  end

  error("the command was not whole after #{read.size} frames")
end

# A pattern of 36 bytes, which no frame size is a multiple of, so a frame that is out of place or repeated changes it.
def body_of(size: Int) -> Bytes
  block = "0123456789abcdefghijklmnopqrstuvwxyz"
  (block * (size / 36 + 1)).bytes.slice(0, size)
end

def test_each_header_has_its_exact_bytes_both_ways() -> Result[Void]
  for vector in vectors()
    wire = Hex.bytes_of(vector.wire)
    try Test.eq(
      "#{vector.label}: #{Hex.of(Content.encode_header(vector.header).unwrap!)}",
      "#{vector.label}: #{Hex.of(wire)}",
    )

    try Test.eq(Content.decode_header(wire), ok(vector.header))
    try Test.eq(Content.encode_header(Content.decode_header(wire).unwrap!), ok(wire))
  end

  ok()
end

def test_a_header_cut_at_any_byte_or_followed_by_more_is_a_protocol_error() -> Result[Void]
  for vector in vectors()
    wire = Hex.bytes_of(vector.wire)
    for size in 0...wire.size
      try Test.eq(
        "#{vector.label} at #{size}: #{Hex.outcome(Content.decode_header(wire.take(size)))}",
        "#{vector.label} at #{size}: amqp.protocol",
      )
    end

    try Test.eq(Hex.outcome(Content.decode_header(wire + Hex.bytes_of("00"))), "amqp.protocol")
  end

  ok()
end

def test_a_header_that_lies_or_that_this_client_cannot_read_is_a_protocol_error() -> Result[Void]
  hostile = [
    "0028 0000 0000000000000000 0000",
    "003c 0001 0000000000000000 0000",
    "003c 0000 0000000000000000 0001",
    "003c 0000 0000000000000000 8001 03 612f62 0000",
    "003c 0000 0000000000000000 0002",
    "003c 0000 0000000000000000 fffe",
    "003c 0000 8000000000000000 0000",
    "003c 0000 ffffffffffffffff 0000",
    "003c 0000 0000000000000000 0040 8000000000000000",
    "003c 0000 0000000000000000 8000 05 6162",
    "003c 0000 0000000000000000 2000 ffffffff 6b",
  ]

  for wire in hostile
    try Test.eq("#{wire}: #{kind_of_decode(wire)}", "#{wire}: amqp.protocol")
  end

  ok()
end

# RabbitMQ does not check the text of a property, so a message from another publisher may hold bytes that are
# not UTF-8:
# the property reads with replacement characters, the others are as they came, and the delivery is not lost.
def test_a_text_property_that_is_not_utf_8_is_read_with_replacement_characters() -> Result[Void]
  header = try Content.decode_header(Hex.bytes_of("003c 0000 0000000000000007 0600 02 6331 02 c328"))
  try Test.eq(header.properties.correlation_id, some("c1"))
  Test.eq(header.properties.reply_to, some("�("))
end

def test_a_header_that_cannot_be_written_is_an_argument_error() -> Result[Void]
  bad = [
    props(Content.Properties(), -1),
    props(Content.Properties(content_type: some("x" * 256))),
    props(Content.Properties(priority: some(256))),
    props(Content.Properties(priority: some(-1))),
    props(Content.Properties(delivery_mode: some(256))),
    props(Content.Properties(timestamp: some(-1))),
  ]

  for header in bad
    try Test.eq(Hex.outcome(Content.encode_header(header)), "amqp.argument")
  end

  Test.eq(Hex.outcome(Content.encode_header(props(Content.Properties(content_type: some("x" * 255))))), "ok")
end

# A body is cut in frames of `frame_max - 8` bytes: 0 bytes has none, and the sizes at the edge of a frame are the
# hard ones.
def test_a_body_is_split_at_the_frame_boundary() -> Result[Void]
  sizes = [0, 1, ROOM - 1, ROOM, ROOM + 1, 2 * ROOM, 2 * ROOM + 1]
  counts = [0, 1, 1, 1, 2, 2, 3]
  for index in 0...sizes.size
    body = body_of(sizes[index])
    frames = try Content.body_frames(5, body, FRAME_MAX)
    try Test.eq("#{sizes[index]}: #{frames.size}", "#{sizes[index]}: #{counts[index]}")
    read = try read_frames(frames, FRAME_MAX)
    try Test.assert(
      read.all? { |frame| frame.kind == Frames.FrameKind.Body and frame.channel == 5 },
      "not body frames",
    )

    try Test.assert(read.all? { |frame| frame.payload.size <= ROOM }, "a frame is over the room")
    try Test.eq(Bytes.concat(read.map { |frame| frame.payload }), body)
  end

  try Test.eq(Hex.outcome(Content.body_frames(5, body_of(1), FRAME_MAX - 1)), "amqp.argument")
  try Test.eq(Hex.outcome(Content.body_frames(70_000, body_of(1), FRAME_MAX)), "amqp.argument")
  Test.eq(Hex.outcome(Content.body_frames(5, Bytes.from_list([]).unwrap!, FRAME_MAX - 1)), "amqp.argument")
end

# The frames of a command are what the link reads: they go through the assembly and give the same method, body and
# properties back, whatever the size of the body.
def test_a_command_is_written_and_assembled_back_at_each_size() -> Result[Void]
  for size in [0, 1, ROOM - 1, ROOM, ROOM + 1, 3 * ROOM]
    sent = command(body_of(size), all_properties())
    try Test.eq("#{size}: #{reassemble(sent, FRAME_MAX)}", "#{size}: #{ok(sent)}")
  end

  Test.eq(
    reassemble(command(body_of(THREE_MIB), all_properties()), BIG_FRAME_MAX),
    ok(command(body_of(THREE_MIB), all_properties())),
  )
end

def test_the_frames_of_a_command_are_the_method_the_header_and_the_bodies() -> Result[Void]
  sent = command(body_of(2 * ROOM + 1), Content.Properties(content_type: some("a/b")))
  frames = try read_frames(try Content.command_frames(3, sent.method, sent.content, FRAME_MAX), FRAME_MAX)
  kinds = frames.map { |frame| frame.kind.name }
  try Test.eq(kinds, ["Method", "Header", "Body", "Body", "Body"])
  try Test.assert(frames.all? { |frame| frame.channel == 3 }, "a frame is on another channel")
  try Test.eq(Content.decode_header(frames[1].payload).unwrap!.body_size, 2 * ROOM + 1)

  # The method and the header cannot be split: a header over the frame-max is `amqp.too_large`.
  big = Content.Properties(headers: some({"x": Frames.Value.Text("y" * 5_000)}))
  try Test.eq(
    Hex.outcome(Content.command_frames(3, sent.method, Content.Content(body: body_of(1), properties: big), FRAME_MAX)),
    "amqp.too_large",
  )

  bind = Frames.Method.QueueBind(
    Frames.Binding(queue: "q", exchange: "e", routing_key: "k", arguments: {"x": Frames.Value.Text("y" * 5_000)}),
  )

  Test.eq(Hex.outcome(Content.command_frames(3, bind, sent.content, FRAME_MAX)), "amqp.too_large")
end

def feed_all(
  method: Frames.Method,
  frames: List[Frames.Frame],
  max_body: Int = Content.MAX_BODY,
) -> Result[Content.Progress]
  pending = Content.begin(method)
  last = Content.Progress.Waiting(pending)
  for frame in frames
    case last
      Content.Progress.Waiting(current) -> last = try Content.feed(current, frame, max_body)
      Content.Progress.Complete(_) -> return error("a frame came after the command was whole")
    end
  end

  ok(last)
end

def header_frame(size: Int) -> Frames.Frame
  payload = Content.encode_header(Content.Header(body_size: size, properties: Content.Properties())).unwrap!
  Frames.Frame(kind: Frames.FrameKind.Header, channel: 3, payload: payload)
end

def body_frame(size: Int) -> Frames.Frame
  Frames.Frame(kind: Frames.FrameKind.Body, channel: 3, payload: body_of(size))
end

def method_frame() -> Frames.Frame
  payload = Hex.bytes_of("003c 0050 0000000000000001 00")
  Frames.Frame(kind: Frames.FrameKind.Method, channel: 3, payload: payload)
end

def beat_frame() -> Frames.Frame = Frames.Frame(kind: Frames.FrameKind.Heartbeat, channel: 0, payload: "".bytes)

def returned() -> Frames.Method
  Frames.Method.BasicReturn(Frames.Return(code: 312, text: "NO_ROUTE", exchange: "", routing_key: "q"))
end

def outcome_of(result: Result[Content.Progress]) -> String
  case result
    ok(Content.Progress.Waiting(_)) -> "waiting"
    ok(Content.Progress.Complete(_)) -> "complete"
    error(e) -> "#{e.kind} #{e.code}"
  end
end

def test_a_frame_out_of_turn_is_an_unexpected_frame_error() -> Result[Void]
  cases = [
    Turn(label: "a body before the header", frames: [body_frame(1)]),
    Turn(label: "a second header", frames: [header_frame(5), header_frame(5)]),
    Turn(label: "a method before the header", frames: [method_frame()]),
    Turn(label: "a method in the middle of the bodies", frames: [header_frame(5), body_frame(2), method_frame()]),
    Turn(label: "a heartbeat in the middle", frames: [header_frame(5), beat_frame()]),
    Turn(label: "a body bigger than the header said", frames: [header_frame(5), body_frame(6)]),
    Turn(label: "a body that goes past it", frames: [header_frame(5), body_frame(3), body_frame(3)]),
  ]

  for item in cases
    try Test.eq(
      "#{item.label}: #{outcome_of(feed_all(returned(), item.frames))}",
      "#{item.label}: amqp.protocol some(505)",
    )
  end

  ok()
end

def test_a_header_that_lies_about_its_body_costs_nothing_until_the_bytes_come() -> Result[Void]
  huge = Content.MAX_BODY
  try Test.eq(outcome_of(feed_all(returned(), [header_frame(huge)])), "waiting")
  try Test.eq(outcome_of(feed_all(returned(), [header_frame(huge), body_frame(10)])), "waiting")
  try Test.eq(outcome_of(feed_all(returned(), [header_frame(huge + 1)])), "amqp.protocol none")
  try Test.eq(outcome_of(feed_all(returned(), [header_frame(11)], 10)), "amqp.protocol none")
  try Test.eq(outcome_of(feed_all(returned(), [header_frame(10)], 10)), "waiting")

  # It says less than the bodies bring: found at the frame that goes over. It says more: the command waits, and
  # a method that comes in its place is the error.
  try Test.eq(outcome_of(feed_all(returned(), [header_frame(4), body_frame(10)])), "amqp.protocol some(505)")
  try Test.eq(outcome_of(feed_all(returned(), [header_frame(10), body_frame(4)])), "waiting")
  Test.eq(
    outcome_of(feed_all(returned(), [header_frame(10), body_frame(4), method_frame()])),
    "amqp.protocol some(505)",
  )
end

def test_a_header_of_0_bytes_is_whole_at_once_and_an_empty_body_frame_adds_nothing() -> Result[Void]
  try Test.eq(outcome_of(feed_all(returned(), [header_frame(0)])), "complete")
  try Test.eq(
    outcome_of(feed_all(returned(), [header_frame(2), body_frame(0), body_frame(1), body_frame(0)])),
    "waiting",
  )

  try Test.eq(
    outcome_of(feed_all(returned(), [header_frame(2), body_frame(0), body_frame(1), body_frame(1)])),
    "complete",
  )

  ok()
end

# The property k of the basic class is present when bit k of the mask is set.
def pick[T](mask: Int, bit: Int, value: T) -> Optional[T]
  return some(value) if mask.shift_right(bit).bit_and(1) == 1

  none
end

# Profile 0 has the usual values, 1 the edges of a short string and of the octets (as in the peer), 2 a priority
# of 255.
def choose[T](edge: Bool, usual: T, edges: T) -> T
  return edges if edge

  usual
end

def properties_of(mask: Int, profile: Int) -> Content.Properties
  edge = profile == 1
  Content.Properties(
    content_type: pick(mask, 0, choose(edge, "text/plain", "")),
    content_encoding: pick(mask, 1, choose(edge, "gzip", "ñ€😀")),
    headers: pick(mask, 2, rich_table()),
    delivery_mode: pick(mask, 3, choose(edge, 2, 1)),
    priority: pick(mask, 4, [9, 0, 255][profile]),
    correlation_id: pick(mask, 5, choose(edge, "c-1", "x" * 255)),
    reply_to: pick(mask, 6, choose(edge, "reply.q", "é" * 127)),
    expiration: pick(mask, 7, "60000"),
    message_id: pick(mask, 8, "m-1"),
    timestamp: pick(mask, 9, 1_700_000_000),
    kind: pick(mask, 10, "t"),
    user_id: pick(mask, 11, "guest"),
    app_id: pick(mask, 12, "app"),
    cluster_id: pick(mask, 13, "cl"),
  )
end

# No property, every property, each alone, each one missing, and 30 more from a generator with a fixed seed.
def masks() -> List[Int]
  every = 16_383
  found = [0, every] + (0...14).map { |bit| 1.shift_left(bit) } + (0...14).map { |bit| every - 1.shift_left(bit) }
  seed = 12_345
  for _ in 0...30
    seed = (seed * 1_103_515_245 + 12_345) % 2_147_483_648
    found = found.push((seed / 65_536) % 16_384)
  end

  found
end

def sizes() -> List[Int] = [0, 1, 7, ROOM, 65_536, 4_294_967_296, Content.MAX_BODY, 9_223_372_036_854_775_807]

def peer_lines(arguments: List[String]) -> Result[List[String]]
  options = Process.Options(timeout_ms: PEER_MS)
  process = try Process.spawn_captured("python3", ["-I", "#{FIXTURES}/content_peer.py"] + arguments, options)
  output = try Process.output(process, PEER_MS)
  _ = Process.wait(process, PEER_MS)
  ok(output.stdout.split("\n").select { |line| line != "" })
end

# An independent writer (Python, struct: test/support/fixtures/content_peer.py) builds the header of each case from
# the mask
# and the size. The code under test writes the same bytes, and reads the peer's bytes back into the same header.
def test_the_header_is_the_same_as_the_one_an_independent_peer_writes() -> Result[Void]
  masks = masks()
  sizes = sizes()
  cases = (0...masks.size).map { |n|
    Content.Header(body_size: sizes[n % sizes.size], properties: properties_of(masks[n], n % 3))
  }

  arguments = (0...masks.size).map { |n| "#{masks[n]}:#{sizes[n % sizes.size]}:#{n % 3}" }
  lines = try peer_lines(arguments)
  try Test.eq(lines.size, cases.size)
  for n in 0...cases.size
    try Test.eq("#{arguments[n]}: #{Hex.of(Content.encode_header(cases[n]).unwrap!)}", "#{arguments[n]}: #{lines[n]}")
    try Test.eq(
      "#{arguments[n]}: #{Content.decode_header(Hex.bytes_of(lines[n]))}",
      "#{arguments[n]}: #{ok(cases[n])}",
    )
  end

  ok()
end

def test_only_the_methods_that_have_a_message_carry_content() -> Result[Void]
  unroutable = Frames.Return(code: 312, text: "NO_ROUTE", exchange: "", routing_key: "q")
  get_ok = Frames.GetOk(tag: 1, redelivered: false, exchange: "", routing_key: "q", messages: 0)
  carrying = [
    Frames.Method.BasicPublish(Frames.Publication(exchange: "", routing_key: "q", mandatory: false)),
    Frames.Method.BasicReturn(unroutable),
    Frames.Method.BasicGetOk(get_ok),
    Frames.Method.BasicDeliver(
      Frames.Deliver(consumer_tag: "c", tag: 1, redelivered: false, exchange: "", routing_key: "q"),
    ),
  ]

  others = [
    Frames.Method.BasicGetEmpty,
    Frames.Method.BasicConsumeOk("c"),
    Frames.Method.BasicCancel(Frames.Cancel(consumer_tag: "c", nowait: false)),
    Frames.Method.BasicReject(Frames.Reject(tag: 1, requeue: true)),
    Frames.Method.BasicGet(Frames.Get(queue: "q", no_ack: true)),
    Frames.Method.BasicAck(Frames.Ack(tag: 1, multiple: false)),
    Frames.Method.ConfirmSelectOk,
    Frames.Method.ChannelOpenOk,
  ]

  try Test.eq(carrying.map { |method| Content.carries?(method) }, [true, true, true, true])
  Test.eq(others.map { |method| Content.carries?(method) }, [false, false, false, false, false, false, false, false])
end

# A body frame with no bytes adds nothing, so the count of them is bounded: 16 follow a header, and a 17th is out
# of turn.
def test_a_header_followed_by_endless_empty_bodies_is_out_of_turn() -> Result[Void]
  publish = Frames.Method.BasicPublish(Frames.Publication(exchange: "", routing_key: "q", mandatory: false))
  header = Frames.Frame(
    kind: Frames.FrameKind.Header,
    channel: 1,
    payload: Content.encode_header(Content.Header(body_size: 4, properties: Content.Properties())).unwrap!,
  )

  empty = Frames.Frame(kind: Frames.FrameKind.Body, channel: 1, payload: "".bytes)
  state = try waiting_after(Content.feed(Content.begin(publish), header))
  for _ in 1..Content.MAX_EMPTY_BODIES
    state = try waiting_after(Content.feed(state, empty))
  end

  case Content.feed(state, empty)
    error(e) -> try Test.eq("#{e.kind} #{e.code}", "amqp.protocol some(505)")
    ok(_) -> return error("a body with no bytes past the limit was taken")
  end

  # The bytes that come after the empty ones still complete the message.
  last = Frames.Frame(kind: Frames.FrameKind.Body, channel: 1, payload: "abcd".bytes)
  case try Content.feed(state, last)
    Content.Progress.Complete(command) -> try Test.eq(command.content.body, "abcd".bytes)
    _ -> return error("the body did not complete the message")
  end

  ok()
end

def waiting_after(progress: Result[Content.Progress]) -> Result[Content.Pending]
  case progress
    ok(Content.Progress.Waiting(next)) -> ok(next)
    ok(_) -> error("the message was whole too soon")
    error(e) -> error(e.message, kind: e.kind)
  end
end

# The cost of the parts is not the payload: a body of 4 bytes in frames of one byte holds 4 bytes and costs 4 parts,
# and the message is whole at the 4th byte, as before.
def test_a_body_frame_costs_at_least_the_part_cost_and_the_body_is_whole_at_its_size() -> Result[Void]
  publish = Frames.Method.BasicPublish(Frames.Publication(exchange: "", routing_key: "q", mandatory: false))
  header = Frames.Frame(
    kind: Frames.FrameKind.Header,
    channel: 1,
    payload: Content.encode_header(Content.Header(body_size: 4, properties: Content.Properties())).unwrap!,
  )

  state = try waiting_after(Content.feed(Content.begin(publish), header))
  tiny = Frames.Frame(kind: Frames.FrameKind.Body, channel: 1, payload: "x".bytes)
  for _ in 1..3
    state = try waiting_after(Content.feed(state, tiny))
  end

  try Test.eq([state.have, state.cost], [3, 3 * Content.PART_COST])
  case try Content.feed(state, tiny)
    Content.Progress.Complete(command) -> try Test.eq(command.content.body, "xxxx".bytes)
    _ -> return error("the 4th byte did not complete the message")
  end

  try Test.eq(Content.part_cost("".bytes), 0)
  try Test.eq(Content.part_cost("x".bytes), Content.PART_COST)
  try Test.eq(Content.part_cost(("x" * 100).bytes), 100)
  ok()
end

# One source for the default of `max_body`: the option and the cap of the content are the same number.
def test_the_default_max_body_is_the_cap_of_the_content() -> Result[Void]
  Test.eq(Connect.Options().max_body, Content.MAX_BODY)
end

# What `publish` gives is what the broker reads, and what is read comes back as the message: a `Message` goes through
# its properties and the codec of the content header and returns equal, for a message with every field, one with none,
# a persistent one and one with an empty table of headers (which is not sent, so it is the same as none).
def test_a_message_goes_through_its_properties_and_the_codec_and_back() -> Result[Void]
  full = Messages.Message(
    body: "b".bytes,
    content_type: some("text/plain"),
    persistent: true,
    headers: {"n": Frames.Value.Int64(7), "s": Frames.Value.Text("t")},
    correlation_id: some("c"),
    reply_to: some("r"),
    message_id: some("m"),
    expiration_ms: some(60_000),
  )

  messages = [full, Messages.Message(body: "".bytes), Messages.Message(body: "x".bytes, persistent: true)]
  for message in messages
    content = Content.of_message(message).unwrap!
    header = Content.Header(body_size: content.body.size, properties: content.properties)
    again = Content.message_of(
      Content.Content(
        body: content.body,
        properties: (try Content.decode_header(try Content.encode_header(header))).properties,
      ),
    )

    try Test.eq(again, message)
  end

  try Test.eq(Content.of_message(full).unwrap!.properties.delivery_mode, some(2))
  try Test.eq(Content.of_message(Messages.Message(body: "".bytes)).unwrap!.properties, Content.Properties())
  try Test.eq(Content.of_message(Messages.Message(body: "".bytes, persistent: true)).unwrap!.properties.headers, none)
  try Test.eq(Content.of_message(full).unwrap!.properties.expiration, some("60000"))
  # A delivery mode that is not 2 is not persistent, and the properties that a message has not are dropped.
  odd = Content.Properties(delivery_mode: some(1), priority: some(5), app_id: some("a"))
  Test.eq(Content.message_of(Content.Content(body: "".bytes, properties: odd)), Messages.Message(body: "".bytes))
end

# The time to live of a message is `expiration_ms`, sent as digits: 0 and 315360000000 (ten years, the most that
# RabbitMQ 4.2.9 takes) are allowed, and a negative one or a larger one is refused at the edge. What a delivery has
# under `expiration` is milliseconds only when it is digits that fit (another client may send any text, which is none
# and not an error).
def test_the_expiration_of_a_message_is_milliseconds_as_digits() -> Result[Void]
  zero = Messages.Message(body: "".bytes, expiration_ms: some(0))
  try Test.eq(Content.of_message(zero).unwrap!.properties.expiration, some("0"))
  try Test.eq(
    Hex.outcome(Content.of_message(Messages.Message(body: "".bytes, expiration_ms: some(-1)))),
    "amqp.argument",
  )

  most = Messages.Message(body: "".bytes, expiration_ms: some(Content.MAX_EXPIRATION_MS))
  try Test.eq(Content.of_message(most).unwrap!.properties.expiration, some("315360000000"))
  over = Messages.Message(body: "".bytes, expiration_ms: some(Content.MAX_EXPIRATION_MS + 1))
  try Test.eq(Hex.outcome(Content.of_message(over)), "amqp.argument")
  for text in ["60000", "007"]
    properties = Content.Properties(expiration: some(text))
    expected = text.to_i.unwrap!
    try Test.eq(
      Content.message_of(Content.Content(body: "".bytes, properties: properties)).expiration_ms,
      some(expected),
    )
  end

  for odd in ["", "-5", "1.5", " 5", "5 ", "abc", "99999999999999999999"]
    properties = Content.Properties(expiration: some(odd))
    try Test.eq(Content.message_of(Content.Content(body: "".bytes, properties: properties)).expiration_ms, none)
  end

  ok()
end
