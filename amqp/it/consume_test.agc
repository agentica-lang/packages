import Amqp from "../src/amqp"
import Env from "env"

# Consumers, `get` and the acks on a real RabbitMQ, for what the scripted broker cannot show: the order of the
# deliveries and the prefetch, what the broker does with a rejected, put-back or cancelled message, and the cancel of
# the broker. Each test uses names of its own (Env.unique), so the tests share a broker.
private

WAIT_MS = 10_000
QUIET_MS = 400

# A channel in confirm mode, and a queue of its own on it.
struct Setup
  connection: Amqp.Connection
  chan: Amqp.Chan
  queue: String
end

def setup(options: Amqp.Options = Amqp.Options()) -> Result[Setup]
  connection = try Amqp.connect(Env.show(try Env.broker()), options)
  chan = try Amqp.open(connection)
  try Amqp.confirm_select(chan)
  queue = Env.unique("amqp-consume")
  _ = try Amqp.declare_queue(chan, queue)
  ok(Setup(connection: connection, chan: chan, queue: queue))
end

def finish(on: Setup) -> Result[Void]
  other = try Amqp.open(on.connection)
  _ = try Amqp.delete_queue(other, on.queue)
  Amqp.close(on.connection)
end

# `count` messages with the bodies `m1`, `m2`, ..., all confirmed by the broker.
def publish(on: Setup, count: Int) -> Result[Void]
  for number in 1..count
    message = Amqp.Message(body: "m#{number}".bytes)
    _ = try Amqp.publish(on.chan, "", on.queue, message)
  end

  outcomes = try Amqp.await_confirms(on.chan, WAIT_MS)
  Test.eq(outcomes.size, count)
end

# The next event as a delivery, or an error that says what came.
def next(consumer: Amqp.Consumer, timeout_ms: Int = WAIT_MS) -> Result[Amqp.Delivery]
  case consumer.events.recv(timeout_ms)
    ok(Amqp.Event.Delivered(delivery)) -> ok(delivery)
    ok(Amqp.Event.Cancelled(tag)) -> error("the consumer #{tag} was cancelled")
    ok(Amqp.Event.Ended(e)) -> error("the consumer ended: #{e.kind}")
    error(e) -> error("no event: #{e.kind}")
  end
end

def body(delivery: Amqp.Delivery) -> String = String.from_bytes(delivery.message.body).unwrap_or("?")

# The queue holds `count` messages (ready, not unacked) once the broker says so: a put-back comes a moment later.
def wait_for_messages(on: Setup, count: Int) -> Result[Void]
  other = try Amqp.open(on.connection)
  for _ in 1..100
    state = try Amqp.declare_queue(other, on.queue, passive: true)
    if state.messages == count
      try Amqp.close_channel(other)
      return ok()
    end

    Task.sleep(50)
  end

  error("#{on.queue} did not get #{count} messages")
end

# With a prefetch of 1 the second message comes only after the first is acked, and the acks empty the queue.
def test_a_consumer_gets_one_message_at_a_time_with_a_prefetch_of_one_and_acks_them() -> Result[Void]
  on = try setup()
  try publish(on, 3)
  try Amqp.qos(on.chan, 1)
  consumer = try Amqp.consume(on.chan, on.queue)
  first = try next(consumer)
  try Test.eq(body(first), "m1")
  try Test.eq(first.redelivered, false)
  try Test.eq(first.consumer_tag, consumer.tag)
  try Test.eq(consumer.events.recv(QUIET_MS).ok?, false)
  try Amqp.ack(on.chan, first)
  second = try next(consumer)
  try Test.eq(body(second), "m2")
  try Amqp.ack(on.chan, second)
  third = try next(consumer)
  try Test.eq(body(third), "m3")
  try Amqp.ack(on.chan, third)
  try Amqp.cancel(on.chan, consumer)
  try wait_for_messages(on, 0)
  try finish(on)
  ok()
end

# A rejected message with `requeue` comes again with `redelivered`; a `nack` with `requeue` false drops it; `ack` with
# `multiple` acks every earlier tag of the channel.
def test_a_reject_with_requeue_redelivers_and_a_nack_without_it_drops_the_message() -> Result[Void]
  on = try setup()
  try publish(on, 1)
  consumer = try Amqp.consume(on.chan, on.queue)
  first = try next(consumer)
  try Test.eq(first.redelivered, false)
  try Amqp.reject(on.chan, first)
  again = try next(consumer)
  try Test.eq(body(again), "m1")
  try Test.eq(again.redelivered, true)
  try Amqp.nack(on.chan, again, requeue: false)
  try Test.eq(consumer.events.recv(QUIET_MS).ok?, false)
  try wait_for_messages(on, 0)
  try publish(on, 3)
  _ = try next(consumer)
  _ = try next(consumer)
  last = try next(consumer)
  try Amqp.ack(on.chan, last, multiple: true)
  try Test.eq(Env.outcome(Amqp.ack(on.chan, last)), "amqp.argument none")
  try Amqp.cancel(on.chan, consumer)
  try wait_for_messages(on, 0)
  try finish(on)
  ok()
end

