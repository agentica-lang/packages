import Amqp from "../src/amqp"
import Env from "env"
import Proxy from "proxy"
import Queues from "queues"

# Consumers, `get` and the acks on a real RabbitMQ, for what the scripted broker cannot show: the order of the
# deliveries and the prefetch, what the broker does with a rejected, put-back or cancelled message, and the cancel of
# the broker. Each test uses names of its own (Env.unique), so the tests share a broker.
private

QUIET_MS = 400
LATE_RPC_MS = 1_000

# With a prefetch of 1 the second message comes only after the first is acked, and the acks empty the queue.
def test_a_consumer_gets_one_message_at_a_time_with_a_prefetch_of_one_and_acks_them() -> Result[Void]
  on = try Queues.setup()
  try Queues.publish(on, 3)
  try Amqp.qos(on.chan, 1)
  consumer = try Amqp.consume(on.chan, on.queue)
  first = try Queues.next(consumer)
  try Test.eq(Queues.body(first), "m1")
  try Test.eq(first.redelivered, false)
  try Test.eq(first.consumer_tag, consumer.tag)
  try Test.eq(consumer.events.recv(QUIET_MS).ok?, false)
  try Amqp.ack(on.chan, first)
  second = try Queues.next(consumer)
  try Test.eq(Queues.body(second), "m2")
  try Amqp.ack(on.chan, second)
  third = try Queues.next(consumer)
  try Test.eq(Queues.body(third), "m3")
  try Amqp.ack(on.chan, third)
  try Amqp.cancel(on.chan, consumer)
  try Queues.wait_for_messages(on, 0)
  try Queues.finish(on)
  ok()
end

# A chosen tag is the one of the consumer and of its deliveries.
def test_a_consumer_has_the_tag_that_was_chosen() -> Result[Void]
  on = try Queues.setup()
  try Queues.publish(on, 1)
  tag = Env.unique("tag")
  consumer = try Amqp.consume(on.chan, on.queue, tag: tag)
  delivery = try Queues.next(consumer)
  try Test.eq(consumer.tag, tag)
  try Test.eq(delivery.consumer_tag, tag)
  try Amqp.ack(on.chan, delivery)
  try Amqp.cancel(on.chan, consumer)
  try Queues.finish(on)
  ok()
end

# The prefetch of a channel that never called `qos` is 100: of 150 messages the consumer gets 100 and the broker keeps
# 50 until an ack makes room.
def test_without_a_qos_a_consumer_gets_100_messages_and_the_next_one_waits_for_an_ack() -> Result[Void]
  on = try Queues.setup()
  try Queues.publish(on, 150)
  consumer = try Amqp.consume(on.chan, on.queue)
  first = try Queues.next(consumer)
  for _ in 2..100
    _ = try Queues.next(consumer)
  end

  try Queues.wait_for_messages(on, 50)
  try Test.eq(consumer.events.recv(QUIET_MS).ok?, false)
  try Amqp.ack(on.chan, first)
  _ = try Queues.next(consumer)
  try Amqp.cancel(on.chan, consumer)
  try Queues.finish(on)
  ok()
end

# A reject with `requeue` comes again with `redelivered`; a `nack` with `requeue` false drops the message.
def test_a_reject_with_requeue_redelivers_and_a_nack_without_it_drops_the_message() -> Result[Void]
  on = try Queues.setup()
  try Queues.publish(on, 1)
  consumer = try Amqp.consume(on.chan, on.queue)
  first = try Queues.next(consumer)
  try Test.eq(first.redelivered, false)
  try Amqp.reject(on.chan, first)
  again = try Queues.next(consumer)
  try Test.eq(Queues.body(again), "m1")
  try Test.eq(again.redelivered, true)
  try Amqp.nack(on.chan, again, requeue: false)
  try Test.eq(consumer.events.recv(QUIET_MS).ok?, false)
  try Queues.wait_for_messages(on, 0)
  try Amqp.cancel(on.chan, consumer)
  try Queues.finish(on)
  ok()
