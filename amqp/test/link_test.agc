import Broker from "broker"
import Handshake from "../src/handshake"
import Hex from "hex"
import Link from "../src/link"
import Types from "../src/types"
import Wire from "../src/wire"

# The link runs against the broker of the tests (broker.agc). The rules of the opening are proven
# in handshake_test.agc;
# these tests prove the wiring: the socket, the tasks, the time and the end of the link.
struct Refusal
  name: String
  steps: List[Broker.Step]
  kind: String
end

struct Cut
  name: String
  step: Broker.Step
  kind: String
  code: Optional[Int]
end

private

EVENT_MS = 3_000
SETTLE_MS = 2_000
POLL_MS = 10
HEARTBEAT_FRAME = "08000000000000ce"
BIG_FRAME_BYTES = 2_621_440
BIG_FRAME_MAX = 4_194_304

struct Run
  idle: Int
  peer: Task[Result[Broker.Played]]
  link: Task[Void]
  events: Channel[Link.Event]
end

def config(heartbeat_s: Int = 30, frame_max: Int = 131_072) -> Handshake.Config
  Handshake.Config(user: "app", password: "pw", vhost: "/v", heartbeat_s: heartbeat_s, frame_max: frame_max)
end

def start(steps: List[Broker.Step], config: Handshake.Config, connect_ms: Int = 2_000, write_ms: Int = 2_000) -> Run
  idle = Task.pending_count()
  listener = Broker.listen().unwrap!
  events: Channel[Link.Event] = Channel.new(64)
  link = dial(TCP.local_port(listener), events, config, connect_ms, write_ms)
  Run(idle: idle, peer: Broker.spawn(listener, steps), link: link, events: events)
end

def dial(
  port: Int,
  events: Channel[Link.Event],
  config: Handshake.Config,
  connect_ms: Int,
  write_ms: Int,
) -> Task[Void]
  args = Link.Dial(
    host: "127.0.0.1",
    port: port,
    config: config,
    connect_timeout_ms: connect_ms,
    write_timeout_ms: write_ms,
    seen: Link.new_seen(),
    report: ->(event) { events.send(event, 1_000) },
  )

  Task.spawn(&Link.run, args)
end

def next_event(run: Run) -> Result[Link.Event] = run.events.recv(EVENT_MS)

# The first event must be `Opened`: the channel of the writer.
def opened(run: Run) -> Result[Channel[Bytes]]
  case try next_event(run)
    Link.Event.Opened(_, outbox) -> ok(outbox)
    Link.Event.Failed(e) -> error("the opening failed: #{e.kind} #{e.message}")
    _ -> error("the first event is not Opened")
  end
end

def command(run: Run) -> Result[Types.Method]
  case try next_event(run)
    Link.Event.Command(method) -> ok(method)
    _ -> error("an event that is not a Command")
  end
end

# The error that fails the opening or ends the link.
def failure(run: Run) -> Result[Error]
  case try next_event(run)
    Link.Event.Failed(e) -> ok(e)
    Link.Event.Ended(e) -> ok(e)
    _ -> error("an event that is not Failed or Ended")
  end
end

# The link and the broker end, and no task is left (the harness fails a test that leaves one).
def finish(run: Run) -> Result[Broker.Played]
  Task.cancel(run.link)
  played = Task.await(run.peer)
  try settle(run.idle)
  played
end

# `idle` is the count of the tasks of the test itself, before it started anything.
def settle(idle: Int) -> Result[Void]
  deadline = Time.monotonic_ms() + SETTLE_MS
  while Task.pending_count() > idle and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  Test.eq(Task.pending_count(), idle)
end

def kilobyte() -> Bytes = Bytes.from_list((0..1023).map { |n| n % 256 }).unwrap!

def big_frame() -> Bytes
  chunk = kilobyte()
  Bytes.concat((1..(BIG_FRAME_BYTES / 1024)).map { |_| chunk })
end

