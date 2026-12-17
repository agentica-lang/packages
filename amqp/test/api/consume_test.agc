import Amqp from "../../src/amqp"
import Broker from "../support/broker"
import Connect from "../support/connect"
import Client from "../../src/session/client"
import Content from "../../src/protocol/content"
import Frames from "../../src/protocol/frames"
import Messages from "../../src/message"

# Consumers against the broker of the tests (broker.agc), through the session: what is written, what the events of a
# consumer hold, and the end of a consumer whatever ends first (the caller, the channel, the connection). The rules of
# the consumers are proven in consumers_test.agc and the bytes of the methods in methods_test.agc.
private

READ_MS = 2_000
CLOSE_ANSWER_MS = 2_000
TAG = "agentica.1"

def reads(count: Int) -> List[Broker.Step] = (1..count).map { |_| Broker.Step.Read(READ_MS) }

def on_channel(method: Frames.Method) -> Broker.Step = Broker.Step.SendMethodOn(1, method)

def deliver(tag: Int, body: String, consumer: String = TAG, channel: Int = 1) -> Broker.Step
  deliver = Frames.Deliver(consumer_tag: consumer, tag: tag, redelivered: false, exchange: "x", routing_key: "k")
  content = Content.Content(body: body.bytes, properties: Content.Properties())
  Broker.command(channel, Frames.Method.BasicDeliver(deliver), content)
end

# What a consumer read, in order: a message as `m:body`, the end of the consumer as its event, or the error that the
# closed events gave.
def read_all(consumer: Client.Consumer, limit: Int = 10) -> List[String]
  seen: List[String] = []
  for _ in 1..limit
    case consumer.events.recv(READ_MS)
      ok(Messages.Event.Delivered(delivery)) -> seen = seen.push("m#{delivery.delivery_tag}")
      ok(Messages.Event.Cancelled(tag)) -> seen = seen.push("cancelled #{tag}")
      ok(Messages.Event.Ended(e)) -> seen = seen.push("ended #{e.kind}")
      error(e) ->
        seen = seen.push(e.kind)
        break
    end
  end

  seen
end

