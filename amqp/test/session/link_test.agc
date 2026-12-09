import Broker from "../support/broker"
import Content from "../../src/protocol/content"
import Handshake from "../../src/connection/handshake"
import Hex from "../support/hex"
import Link from "../../src/session/link"
import Frames from "../../src/protocol/frames"
import Wire from "../../src/protocol/wire"

# The link runs against the broker of the tests (broker.agc). The rules of the opening are proven in
# handshake_test.agc; these tests prove the wiring: the socket, the tasks, the time and the end of the link. Two things
# cannot be proven with a broker on 127.0.0.1: a write that times out during the opening (the frames of the opening
# are under 4096 bytes, which the kernel buffers whatever the broker does), and a connect that times out when the
# broker answers nothing at all, which needs a host that drops packets.
struct Refusal
  name: String
  steps: List[Broker.Step]
  kind: String
end

struct Broken
  name: String
  steps: List[Broker.Step]
  code: Int
end

struct Cut
  name: String
  step: Broker.Step
  kind: String
  code: Optional[Int]
end

private

EVENT_MS = 5_000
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
  seen: ATS[String, Int]
end

def config(heartbeat_s: Int = 30, frame_max: Int = 131_072) -> Handshake.Config
  Handshake.Config(user: "app", password: "pw", vhost: "/v", heartbeat_s: heartbeat_s, frame_max: frame_max)
end

def start(
  steps: List[Broker.Step],
  config: Handshake.Config,
  connect_ms: Int = 2_000,
  write_ms: Int = 2_000,
  max_body: Int = Content.MAX_BODY,
) -> Run
  idle = Task.pending_count()
  listener = Broker.listen().unwrap!
  events: Channel[Link.Event] = Channel.new(64)
  seen = Link.new_seen()
  report = ->(event: Link.Event) { events.send(event, 1_000) }
  link = dial(TCP.local_port(listener), config, connect_ms, write_ms, seen, report, Link.PUBLISH_ITEMS, max_body)
  Run(idle: idle, peer: Broker.spawn(listener, steps), link: link, events: events, seen: seen)
end

def dial(
  port: Int,
  config: Handshake.Config,
  connect_ms: Int,
  write_ms: Int,
  seen: ATS[String, Int],
  report: Fn[Link.Event, Result[Void]],
  publish_items: Int = Link.PUBLISH_ITEMS,
  max_body: Int = Content.MAX_BODY,
) -> Task[Void]
  args = Link.Dial(
    host: "127.0.0.1",
    port: port,
    config: config,
    connect_timeout_ms: connect_ms,
    write_timeout_ms: write_ms,
    publish_items: publish_items,
    max_body: max_body,
    seen: seen,
    report: report,
  )

  Task.spawn(&Link.run, args)
end

def next_event(run: Run) -> Result[Link.Event] = run.events.recv(EVENT_MS)

# The first event must be `Opened`: the channel of the writer.
def opened(run: Run) -> Result[Channel[Bytes]]
  case try next_event(run)
    Link.Event.Opened(_, outbox, _) -> ok(outbox)
    Link.Event.Failed(e) -> error("the opening failed: #{e.kind} #{e.message}")
    _ -> error("the first event is not Opened")
  end
end

def command(run: Run) -> Result[Frames.Method]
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

# The link returns by itself, without a cancel.
def returned(run: Run) -> Result[Void]
  case Task.await(run.link, EVENT_MS)
    Await.Done(_) -> ok()
    Await.TimedOut -> error("the link did not return")
  end
end