# A second ack of a tag is refused here, with nothing written: the broker would close the channel with 406. The channel
# and its other consumer go on.
def test_a_second_ack_is_an_argument_error_and_the_channel_stays_open() -> Result[Void]
  on = try setup()
  try publish(on, 2)
  consumer = try Amqp.consume(on.chan, on.queue)
  first = try next(consumer)
  try Amqp.ack(on.chan, first)
  try Test.eq(Env.outcome(Amqp.ack(on.chan, first)), "amqp.argument none")
  second = try next(consumer)
  try Test.eq(body(second), "m2")
  try Amqp.ack(on.chan, second)
  try Test.eq(Env.outcome(Amqp.reject(on.chan, second)), "amqp.argument none")
  _ = try Amqp.declare_queue(on.chan, on.queue, passive: true)
  try Amqp.cancel(on.chan, consumer)
  try finish(on)
  ok()
end

# Our cancel with messages in flight: what the broker had sent before `cancel-ok` is in the events and is still acked,
# nothing comes after, and the queue keeps the rest.
def test_a_cancel_leaves_the_messages_in_flight_to_read_and_ack() -> Result[Void]
  on = try setup()
  try publish(on, 300)
  try Amqp.qos(on.chan, 50)
  consumer = try Amqp.consume(on.chan, on.queue)
  try Amqp.cancel(on.chan, consumer)
  acked = 0
  while true
    case consumer.events.recv(WAIT_MS)
      ok(Amqp.Event.Delivered(delivery)) ->
        try Amqp.ack(on.chan, delivery)
        acked += 1
      ok(_) -> return error("an end came for a consumer that we cancelled")
      error(_) -> break
    end
  end

  try Test.assert(acked <= 50, "#{acked} messages arrived with a prefetch of 50")
  try wait_for_messages(on, 300 - acked)
  try finish(on)
  ok()
end

# The queue is deleted under a consumer: the broker cancels it, the reader gets `Cancelled` with its tag, and the
# channel is still usable.
def test_the_cancel_of_the_broker_when_its_queue_is_deleted_is_a_cancelled_event() -> Result[Void]
  on = try setup()
  consumer = try Amqp.consume(on.chan, on.queue)
  other = try Amqp.open(on.connection)
  _ = try Amqp.delete_queue(other, on.queue)
  case consumer.events.recv(WAIT_MS)
    ok(Amqp.Event.Cancelled(tag)) -> try Test.eq(tag, consumer.tag)
    ok(_) -> return error("the end of the consumer is not Cancelled")
    error(e) -> return error("no event: #{e.kind}")
  end

  try Test.eq(Env.outcome(Amqp.cancel(on.chan, consumer)), "amqp.argument none")
  _ = try Amqp.declare_queue(on.chan, Env.unique("amqp-after"), exclusive: true)
  try Amqp.close(on.connection)
  ok()
end

# A reader that does not read, with no limit of prefetch: the events hold 1002 messages, the next one does not fit, and
# the consumer is cancelled. Every message that was sent goes back to the queue (rejected with `requeue`), the events
# close with `amqp.limit`, and nothing stays unacked.
def test_a_reader_that_does_not_read_is_cancelled_and_every_message_goes_back_to_the_queue() -> Result[Void]
  on = try setup()
  total = 1_003
  try publish(on, total)
  try Amqp.qos(on.chan, 0)
  consumer = try Amqp.consume(on.chan, on.queue)
  Task.sleep(1_500)
  seen = 0
  while true
    case consumer.events.recv(WAIT_MS)
      ok(_) -> seen += 1
      error(e) ->
        try Test.eq(e.kind, "amqp.limit")
        break
    end
  end

  try Test.eq(seen, 0)
  try wait_for_messages(on, total)
  try finish(on)
  ok()
end

# A `get` that has no time for its answer: the message that comes late goes back to its queue (`basic.reject` with
# `requeue`), which the scripted broker only shows being written. A time of 1 ms is not always short enough on a fast
# machine, so a get that did arrive in time is acked and the next message is tried.
def test_a_message_that_a_get_got_too_late_is_back_in_its_queue() -> Result[Void]
  on = try setup()
  quick = try Amqp.connect(Env.show(try Env.broker()), Amqp.Options(rpc_timeout_ms: 1))
  chan = try Amqp.open(quick)
  late = false
  for _ in 1..40
    try publish(on, 1)
    case Amqp.get(chan, on.queue)
      ok(some(delivery)) -> try Amqp.ack(chan, delivery)
      ok(none) -> nil
      error(e) ->
        try Test.eq(e.kind, "amqp.timeout")
        late = true
        break
    end
  end

  try Test.assert(late, "a get with a time of 1 ms was always in time")
  try wait_for_messages(on, 1)
  try Amqp.close(quick)
  try finish(on)
  ok()
end

# `get` takes one message and waits for its ack by default; the channel that closes without it gives the message back.
def test_a_message_of_get_is_acked_by_hand_and_comes_back_when_the_channel_closes() -> Result[Void]
  on = try setup()
  try publish(on, 1)
  taken = try Amqp.open(on.connection)
  got = (try Amqp.get(taken, on.queue)).unwrap!
  try Test.eq(body(got), "m1")
  try Test.eq(Env.outcome(Amqp.ack(on.chan, got)), "amqp.argument none")
  try Amqp.close_channel(taken)
  try wait_for_messages(on, 1)
  again = try Amqp.open(on.connection)
  second = (try Amqp.get(again, on.queue)).unwrap!
  try Test.eq(second.redelivered, true)
  try Amqp.ack(again, second)
  try Test.eq(try Amqp.get(again, on.queue), none)
  try finish(on)
  ok()
end