def outcome[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> "#{e.kind} #{e.code}"
  end
end

def delivery_of(consumer: Client.Consumer) -> Result[Messages.Delivery]
  case consumer.events.recv(READ_MS)
    ok(Messages.Event.Delivered(delivery)) -> ok(delivery)
    ok(_) -> error("the events gave an end, not a message")
    error(e) -> error("no event: #{e.kind}")
  end
end

def test_a_consumer_gets_its_messages_and_acks_them_once_with_the_default_prefetch() -> Result[Void]
  script = Broker.opening() + [Broker.Step.Answer(3), deliver(7, "one"), deliver(8, "two")]
  setup = Broker.begin(script + reads(2) + [Broker.Step.AnswerClose(CLOSE_ANSWER_MS)])

  connection = try Amqp.connect(setup.url)
  chan = try Amqp.open(connection)
  from = {"x-stream-offset": Frames.Value.Int64(7)}
  consumer = try Amqp.consume(chan, "q", arguments: from)
  try Test.eq(consumer.tag, TAG)
  first = try delivery_of(consumer)
  second = try delivery_of(consumer)
  try Test.eq([first.delivery_tag, second.delivery_tag], [7, 8])
  try Test.eq(first.message.body, "one".bytes)
  try Client.ack(chan, first)

  # A tag is settled once: the second ack is an argument error and nothing is written for it.
  try Test.eq(outcome(Client.ack(chan, first)), "amqp.argument none")
  try Client.nack(chan, second, multiple: true, requeue: false)
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  methods = Broker.methods(played).drop(6)
  try Test.eq(
    Broker.methods(played).drop(4).take(2),
    [
      Frames.Method.BasicQos(Frames.Qos(prefetch_size: 0, prefetch_count: 100, global: false)),
      Frames.Method.BasicConsume(
        Frames.Consume(
          queue: "q",
          consumer_tag: TAG,
          no_local: false,
          no_ack: false,
          exclusive: false,
          nowait: false,
          arguments: from,
        ),
      ),
    ],
  )

  try Test.eq(
    methods.take(2),
    [
      Frames.Method.BasicAck(Frames.Ack(tag: 7, multiple: false)),
      Frames.Method.BasicNack(Frames.Nack(tag: 8, multiple: true, requeue: false)),
    ],
  )

  Test.eq(methods.size, 3)
end

def test_arguments_that_cannot_be_written_send_nothing_and_take_no_tag() -> Result[Void]
  setup = Broker.begin(Broker.opening() + [Broker.Step.Answer(3), Broker.Step.AnswerClose(CLOSE_ANSWER_MS)])
  connection = try Amqp.connect(setup.url, Amqp.Options(frame_max: Frames.MIN_FRAME_MAX))
  chan = try Amqp.open(connection)
  big = {"x": Frames.Value.Text("y" * 5_000)}
  try Test.eq(outcome(Amqp.consume(chan, "q", arguments: big)), "amqp.too_large none")
  wrong = {"x": Frames.Value.Decimal(256, 1)}
  try Test.eq(outcome(Amqp.consume(chan, "q", arguments: wrong)), "amqp.argument none")
  try Test.eq((try Amqp.consume(chan, "q")).tag, TAG)
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  Test.eq(Broker.sent(played).drop(3), ["1 ChannelOpen", "1 BasicQos", "1 BasicConsume", "0 ConnectionClose"])
end

# A cancel of ours crosses a message that the broker had sent: the message is still read and can be acked, and the
# events close at `cancel-ok` with no end event.
def test_a_message_in_flight_when_the_consumer_is_cancelled_is_still_read_and_acked() -> Result[Void]
  script = Broker.opening() + [Broker.Step.Answer(3), deliver(1, "one"), Broker.Step.Read(READ_MS)]
  crossing = [Broker.Step.Read(READ_MS), deliver(2, "two"), on_channel(Frames.Method.BasicCancelOk(TAG))]
  setup = Broker.begin(script + crossing + [Broker.Step.Read(READ_MS), Broker.Step.AnswerClose(CLOSE_ANSWER_MS)])
  connection = try Amqp.connect(setup.url)
  chan = try Amqp.open(connection)
  consumer = try Client.consume(chan, "q")
  try Client.ack(chan, try delivery_of(consumer))
  try Client.cancel(chan, consumer)
  second = try delivery_of(consumer)
  try Test.eq(second.delivery_tag, 2)
  try Client.ack(chan, second)
  try Test.eq(read_all(consumer).size, 1)
  try Test.eq(outcome(Client.cancel(chan, consumer)), "amqp.argument none")
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  Test.eq(
    Broker.methods(played).drop(6),
    [
      Frames.Method.BasicAck(Frames.Ack(tag: 1, multiple: false)),
      Frames.Method.BasicCancel(Frames.Cancel(consumer_tag: TAG, nowait: false)),
      Frames.Method.BasicAck(Frames.Ack(tag: 2, multiple: false)),
      Frames.Method.ConnectionClose(Frames.Close(code: 200, text: "Goodbye", class_id: 0, method_id: 0)),
    ],
  )
end

# The caller of `consume` left (its time ran out) before `consume-ok`: the consumer is cancelled and the message that
# comes first goes back to its queue, once the broker has answered the cancel.
def test_a_consumer_that_starts_after_its_caller_left_is_cancelled_and_its_message_put_back() -> Result[Void]
  opening = [Broker.Step.Read(READ_MS), on_channel(Frames.Method.ChannelOpenOk)]
  consuming = [Broker.Step.Read(READ_MS), on_channel(Frames.Method.BasicQosOk), Broker.Step.Read(READ_MS)]
  late = [Broker.Step.Sleep(300), on_channel(Frames.Method.BasicConsumeOk(TAG)), deliver(9, "late")]
  setup = Broker.begin(
    Broker.opening() +
    opening +
    consuming +
    late +
    [
      Broker.Step.Read(READ_MS),
      on_channel(Frames.Method.BasicCancelOk(TAG)),
      Broker.Step.Read(READ_MS),
      Broker.Step.AnswerClose(CLOSE_ANSWER_MS),
    ],
  )

  connection = try Amqp.connect(setup.url, Amqp.Options(rpc_timeout_ms: 150))
  chan = try Amqp.open(connection)
  try Test.eq(outcome(Client.consume(chan, "q")), "amqp.timeout none")
  Task.sleep(800)
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  Test.eq(
    Broker.methods(played).drop(6),
    [
      Frames.Method.BasicCancel(Frames.Cancel(consumer_tag: TAG, nowait: false)),
      Frames.Method.BasicReject(Frames.Reject(tag: 9, requeue: true)),
      Frames.Method.ConnectionClose(Frames.Close(code: 200, text: "Goodbye", class_id: 0, method_id: 0)),
    ],
  )
end

# The channel closes with a consumer on it: it reads what came, and then its end, with the error of the close; what was
# not acked can no longer be.
def test_a_channel_that_closes_ends_its_consumers_and_leaves_their_tags() -> Result[Void]
  close = Frames.Close(code: 404, text: "NOT_FOUND - no queue 'q'", class_id: 60, method_id: 20)
  script = Broker.opening() + [Broker.Step.Answer(3), deliver(1, "one"), on_channel(Frames.Method.ChannelClose(close))]
  setup = Broker.begin(script + [Broker.Step.Read(READ_MS), Broker.Step.AnswerClose(CLOSE_ANSWER_MS)])
  connection = try Amqp.connect(setup.url)
  chan = try Amqp.open(connection)
  consumer = try Client.consume(chan, "q")
  first = try delivery_of(consumer)
  try Test.eq(read_all(consumer).take(1), ["ended amqp.closed.channel"])
  try Test.eq(outcome(Client.ack(chan, first)), "amqp.closed.channel some(404)")
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  Test.eq(Broker.methods(played).drop(6).take(1), [Frames.Method.ChannelCloseOk])
end

# The socket is lost with messages that were not acked: the consumer is told, and nothing can be acked.
def test_a_connection_that_is_lost_ends_its_consumers() -> Result[Void]
  setup = Broker.begin(Broker.opening() + [Broker.Step.Answer(3), deliver(1, "one"), Broker.Step.Close])
  connection = try Amqp.connect(setup.url)
  chan = try Amqp.open(connection)
  consumer = try Client.consume(chan, "q")
  first = try delivery_of(consumer)
  try Test.eq(read_all(consumer).take(1), ["ended amqp.closed.connection"])
  try Test.eq(outcome(Client.ack(chan, first)).start_with?("amqp.closed"), true)
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  Test.eq(Broker.methods(played).drop(3).size, 3)
end

# The broker cancels the consumer (its queue was deleted): the reader gets the event, and `cancel-ok` is written.
def test_the_cancel_of_the_broker_is_an_event_and_is_answered() -> Result[Void]
  cancel = Frames.Method.BasicCancel(Frames.Cancel(consumer_tag: TAG, nowait: false))
  setup = Broker.begin(
    Broker.opening() +
    [Broker.Step.Answer(3), on_channel(cancel), Broker.Step.Read(READ_MS), Broker.Step.AnswerClose(CLOSE_ANSWER_MS)],
  )

  connection = try Amqp.connect(setup.url)
  chan = try Amqp.open(connection)
  consumer = try Client.consume(chan, "q")
  try Test.eq(read_all(consumer).take(1), ["cancelled #{TAG}"])
  try Test.eq(outcome(Client.cancel(chan, consumer)), "amqp.argument none")
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  Test.eq(Broker.methods(played).drop(6).take(1), [Frames.Method.BasicCancelOk(TAG)])
end

# A reader that does not read: the events hold the prefetch and 2 more, so the fourth message of a consumer with
# `qos(1)` finds them full. With `no_ack` what was in is lost (the broker took it as delivered), the consumer is
# cancelled and the reader gets only `amqp.limit`. The session never waited for the reader.
def test_a_consumer_that_does_not_read_is_cancelled_when_its_events_are_full() -> Result[Void]
  sent = (1..5).map { |number| deliver(number, "m") }
  script = Broker.opening() + [Broker.Step.Answer(3)] + sent + [Broker.Step.Read(READ_MS)]
  setup = Broker.begin(
    script + [on_channel(Frames.Method.BasicCancelOk(TAG)), Broker.Step.AnswerClose(CLOSE_ANSWER_MS)],
  )

  connection = try Amqp.connect(setup.url)
  chan = try Amqp.open(connection)
  try Client.qos(chan, 1)
  consumer = try Client.consume(chan, "q", no_ack: true)
  Task.sleep(400)
  try Test.eq(read_all(consumer), ["amqp.limit"])
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  Test.eq(
    Broker.methods(played).drop(6).take(1),
    [Frames.Method.BasicCancel(Frames.Cancel(consumer_tag: TAG, nowait: false))],
  )
end

# A consumer that acks by hand and does not keep up: what its events held and the message that did not fit all go back
# to their queue (`basic.reject` with `requeue`, the message first), nothing stays unacked, the reader gets only
# `amqp.limit`, and its `cancel` is `ok` while the cancel of the session is on its way.
def test_a_manual_ack_consumer_that_overflows_has_all_its_messages_put_back() -> Result[Void]
  sent = (1..4).map { |number| deliver(number, "m") }
  script = Broker.opening() + [Broker.Step.Answer(3)] + sent + reads(5)
  late = [Broker.Step.Sleep(600), on_channel(Frames.Method.BasicCancelOk(TAG))]
  setup = Broker.begin(script + late + [Broker.Step.AnswerClose(CLOSE_ANSWER_MS)])

  connection = try Amqp.connect(setup.url)
  chan = try Amqp.open(connection)
  try Client.qos(chan, 1)
  consumer = try Client.consume(chan, "q")
  Task.sleep(300)
  try Test.eq(read_all(consumer), ["amqp.limit"])
  try Test.eq(outcome(Client.cancel(chan, consumer)), "ok")
  Task.sleep(800)
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  Test.eq(
    Broker.methods(played).drop(6),
    [
      Frames.Method.BasicReject(Frames.Reject(tag: 4, requeue: true)),
      Frames.Method.BasicReject(Frames.Reject(tag: 1, requeue: true)),
      Frames.Method.BasicReject(Frames.Reject(tag: 2, requeue: true)),
      Frames.Method.BasicReject(Frames.Reject(tag: 3, requeue: true)),
      Frames.Method.BasicCancel(Frames.Cancel(consumer_tag: TAG, nowait: false)),
      Frames.Method.ConnectionClose(Frames.Close(code: 200, text: "Goodbye", class_id: 0, method_id: 0)),
    ],
  )
end

# The `basic.qos` that a consume queues for the default prefetch is dropped with the consume when it waits behind
# a call that outlasts its time (a `qos` with `global` here, which does not set the prefetch of a consumer
# either): the next consume still writes it, so the consumer has the prefetch that its events were made for.
def test_a_default_qos_that_was_dropped_with_its_consume_is_written_by_the_next_consume() -> Result[Void]
  slow = [Broker.Step.Read(READ_MS), Broker.Step.Sleep(1_200), on_channel(Frames.Method.BasicQosOk)]
  setup = Broker.begin(
    Broker.opening() +
    [Broker.Step.Answer(1)] +
    slow +
    [Broker.Step.Answer(2), Broker.Step.AnswerClose(CLOSE_ANSWER_MS)],
  )

  connection = try Amqp.connect(setup.url, Amqp.Options(rpc_timeout_ms: 400))
  chan = try Amqp.open(connection)
  try Test.eq(outcome(Client.qos(chan, 7, global: true)), "amqp.timeout none")
  try Test.eq(outcome(Client.consume(chan, "q")), "amqp.timeout none")
  Task.sleep(700)
  consumer = try Client.consume(chan, "q")
  try Test.eq(consumer.tag, "agentica.2")
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  Test.eq(
    Broker.methods(played).drop(4).take(3),
    [
      Frames.Method.BasicQos(Frames.Qos(prefetch_size: 0, prefetch_count: 7, global: true)),
      Frames.Method.BasicQos(Frames.Qos(prefetch_size: 0, prefetch_count: 100, global: false)),
      Frames.Method.BasicConsume(
        Frames.Consume(
          queue: "q",
          consumer_tag: "agentica.2",
          no_local: false,
          no_ack: false,
          exclusive: false,
          nowait: false,
          arguments: {},
        ),
      ),
    ],
  )
end

# The ack again until the room is there: a call that was a limit wrote nothing, so asking again cannot ack twice.
def ack_patiently(chan: Amqp.Chan, delivery: Messages.Delivery) -> Result[Void]
  tries = 0
  while true
    case Client.ack(chan, delivery)
      ok(_) -> return ok()
      error(e) if e.kind == "amqp.limit" ->
        tries += 1
        return error("the ack did not go in #{tries} tries") if tries > 60
        Task.sleep(100)
      error(e) -> return error("the ack: #{e.kind}")
    end
  end

  ok()
end

# The ack of a caller waits for room like a publish does. The broker reads nothing for a while, so the writer is stuck
# on big publishes and the room is full: the acks are `amqp.limit` with nothing written and their tags still waiting,
# the connection stays, and the same acks go out when the broker reads again.
def test_acks_with_no_room_in_the_writer_are_a_limit_and_the_connection_stays() -> Result[Void]
  sent = (1..3).map { |number| deliver(number, "m") }
  stuck = [Broker.Step.Sleep(2_500), Broker.Step.AnswerClose(15_000)]
  setup = Broker.begin(Broker.opening() + [Broker.Step.Answer(1), Broker.Step.Answer(2)] + sent + stuck)

  connection = try Connect.with_room(setup, 2, channel_max: 1, rpc_timeout_ms: 400)
  chan = try Amqp.open(connection)
  consumer = try Client.consume(chan, "q")
  deliveries = [try delivery_of(consumer), try delivery_of(consumer), try delivery_of(consumer)]
  big = Content.Content(body: ("0123456789abcdef" * 65_536).bytes, properties: Content.Properties())
  publication = Frames.Publication(exchange: "x", routing_key: "k", mandatory: false)
  for _ in 1..24
    _ = Client.publish(chan, publication, big, some(20))
  end

  try Test.eq(outcome(Client.ack(chan, deliveries[0])), "amqp.limit none")
  try Test.eq(outcome(Client.nack(chan, deliveries[2], multiple: true)), "amqp.limit none")
  try ack_patiently(chan, deliveries[0])
  try Test.eq(outcome(Client.ack(chan, deliveries[0])), "amqp.argument none")
  try ack_patiently(chan, deliveries[1])
  try ack_patiently(chan, deliveries[2])
  try Amqp.close(connection)
  _ = try Broker.finish(setup)
  ok()
end

# The events are made when the broker answers `consume-ok`, for the prefetch that it applies by then: a `qos(50)` that
# timed out for its caller but is still in flight (the broker answers it before the consume) counts, so ten messages
# sent at once fit and a reader that keeps up is never cancelled.
def test_the_events_follow_a_qos_that_was_still_in_flight_when_the_consume_was_asked() -> Result[Void]
  slow = [Broker.Step.Read(READ_MS), Broker.Step.Sleep(700), on_channel(Frames.Method.BasicQosOk)]
  started = [Broker.Step.Read(READ_MS), on_channel(Frames.Method.BasicConsumeOk(TAG))]
  sent = (1..10).map { |number| deliver(number, "m") }
  setup = Broker.begin(
    Broker.opening() + [Broker.Step.Answer(2)] + slow + started + sent + [Broker.Step.AnswerClose(CLOSE_ANSWER_MS)],
  )

  connection = try Amqp.connect(setup.url, Amqp.Options(rpc_timeout_ms: 500))
  chan = try Amqp.open(connection)
  try Client.qos(chan, 1)
  try Test.eq(outcome(Client.qos(chan, 50)), "amqp.timeout none")
  consumer = try Client.consume(chan, "q")
  Task.sleep(300)
  try Test.eq(read_all(consumer, 10).size, 10)
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  Test.eq(
    Broker.methods(played).drop(5),
    [
      Frames.Method.BasicQos(Frames.Qos(prefetch_size: 0, prefetch_count: 50, global: false)),
      Frames.Method.BasicConsume(
        Frames.Consume(
          queue: "q",
          consumer_tag: TAG,
          no_local: false,
          no_ack: false,
          exclusive: false,
          nowait: false,
          arguments: {},
        ),
      ),
      Frames.Method.ConnectionClose(Frames.Close(code: 200, text: "Goodbye", class_id: 0, method_id: 0)),
    ],
  )
end

# The connection of a test, opened by the task that runs this and kept open until it is cancelled.
def open_and_consume(url: String, out: Channel[Client.Consumer]) -> Void
  connection = Amqp.connect(url).unwrap!
  chan = Amqp.open(connection).unwrap!
  consumer = Client.consume(chan, "q").unwrap!
  _ = out.send(consumer, 1_000)
  Task.sleep(60_000)
end

# The task that opened the connection is cancelled, which stops the session without a word: the reader finds what
# was buffered and then `Ended`, which is final (the events stay open, so a third read only times out) and does
# not wait for ever.
def test_a_cancelled_session_ends_the_events_of_a_reader_with_ended() -> Result[Void]
  setup = Broker.begin(Broker.opening() + [Broker.Step.Answer(3), deliver(1, "one"), Broker.Step.Eof(5_000)])
  out: Channel[Client.Consumer] = Channel.new(1)
  opener = Task.spawn do open_and_consume(setup.url, out) end
  consumer = try out.recv(5_000)
  Task.sleep(200)
  Task.cancel(opener)
  try Test.eq(read_all(consumer, 2), ["m1", "ended amqp.closed.connection"])
  case consumer.events.recv(300)
    error(e) -> try Test.eq(e.kind, "channel.timeout")
    ok(_) -> return error("an event came after Ended")
  end

  _ = try Broker.finish(setup)
  ok()
end

# The reader of a consumer with `Link` is a task of its own: it asks for the consumer, hands it to the test
# (which reads
# its events) and waits for ever, so only a cancel stops it.
def read_linked(chans: Channel[Amqp.Chan], given: Channel[Client.Consumer]) -> Void
  chan = chans.recv(5_000).unwrap!
  consumer = Amqp.consume(chan, "q", on_end: Amqp.OnEnd.Link).unwrap!
  _ = given.send(consumer, 1_000)
  while true
    Task.sleep(50)
  end
end

def open_and_give(url: String, chans: Channel[Amqp.Chan]) -> Void
  connection = Amqp.connect(url).unwrap!
  _ = chans.send(Amqp.open(connection).unwrap!, 1_000)
  Task.sleep(60_000)
end

# With `Link` the task that called `consume` falls with the session, also when the session is cancelled (a link of
# tasks carries only a crash), and its watcher is gone after it. The events still get `Ended`, for a task that
# reads them.
def test_a_cancelled_session_cancels_the_reader_with_link() -> Result[Void]
  setup = Broker.begin(Broker.opening() + [Broker.Step.Answer(3), Broker.Step.Eof(5_000)])
  chans: Channel[Amqp.Chan] = Channel.new(1)
  given: Channel[Client.Consumer] = Channel.new(1)
  opener = Task.spawn do open_and_give(setup.url, chans) end
  reader = Task.spawn do read_linked(chans, given) end
  consumer = try given.recv(5_000)
  try Test.eq(Task.alive?(reader), true)
  Task.cancel(opener)
  for _ in 1..50
    break if not Task.alive?(reader)

    Task.sleep(100)
  end

  try Test.eq(read_all(consumer, 1), ["ended amqp.closed.connection"])
  _ = try Broker.finish(setup)
  Test.eq(Task.alive?(reader), false)
end

# A clean close of the connection tells the events their error and cancels nobody: the connection is over, the reader
# is told, and it decides.
def test_a_close_of_the_connection_does_not_cancel_a_reader_with_link() -> Result[Void]
  setup = Broker.begin(Broker.opening() + [Broker.Step.Answer(3), Broker.Step.AnswerClose(CLOSE_ANSWER_MS)])
  connection = try Amqp.connect(setup.url)
  chans: Channel[Amqp.Chan] = Channel.new(1)
  given: Channel[Client.Consumer] = Channel.new(1)
  before = Task.pending_count()
  try chans.send(try Amqp.open(connection), 1_000)
  reader = Task.spawn do read_linked(chans, given) end
  _ = try given.recv(5_000)
  try Amqp.close(connection)
  Task.sleep(300)
  alive = Task.alive?(reader)
  try Test.assert(settled(before + 1), "the watcher is left after the close, with its reader still there")
  Task.cancel(reader)
  _ = try Broker.finish(setup)
  Test.eq(alive, true)
end

# A task that asks for a consumer with `Link` and then does what it is told: the outcome of the call, and a sign
# that it
# was not cancelled by it.
def consume_linked(chan: Amqp.Chan, told: Channel[String]) -> Void
  _ = told.send(outcome(Amqp.consume(chan, "q", on_end: Amqp.OnEnd.Link)), 1_000)
  _ = told.send("not cancelled", 1_000)
end

# A consume on a connection that is dead returns its error, and nothing is watching yet, so the caller is
# not cancelled.
def test_a_consume_with_link_on_a_dead_connection_gives_its_error_and_cancels_nobody() -> Result[Void]
  setup = Broker.begin(Broker.opening() + [Broker.Step.Answer(1), Broker.Step.Close])
  connection = try Amqp.connect(setup.url)
  chan = try Amqp.open(connection)
  Task.sleep(300)
  before = Task.pending_count()
  told: Channel[String] = Channel.new(2)
  _ = Task.spawn do consume_linked(chan, told) end
  try Test.eq(try told.recv(5_000), "amqp.closed.connection none")
  try Test.eq(try told.recv(5_000), "not cancelled")
  try Amqp.close(connection)
  _ = try Broker.finish(setup)
  try Test.eq(Task.pending_count() <= before, true)
  ok()
end

# The watcher of a reader is a task that ends with its purpose: when the consumer is cancelled (the reader stays), when
# the reader returns without that, and when the connection closes.
def watched_and_cancelled(chan: Amqp.Chan, done: Channel[Bool]) -> Void
  consumer = Amqp.consume(chan, "q", on_end: Amqp.OnEnd.Link).unwrap!
  Amqp.cancel(chan, consumer).unwrap!
  _ = done.send(true, 1_000)
  Task.sleep(60_000)
end

def watched_and_gone(chan: Amqp.Chan, done: Channel[Bool]) -> Void
  _ = Amqp.consume(chan, "q", on_end: Amqp.OnEnd.Link).unwrap!
  _ = done.send(true, 1_000)
end

# Waits until the tasks that the runtime holds are down to `count`.
def settled(count: Int) -> Bool
  for _ in 1..50
    return true if Task.pending_count() <= count

    Task.sleep(50)
  end

  false
end

def test_the_watcher_of_a_reader_ends_with_the_cancel_of_its_consumer_with_its_reader_and_with_the_close() -> Result[Void]
  script = Broker.opening() + [Broker.Step.Answer(4), Broker.Step.Answer(3), Broker.Step.AnswerClose(CLOSE_ANSWER_MS)]
  setup = Broker.begin(script)
  connection = try Amqp.connect(setup.url)
  chan = try Amqp.open(connection)
  before = Task.pending_count()
  done: Channel[Bool] = Channel.new(2)
  staying = Task.spawn do watched_and_cancelled(chan, done) end
  try done.recv(5_000)
  try Test.assert(settled(before + 1), "a watcher is left after a cancel, with its reader still there")
  Task.cancel(staying)
  other = try Amqp.open(connection)
  _ = Task.spawn do watched_and_gone(other, done) end
  try done.recv(5_000)
  try Test.assert(settled(before), "a watcher is left after its reader returned")
  try Amqp.close(connection)
  _ = try Broker.finish(setup)
  ok()
end

# A delivery is settled on the channel that it came from: with another channel that has the same tag outstanding, or
# with a channel that was closed and opened again with the same id, it is `amqp.argument` and nothing is written.
def test_a_delivery_is_settled_only_on_its_own_channel() -> Result[Void]
  first = [Broker.Step.Answer(1), Broker.Step.Answer(2), deliver(1, "a")]
  second = [Broker.Step.Answer(1), Broker.Step.Answer(2), deliver(1, "b", channel: 2)]
  reopened = [Broker.Step.Read(READ_MS), Broker.Step.Answer(2)]
  setup = Broker.begin(Broker.opening() + first + second + reopened + [Broker.Step.AnswerClose(CLOSE_ANSWER_MS)])

  connection = try Amqp.connect(setup.url)
  chan_a = try Amqp.open(connection)
  from_a = try delivery_of(try Client.consume(chan_a, "q"))
  chan_b = try Amqp.open(connection)
  consumer_b = try Client.consume(chan_b, "q")
  from_b = try delivery_of(consumer_b)
  try Test.eq(outcome(Client.ack(chan_b, from_a)), "amqp.argument none")

  # The tag of channel b is still outstanding: its own delivery acks.
  try Client.ack(chan_b, from_b)
  try Client.close_channel(chan_a)
  again = try Amqp.open(connection)
  try Test.eq(outcome(Client.ack(again, from_a)), "amqp.argument none")
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  one = Frames.Method.BasicAck(Frames.Ack(tag: 1, multiple: false))
  written = Broker.methods(played).drop(4)
  try Test.eq(written.select { |method| method == one }.size, 1)
  Test.eq(written.size, 9)
end

# The first channel of every connection is channel 1 with serial 1, so a delivery also knows its connection:
# the delivery
# of one connection acked on the first channel of another, which has the same tag outstanding, is `amqp.argument` and
# neither broker reads an ack for it (the reconnect case, where the other message would be lost).
def test_a_delivery_is_settled_only_on_its_own_connection() -> Result[Void]
  script = Broker.opening() + [Broker.Step.Answer(3), deliver(1, "m")]
  setup_a = Broker.begin(script + [Broker.Step.AnswerClose(CLOSE_ANSWER_MS)])
  connection_a = try Amqp.connect(setup_a.url)
  chan_a = try Amqp.open(connection_a)
  from_a = try delivery_of(try Client.consume(chan_a, "q"))
  setup_b = Broker.begin(script + [Broker.Step.Read(READ_MS), Broker.Step.AnswerClose(CLOSE_ANSWER_MS)])
  connection_b = try Amqp.connect(setup_b.url)
  chan_b = try Amqp.open(connection_b)
  from_b = try delivery_of(try Client.consume(chan_b, "q"))
  try Test.eq(outcome(Client.ack(chan_b, from_a)), "amqp.argument none")
  try Test.eq(outcome(Client.ack(chan_a, from_b)), "amqp.argument none")

  # Each tag is still outstanding on its own channel.
  try Client.ack(chan_b, from_b)
  try Amqp.close(connection_b)
  one = Frames.Method.BasicAck(Frames.Ack(tag: 1, multiple: false))
  acks_b = Broker.methods(try Broker.finish(setup_b)).select { |method| method == one }
  try Amqp.close(connection_a)
  acks_a = Broker.methods(try Broker.finish(setup_a)).select { |method| method == one }
  try Test.eq(acks_a.size, 0)
  Test.eq(acks_b.size, 1)
end

# A broker that did not say that it has `basic.nack` (its capabilities, as RabbitMQ sends them, do): a `nack` is
# `amqp.argument` with nothing written, and the tag still waits, so `reject` and `ack` of it go out.
def test_a_nack_is_refused_when_the_broker_did_not_say_that_it_has_it() -> Result[Void]
  script = Broker.opening(nack: false) + [Broker.Step.Answer(3), deliver(1, "a"), deliver(2, "b")]
  setup = Broker.begin(script + reads(2) + [Broker.Step.Answer(1), Broker.Step.AnswerClose(CLOSE_ANSWER_MS)])
  connection = try Amqp.connect(setup.url)
  chan = try Amqp.open(connection)
  consumer = try Client.consume(chan, "q")
  first = try delivery_of(consumer)
  second = try delivery_of(consumer)
  try Test.eq(outcome(Client.nack(chan, first)), "amqp.argument none")
  try Test.eq(outcome(Client.nack(chan, second, multiple: true, requeue: false)), "amqp.argument none")
  try Client.reject(chan, first)
  try Client.ack(chan, second)

  # The channel is checked first: on a closed one the error is the closed channel, not the missing capability.
  try Client.close_channel(chan)
  try Test.eq(outcome(Client.nack(chan, first)), "amqp.closed.channel none")
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  Test.eq(
    Broker.methods(played).drop(6),
    [
      Frames.Method.BasicReject(Frames.Reject(tag: 1, requeue: true)),
      Frames.Method.BasicAck(Frames.Ack(tag: 2, multiple: false)),
      Frames.Method.ChannelClose(Frames.Close(code: 200, text: "Goodbye", class_id: 0, method_id: 0)),
      Frames.Method.ConnectionClose(Frames.Close(code: 200, text: "Goodbye", class_id: 0, method_id: 0)),
    ],
  )
end