# The link and the broker end, and no task is left (the harness fails a test that leaves one).
def finish(run: Run) -> Result[Broker.Played]
  Task.cancel(run.link)
  played = Task.await(run.peer)
  try settle(run.idle)
  try Test.assert(run.events.empty?, "the link told more than what the test took")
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
  blocked = Frames.Method.ConnectionBlocked("low on memory")
  body = Frames.Frame(kind: Frames.FrameKind.Body, channel: 1, payload: big_frame())
  steps = (
    Broker.opening(frame_max: BIG_FRAME_MAX) +
    [
      Broker.Step.ReadBytes(3),
      Broker.Step.ReadBytes(BIG_FRAME_BYTES),
      Broker.Step.SendMethod(blocked),
      Broker.Step.Send(Wire.encode(body, BIG_FRAME_MAX).unwrap!),
      Broker.Step.Send(Hex.bytes_of(HEARTBEAT_FRAME)),
      Broker.Step.SendMethodOn(1, Frames.Method.ChannelOpenOk),
      Broker.Step.SendMethod(Frames.Method.ConnectionUnblocked),
      Broker.Step.Eof(EVENT_MS),
    ]
  )

  run = start(steps, config(frame_max: BIG_FRAME_MAX))
  outbox = try opened(run)
  try outbox.send("abc".bytes, 1_000)
  try outbox.send(big_frame(), 1_000)

  # A heartbeat is no event. A method of channel 0 is a command, a method of another channel is a method of that
  # channel, and any other frame of a channel is left to the session.
  try Test.eq(try command(run), blocked)
  case try next_event(run)
    Link.Event.Other(frame) -> try Test.eq(frame, body)
    _ -> return error("a body of channel 1 is not Other")
  end

  case try next_event(run)
    Link.Event.ChannelMethod(channel, method) ->
      try Test.eq(channel, 1)
      try Test.eq(method, Frames.Method.ChannelOpenOk)
    _ -> return error("a method of channel 1 is not a ChannelMethod")
  end

  try Test.eq(try command(run), Frames.Method.ConnectionUnblocked)
  played = try finish(run)
  try Test.eq(played.raw, ["abc".bytes, big_frame()])
  try Test.eq(Hex.of(played.header), "414d515000000901")
  try Test.eq(played.eof, true)
  methods = Broker.methods(played)
  try Test.eq(methods.size, 3)
  tuned = Frames.Tune(channel_max: 2047, frame_max: BIG_FRAME_MAX, heartbeat: 30)
  try Test.eq(methods[1], Frames.Method.ConnectionTuneOk(tuned))
  Test.eq(methods[2], Frames.Method.ConnectionOpen("/v"))
end

def test_a_frame_that_arrives_one_byte_at_a_time_is_read_whole() -> Result[Void]
  slow = Broker.say(Frames.Method.ConnectionBlocked("slow"), true)
  run = start(Broker.opening(slow: true) + [slow, Broker.Step.Eof(EVENT_MS)], config(), connect_ms: 20_000)
  _ = try opened(run)
  try Test.eq(try command(run), Frames.Method.ConnectionBlocked("slow"))
  _ = try finish(run)
  ok()
end

# Once the tune is agreed a broker may send a heartbeat before `open-ok`: it is no method, and the opening goes on.
def test_a_heartbeat_before_open_ok_is_skipped() -> Result[Void]
  steps = Broker.opening()
  beat = Broker.Step.Send(Hex.bytes_of(HEARTBEAT_FRAME))
  run = start(steps.take(steps.size - 1) + [beat, steps.last, Broker.Step.Eof(EVENT_MS)], config())
  _ = try opened(run)
  _ = try finish(run)
  ok()
end

# The time of the last read moves while a frame arrives, so a frame that comes slowly is a sign of life.
def test_every_chunk_of_a_slow_frame_stamps_the_time_of_the_last_read() -> Result[Void]
  text = "x" * 150
  slow = Broker.say(Frames.Method.ConnectionBlocked(text), true)
  run = start(Broker.opening() + [Broker.Step.Sleep(100), slow, Broker.Step.Eof(EVENT_MS)], config())
  _ = try opened(run)
  stamps: List[Int] = []
  arrived = false
  while not arrived
    case run.events.recv(5)
      ok(_) -> arrived = true
      error(_) -> stamps = stamps.push(Link.last_read(run.seen, 0))
    end
  end

  moved = stamps.uniq.size
  try Test.assert(moved >= 5, "the time of the last read moved #{moved} times while a frame arrived")
  _ = try finish(run)
  ok()
end

