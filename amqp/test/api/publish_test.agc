import Amqp from "../../src/amqp"
import Broker from "../support/broker"
import Connect from "../support/connect"
import Content from "../../src/protocol/content"
import Handshake from "../../src/connection/handshake"
import Messages from "../../src/message"
import Methods from "../../src/protocol/methods"
import Client from "../../src/session/client"
import Frames from "../../src/protocol/frames"
import Wire from "../../src/protocol/wire"

# `publish` and `get` of the session against the broker of the tests (broker.agc). The bytes of the content are proven
# in content_test.agc and the rules of the channels in channels_test.agc; these tests prove the wiring: the frames that
# go out together, the room of the writer, the message that comes whole, and that no task is left.
private

CLOSE_MS = 2_000
READ_MS = 2_000
SMALL_FRAME = 4_096
THREE_MIB = 3_145_728
SMALL_BURST = 480
BIG_MESSAGES = 24

def outcome[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> "#{e.kind} #{e.code}"
  end
end

# A pattern of 36 bytes, which no frame size is a multiple of, so a frame that is out of place or repeated changes it.
def body_of(size: Int) -> Bytes
  block = "0123456789abcdefghijklmnopqrstuvwxyz"
  (block * (size / 36 + 1)).bytes.slice(0, size)
end

def reads(count: Int) -> List[Broker.Step] = (1..count).map { |_| Broker.Step.Read(READ_MS) }

def frames_of(size: Int, frame_max: Int) -> Int
  return 2 if size == 0

  2 + (size + frame_max - 9) / (frame_max - 8)
end

def publication(key: String = "k1") -> Frames.Publication
  Frames.Publication(exchange: "x", routing_key: key, mandatory: false)
end

def message(size: Int, id: String = "m") -> Content.Content
  properties = Content.Properties(
    content_type: some("text/plain"),
    headers: some({"k": Frames.Value.Text("v"), "n": Frames.Value.Int64(7)}),
    message_id: some(id),
  )

  Content.Content(body: body_of(size), properties: properties)
end

# The commands that the broker read, each reassembled from its frames: a frame of another command between the frames
# of one would be a method out of turn, which the assembly refuses.
def published(played: Broker.Played) -> Result[List[Content.Command]]
  found: List[Content.Command] = []
  waiting: Optional[Content.Pending] = none
  for got in played.got
    case waiting
      some(pending) ->
        case try Content.feed(pending, got.frame)
          Content.Progress.Waiting(next) -> waiting = some(next)
          Content.Progress.Complete(command) ->
            found = found.push(command)
            waiting = none
        end

      none ->
        if got.frame.kind == Frames.FrameKind.Method and got.frame.channel != 0
          method = Methods.decode(got.frame.payload).unwrap!
          case method
            Frames.Method.BasicPublish(_) -> waiting = some(Content.begin(method))
            _ -> nil
          end
        end
    end
  end

  try Test.assert(waiting.none?, "the broker read a command that is not whole")
  ok(found)
end

def connect(setup: Broker.Setup, options: Amqp.Options = Amqp.Options()) -> Result[Amqp.Connection]
  Amqp.connect(setup.url, options)
end

# Messages of 0 bytes, of 1, of what fills a frame, of one byte more and of three frames: each goes out as the method,
# the header and the bodies, in order, and reads back as what was given.
def test_a_publish_goes_out_as_one_command_in_frames_of_every_size() -> Result[Void]
  sizes = [0, 1, SMALL_FRAME - 8, SMALL_FRAME - 7, 10_000]
  frames = sizes.map { |size| frames_of(size, SMALL_FRAME) }.sum
  try Test.eq(frames, 2 + 3 + 3 + 4 + 5)
  steps = (
    Broker.opening(frame_max: SMALL_FRAME) +
    [Broker.Step.Answer(1)] +
    reads(frames) +
    [Broker.Step.AnswerClose(CLOSE_MS)]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup, Amqp.Options(frame_max: SMALL_FRAME))
  chan = try Amqp.open(connection)
  for size in sizes
    try Client.publish(chan, publication(), message(size, "m#{size}"))
  end

  try Amqp.close(connection)
  played = try Broker.finish(setup)
  commands = try published(played)
  try Test.eq(commands.size, sizes.size)
  for index in 0...sizes.size
    expected = Content.Command(
      method: Frames.Method.BasicPublish(publication()),
      content: message(sizes[index], "m#{sizes[index]}"),
    )

    try Test.eq(commands[index], expected)
  end

  ok()
end

# Four messages of 3 MiB are more than the room of the writer (8 MiB): each one goes once the bytes before it are
# written, and they read back whole.
def test_messages_of_three_mebibytes_go_out_in_frames_that_read_back_whole() -> Result[Void]
  count = 4
  frames = count * frames_of(THREE_MIB, 131_072)
  try Test.eq(frames, 108)
  setup = Broker.begin(
    Broker.opening() + [Broker.Step.Answer(1)] + reads(frames) + [Broker.Step.AnswerClose(CLOSE_MS)],
  )

  connection = try connect(setup)
  chan = try Amqp.open(connection)
  for _ in 1..count
    try Client.publish(chan, publication(), message(THREE_MIB))
  end

  try Amqp.close(connection)
  played = try Broker.finish(setup)
  commands = try published(played)
  try Test.eq(commands.size, count)
  for command in commands
    try Test.eq(command.content.body == body_of(THREE_MIB), true)
  end

  ok()
end

# What cannot be written fails with nothing sent, and a channel that is closed is refused.
def test_a_message_that_cannot_be_written_or_a_channel_that_is_closed_fails_before_anything_is_sent() -> Result[Void]
  setup = Broker.begin(
    Broker.opening(frame_max: SMALL_FRAME) + [Broker.Step.Answer(2), Broker.Step.AnswerClose(CLOSE_MS)],
  )

  connection = try connect(setup, Amqp.Options(frame_max: SMALL_FRAME))
  chan = try Amqp.open(connection)
  wide = Content.Content(
    body: "x".bytes,
    properties: Content.Properties(headers: some({"k": Frames.Value.Text("x" * 5_000)})),
  )

  try Test.eq(outcome(Client.publish(chan, publication(), wide)), "amqp.too_large none")
  try Test.eq(outcome(Client.publish(chan, publication("k" * 300), message(1))), "amqp.argument none")
  try Amqp.close_channel(chan)
  try Test.eq(outcome(Client.publish(chan, publication(), message(1))), "amqp.closed.channel none")
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  try Test.eq(Broker.sent(played).drop(3), ["1 ChannelOpen", "1 ChannelClose", "0 ConnectionClose"])
  Test.eq(try published(played), [])
end

# A publish has no answer, so it does not wait behind a call that is in flight: its frames go out at once, and the call
# gets its answer later.
def test_a_publish_does_not_wait_behind_a_call_in_flight() -> Result[Void]
  state = Frames.QueueState(name: "q", messages: 0, consumers: 0)
  steps = (
    Broker.opening() +
    [Broker.Step.Answer(1)] +
    reads(4) +
    [Broker.Step.SendMethodOn(1, Frames.Method.QueueDeclareOk(state)), Broker.Step.AnswerClose(CLOSE_MS)]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  declare = Task.spawn do Amqp.declare_queue(chan, "q") end
  Task.sleep(100)
  try Client.publish(chan, publication(), message(5))
  case Task.await(declare, 3_000)
    Await.Done(result) -> try Test.eq(result, ok(state))
    Await.TimedOut -> return error("the declare did not end")
  end

  try Amqp.close(connection)
  played = try Broker.finish(setup)
  try Test.eq(Broker.sent(played).drop(3), ["1 ChannelOpen", "1 QueueDeclare", "1 BasicPublish", "0 ConnectionClose"])
  Test.eq((try published(played)).size, 1)
end

# Tasks that publish on their own channels at once: the frames of a command are never split by another one (the
# assembly of the broker's side would refuse a method in the middle), and every message arrives.
def test_publishers_on_many_channels_do_not_mix_their_frames() -> Result[Void]
  tasks = 3
  each = 5
  frames = tasks * each * frames_of(10_000, SMALL_FRAME)
  steps = (
    Broker.opening(frame_max: SMALL_FRAME) +
    [Broker.Step.Answer(tasks)] +
    reads(frames) +
    [Broker.Step.AnswerClose(CLOSE_MS)]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup, Amqp.Options(frame_max: SMALL_FRAME))
  channels = (1..tasks).map { |_| Amqp.open(connection).unwrap! }
  workers: List[Task[Result[Void]]] = []
  for t in 1..tasks
    chan = channels[t - 1]
    workers = workers.push(Task.spawn do publish_many(chan, t, each) end)
  end

  for worker in workers
    case Task.await(worker, 10_000)
      Await.Done(result) -> try result
      Await.TimedOut -> return error("a publisher did not end")
    end
  end

  try Amqp.close(connection)
  played = try Broker.finish(setup)
  commands = try published(played)
  try Test.eq(commands.size, tasks * each)
  ids = commands.map { |command| command.content.properties.message_id.unwrap_or("") }.sort()
  expected = (1..tasks).flat_map { |t| (1..each).map { |n| "t#{t}-#{n}" } }.sort()
  try Test.eq(ids, expected)
  try Test.eq(commands.select { |command| command.content.body.size == 10_000 }.size, tasks * each)
  ok()
end

def publish_many(chan: Amqp.Chan, name: Int, count: Int) -> Result[Void]
  for n in 1..count
    try Client.publish(chan, publication(), message(10_000, "t#{name}-#{n}"))
  end

  ok()
end

# The writer holds a bounded number of bytes that it has not written: a broker that reads nothing makes the publishes
# wait for room, and a publish that finds none in its time is `amqp.timeout`, not memory without end.
def test_a_publish_waits_for_room_in_the_writer_and_gives_up_in_its_time() -> Result[Void]
  steps = Broker.opening() + [Broker.Step.Answer(1), Broker.Step.Sleep(2_500), Broker.Step.Close]
  setup = Broker.begin(steps)
  connection = try connect(setup, Amqp.Options(rpc_timeout_ms: 400, write_timeout_ms: 10_000))
  chan = try Amqp.open(connection)
  accepted = 0
  last = "ok"
  while last == "ok" and accepted < 40
    last = outcome(Client.publish(chan, publication(), message(THREE_MIB)))
    if last == "ok"
      accepted += 1
    end
  end

  try Test.eq(last, "amqp.timeout none")
  try Test.assert(accepted >= 1 and accepted < 40, "#{accepted} messages of 3 MiB were accepted")
  _ = Amqp.close(connection, 200)
  _ = try Broker.finish(setup)
  ok()
end

# The call again until the room is there: a publish that timed out queued nothing, so asking again cannot send twice.
def publish_patiently(chan: Amqp.Chan, count: Int) -> Result[Void]
  for n in 1..count
    tries = 0
    done = false
    while not done
      case Client.publish(
        chan,
        publication(),
        Content.Content(body: "small".bytes, properties: Content.Properties(message_id: some("s#{n}"))),
      )
        ok(_) -> done = true
        error(e) if e.kind == "amqp.timeout" ->
          tries += 1
          return error("message #{n} did not go in #{tries} tries") if tries > 40
        error(e) -> return error("message #{n}: #{e.kind}")
      end
    end
  end

  ok()
end

# The outbox of the writer holds a number of items besides the bytes: a producer of small messages used to fill it
# before the room in bytes, and a full outbox ends the connection. The broker reads nothing at first, so the writer is
# stuck on 24 MiB of messages; 480 small ones then wait for room, and none ends the connection. The outbox has 468
# places (68 for the session and one channel, and the 400 of `room_items`, more than the 256 that a connection has by
# default), so a publish that was let in past the room would find it full, and an outbox that did not follow
# `room_items` would be full before the room. The broker reads every message once, in order.
def test_a_burst_of_small_publishes_waits_for_the_writer_and_never_ends_the_connection() -> Result[Void]
  setup = Broker.begin(
    Broker.opening() + [Broker.Step.Answer(1), Broker.Step.Sleep(2_500), Broker.Step.AnswerClose(15_000)],
  )

  connection = try Connect.with_room(setup, 400, channel_max: 1, rpc_timeout_ms: 400)
  chan = try Amqp.open(connection)
  # More than a socket takes (some megabytes), so the writer is stuck on them.
  for n in 0...BIG_MESSAGES
    try Client.publish(chan, publication(), message(1_048_576, "big#{n}"))
  end

  worker = Task.spawn do publish_patiently(chan, SMALL_BURST) end
  case Task.await(worker, 20_000)
    Await.Done(result) -> try result
    Await.TimedOut -> return error("the small publishes did not end")
  end

  try Amqp.close(connection)
  played = try Broker.finish(setup)
  ids = (try published(played)).map { |command| command.content.properties.message_id.unwrap_or("") }
  expected = (0...BIG_MESSAGES).map { |n| "big#{n}" } + (1..SMALL_BURST).map { |n| "s#{n}" }
  Test.eq(ids, expected)
end

# Callers that give up leave their request in the inbox of the session, which handles it later: nothing is written for
# them. 600 tasks publish at once with a time of 3 ms, so the inbox holds more than the session takes in that time;
# what the broker reads is exactly the messages that were told queued.
def test_a_publish_that_times_out_is_never_written() -> Result[Void]
  setup = Broker.begin(Broker.opening() + [Broker.Step.Answer(1), Broker.Step.AnswerClose(20_000)])
  connection = try Connect.with_room(setup, 1_024)
  chan = try Amqp.open(connection)
  tasks = (1..600).map { |n| Task.spawn do publish_once(chan, n) end }
  told: List[Int] = []
  timeouts = 0
  for task in tasks
    case Task.await(task, 20_000)
      Await.Done(0) -> timeouts += 1
      Await.Done(n) -> told = told.push(n)
      Await.TimedOut -> return error("a publisher did not end")
    end
  end

  try Amqp.close(connection)
  played = try Broker.finish(setup)
  ids = (try published(played)).map { |command| command.content.properties.message_id.unwrap_or("") }.sort()
  try Test.eq(ids, told.map { |n| "p#{n}" }.sort())
  try Test.assert(told.size + timeouts == 600, "a publisher ended with another error")
  ok()
end

# The number of the message if it was queued, 0 when it timed out, and -1 for any other error.
def publish_once(chan: Amqp.Chan, n: Int) -> Int
  case Client.publish(chan, publication(), message(10, "p#{n}"), some(3))
    ok(_) -> n
    error(e) if e.kind == "amqp.timeout" -> 0
    error(_) -> -1
  end
end

# The room of the writer is checked before a socket is opened: it is the size of the outbox, so it cannot be 0.
def test_a_room_under_one_is_an_argument() -> Result[Void]
  config = Handshake.Config()
  for bad in [0, -1]
    bytes = Client.Start(
      host: "127.0.0.1",
      port: 1,
      config: config,
      connect_timeout_ms: 100,
      write_timeout_ms: 100,
      rpc_timeout_ms: 100,
      room_bytes: bad,
    )

    items = bytes.with(room_bytes: 1, room_items: bad)
    try Test.eq(outcome(Client.open(bytes)), "amqp.argument none")
    try Test.eq(outcome(Client.open(items)), "amqp.argument none")
  end

  ok()
end

def properties_of_get() -> Content.Properties
  Content.Properties(
    message_id: some("g1"),
    headers: some({"k": Frames.Value.Text("v"), "x-amqp-publish-number": Frames.Value.Int64(3)}),
  )
end

def get_ok() -> Frames.Method
  Frames.Method.BasicGetOk(Frames.GetOk(tag: 5, redelivered: true, exchange: "x", routing_key: "k1", messages: 2))
end

# `get` gives the message with what the broker said of it, and none for an empty queue; the header of `publish` is not
# part of what the application gets, and the other headers are. The call behind it goes on.
def test_a_get_gives_the_message_without_the_header_of_publish_and_none_for_an_empty_queue() -> Result[Void]
  content = Content.Content(body: body_of(9_000), properties: properties_of_get())
  steps = (
    Broker.opening() +
    [
      Broker.Step.Answer(1),
      Broker.Step.Read(READ_MS),
      Broker.command(1, get_ok(), content),
      Broker.Step.Read(READ_MS),
      Broker.Step.SendMethodOn(1, Frames.Method.BasicGetEmpty),
      Broker.Step.AnswerClose(CLOSE_MS),
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  got = (try Client.get(chan, "q", false)).unwrap!
  expected = Messages.Message(body: body_of(9_000), message_id: some("g1"), headers: {"k": Frames.Value.Text("v")})
  try Test.eq(got.message, expected)
  try Test.eq([got.consumer_tag, got.exchange, got.routing_key], ["", "x", "k1"])
  try Test.eq(got.delivery_tag, 5)
  try Test.eq(got.redelivered, true)
  try Test.eq(try Client.get(chan, "q", true), none)
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  asked = Broker.methods(played).filter { |method| method.name == "BasicGet" }
  try Test.eq(
    asked,
    [
      Frames.Method.BasicGet(Frames.Get(queue: "q", no_ack: false)),
      Frames.Method.BasicGet(Frames.Get(queue: "q", no_ack: true)),
    ],
  )

  ok()
end

# The header of `publish` and nothing else in the table is no table, as a message published with no headers.
def test_a_get_of_a_message_with_only_the_header_of_publish_has_no_headers() -> Result[Void]
  properties = Content.Properties(headers: some({"x-amqp-publish-number": Frames.Value.Int64(1)}))
  content = Content.Content(body: "hi".bytes, properties: properties)
  steps = (
    Broker.opening() +
    [
      Broker.Step.Answer(1),
      Broker.Step.Read(READ_MS),
      Broker.command(1, get_ok(), content),
      Broker.Step.AnswerClose(CLOSE_MS),
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  got = (try Client.get(chan, "q")).unwrap!
  try Test.eq(got.message.headers, {})
  try Amqp.close(connection)
  _ = try Broker.finish(setup)
  ok()
end

# `max_body` of the options reaches the link: a message over it ends the connection, and the call that waits gets the
# error of its end. The option is checked before the socket is opened.
def test_a_message_over_max_body_ends_the_connection_and_the_option_is_checked() -> Result[Void]
  content = Content.Content(body: body_of(101), properties: Content.Properties())
  steps = (
    Broker.opening() +
    [
      Broker.Step.Answer(1),
      Broker.Step.Read(READ_MS),
      Broker.command(1, get_ok(), content),
      Broker.Step.Read(READ_MS),
      Broker.Step.Eof(1_000),
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup, Amqp.Options(max_body: 100))
  chan = try Amqp.open(connection)
  try Test.eq(outcome(Client.get(chan, "q")), "amqp.closed.connection none")
  case try connection.notices.recv(READ_MS)
    Amqp.Notice.Closed(e) -> try Test.eq("#{e.kind} #{e.code}", "amqp.protocol some(502)")
    _ -> return error("the first notice is not Closed")
  end

  try Test.eq(outcome(Client.publish(chan, publication(), message(1))), "amqp.closed.connection none")
  _ = try Broker.finish(setup)
  for bad in [0, -1, Content.MAX_BODY + 1]
    try Test.eq(outcome(Amqp.connect("amqp://127.0.0.1:1", Amqp.Options(max_body: bad))), "amqp.argument none")
  end

  ok()
end

# The same limit holds for a delivery: the link puts it together as it does a `get-ok`, so one over `max_body` ends the
# connection with 502 before its bytes are held, whether a consumer exists or not.
def test_a_delivery_over_max_body_ends_the_connection() -> Result[Void]
  deliver = Frames.Method.BasicDeliver(
    Frames.Deliver(consumer_tag: "c", tag: 1, redelivered: false, exchange: "x", routing_key: "k"),
  )

  content = Content.Content(body: body_of(101), properties: Content.Properties())
  steps = Broker.opening() + [Broker.Step.Answer(1), Broker.command(1, deliver, content), Broker.Step.Eof(1_000)]
  setup = Broker.begin(steps)
  connection = try connect(setup, Amqp.Options(max_body: 100))
  _ = try Amqp.open(connection)
  case try connection.notices.recv(READ_MS)
    Amqp.Notice.Closed(e) -> try Test.eq("#{e.kind} #{e.code}", "amqp.protocol some(502)")
    _ -> return error("the first notice is not Closed")
  end

  _ = try Broker.finish(setup)
  ok()
end

def raw_frame(kind: Frames.FrameKind, channel: Int, payload: Bytes) -> Broker.Step
  Broker.Step.Send(Wire.encode(Frames.Frame(kind: kind, channel: channel, payload: payload), 131_072).unwrap!)
end

def header_step(size: Int) -> Broker.Step
  header = Content.Header(body_size: size, properties: Content.Properties())
  raw_frame(Frames.FrameKind.Header, 1, Content.encode_header(header).unwrap!)
end

# A heartbeat on channel 0 may come anywhere between the frames of a message, also between its header and its body: it
# is no part of the content, so the message is whole.
def test_a_heartbeat_between_the_header_and_the_body_does_not_break_the_message() -> Result[Void]
  beat = raw_frame(Frames.FrameKind.Heartbeat, 0, "".bytes)
  body = raw_frame(Frames.FrameKind.Body, 1, "hello".bytes)
  steps = (
    Broker.opening() +
    [
      Broker.Step.Answer(1),
      Broker.Step.Read(READ_MS),
      Broker.Step.SendMethodOn(1, get_ok()),
      beat,
      header_step(5),
      beat,
      body,
      Broker.Step.AnswerClose(CLOSE_MS),
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  got = (try Client.get(chan, "q")).unwrap!
  try Test.eq(got.message.body, "hello".bytes)
  try Test.eq(got.delivery_tag, 5)
  try Amqp.close(connection)
  _ = try Broker.finish(setup)
  ok()
end

# A header that promises bytes and is followed by bodies with none, for ever: the 17th ends the connection with the
# reply code 505, which the broker is told, and the call that waits gets the error of the end.
def test_a_header_followed_by_endless_empty_bodies_ends_the_connection() -> Result[Void]
  empty = raw_frame(Frames.FrameKind.Body, 1, "".bytes)
  steps = (
    Broker.opening() +
    [Broker.Step.Answer(1), Broker.Step.Read(READ_MS), Broker.Step.SendMethodOn(1, get_ok()), header_step(10)] +
    (1..17).map { |_| empty } +
    [Broker.Step.Read(READ_MS), Broker.Step.Eof(1_000)]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  try Test.eq(outcome(Client.get(chan, "q")), "amqp.closed.connection none")
  case try connection.notices.recv(READ_MS)
    Amqp.Notice.Closed(e) -> try Test.eq("#{e.kind} #{e.code}", "amqp.protocol some(505)")
    _ -> return error("the first notice is not Closed")
  end

  played = try Broker.finish(setup)
  case Broker.methods(played).last
    Frames.Method.ConnectionClose(close) -> try Test.eq(close.code, 505)
    _ -> return error("the broker was not told with connection.close")
  end

  ok()
end

# A `get` whose caller gave up stays in flight, so the `get-ok` that comes late is the answer to it, not to the next
# call: that one waits behind it and gets its own message. The late message goes to nobody, and goes back to its queue
# with `basic.reject` and `requeue` (the get waits for an ack by default), before the next get is written.
def test_a_get_that_timed_out_does_not_hand_its_message_to_the_next_get_and_puts_it_back() -> Result[Void]
  late = Content.Content(body: "late".bytes, properties: Content.Properties(message_id: some("a")))
  next = Content.Content(body: "next".bytes, properties: Content.Properties(message_id: some("b")))
  steps = (
    Broker.opening() +
    [
      Broker.Step.Answer(1),
      Broker.Step.Read(READ_MS),
      Broker.Step.Sleep(600),
      Broker.command(1, get_ok(), late),
      Broker.Step.Read(READ_MS),
      Broker.Step.Read(READ_MS),
      Broker.command(1, get_ok(), next),
      Broker.Step.AnswerClose(CLOSE_MS),
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup, Amqp.Options(rpc_timeout_ms: 400))
  chan = try Amqp.open(connection)
  try Test.eq(outcome(Client.get(chan, "q")), "amqp.timeout none")
  got = (try Client.get(chan, "q")).unwrap!
  try Test.eq(got.message.body, "next".bytes)
  try Test.eq(got.message.message_id, some("b"))
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  try Test.eq(
    Broker.sent(played).drop(3),
    ["1 ChannelOpen", "1 BasicGet", "1 BasicReject", "1 BasicGet", "0 ConnectionClose"],
  )

  rejects = Broker.methods(played).select { |method|
    method == Frames.Method.BasicReject(Frames.Reject(tag: 5, requeue: true))
  }

  try Test.eq(rejects.size, 1)
  ok()
end

# The same with `no_ack`: the broker took the late message as delivered, so it cannot be put back, and nothing is
# written for it.
def test_a_get_with_no_ack_that_timed_out_loses_its_late_message() -> Result[Void]
  late = Content.Content(body: "late".bytes, properties: Content.Properties())
  steps = (
    Broker.opening() +
    [
      Broker.Step.Answer(1),
      Broker.Step.Read(READ_MS),
      Broker.Step.Sleep(600),
      Broker.command(1, get_ok(), late),
      Broker.Step.AnswerClose(CLOSE_MS),
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup, Amqp.Options(rpc_timeout_ms: 400))
  chan = try Amqp.open(connection)
  try Test.eq(outcome(Client.get(chan, "q", true)), "amqp.timeout none")
  Task.sleep(500)
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  try Test.eq(Broker.sent(played).drop(3), ["1 ChannelOpen", "1 BasicGet", "0 ConnectionClose"])
  ok()
end

# A get delivery is settled once, on its own channel of its own connection, as a consumer's is: a second ack is
# `amqp.argument`, and so is the ack on another connection that has the same channel and tag. Nothing is written for
# them.
def test_a_get_delivery_is_acked_once_and_only_on_its_own_connection() -> Result[Void]
  content = Content.Content(body: "one".bytes, properties: Content.Properties())
  script = Broker.opening() + [Broker.Step.Answer(1), Broker.Step.Read(READ_MS), Broker.command(1, get_ok(), content)]
  setup_a = Broker.begin(script + [Broker.Step.AnswerClose(CLOSE_MS)])
  connection_a = try connect(setup_a)
  chan_a = try Amqp.open(connection_a)
  from_a = (try Client.get(chan_a, "q")).unwrap!
  setup_b = Broker.begin(script + [Broker.Step.Read(READ_MS), Broker.Step.AnswerClose(CLOSE_MS)])
  connection_b = try connect(setup_b)
  chan_b = try Amqp.open(connection_b)
  from_b = (try Client.get(chan_b, "q")).unwrap!
  try Test.eq(outcome(Client.ack(chan_b, from_a)), "amqp.argument none")
  try Client.ack(chan_b, from_b)
  try Test.eq(outcome(Client.ack(chan_b, from_b)), "amqp.argument none")
  try Amqp.close(connection_b)
  one = Frames.Method.BasicAck(Frames.Ack(tag: 5, multiple: false))
  acks_b = Broker.methods(try Broker.finish(setup_b)).select { |method| method == one }
  try Amqp.close(connection_a)
  acks_a = Broker.methods(try Broker.finish(setup_a)).select { |method| method == one }
  try Test.eq(acks_a.size, 0)
  Test.eq(acks_b.size, 1)
end