def test_the_link_opens_the_connection_and_moves_frames_in_both_directions() -> Result[Void]
  blocked = Types.Method.ConnectionBlocked("low on memory")
  body = Types.Frame(kind: Types.FrameKind.Body, channel: 1, payload: big_frame())
  steps = (
    Broker.opening(frame_max: BIG_FRAME_MAX) +
    [
      Broker.Step.ReadBytes(3),
      Broker.Step.ReadBytes(BIG_FRAME_BYTES),
      Broker.Step.SendMethod(blocked),
      Broker.Step.Send(Wire.encode(body, BIG_FRAME_MAX).unwrap!),
      Broker.Step.Send(Hex.bytes_of(HEARTBEAT_FRAME)),
      Broker.Step.SendMethodOn(1, Types.Method.ChannelOpenOk),
      Broker.Step.SendMethod(Types.Method.ConnectionUnblocked),
      Broker.Step.Eof(EVENT_MS),
    ]
  )

  run = start(steps, config(frame_max: BIG_FRAME_MAX))
  outbox = try opened(run)
  try outbox.send("abc".bytes, 1_000)
  try outbox.send(big_frame(), 1_000)

  # A heartbeat is no event. A method of channel 0 is a command, and a frame of another channel is left to the session.
  try Test.eq(try command(run), blocked)
  case try next_event(run)
    Link.Event.Other(frame) -> try Test.eq(frame, body)
    _ -> return error("a frame of channel 1 is not Other")
  end

  case try next_event(run)
    Link.Event.Other(frame) -> try Test.eq(frame.channel, 1)
    _ -> return error("a frame of channel 1 is not Other")
  end

  try Test.eq(try command(run), Types.Method.ConnectionUnblocked)
  played = try finish(run)
  try Test.eq(played.raw, ["abc".bytes, big_frame()])
  try Test.eq(Hex.of(played.header), "414d515000000901")
  try Test.eq(played.eof, true)
  methods = Broker.methods(played)
  try Test.eq(methods.size, 3)
  tuned = Types.Tune(channel_max: 2047, frame_max: BIG_FRAME_MAX, heartbeat: 30)
  try Test.eq(methods[1], Types.Method.ConnectionTuneOk(tuned))
  Test.eq(methods[2], Types.Method.ConnectionOpen("/v"))
end

def test_a_frame_that_arrives_one_byte_at_a_time_is_read_whole() -> Result[Void]
  slow = Broker.say(Types.Method.ConnectionBlocked("slow"), true)
  run = start(Broker.opening(slow: true) + [slow, Broker.Step.Eof(EVENT_MS)], config())
  _ = try opened(run)
  try Test.eq(try command(run), Types.Method.ConnectionBlocked("slow"))
  _ = try finish(run)
  ok()
end

def test_each_failure_of_the_opening_has_its_kind() -> Result[Void]
  start_frame = Broker.frame_of(Broker.start())
  refused = Types.Close(code: 403, text: "ACCESS_REFUSED - Login was refused", class_id: 10, method_id: 11)
  tune = Types.Method.ConnectionTune(Types.Tune(channel_max: 1, frame_max: 131_072, heartbeat: 0))
  after_start_ok = [Broker.Step.SendMethod(Broker.start()), Broker.Step.Read(2_000)]
  cases = [
    Refusal(
      name: "login refused with a close",
      steps: after_start_ok + [Broker.Step.SendMethod(Types.Method.ConnectionClose(refused))],
      kind: "amqp.auth",
    ),
    Refusal(name: "socket closed after start-ok", steps: after_start_ok + [Broker.Step.Close], kind: "amqp.auth"),
    Refusal(
      name: "socket closed after open",
      steps: (
        after_start_ok +
        [Broker.Step.SendMethod(tune), Broker.Step.Read(2_000), Broker.Step.Read(2_000), Broker.Step.Close]
      ),
      kind: "amqp.closed.connection",
    ),
    Refusal(
      name: "start cut in half",
      steps: [Broker.Step.Send(start_frame.slice(0, start_frame.size / 2)), Broker.Step.Close],
      kind: "amqp.closed.connection",
    ),
    Refusal(
      name: "http text",
      steps: [Broker.Step.Send("HTTP/1.1 400 Bad Request\r\n\r\n".bytes)],
      kind: "amqp.protocol",
    ),
    Refusal(
      name: "its own protocol header",
      steps: [Broker.Step.Send(Hex.bytes_of("414d5150 00000800")), Broker.Step.Close],
      kind: "amqp.protocol",
    ),
    Refusal(
      name: "bad frame-end",
      steps: [Broker.Step.Send(start_frame.slice(0, start_frame.size - 1) + Hex.bytes_of("cf"))],
      kind: "amqp.protocol",
    ),
    Refusal(
      name: "frame over the limit",
      steps: [Broker.Step.Send(Hex.bytes_of("01 0000 00030d40"))],
      kind: "amqp.protocol",
    ),
    Refusal(name: "tune before start", steps: [Broker.Step.SendMethod(tune)], kind: "amqp.protocol"),
    Refusal(
      name: "frame of another channel",
      steps: [Broker.Step.SendMethodOn(3, Broker.start())],
      kind: "amqp.protocol",
    ),
  ]

  for item in cases
    run = start(item.steps, config())
    kind = (try failure(run)).kind
    try Test.assert(kind == item.kind, "#{item.name} gave #{kind}, not #{item.kind}")
    _ = try finish(run)
  end

  ok()