def test_each_failure_of_the_opening_has_its_kind() -> Result[Void]
  start_frame = Broker.frame_of(Broker.start())
  refused = Frames.Close(code: 403, text: "ACCESS_REFUSED - Login was refused", class_id: 10, method_id: 11)
  tune = Frames.Method.ConnectionTune(Frames.Tune(channel_max: 1, frame_max: 131_072, heartbeat: 0))
  after_start_ok = [Broker.Step.SendMethod(Broker.start()), Broker.Step.Read(2_000)]
  cases = [
    Refusal(
      name: "login refused with a close",
      steps: after_start_ok + [Broker.Step.SendMethod(Frames.Method.ConnectionClose(refused))],
      kind: "amqp.auth",
    ),
    Refusal(name: "socket closed after start-ok", steps: after_start_ok + [Broker.Step.Close], kind: "amqp.auth"),
    Refusal(
      name: "tune cut in half after start-ok",
      steps: after_start_ok + [Broker.Step.Send(Broker.frame_of(tune).slice(0, 9)), Broker.Step.Close],
      kind: "amqp.closed.connection",
    ),
    Refusal(
      name: "reset after start-ok",
      steps: [Broker.Step.SendMethod(Broker.start()), Broker.Step.Sleep(300), Broker.Step.Close],
      kind: "amqp.closed.connection",
    ),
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
    Refusal(
      name: "heartbeat before the tune",
      steps: after_start_ok + [Broker.Step.Send(Hex.bytes_of(HEARTBEAT_FRAME))],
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

  # Its own header is told apart from a frame that does not parse: a header is eight bytes, and that frame is not.
  own_header = start([Broker.Step.Send(Hex.bytes_of("414d5150 00000800")), Broker.Step.Close], config())
  header_error = try failure(own_header)
  try Test.assert(header_error.message.include?("own protocol header"), "the header gave: #{header_error.message}")
  _ = try finish(own_header)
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

  no_time = start([Broker.Step.Sleep(500)], config(), connect_ms: 0)
  try Test.eq((try failure(no_time)).kind, "amqp.timeout")
  Task.cancel(no_time.peer)
  try settle(no_time.idle)

  idle = Task.pending_count()
  listener = Broker.listen().unwrap!
  port = TCP.local_port(listener)
  TCP.close_listener(listener)
  events: Channel[Link.Event] = Channel.new(4)
  link = dial(port, config(), 1_000, 1_000, Link.new_seen(), ->(event) { events.send(event, 1_000) })
  case try events.recv(EVENT_MS)
    Link.Event.Failed(e) -> try Test.eq(e.kind, "amqp.connect")
    _ -> return error("a port with no broker did not fail the opening")
  end

  Task.await(link)
  settle(idle)
end

def test_what_breaks_the_protocol_after_the_opening_ends_the_link_with_the_reply_code() -> Result[Void]
  frame = Broker.frame_of(Frames.Method.ConnectionBlocked("x"))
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
      code: some(540),
    ),
    Cut(
      name: "method that is cut",
      step: Broker.Step.Send(Hex.bytes_of("01 0000 00000004 000a000b ce")),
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

# A frame-max of 0 is "no limit" for the broker and for the config, and the link still has a ceiling.
def test_a_header_that_asks_for_gigabytes_ends_the_link_without_reading_them() -> Result[Void]
  hostile = Hex.bytes_of("01 0000 7fffffff")
  run = start(
    Broker.opening(frame_max: 0) + [Broker.Step.Send(hostile), Broker.Step.Eof(EVENT_MS)],
    config(frame_max: 0),
  )

  case try next_event(run)
    Link.Event.Opened(tune, _, _) -> try Test.eq(tune.frame_max, Handshake.MAX_AGREED_FRAME_MAX)
    _ -> return error("the first event is not Opened")
  end

  failed = try failure(run)
  try Test.eq(failed.kind, "amqp.protocol")
  try Test.eq(failed.code, some(501))
  _ = try finish(run)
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
  try returned(run)
  try Test.assert(run.events.empty?, "the end was told twice")
  try Test.assert(outbox.closed?, "the writer left its channel open")
  try Test.assert(not outbox.send(chunk, 0).ok?, "a frame went into the channel of a writer that ended")
  Task.cancel(run.peer)
  settle(run.idle)
end

# The session may not close the channel of the writer (it is slow, or it forgets): the link stops the writer by the
# time of a write, and closes the channel itself.
def test_a_writer_that_nobody_closes_is_stopped_by_the_time_of_a_write() -> Result[Void]
  run = start(
    Broker.opening() + [Broker.Step.Send(Hex.bytes_of("09 0000 00000000")), Broker.Step.Eof(EVENT_MS)],
    config(),
    write_ms: 300,
  )

  outbox = try opened(run)
  failed = try failure(run)
  try Test.eq(failed.kind, "amqp.protocol")
  try Test.assert(not outbox.closed?, "the channel was closed before the session could use it")
  began = Time.monotonic_ms()
  try returned(run)
  try Test.assert(outbox.closed?, "the link returned and left the channel open")
  try Test.assert(Time.monotonic_ms() - began < 1_500, "the link waited too long for the writer")
  _ = try finish(run)
  ok()
end

# The writer is stopped when the time of a write has passed since the end, also when it is moving: a peer that reads
# a little at a time keeps every send inside its time, and the backlog would take longer than the link waits.
def test_a_writer_that_is_still_moving_is_stopped_after_the_end() -> Result[Void]
  slow_reads = (1..24).flat_map { |_| [Broker.Step.ReadBytes(1_048_576), Broker.Step.Sleep(100)] }
  steps = Broker.opening() + [Broker.Step.Send(Hex.bytes_of("09 0000 00000000")), Broker.Step.Sleep(500)] + slow_reads
  run = start(steps, config(), write_ms: 1_000)
  outbox = try opened(run)
  piece = kilobyte()
  chunk = Bytes.concat((1..1024).map { |_| piece })
  sent = 0
  while sent < 48 and outbox.send(chunk, 100).ok?
    sent += 1
  end

  try Test.eq((try failure(run)).kind, "amqp.protocol")
  try returned(run)
  # The broker is still reading, so only the writer can be the second task left.
  deadline = Time.monotonic_ms() + 400
  while Task.pending_count() > run.idle + 1 and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  try Test.assert(Task.pending_count() <= run.idle + 1, "the writer went on after the link ended")
  try Test.assert(outbox.closed?, "the link returned and left the channel open")
  Task.cancel(run.peer)
  settle(run.idle)
end

# A session that is gone cannot close the channel, so the link does not wait for it.
def test_a_session_that_is_gone_ends_the_link_at_once() -> Result[Void]
  blocked = Frames.Method.ConnectionBlocked("x")
  steps = Broker.opening() + [Broker.Step.Sleep(500), Broker.Step.SendMethod(blocked), Broker.Step.Eof(EVENT_MS)]
  run = start(steps, config(), write_ms: 3_000)
  outbox = try opened(run)
  run.events.close
  began = Time.monotonic_ms()
  try returned(run)
  try Test.assert(Time.monotonic_ms() - began < 1_500, "the link waited for a session that is gone")
  try Test.assert(outbox.closed?, "the link returned and left the channel open")
  _ = try finish(run)
  ok()
end

# The outbox is small (one channel and no place for publishes, so 66 frames), so that a writer that stops taking
# frames shows in a send that fails.
def test_a_failed_write_does_not_lose_what_the_broker_said_before_it_closed() -> Result[Void]
  refused = Frames.Close(code: 406, text: "PRECONDITION_FAILED", class_id: 0, method_id: 0)
  blocked = Frames.Method.ConnectionBlocked("low on memory")
  steps = (
    Broker.opening() +
    [
      Broker.Step.SendMethod(blocked),
      Broker.Step.SendMethod(blocked),
      Broker.Step.SendMethod(blocked),
      Broker.Step.SendMethod(Frames.Method.ConnectionClose(refused)),
      Broker.Step.Close,
    ]
  )

  idle = Task.pending_count()
  listener = Broker.listen().unwrap!
  events: Channel[Link.Event] = Channel.new(1)
  seen = Link.new_seen()
  link = dial(
    TCP.local_port(listener),
    config().with(channel_max: 1),
    2_000,
    2_000,
    seen,
    ->(event) { events.send(event, 5_000) },
    0,
  )

  peer = Broker.spawn(listener, steps)
  run = Run(idle: idle, peer: peer, link: link, events: events, seen: seen)
  outbox = try opened(run)
  piece = kilobyte()
  chunk = Bytes.concat((1..1024).map { |_| piece })
  sent = 0
  while sent < 256 and outbox.send(chunk, 1_000).ok?
    sent += 1
  end

  try Test.assert(outbox.closed?, "the writer did not fail")
  try Test.assert(sent < 256, "the writer took every frame")
  try Test.eq(try command(run), blocked)
  try Test.eq(try command(run), blocked)
  try Test.eq(try command(run), blocked)
  case try command(run)
    Frames.Method.ConnectionClose(close) -> try Test.eq(close.code, 406)
    _ -> return error("the close of the broker did not arrive")
  end

  failed = try failure(run)
  try Test.eq(failed.kind, "amqp.closed.connection")
  _ = try finish(run)
  ok()
end

def test_a_cancelled_link_closes_its_socket_and_stops_its_tasks() -> Result[Void]
  run = start(Broker.opening() + [Broker.Step.Eof(EVENT_MS)], config())
  outbox = try opened(run)
  played = try finish(run)
  try Test.assert(outbox.closed?, "the cancelled link left the channel open")
  Test.eq(played.eof, true)
end

def frame_of(kind: Frames.FrameKind, payload: Bytes) -> Broker.Step
  Broker.Step.Send(Wire.encode(Frames.Frame(kind: kind, channel: 1, payload: payload), 131_072).unwrap!)
end

def header_of(size: Int) -> Broker.Step
  frame_of(
    Frames.FrameKind.Header,
    Content.encode_header(Content.Header(body_size: size, properties: Content.Properties())).unwrap!,
  )
end

def get_ok() -> Frames.Method
  Frames.Method.BasicGetOk(Frames.GetOk(tag: 1, redelivered: false, exchange: "x", routing_key: "k", messages: 0))
end

# The link assembles the message that follows a method, one frame at a time: a heartbeat between its frames is not part
# of it, and the method after it is an event of its own.
def test_a_message_comes_whole_when_heartbeats_come_between_its_frames() -> Result[Void]
  content = Content.Content(body: ("0123456789" * 1000).bytes, properties: Content.Properties(message_id: some("m")))
  command = Broker.command(1, get_ok(), content, 4096)
  pieces = case command
    Broker.Step.Send(bytes) -> bytes
    _ -> "".bytes
  end

  # Frames of 4096 bytes at most: the method, the header and three bodies.
  frames = split_frames(pieces)
  try Test.eq(frames.size, 5)
  beat = Broker.Step.Send(Hex.bytes_of(HEARTBEAT_FRAME))
  steps = (
    Broker.opening() +
    [
      Broker.Step.Send(frames[0]),
      beat,
      Broker.Step.Send(frames[1]),
      beat,
      Broker.Step.Send(frames[2]),
      Broker.Step.Send(frames[3]),
      beat,
      Broker.Step.Send(frames[4]),
      Broker.Step.SendMethodOn(1, Frames.Method.ChannelOpenOk),
      Broker.Step.Eof(EVENT_MS),
    ]
  )

  run = start(steps, config())
  _ = try opened(run)
  case try next_event(run)
    Link.Event.ChannelCommand(channel, whole) ->
      try Test.eq(channel, 1)
      try Test.eq(whole, Content.Command(method: get_ok(), content: content))
    _ -> return error("the message did not come as a ChannelCommand")
  end

  case try next_event(run)
    Link.Event.ChannelMethod(_, method) -> try Test.eq(method, Frames.Method.ChannelOpenOk)
    _ -> return error("the method after the message is not a ChannelMethod")
  end

  _ = try finish(run)
  ok()
end

def split_frames(bytes: Bytes) -> List[Bytes]
  frames: List[Bytes] = []
  at = 0
  while at < bytes.size
    size = Wire.rest_size(bytes.slice(at, Wire.HEAD_BYTES), Frames.MAX_FRAME_MAX).unwrap!
    frames = frames.push(bytes.slice(at, Wire.HEAD_BYTES + size))
    at += Wire.HEAD_BYTES + size
  end

  frames
end

# What breaks the order of a message ends the link with the reply code 505 (a method, a second header, a body past its
# size and endless empty bodies in the middle of one); a header over `max_body` is a syntax error (502).
def test_a_message_that_breaks_the_order_of_its_frames_ends_the_link_with_the_reply_code() -> Result[Void]
  empty = frame_of(Frames.FrameKind.Body, "".bytes)
  cases = [
    Broken(
      name: "a method in the middle",
      steps: [
        Broker.Step.SendMethodOn(1, get_ok()),
        header_of(10),
        Broker.Step.SendMethodOn(1, Frames.Method.ChannelOpenOk),
      ],
      code: 505,
    ),
    Broken(
      name: "a second header",
      steps: [Broker.Step.SendMethodOn(1, get_ok()), header_of(10), header_of(10)],
      code: 505,
    ),
    Broken(
      name: "a body past the size",
      steps: [Broker.Step.SendMethodOn(1, get_ok()), header_of(3), frame_of(Frames.FrameKind.Body, "four".bytes)],
      code: 505,
    ),
    Broken(
      name: "endless empty bodies",
      steps: [Broker.Step.SendMethodOn(1, get_ok()), header_of(10)] + (1..17).map { |_| empty },
      code: 505,
    ),
    Broken(name: "a header over max_body", steps: [Broker.Step.SendMethodOn(1, get_ok()), header_of(101)], code: 502),
  ]

  for item in cases
    run = start(Broker.opening() + item.steps + [Broker.Step.Eof(EVENT_MS)], config(), max_body: 100)
    _ = try opened(run)
    failed = try failure(run)
    try Test.eq("#{item.name}: #{failed.kind} #{failed.code}", "#{item.name}: amqp.protocol some(#{item.code})")
    _ = try finish(run)
  end

  ok()
end

def frame_at(channel: Int, kind: Frames.FrameKind, payload: Bytes) -> Broker.Step
  Broker.Step.Send(Wire.encode(Frames.Frame(kind: kind, channel: channel, payload: payload), 131_072).unwrap!)
end

def header_at(channel: Int, size: Int) -> Broker.Step
  header = Content.Header(body_size: size, properties: Content.Properties())
  frame_at(channel, Frames.FrameKind.Header, Content.encode_header(header).unwrap!)
end

def whole_message(channel: Int, size: Int) -> List[Broker.Step]
  half = size / 2
  [
    Broker.Step.SendMethodOn(channel, get_ok()),
    header_at(channel, size),
    frame_at(channel, Frames.FrameKind.Body, ("x" * half).bytes),
    frame_at(channel, Frames.FrameKind.Body, ("x" * (size - half)).bytes),
  ]
end

# A message is refused where it begins, before any byte of it is held: a `basic.publish` from the broker is not for a
# client, and a channel above the limit cannot be open. Only the method is sent: a link that waited for the header of
# the message would not end.
def test_a_message_that_the_session_would_refuse_is_refused_at_its_method() -> Result[Void]
  publish = Frames.Method.BasicPublish(Frames.Publication(exchange: "", routing_key: "q", mandatory: false))
  unroutable = Frames.Return(code: 312, text: "NO_ROUTE", exchange: "", routing_key: "q")
  cases = [
    Broken(name: "a basic.publish from the broker", steps: [Broker.Step.SendMethodOn(1, publish)], code: 503),
    Broken(
      name: "a return on a channel above the limit",
      steps: [Broker.Step.SendMethodOn(3_000, Frames.Method.BasicReturn(unroutable))],
      code: 504,
    ),
    Broken(
      name: "a get-ok on the last id that exists plus one",
      steps: [Broker.Step.SendMethodOn(2_048, get_ok())],
      code: 504,
    ),
  ]

  for item in cases
    run = start(Broker.opening() + item.steps + [Broker.Step.Eof(EVENT_MS)], config())
    _ = try opened(run)
    failed = try failure(run)
    try Test.eq("#{item.name}: #{failed.kind} #{failed.code}", "#{item.name}: amqp.protocol some(#{item.code})")
    _ = try finish(run)
  end

  ok()
end

# What the broker's messages hold at one time never passes `max_body` in all, not only each one: two channels with a
# part of 160 bytes each of a message of 200 are over a limit of 300, whichever channel gets there last. What a message
# that is whole held is given back first, so messages one after the other are not counted twice.
def test_the_partial_messages_of_two_channels_together_are_bounded_by_max_body() -> Result[Void]
  partial = [
    Broker.Step.SendMethodOn(1, get_ok()),
    header_at(1, 200),
    frame_at(1, Frames.FrameKind.Body, ("x" * 160).bytes),
  ]

  second = [
    Broker.Step.SendMethodOn(2, get_ok()),
    header_at(2, 200),
    frame_at(2, Frames.FrameKind.Body, ("y" * 160).bytes),
  ]

  steps = Broker.opening() + whole_message(1, 200) + whole_message(2, 200) + partial + second
  run = start(steps + [Broker.Step.Eof(EVENT_MS)], config(), max_body: 300)
  _ = try opened(run)
  for channel in [1, 2]
    case try next_event(run)
      Link.Event.ChannelCommand(found, command) ->
        try Test.eq(found, channel)
        try Test.eq(command.content.body.size, 200)
      _ -> return error("a message of channel #{channel} did not come whole")
    end
  end

  failed = try failure(run)
  try Test.eq("#{failed.kind} #{failed.code}", "amqp.protocol some(502)")
  _ = try finish(run)
  ok()
end

# A body frame that waits costs at least `PART_COST` bytes, whatever it carries: with a limit of 1000, a header of 1000
# bytes and frames of one byte end the link at the 16th frame (16 * 64 is over it), when 16 bytes have come and
# not 1000,
# so the memory of the frames that wait is bounded and not only their payload.
def test_body_frames_of_one_byte_end_the_link_by_their_cost_and_not_by_their_payload() -> Result[Void]
  tiny = frame_at(1, Frames.FrameKind.Body, "x".bytes)
  steps = Broker.opening() + [Broker.Step.SendMethodOn(1, get_ok()), header_at(1, 1_000)] + (1..16).map { |_| tiny }
  run = start(steps + [Broker.Step.Eof(EVENT_MS)], config(), max_body: 1_000)
  _ = try opened(run)
  failed = try failure(run)
  try Test.eq("#{failed.kind} #{failed.code}", "amqp.protocol some(502)")
  _ = try finish(run)
  ok()
end

# Messages on two channels whose frames come one by one, in turn, are put together each on its own.
def test_two_messages_whose_frames_interleave_come_whole_each_on_its_channel() -> Result[Void]
  one = Content.Content(body: ("a" * 10_000).bytes, properties: Content.Properties(message_id: some("one")))
  two = Content.Content(body: ("b" * 9_000).bytes, properties: Content.Properties(message_id: some("two")))
  first = Content.command_frames(1, get_ok(), one, 4_096).unwrap!
  other = Content.command_frames(2, get_ok(), two, 4_096).unwrap!
  try Test.eq([first.size, other.size], [5, 5])
  turns: List[Broker.Step] = []
  for index in 0...5
    turns = turns.push(Broker.Step.Send(first[index]))
    turns = turns.push(Broker.Step.Send(other[index]))
  end

  run = start(Broker.opening() + turns + [Broker.Step.Eof(EVENT_MS)], config())
  _ = try opened(run)
  for channel in [1, 2]
    expected = [one, two][channel - 1]
    case try next_event(run)
      Link.Event.ChannelCommand(found, command) ->
        try Test.eq(found, channel)
        try Test.eq(command.content, expected)
      _ -> return error("a message did not come whole")
    end
  end

  _ = try finish(run)
  ok()
end

# A message within `max_body` is never refused for its shape: the frame that completes it costs its payload only (the
# parts are joined at once and given back). A message of 5 bytes in one frame under a limit of 10 comes, and so
# does one
# of exactly 1000 bytes under a limit of 1000 whose last frame has 20 bytes (980 and 20: the cost of a 64-byte floor
# would be 1044).
def test_a_message_within_max_body_comes_whatever_the_size_of_its_frames() -> Result[Void]
  small = [Broker.Step.SendMethodOn(1, get_ok()), header_at(1, 5), frame_at(1, Frames.FrameKind.Body, "small".bytes)]
  run = start(Broker.opening() + small + [Broker.Step.Eof(EVENT_MS)], config(), max_body: 10)
  _ = try opened(run)
  case try next_event(run)
    Link.Event.ChannelCommand(_, command) -> try Test.eq(command.content.body.size, 5)
    _ -> return error("a message of 5 bytes did not come under a limit of 10")
  end

  _ = try finish(run)
  exact = [
    Broker.Step.SendMethodOn(1, get_ok()),
    header_at(1, 1_000),
    frame_at(1, Frames.FrameKind.Body, ("x" * 980).bytes),
    frame_at(1, Frames.FrameKind.Body, ("x" * 20).bytes),
  ]

  run = start(Broker.opening() + exact + [Broker.Step.Eof(EVENT_MS)], config(), max_body: 1_000)
  _ = try opened(run)
  case try next_event(run)
    Link.Event.ChannelCommand(_, command) -> try Test.eq(command.content.body.size, 1_000)
    _ -> return error("a message of exactly max_body did not come")
  end

  _ = try finish(run)
  ok()
end