end

# A `nack` with `multiple` puts back every delivery up to its tag.
def test_a_nack_with_multiple_requeues_every_earlier_delivery() -> Result[Void]
  on = try Queues.setup()
  try Queues.publish(on, 3)
  consumer = try Amqp.consume(on.chan, on.queue)
  _ = try Queues.next(consumer)
  _ = try Queues.next(consumer)
  third = try Queues.next(consumer)
  try Amqp.nack(on.chan, third, multiple: true)
  bodies: List[String] = []
  last = third
  for _ in 1..3
    last = try Queues.next(consumer)
    try Test.eq(last.redelivered, true)
    bodies = bodies.append(Queues.body(last))
  end

  try Test.eq(bodies.sort(), ["m1", "m2", "m3"])
  try Amqp.ack(on.chan, last, multiple: true)
  try Amqp.cancel(on.chan, consumer)
  try Queues.finish(on)
  ok()
end

# `ack` with `multiple` acks the earlier tags of its channel and no other. The first channel reads three messages and
# acks the last with `multiple`; a second channel holds a message that it has not acked. When both channels close, the
# queue gets back the message of the second one only: the three of the first were acked.
def test_an_ack_with_multiple_settles_the_earlier_deliveries_of_its_own_channel_only() -> Result[Void]
  on = try Queues.setup()
  try Queues.publish(on, 3)
  first = try Amqp.open(on.connection)
  consumer = try Amqp.consume(first, on.queue)
  _ = try Queues.next(consumer)
  _ = try Queues.next(consumer)
  third = try Queues.next(consumer)
  try Amqp.cancel(first, consumer)
  try Queues.publish(on, 1, first: 4)
  second = try Amqp.open(on.connection)
  held = (try Amqp.get(second, on.queue)).unwrap!
  try Test.eq(Queues.body(held), "m4")
  try Amqp.ack(first, third, multiple: true)
  try Amqp.close_channel(first)
  try Amqp.close_channel(second)
  try Queues.wait_for_messages(on, 1)
  taker = try Amqp.open(on.connection)
  back = (try Amqp.get(taker, on.queue)).unwrap!
  try Test.eq(Queues.body(back), "m4")
  try Test.eq(back.redelivered, true)
  try Test.eq(try Amqp.get(taker, on.queue), none)
  try Queues.finish(on)
  ok()
end

# A second ack of a tag is refused here, with nothing written: the broker would close the channel with 406. The channel
# and its other consumer go on.
def test_a_second_ack_is_an_argument_error_and_the_channel_stays_open() -> Result[Void]
  on = try Queues.setup()
  try Queues.publish(on, 2)
  consumer = try Amqp.consume(on.chan, on.queue)
  first = try Queues.next(consumer)
  try Amqp.ack(on.chan, first)
  try Test.eq(Env.outcome(Amqp.ack(on.chan, first)), "amqp.argument none")
  second = try Queues.next(consumer)
  try Test.eq(Queues.body(second), "m2")
  try Amqp.ack(on.chan, second)
  try Test.eq(Env.outcome(Amqp.reject(on.chan, second)), "amqp.argument none")
  _ = try Amqp.declare_queue(on.chan, on.queue, passive: true)
  try Amqp.cancel(on.chan, consumer)
  try Queues.finish(on)
  ok()
end