end

def test_the_opening_ends_by_its_time_and_a_port_with_no_broker_is_refused() -> Result[Void]
  silent = start([Broker.Step.Sleep(1_500)], config(), connect_ms: 300)
  began = Time.monotonic_ms()
  try Test.eq((try failure(silent)).kind, "amqp.timeout")
  try Test.assert(Time.monotonic_ms() - began < 1_000, "the opening gave up late")
  _ = try finish(silent)

  stalled_steps = [Broker.Step.SendMethod(Broker.start()), Broker.Step.Read(2_000), Broker.Step.Sleep(1_500)]
  stalled = start(stalled_steps, config(), connect_ms: 400)
  try Test.eq((try failure(stalled)).kind, "amqp.timeout")
  _ = try finish(stalled)

  idle = Task.pending_count()
  listener = Broker.listen().unwrap!
  port = TCP.local_port(listener)
  TCP.close_listener(listener)
  events: Channel[Link.Event] = Channel.new(4)
  link = dial(port, events, config(), 1_000, 1_000)
  case try events.recv(EVENT_MS)
    Link.Event.Failed(e) -> try Test.eq(e.kind, "amqp.connect")
    _ -> return error("a port with no broker did not fail the opening")
  end

  Task.await(link)
  settle(idle)
end

def test_what_breaks_the_protocol_after_the_opening_ends_the_link_with_the_reply_code() -> Result[Void]
  frame = Broker.frame_of(Types.Method.ConnectionBlocked("x"))
  cases = [
    Cut(
      name: "bad frame-end",
      step: Broker.Step.Send(frame.slice(0, frame.size - 1) + Hex.bytes_of("cf")),
      kind: "amqp.protocol",
      code: some(501),
    ),
    Cut(
      name: "frame over the frame-max",
      step: Broker.Step.Send(Hex.bytes_of("01 0000 00001388")),
      kind: "amqp.protocol",
      code: some(501),
    ),
    Cut(
      name: "unknown frame type",
      step: Broker.Step.Send(Hex.bytes_of("09 0000 00000000")),
      kind: "amqp.protocol",
      code: some(501),
    ),
    Cut(
      name: "heartbeat on a channel",
      step: Broker.Step.Send(Hex.bytes_of("08 0001 00000000 ce")),
      kind: "amqp.protocol",
      code: some(501),
    ),
    Cut(
      name: "method that does not exist",
      step: Broker.Step.Send(Hex.bytes_of("01 0000 00000004 00630001 ce")),
      kind: "amqp.protocol",
      code: some(502),
    ),
    Cut(
      name: "close in the middle of a frame",
      step: Broker.Step.Send(frame.slice(0, 5)),
      kind: "amqp.closed.connection",
      code: none,
    ),
    Cut(name: "close between frames", step: Broker.Step.Sleep(0), kind: "amqp.closed.connection", code: none),
  ]

  for item in cases
    run = start(Broker.opening() + [item.step, Broker.Step.Close], config(frame_max: 4_096))
    _ = try opened(run)
    failed = try failure(run)
    try Test.assert(failed.kind == item.kind, "#{item.name} gave #{failed.kind}, not #{item.kind}")
    try Test.assert(failed.code == item.code, "#{item.name} gave the code #{failed.code}, not #{item.code}")
    _ = try finish(run)
  end

  ok()
end

def test_a_peer_that_does_not_read_ends_the_link_by_the_time_of_a_write() -> Result[Void]
  run = start(Broker.opening() + [Broker.Step.Sleep(10_000)], config(), write_ms: 300)
  outbox = try opened(run)
  piece = kilobyte()
  chunk = Bytes.concat((1..1024).map { |_| piece })
  sent = 0
  while sent < 48 and outbox.send(chunk, 100).ok?
    sent += 1
  end

  failed = try failure(run)
  try Test.eq(failed.kind, "amqp.closed.connection")
  # The socket that a timeout closes may end the read before the writer has told of its own end.
  deadline = Time.monotonic_ms() + SETTLE_MS
  while not outbox.closed? and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  try Test.assert(outbox.closed?, "the writer left its channel open")
  try Test.assert(not outbox.send(chunk, 0).ok?, "a frame went into the channel of a writer that ended")
  Task.cancel(run.peer)
  Task.cancel(run.link)
  settle(run.idle)
end

def test_a_cancelled_link_closes_its_socket_and_stops_its_tasks() -> Result[Void]
  run = start(Broker.opening() + [Broker.Step.Eof(EVENT_MS)], config())
  _ = try opened(run)
  played = try finish(run)
  Test.eq(played.eof, true)
end
