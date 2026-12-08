import Amqp from "../../src/amqp"
import Broker from "../support/broker"
import Confirms from "../../src/channels/confirms"
import Content from "../../src/protocol/content"
import Session from "../../src/session/session"
import Frames from "../../src/protocol/frames"
import Wire from "../../src/protocol/wire"

# The confirms of the session against the broker of the tests (broker.agc): a channel in confirm mode numbers its
# publishes, the `ack`, `nack` and `basic.return` of the broker settle them, and a caller that waits is told. The rules
# are proven in confirms_test.agc and channel_confirms_test.agc; these tests prove the wiring on a socket.
private

CLOSE_MS = 2_000
READ_MS = 2_000
LATE_MS = 400
SELECT_MS = 2_000

def outcome[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> "#{e.kind} #{e.code}"
  end
end

def text(result: Result[Confirms.Outcome]) -> String
  case result
    ok(Confirms.Outcome.Acked) -> "acked"
    ok(Confirms.Outcome.Nacked) -> "nacked"
    ok(Confirms.Outcome.Returned(returned)) -> "returned #{returned.code} #{returned.exchange} #{returned.routing_key}"
    error(e) -> "#{e.kind} #{e.code}"
  end
end

# The three frames of a publish of a short message.
def reads(count: Int) -> List[Broker.Step] = (1..count).map { |_| Broker.Step.Read(READ_MS) }

def publication(mandatory: Bool = false) -> Frames.Publication
  Frames.Publication(exchange: "x", routing_key: "k1", mandatory: mandatory)
end

def message(id: String) -> Content.Content
  properties = Content.Properties(headers: some({"k": Frames.Value.Text("v")}), message_id: some(id))
  Content.Content(body: "hello".bytes, properties: properties)
end

def numbered(number: Int) -> Content.Properties
  Content.Properties(headers: some({Confirms.PUBLISH_NUMBER_HEADER: Frames.Value.Int64(number)}))
end

def unroutable() -> Frames.Method
  Frames.Method.BasicReturn(Frames.Return(code: 312, text: "NO_ROUTE", exchange: "x", routing_key: "k1"))
end

def back(properties: Content.Properties) -> Broker.Step
  Broker.command(1, unroutable(), Content.Content(body: "hello".bytes, properties: properties))
end

def ack(tag: Int, multiple: Bool = false) -> Broker.Step
  Broker.Step.SendMethodOn(1, Frames.Method.BasicAck(Frames.Ack(tag: tag, multiple: multiple)))
end

def raw_frame(kind: Frames.FrameKind, payload: Bytes) -> Broker.Step
  Broker.Step.Send(Wire.encode(Frames.Frame(kind: kind, channel: 1, payload: payload), 131_072).unwrap!)
end

# The properties of the content headers that the broker read, in order.
def headers_read(played: Broker.Played) -> List[Content.Properties]
  frames = played.got.select { |got| got.frame.kind == Frames.FrameKind.Header }
  frames.map { |got| Content.decode_header(got.frame.payload).unwrap!.properties }
end

def connect(setup: Broker.Setup, options: Amqp.Options = Amqp.Options()) -> Result[Amqp.Connection]
  Amqp.connect(setup.url, options)
end

def closed_by(connection: Amqp.Connection) -> Result[String]
  case try connection.notices.recv(READ_MS)
    Amqp.Notice.Closed(e) -> ok("#{e.kind} #{e.code}")
    _ -> error("the first notice is not Closed")
  end
end

# A publish has no number before `confirm.select` and a `mandatory` one is refused, with nothing sent. After it the
# numbers are 1, 2 and 3, the number of a `mandatory` message is in its headers next to those of the caller, and the
# broker's answers settle each: a return then the `multiple` ack (the first is acked, the second returned) and a nack.
def test_publishes_are_numbered_in_confirm_mode_and_the_answers_of_the_broker_settle_them() -> Result[Void]
  steps = (
    Broker.opening() +
    [Broker.Step.Answer(1)] +
    reads(3) +
    [Broker.Step.Answer(1)] +
    reads(9) +
    [
      back(numbered(2)),
      ack(2, true),
      Broker.Step.SendMethodOn(1, Frames.Method.BasicNack(Frames.Nack(tag: 3, multiple: false, requeue: false))),
      Broker.Step.AnswerClose(CLOSE_MS),
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  try Test.eq(outcome(Session.publish(chan, publication(true), message("m0"))), "amqp.argument none")
  try Test.eq(try Session.publish(chan, publication(), message("m0")), none)
  try Test.eq(outcome(Session.await_confirm(chan, 1)), "amqp.argument none")
  try Session.confirm_select(chan)
  try Test.eq(try Session.publish(chan, publication(), message("m1")), some(1))
  try Test.eq(try Session.publish(chan, publication(true), message("m2")), some(2))
  try Test.eq(try Session.publish(chan, publication(), message("m3")), some(3))
  try Test.eq(text(Session.await_confirm(chan, 3)), "nacked")
  try Test.eq(text(Session.await_confirm(chan, 2)), "returned 312 x k1")
  try Test.eq(text(Session.await_confirm(chan, 1)), "acked")
  try Test.eq(outcome(Session.await_confirm(chan, 1)), "amqp.argument none")
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  heads = headers_read(played)
  try Test.eq(heads.size, 4)
  try Test.eq(heads[0].message_id, some("m0"))
  try Test.eq(heads[1].headers, some({"k": Frames.Value.Text("v")}))
  try Test.eq(
    heads[2].headers,
    some({"k": Frames.Value.Text("v"), Confirms.PUBLISH_NUMBER_HEADER: Frames.Value.Int64(2)}),
  )

  try Test.eq(heads[3].headers, some({"k": Frames.Value.Text("v")}))
  ok()
end

# A caller whose time is over is told `amqp.timeout` and the number stays: the ack that comes late is kept, and the
# later publishes settle as before.
def test_a_wait_that_times_out_leaves_the_confirm_for_a_later_wait() -> Result[Void]
  steps = (
    Broker.opening() +
    [Broker.Step.Answer(2)] +
    reads(3) +
    [Broker.Step.Sleep(LATE_MS), ack(1)] +
    reads(3) +
    [ack(2), Broker.Step.AnswerClose(CLOSE_MS)]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  try Session.confirm_select(chan)
  try Test.eq(try Session.publish(chan, publication(), message("m1")), some(1))
  try Test.eq(text(Session.await_confirm(chan, 1, 100)), "amqp.timeout none")
  try Test.eq(try Session.publish(chan, publication(), message("m2")), some(2))
  try Test.eq(text(Session.await_confirm(chan, 2)), "acked")
  try Test.eq(text(Session.await_confirm(chan, 1)), "acked")
  try Amqp.close(connection)
  _ = try Broker.finish(setup)
  ok()
end

# A channel that closes fails the confirms of its publishes with `amqp.closed.channel`, the one that waits and the ones
# that are read after.
def test_a_channel_that_closes_fails_the_confirms_that_wait_and_those_that_come_after() -> Result[Void]
  steps = (
    Broker.opening() +
    [Broker.Step.Answer(2)] +
    reads(6) +
    [Broker.Step.Answer(1), Broker.Step.AnswerClose(CLOSE_MS)]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  try Session.confirm_select(chan)
  try Test.eq(try Session.publish(chan, publication(), message("m1")), some(1))
  try Test.eq(try Session.publish(chan, publication(), message("m2")), some(2))
  waiter = Task.spawn do Session.await_confirm(chan, 1, READ_MS) end
  Task.sleep(100)
  try Session.close_channel(chan)
  try Test.eq(text(Task.await(waiter)), "amqp.closed.channel none")
  try Test.eq(text(Session.await_confirm(chan, 2)), "amqp.closed.channel none")
  try Amqp.close(connection)
  _ = try Broker.finish(setup)
  ok()
end

# A return that has no number in its headers is a breach: the connection ends with 503, the broker is told, and the
# caller that waits gets the error of the end.
def test_a_return_without_its_number_ends_the_connection_with_503() -> Result[Void]
  steps = (
    Broker.opening() +
    [Broker.Step.Answer(2)] +
    reads(3) +
    [back(Content.Properties()), Broker.Step.Read(READ_MS), Broker.Step.Eof(1_000)]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  try Session.confirm_select(chan)
  try Test.eq(try Session.publish(chan, publication(true), message("m1")), some(1))
  try Test.eq(text(Session.await_confirm(chan, 1)), "amqp.closed.connection none")
  try Test.eq(try closed_by(connection), "amqp.protocol some(503)")
  played = try Broker.finish(setup)
  case Broker.methods(played).last
    Frames.Method.ConnectionClose(close) -> try Test.eq(close.code, 503)
    _ -> return error("the broker was not told with connection.close")
  end

  ok()
end

# The frames of a returned message cost at least what a frame costs, as the frames of any message that the broker
# sends: with a limit of 1000, a header of 1000 bytes and bodies of one byte end the connection at the 16th, and the
# confirm of the publish is the error of the end.
def test_a_returned_message_in_frames_of_one_byte_ends_the_connection_by_their_cost() -> Result[Void]
  one = raw_frame(Frames.FrameKind.Body, "x".bytes)
  header = Content.encode_header(Content.Header(body_size: 1_000, properties: numbered(1))).unwrap!
  steps = (
    Broker.opening() +
    [Broker.Step.Answer(2)] +
    reads(3) +
    [Broker.Step.SendMethodOn(1, unroutable()), raw_frame(Frames.FrameKind.Header, header)] +
    (1..16).map { |_| one } +
    [Broker.Step.Read(READ_MS), Broker.Step.Eof(1_000)]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup, Amqp.Options(max_body: 1_000))
  chan = try Amqp.open(connection)
  try Session.confirm_select(chan)
  try Test.eq(try Session.publish(chan, publication(true), message("m1")), some(1))
  try Test.eq(text(Session.await_confirm(chan, 1)), "amqp.closed.connection none")
  try Test.eq(try closed_by(connection), "amqp.protocol some(502)")
  _ = try Broker.finish(setup)
  ok()
end

# A connection that ends with confirms pending fails the caller that waits and the confirms that are read
# after, with the end of the connection: a publish that was queued and never written is told the same way.
def test_a_connection_that_ends_fails_the_confirms_that_wait_and_those_that_come_after() -> Result[Void]
  steps = Broker.opening() + [Broker.Step.Answer(2)] + reads(6) + [Broker.Step.Sleep(200), Broker.Step.Close]
  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  try Session.confirm_select(chan)
  try Test.eq(try Session.publish(chan, publication(), message("m1")), some(1))
  try Test.eq(try Session.publish(chan, publication(), message("m2")), some(2))
  try Test.eq(text(Session.await_confirm(chan, 1)), "amqp.closed.connection none")
  try Test.eq(try closed_by(connection), "amqp.closed.connection none")
  try Test.eq(text(Session.await_confirm(chan, 2)), "amqp.closed.connection none")
  try Test.eq(outcome(Session.publish(chan, publication(), message("m3"))), "amqp.closed.connection none")
  _ = try Broker.finish(setup)
  ok()
end

# The properties of a message that has a header table of `size` bytes in one text.
def wide(size: Int) -> Content.Properties = Content.Properties(headers: some({"k": Frames.Value.Text("x" * size)}))

# The widest properties whose content header still fits a frame of `frame_max`, with no number in them.
def widest(frame_max: Int) -> Content.Properties
  size = frame_max
  while outcome(Content.header_frame(1, 5, wide(size), frame_max)) != "ok"
    size -= 1
  end

  wide(size)
end

# A `mandatory` message whose header fits `frame_max` until its number goes into it: the call is
# `amqp.too_large` after the number was given, and nothing is sent. The number goes back with it: the next
# publish has the same number, and the ack of the broker for it is for that message and no other.
def test_a_publish_that_fails_after_its_number_is_given_does_not_use_the_number() -> Result[Void]
  steps = (
    Broker.opening(frame_max: 4_096) +
    [Broker.Step.Answer(2)] +
    reads(3) +
    [ack(1), Broker.Step.AnswerClose(CLOSE_MS)]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  try Session.confirm_select(chan)
  fat = Content.Content(body: "hello".bytes, properties: widest(4_096))
  try Test.eq(outcome(Session.publish(chan, publication(true), fat)), "amqp.too_large none")
  try Test.eq(try Session.publish(chan, publication(true), message("m1")), some(1))
  try Test.eq(text(Session.await_confirm(chan, 1, 1_000)), "acked")
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  try Test.eq(headers_read(played).size, 1)
  ok()
end

# A publish made while the call of `confirm.select` has no answer waits for it: the broker numbers what it reads after
# that call, so the message is numbered when it is written, and it is the first.
def test_a_publish_made_while_confirm_select_waits_for_its_answer_and_is_numbered() -> Result[Void]
  steps = (
    Broker.opening() +
    [Broker.Step.Answer(1), Broker.Step.Read(READ_MS), Broker.Step.Sleep(SELECT_MS)] +
    [Broker.Step.SendMethodOn(1, Frames.Method.ConfirmSelectOk)] +
    reads(3) +
    [ack(1), Broker.Step.AnswerClose(CLOSE_MS)]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  selecting = Task.spawn do Session.confirm_select(chan) end
  Task.sleep(SELECT_MS / 5)
  try Test.eq(try Session.publish(chan, publication(), message("m1")), some(1))
  try Task.await(selecting)
  try Test.eq(text(Session.await_confirm(chan, 1, 1_000)), "acked")
  try Amqp.close(connection)
  _ = try Broker.finish(setup)
  ok()
end

# The public calls: a persistent message with headers and a message with nothing go out with the properties that a
# `Message` stands for (the second has no header table at all), `mandatory` is told to the broker, and
# `await_confirms` gives every outcome by number, lowest first: an ack, a nack and a return then its ack.
def test_the_public_calls_publish_messages_and_wait_for_all_the_confirms() -> Result[Void]
  steps = (
    Broker.opening() +
    [Broker.Step.Answer(2)] +
    reads(9) +
    [
      ack(1),
      Broker.Step.SendMethodOn(1, Frames.Method.BasicNack(Frames.Nack(tag: 2, multiple: false, requeue: false))),
    ] +
    [back(numbered(3)), ack(3), Broker.Step.AnswerClose(CLOSE_MS)]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  try Test.eq(outcome(Amqp.await_confirms(chan)), "amqp.argument none")
  try Amqp.confirm_select(chan)
  try Test.eq(try Amqp.await_confirms(chan), {})
  # A negative time to live is refused before anything is sent or numbered.
  late = Amqp.Message(body: "x".bytes, expiration_ms: some(-1))
  try Test.eq(outcome(Amqp.publish(chan, "x", "k1", late)), "amqp.argument none")
  first = Amqp.Message(
    body: "one".bytes,
    content_type: some("text/plain"),
    persistent: true,
    headers: {"k": Amqp.Value.Text("v")},
    message_id: some("m1"),
    expiration_ms: some(60_000),
  )

  try Test.eq(try Amqp.publish(chan, "x", "k1", first), some(1))
  try Test.eq(try Amqp.publish(chan, "x", "k1", Amqp.Message(body: "two".bytes)), some(2))
  try Test.eq(try Amqp.publish(chan, "x", "k1", Amqp.Message(body: "three".bytes), mandatory: true), some(3))
  found = try Amqp.await_confirms(chan)
  try Test.eq(found.keys, [1, 2, 3])
  try Test.eq(text(ok(found.get(1).unwrap!)), "acked")
  try Test.eq(text(ok(found.get(2).unwrap!)), "nacked")
  try Test.eq(text(ok(found.get(3).unwrap!)), "returned 312 x k1")
  try Test.eq(try Amqp.await_confirms(chan), {})
  try Test.eq(outcome(Amqp.await_confirm(chan, 1, 0)), "amqp.argument none")
  try Test.eq(outcome(Amqp.await_confirms(chan, 0)), "amqp.argument none")
  try Test.eq(outcome(Amqp.await_confirms(chan, 3_600_001)), "amqp.argument none")
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  heads = headers_read(played)
  try Test.eq(heads[0].delivery_mode, some(2))
  try Test.eq(heads[0].expiration, some("60000"))
  try Test.eq(heads[0].headers, some({"k": Frames.Value.Text("v")}))
  try Test.eq(heads[0].content_type, some("text/plain"))
  try Test.eq(heads[1], Content.Properties())
  try Test.eq(heads[2].headers, some({Confirms.PUBLISH_NUMBER_HEADER: Frames.Value.Int64(3)}))
  ok()
end

# `await_confirms` has `timeout_ms` for all the numbers together, and it is all or nothing: when the second is not
# confirmed in time the call is `amqp.timeout` and nothing was read, so the next call gets both, the first that was
# acked and the second that came late.
def test_await_confirms_times_out_as_a_whole_and_reads_nothing() -> Result[Void]
  steps = (
    Broker.opening() +
    [Broker.Step.Answer(2)] +
    reads(6) +
    [ack(1), Broker.Step.Sleep(LATE_MS), ack(2), Broker.Step.AnswerClose(CLOSE_MS)]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  try Amqp.confirm_select(chan)
  try Test.eq(try Amqp.publish(chan, "x", "k1", Amqp.Message(body: "one".bytes)), some(1))
  try Test.eq(try Amqp.publish(chan, "x", "k1", Amqp.Message(body: "two".bytes)), some(2))
  try Test.eq(outcome(Amqp.await_confirms(chan, 100)), "amqp.timeout none")
  found = try Amqp.await_confirms(chan)
  try Test.eq(found.keys, [1, 2])
  try Test.eq(text(ok(found.get(1).unwrap!)), "acked")
  try Amqp.close(connection)
  _ = try Broker.finish(setup)
  ok()
end

# A task that reads one number while `await_confirms` waits is no error for it: the number is left out of the map.
def test_a_number_that_another_task_reads_is_left_out_of_await_confirms() -> Result[Void]
  steps = (
    Broker.opening() +
    [Broker.Step.Answer(2)] +
    reads(9) +
    [Broker.Step.Sleep(LATE_MS), ack(1), Broker.Step.Sleep(LATE_MS), ack(3, true), Broker.Step.AnswerClose(CLOSE_MS)]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  try Amqp.confirm_select(chan)
  for number in 1..3
    try Test.eq(try Amqp.publish(chan, "x", "k1", Amqp.Message(body: "m".bytes)), some(number))
  end

  all = Task.spawn do Amqp.await_confirms(chan, READ_MS) end
  Task.sleep(100)
  try Test.eq(text(Amqp.await_confirm(chan, 1, READ_MS)), "acked")
  found = try Task.await(all)
  try Test.eq(found.keys, [2, 3])
  try Amqp.close(connection)
  _ = try Broker.finish(setup)
  ok()
end

# A channel that closes while `await_confirms` waits fails it with `amqp.closed.channel`.
def test_a_channel_that_closes_fails_await_confirms() -> Result[Void]
  steps = (
    Broker.opening() +
    [Broker.Step.Answer(2)] +
    reads(6) +
    [ack(1), Broker.Step.Answer(1)] +
    [Broker.Step.AnswerClose(CLOSE_MS)]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  try Amqp.confirm_select(chan)
  try Test.eq(try Amqp.publish(chan, "x", "k1", Amqp.Message(body: "one".bytes)), some(1))
  try Test.eq(try Amqp.publish(chan, "x", "k1", Amqp.Message(body: "two".bytes)), some(2))
  all = Task.spawn do Amqp.await_confirms(chan, READ_MS) end
  Task.sleep(200)
  try Amqp.close_channel(chan)
  try Test.eq(outcome(Task.await(all)), "amqp.closed.channel none")
  try Amqp.close(connection)
  _ = try Broker.finish(setup)
  ok()
end