# Our cancel with messages in flight: the broker sent 50 before it was asked to cancel, and the 50 are in the events
# when `cancel` returns. They are acked after it, the events then close (they do not time out), and the queue keeps
# the other 250.
def test_a_cancel_leaves_the_messages_in_flight_to_read_and_ack() -> Result[Void]
  on = try Queues.setup()
  try Queues.publish(on, 300)
  try Amqp.qos(on.chan, 50)
  consumer = try Amqp.consume(on.chan, on.queue)
  try Queues.wait_for_messages(on, 250)
  try Amqp.cancel(on.chan, consumer)
  acked = 0
  while true
    case consumer.events.recv(Queues.WAIT_MS)
      ok(Amqp.Event.Delivered(delivery)) ->
        try Amqp.ack(on.chan, delivery)
        acked += 1
      ok(_) -> return error("an end came for a consumer that we cancelled")
      error(e) ->
        try Test.assert(consumer.events.closed?, "the events are open and gave #{e.kind}")
        break
    end
  end

  try Test.eq(acked, 50)
  try Queues.wait_for_messages(on, 250)
  try Queues.finish(on)
  ok()
end

# The queue is deleted under a consumer: the broker cancels it, the reader gets `Cancelled` with its tag, and the
# channel is still usable.
def test_the_cancel_of_the_broker_when_its_queue_is_deleted_is_a_cancelled_event() -> Result[Void]
  on = try Queues.setup()
  consumer = try Amqp.consume(on.chan, on.queue)
  other = try Amqp.open(on.connection)
  _ = try Amqp.delete_queue(other, on.queue)
  case consumer.events.recv(Queues.WAIT_MS)
    ok(Amqp.Event.Cancelled(tag)) -> try Test.eq(tag, consumer.tag)
    ok(_) -> return error("the end of the consumer is not Cancelled")
    error(e) -> return error("no event: #{e.kind}")
  end

  try Test.eq(Env.outcome(Amqp.cancel(on.chan, consumer)), "amqp.argument none")
  _ = try Amqp.declare_queue(on.chan, Env.unique("amqp-after"), exclusive: true)
  try Amqp.close(on.connection)
  ok()
end

# A channel that the caller closes ends its consumers: the reader gets `Ended`, or the events close.
def test_closing_a_channel_ends_its_consumer() -> Result[Void]
  on = try Queues.setup()
  taken = try Amqp.open(on.connection)
  consumer = try Amqp.consume(taken, on.queue)
  try Amqp.close_channel(taken)
  case consumer.events.recv(Queues.WAIT_MS)
    ok(Amqp.Event.Ended(_)) -> nil
    ok(_) -> return error("the end of the consumer is not Ended")
    error(e) -> try Test.assert(consumer.events.closed?, "no end and open events: #{e.kind}")
  end

  try Queues.finish(on)
  ok()
end

# A channel that closes with messages that it has not acked gives them back to the queue, marked `redelivered`.
def test_the_messages_of_a_consumer_that_were_not_acked_come_back_when_its_channel_closes() -> Result[Void]
  on = try Queues.setup()
  try Queues.publish(on, 3)
  taken = try Amqp.open(on.connection)
  consumer = try Amqp.consume(taken, on.queue)
  for _ in 1..3
    _ = try Queues.next(consumer)
  end

  try Queues.wait_for_messages(on, 0)
  try Amqp.close_channel(taken)
  try Queues.wait_for_messages(on, 3)
  again = try Amqp.open(on.connection)
  second = try Amqp.consume(again, on.queue)
  for _ in 1..3
    delivery = try Queues.next(second)
    try Test.eq(delivery.redelivered, true)
  end

  try Queues.finish(on)
  ok()
end

# With `no_ack` the broker takes each message as delivered: there is nothing to ack, and a tag of it is refused.
def test_a_consumer_with_no_ack_has_nothing_to_settle() -> Result[Void]
  on = try Queues.setup()
  try Queues.publish(on, 3)
  taken = try Amqp.open(on.connection)
  consumer = try Amqp.consume(taken, on.queue, no_ack: true)
  last = try Queues.next(consumer)
  _ = try Queues.next(consumer)
  _ = try Queues.next(consumer)
  try Test.eq(Env.outcome(Amqp.ack(taken, last)), "amqp.argument none")
  try Queues.wait_for_messages(on, 0)
  try Amqp.close_channel(taken)
  try Queues.finish(on)
  ok()
end

# An exclusive consumer keeps the others out: the broker closes the channel of a second consume with 403, and the
# first one goes on.
def test_an_exclusive_consumer_keeps_another_consume_out() -> Result[Void]
  on = try Queues.setup()
  consumer = try Amqp.consume(on.chan, on.queue, exclusive: true)
  other = try Amqp.open(on.connection)
  refused = Amqp.consume(other, on.queue)
  case refused
    ok(_) -> return error("a second consumer was accepted on a queue in exclusive use")
    error(e) -> try Test.eq(e.kind, "amqp.closed.access_refused")
  end

  try Queues.publish(on, 1)
  delivery = try Queues.next(consumer)
  try Amqp.ack(on.chan, delivery)
  try Amqp.cancel(on.chan, consumer)
  try Queues.finish(on)
  ok()
end

# A message that is refused without `requeue` goes to the dead-letter exchange of its queue.
def test_a_nack_without_requeue_sends_the_message_to_the_dead_letter_queue() -> Result[Void]
  on = try Queues.setup()
  work = Env.unique("amqp-work")
  _ = try Amqp.declare_queue(
    on.chan,
    work,
    arguments: {"x-dead-letter-exchange": Amqp.Value.Text(""), "x-dead-letter-routing-key": Amqp.Value.Text(on.queue)},
  )

  _ = try Amqp.publish(on.chan, "", work, Amqp.Message(body: "m1".bytes))
  consumer = try Amqp.consume(on.chan, work)
  delivery = try Queues.next(consumer)
  try Amqp.nack(on.chan, delivery, requeue: false)
  try Queues.wait_for_messages(on, 1)
  dead = (try Amqp.get(on.chan, on.queue)).unwrap!
  try Test.eq(Queues.body(dead), "m1")
  try Test.assert(dead.message.headers.get("x-death").some?, "the dead letter has no x-death header")
  try Amqp.ack(on.chan, dead)
  try Amqp.cancel(on.chan, consumer)
  _ = try Amqp.delete_queue(on.chan, work)
  try Queues.finish(on)
  ok()
end

# The retry pattern of a worker: a message that failed is refused without `requeue`, waits in a queue with a time to
# live, and goes back to the work queue when the time ends.
def test_a_refused_message_comes_back_through_a_retry_queue_after_its_time_to_live() -> Result[Void]
  on = try Queues.setup()
  retry = Env.unique("amqp-retry")
  _ = try Amqp.declare_queue(
    on.chan,
    retry,
    arguments: {
      "x-message-ttl": Amqp.Value.Int32(200),
      "x-dead-letter-exchange": Amqp.Value.Text(""),
      "x-dead-letter-routing-key": Amqp.Value.Text(on.queue),
    },
  )

  work = Env.unique("amqp-work")
  _ = try Amqp.declare_queue(
    on.chan,
    work,
    arguments: {"x-dead-letter-exchange": Amqp.Value.Text(""), "x-dead-letter-routing-key": Amqp.Value.Text(retry)},
  )

  _ = try Amqp.publish(on.chan, "", work, Amqp.Message(body: "job".bytes))
  consumer = try Amqp.consume(on.chan, work)
  first = try Queues.next(consumer)
  try Amqp.nack(on.chan, first, requeue: false)
  try Amqp.cancel(on.chan, consumer)
  again = try Amqp.consume(on.chan, on.queue)
  second = try Queues.next(again)
  try Test.eq(Queues.body(second), "job")
  try Test.assert(second.message.headers.get("x-death").some?, "the retried message has no x-death header")
  try Amqp.ack(on.chan, second)
  try Amqp.cancel(on.chan, again)
  _ = try Amqp.delete_queue(on.chan, work)
  _ = try Amqp.delete_queue(on.chan, retry)
  try Queues.finish(on)
  ok()
end

# A `get` that has no time for its answer: a proxy holds what the broker says until the call has timed out, and then
# lets it through. The message that comes late goes back to its queue (`basic.reject` with `requeue`): the queue shows
# it handed out while the answer is held, and ready again, `redelivered`, when it is let through.
def test_a_message_that_a_get_got_too_late_is_back_in_its_queue() -> Result[Void]
  on = try Queues.setup()
  url = try Env.broker()
  proxy = try Proxy.start(url)
  slow = try Amqp.connect(Env.show_on(url, proxy.host, proxy.port), Amqp.Options(rpc_timeout_ms: LATE_RPC_MS))
  chan = try Amqp.open(slow)
  try Queues.publish(on, 1)
  try Proxy.hold(proxy)
  late = Amqp.get(chan, on.queue)
  case late
    ok(_) -> return error("the get was answered while its answer was held")
    error(e) -> try Test.eq(e.kind, "amqp.timeout")
  end

  try Queues.wait_for_messages(on, 0)
  try Proxy.release(proxy)
  try Queues.wait_for_messages(on, 1)
  taker = try Amqp.open(on.connection)
  back = (try Amqp.get(taker, on.queue)).unwrap!
  try Test.eq(Queues.body(back), "m1")
  try Test.eq(back.redelivered, true)
  try Amqp.ack(taker, back)
  try Amqp.close(slow)
  try Queues.finish(on)
  ok()
end

# `get` takes one message and waits for its ack by default; the channel that closes without it gives the message back.
def test_a_message_of_get_is_acked_by_hand_and_comes_back_when_the_channel_closes() -> Result[Void]
  on = try Queues.setup()
  try Queues.publish(on, 1)
  taken = try Amqp.open(on.connection)
  got = (try Amqp.get(taken, on.queue)).unwrap!
  try Test.eq(Queues.body(got), "m1")
  try Test.eq(Env.outcome(Amqp.ack(on.chan, got)), "amqp.argument none")
  try Amqp.close_channel(taken)
  try Queues.wait_for_messages(on, 1)
  again = try Amqp.open(on.connection)
  second = (try Amqp.get(again, on.queue)).unwrap!
  try Test.eq(second.redelivered, true)
  try Amqp.ack(again, second)
  try Test.eq(try Amqp.get(again, on.queue), none)
  try Queues.finish(on)
  ok()
end

# A stream keeps what was read and acked, so a later consumer starts at any offset, and each delivery says its own. The
# prefetch is the credit: 2 messages, and the next ones come after an ack.
def test_a_consumer_reads_a_stream_from_an_offset_and_again_after_its_acks() -> Result[Void]
  on = try Queues.setup()
  try Amqp.qos(on.chan, 2)
  stream = on.with(queue: Env.unique("amqp-stream"))
  kind = {"x-queue-type": Amqp.Value.Text("stream")}
  _ = try Amqp.declare_queue(on.chan, stream.queue, durable: true, arguments: kind)
  try Queues.publish(stream, 6)
  for _ in 1..2
    consumer = try Amqp.consume(on.chan, stream.queue, arguments: {"x-stream-offset": Amqp.Value.Int64(3)})
    fourth = try Queues.next(consumer)
    fifth = try Queues.next(consumer)
    try Test.eq([place(fourth), place(fifth)], ["m4 at 3", "m5 at 4"])
    try Test.eq(consumer.events.recv(QUIET_MS).ok?, false)
    try Amqp.ack(on.chan, fifth, multiple: true)
    sixth = try Queues.next(consumer)
    try Test.eq(place(sixth), "m6 at 5")
    try Amqp.ack(on.chan, sixth)
    try Amqp.cancel(on.chan, consumer)
  end

  _ = try Amqp.delete_queue(on.chan, stream.queue)
  try Queues.finish(on)
  ok()
end

def place(delivery: Amqp.Delivery) -> String
  case delivery.message.headers.get("x-stream-offset")
    some(Amqp.Value.Int64(offset)) -> "#{Queues.body(delivery)} at #{offset}"
    _ -> "#{Queues.body(delivery)} with no offset"
  end
end
