import Channels from "../../src/channels/channels"
import Content from "../../src/protocol/content"
import Methods from "../../src/protocol/methods"
import Frames from "../../src/protocol/frames"
import Wire from "../../src/protocol/wire"

# The consumers of a channel with no socket and no clock: a consume, its deliveries, the cancel from either side, the
# acks, and the `get-ok` that comes after its `get` gave up. A step is read as text, as in `channels_test.agc`.
private

NOW = 1_000
LATER = 2_000
CLOSE_TO = "amqp.protocol some(503)"

def fresh() -> Channels.State[Int]
  made: Result[Channels.State[Int]] = Channels.new(3, Frames.DEFAULT_FRAME_MAX)
  made.unwrap!
end

# One channel, open: id 1, serial 1, with no `qos` answered.
def bare() -> Channels.State[Int]
  state = Channels.open(fresh(), 0).state
  Channels.on_method(state, 1, Frames.Method.ChannelOpenOk, NOW).unwrap!.state
end

# The same with a `qos` answered, so a consume writes nothing before its own frame.
def opened() -> Channels.State[Int]
  asked = Channels.call(bare(), 1, 1, call_on(qos_of(100, false), 9, LATER), NOW)
  Channels.on_method(asked.state, 1, Frames.Method.BasicQosOk, NOW).unwrap!.state
end

def qos_of(count: Int, global: Bool) -> Frames.Method
  Frames.Method.BasicQos(Frames.Qos(prefetch_size: 0, prefetch_count: count, global: global))
end

def consume_of(tag: String, no_ack: Bool = false, nowait: Bool = false) -> Frames.Consume
  Frames.Consume(
    queue: "q",
    consumer_tag: tag,
    no_local: false,
    no_ack: no_ack,
    exclusive: false,
    nowait: nowait,
    arguments: {},
  )
end

def call_on(method: Frames.Method, who: Int, deadline: Int) -> Channels.Call[Int]
  frame = Methods.frame(1, method, Frames.DEFAULT_FRAME_MAX).unwrap!
  Channels.Call(request: method, frame: frame, reply: some(who), deadline: deadline)
end

# The channel with a consumer `tag` started: its consume written and its `consume-ok` read.
def started(state: Channels.State[Int], tag: String, no_ack: Bool = false) -> Channels.State[Int]
  consuming = Channels.consume(state, 1, 1, consume_of(tag, no_ack), 0, LATER, 100, NOW).unwrap!
  answered = Channels.on_method(consuming.step.state, 1, Frames.Method.BasicConsumeOk(consuming.tag), NOW)
  answered.unwrap!.state
end

def deliver_of(tag: String, number: Int, redelivered: Bool = false) -> Content.Command
  deliver = Frames.Deliver(consumer_tag: tag, tag: number, redelivered: redelivered, exchange: "x", routing_key: "k")
  Content.Command(
    method: Frames.Method.BasicDeliver(deliver),
    content: Content.Content(body: "hi".bytes, properties: Content.Properties()),
  )
end

def written(step: Channels.Step[Int]) -> List[String]
  step.frames.map do |bytes|
    frame = Wire.decode(bytes, Frames.DEFAULT_FRAME_MAX).unwrap!
    method = Methods.decode(frame.payload).unwrap!
    "#{frame.channel} #{describe(method)}"
  end
end

def describe(method: Frames.Method) -> String
  case method
    Frames.Method.BasicReject(reject) -> "BasicReject #{reject.tag} requeue #{reject.requeue}"
    Frames.Method.BasicAck(ack) -> "BasicAck #{ack.tag} multiple #{ack.multiple}"
    Frames.Method.BasicNack(nack) -> "BasicNack #{nack.tag} multiple #{nack.multiple} requeue #{nack.requeue}"
    Frames.Method.BasicCancelOk(tag) -> "BasicCancelOk #{tag}"
    _ -> method.name
  end
end

def delivered(step: Channels.Step[Int]) -> List[String]
  step.deliveries.map do |item|
    "#{item.id} #{item.deliver.consumer_tag} #{item.deliver.tag} redelivered #{item.deliver.redelivered}"
  end
end

def ended(step: Channels.Step[Int]) -> List[String]
  step.ended.map { |item| "#{item.id} #{item.tag} #{reason_of(item.reason)}" }
end

def reason_of(reason: Channels.Reason) -> String
  case reason
    Channels.Reason.Cancelled -> "cancelled"
    Channels.Reason.CancelledByBroker -> "by broker"
    Channels.Reason.Failed(e) -> "failed #{e.kind}"
  end
end

def answers(step: Channels.Step[Int]) -> List[String]
  step.answers.map { |answer| "#{answer.to}: #{shown(answer.outcome)}" }
end

def shown(outcome: Result[Channels.Reply]) -> String
  case outcome
    ok(Channels.Reply.Answered(method)) -> "answered #{method.name}"
    ok(Channels.Reply.Got(_, _, command)) -> "got #{command.method.name}"
    ok(Channels.Reply.Started(id, _, tag)) -> "started #{id} #{tag}"
    ok(_) -> "reply"
    error(e) -> e.kind
  end
end

def kind_of[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> "#{e.kind} #{e.code}"
  end
end

def settle(state: Channels.State[Int], method: Frames.Method) -> Result[Channels.Step[Int]]
  Channels.acknowledge(state, 1, 1, method)
end

def test_a_consume_is_a_call_whose_answer_starts_the_consumer_and_a_delivery_is_given_with_its_flag() -> Result[Void]
  state = opened()
  consuming = try Channels.consume(state, 1, 1, consume_of("c1"), 7, LATER, 100, NOW)
  try Test.eq(consuming.tag, "c1")
  try Test.eq(written(consuming.step), ["1 BasicConsume"])

  # Until `consume-ok` there is no consumer: a message for the tag is a breach.
  try Test.eq(kind_of(Channels.on_command(consuming.step.state, 1, deliver_of("c1", 1), NOW)), CLOSE_TO)
  answered = try Channels.on_method(consuming.step.state, 1, Frames.Method.BasicConsumeOk("c1"), NOW)
  try Test.eq(answers(answered), ["7: started 1 c1"])

  fresh_one = try Channels.on_command(answered.state, 1, deliver_of("c1", 1), NOW)
  try Test.eq(delivered(fresh_one), ["1 c1 1 redelivered false"])
  again = try Channels.on_command(fresh_one.state, 1, deliver_of("c1", 2, true), NOW)
  try Test.eq(delivered(again), ["1 c1 2 redelivered true"])
  try Test.eq(again.deliveries[0].content.body, "hi".bytes)

  # A tag that is not a consumer, and a `consume-ok` for another tag than the call asked for, are breaches.
  try Test.eq(kind_of(Channels.on_command(answered.state, 1, deliver_of("other", 3), NOW)), CLOSE_TO)
  Test.eq(kind_of(Channels.on_method(consuming.step.state, 1, Frames.Method.BasicConsumeOk("other"), NOW)), CLOSE_TO)
end

def test_a_consumer_tag_is_made_when_empty_and_one_in_use_or_waiting_is_an_argument_error() -> Result[Void]
  state = opened()
  first = try Channels.consume(state, 1, 1, consume_of(""), 0, LATER, 100, NOW)
  second = try Channels.consume(first.step.state, 1, 1, consume_of(""), 1, LATER, 100, NOW)
  try Test.eq(first.tag != second.tag, true)
  try Test.eq(written(second.step), [])

  named = try Channels.consume(second.step.state, 1, 1, consume_of("mine"), 2, LATER, 100, NOW)
  try Test.eq(
    kind_of(Channels.consume(named.step.state, 1, 1, consume_of("mine"), 3, LATER, 100, NOW)),
    "amqp.argument none",
  )

  try Test.eq(
    kind_of(Channels.consume(named.step.state, 1, 1, consume_of(first.tag), 3, LATER, 100, NOW)),
    "amqp.argument none",
  )

  try Test.eq(
    kind_of(Channels.consume(state, 1, 1, consume_of("c", nowait: true), 0, LATER, 100, NOW)),
    "amqp.argument none",
  )

  try Test.eq(kind_of(Channels.consume(state, 1, 9, consume_of("c"), 0, LATER, 100, NOW)), "amqp.closed.channel none")

  # A consumer that started keeps its tag taken.
  running = started(state, "c1")
  Test.eq(kind_of(Channels.consume(running, 1, 1, consume_of("c1"), 0, LATER, 100, NOW)), "amqp.argument none")
end

def test_a_cancel_of_the_broker_ends_the_consumer_and_is_answered_unless_it_says_nowait() -> Result[Void]
  state = started(opened(), "c1")
  asked = try Channels.on_method(
    state,
    1,
    Frames.Method.BasicCancel(Frames.Cancel(consumer_tag: "c1", nowait: false)),
    NOW,
  )

  try Test.eq(ended(asked), ["1 c1 by broker"])
  try Test.eq(written(asked), ["1 BasicCancelOk c1"])

  quiet = try Channels.on_method(
    state,
    1,
    Frames.Method.BasicCancel(Frames.Cancel(consumer_tag: "c1", nowait: true)),
    NOW,
  )

  try Test.eq(ended(quiet), ["1 c1 by broker"])
  try Test.eq(written(quiet), [])

  # It is over: what the broker sends for the tag then is a breach, and a cancel of ours has no consumer to cancel.
  try Test.eq(kind_of(Channels.on_command(asked.state, 1, deliver_of("c1", 1), NOW)), CLOSE_TO)
  try Test.eq(answers(Channels.cancel(asked.state, 1, 1, "c1", 5, LATER, NOW)), ["5: amqp.argument"])

  # A cancel for a tag that nobody has (the crossing of our own cancel) ends nothing and is answered the same.
  crossing = try Channels.on_method(
    asked.state,
    1,
    Frames.Method.BasicCancel(Frames.Cancel(consumer_tag: "c1", nowait: false)),
    NOW,
  )

  try Test.eq(ended(crossing), [])
  Test.eq(written(crossing), ["1 BasicCancelOk c1"])
end

# The plan of #253: after our cancel is written, what the broker had already sent is still in the channel and can be
# acked; only what comes after `cancel-ok` is a breach.
def test_a_consumer_being_cancelled_still_gets_what_was_sent_until_cancel_ok() -> Result[Void]
  state = opened()
  state = started(state, "acks")
  state = started(state, "quiet", true)
  cancel = Channels.cancel(state, 1, 1, "acks", 4, LATER, NOW)
  try Test.eq(written(cancel), ["1 BasicCancel"])
  other = Channels.cancel(cancel.state, 1, 1, "quiet", 5, LATER, NOW)

  # The cancel of "acks" is written and the one of "quiet" waits behind it: both are given what comes.
  taken = try Channels.on_command(other.state, 1, deliver_of("acks", 9), NOW)
  try Test.eq(delivered(taken), ["1 acks 9 redelivered false"])
  try Test.eq(written(taken), [])
  try Test.eq(kind_of(settle(taken.state, Frames.Method.BasicAck(Frames.Ack(tag: 9, multiple: false)))), "ok")
  try Test.eq(
    delivered(try Channels.on_command(other.state, 1, deliver_of("quiet", 8), NOW)),
    ["1 quiet 8 redelivered false"],
  )

  # The answer ends the consumer and writes the cancel of the next one, which is given what was sent as well.
  done = try Channels.on_method(taken.state, 1, Frames.Method.BasicCancelOk("acks"), NOW)
  try Test.eq(answers(done), ["4: answered BasicCancelOk"])
  try Test.eq(ended(done), ["1 acks cancelled"])
  try Test.eq(written(done), ["1 BasicCancel"])
  last = try Channels.on_command(done.state, 1, deliver_of("quiet", 10), NOW)
  try Test.eq(delivered(last), ["1 quiet 10 redelivered false"])

  # After `cancel-ok` nothing comes for the tag, and a tag that was not acked still can be (it is the channel's).
  try Test.eq(kind_of(Channels.on_command(done.state, 1, deliver_of("acks", 11), NOW)), CLOSE_TO)
  try Test.eq(kind_of(settle(done.state, Frames.Method.BasicAck(Frames.Ack(tag: 9, multiple: false)))), "ok")

  # A cancel that gives a wrong tag back is a breach.
  try Test.eq(kind_of(Channels.on_method(cancel.state, 1, Frames.Method.BasicCancelOk("other"), NOW)), CLOSE_TO)

  # A second cancel of a consumer that is being cancelled, written or waiting, is an argument error.
  try Test.eq(answers(Channels.cancel(cancel.state, 1, 1, "acks", 6, LATER, NOW)), ["6: amqp.argument"])
  Test.eq(answers(Channels.cancel(other.state, 1, 1, "quiet", 7, LATER, NOW)), ["7: amqp.argument"])
end

# Our cancel is in flight and the broker cancels the same consumer: the consumer ends once, by the broker, and our
# `cancel-ok` is the answer of our call, with nothing to end.
def test_a_cancel_of_ours_that_crosses_the_cancel_of_the_broker_ends_the_consumer_once() -> Result[Void]
  state = started(opened(), "c1")
  ours = Channels.cancel(state, 1, 1, "c1", 4, LATER, NOW)
  theirs = try Channels.on_method(
    ours.state,
    1,
    Frames.Method.BasicCancel(Frames.Cancel(consumer_tag: "c1", nowait: true)),
    NOW,
  )

  try Test.eq(ended(theirs), ["1 c1 by broker"])
  answered = try Channels.on_method(theirs.state, 1, Frames.Method.BasicCancelOk("c1"), NOW)
  try Test.eq(answers(answered), ["4: answered BasicCancelOk"])
  try Test.eq(ended(answered), [])
  Test.eq(kind_of(Channels.on_command(answered.state, 1, deliver_of("c1", 1), NOW)), CLOSE_TO)
end

# A `consume-ok` that comes when nobody waits for it any more starts a consumer that nobody takes: its caller is told
# `amqp.timeout`, `basic.cancel` is written, and what the broker sent before it answers is held, and goes back to its
# queue (`basic.reject` with `requeue`) when `cancel-ok` comes, so the broker cannot hand it to the same consumer
# again (it is lost with `no_ack`, which cannot be saved). The consumer ends with no `Ended`: no caller knew it.
def test_a_consume_ok_that_comes_after_the_caller_left_cancels_the_consumer_and_sends_its_messages_back() -> Result[Void]
  state = opened()
  acks = try Channels.consume(state, 1, 1, consume_of("acks"), 3, NOW + 10, 100, NOW)
  late = try Channels.on_method(acks.step.state, 1, Frames.Method.BasicConsumeOk("acks"), NOW + 10)
  try Test.eq(answers(late), ["3: amqp.timeout"])
  try Test.eq(written(late), ["1 BasicCancel"])

  first = try Channels.on_command(late.state, 1, deliver_of("acks", 5), NOW + 11)
  back = try Channels.on_command(first.state, 1, deliver_of("acks", 6), NOW + 11)
  try Test.eq(written(first) + written(back), [])
  try Test.eq(delivered(back), [])
  try Test.eq(
    kind_of(settle(back.state, Frames.Method.BasicAck(Frames.Ack(tag: 5, multiple: false)))),
    "amqp.argument none",
  )

  # The channel ends with the consumer held: the broker puts its messages back, and no caller is told.
  closed = Channels.close(back.state, 1, 1, none)
  try Test.eq(ended(closed), [])

  done = try Channels.on_method(back.state, 1, Frames.Method.BasicCancelOk("acks"), NOW + 12)
  try Test.eq(answers(done), [])
  try Test.eq(ended(done), [])
  try Test.eq(written(done), ["1 BasicReject 5 requeue true", "1 BasicReject 6 requeue true"])
  try Test.eq(kind_of(Channels.on_command(done.state, 1, deliver_of("acks", 6), NOW)), CLOSE_TO)

  # With `no_ack` the message is lost: nothing to write. A cancel behind another call waits for it.
  quiet = try Channels.consume(state, 1, 1, consume_of("quiet", true), 3, NOW + 10, 100, NOW)
  behind = Channels.call(quiet.step.state, 1, 1, call_on(get_for(true), 8, LATER), NOW)
  gone = try Channels.on_method(behind.state, 1, Frames.Method.BasicConsumeOk("quiet"), NOW + 10)
  try Test.eq(written(gone), ["1 BasicGet"])
  dropped = try Channels.on_command(gone.state, 1, deliver_of("quiet", 7), NOW + 11)
  try Test.eq(written(dropped) + delivered(dropped), [])
  empty = try Channels.on_method(dropped.state, 1, Frames.Method.BasicGetEmpty, NOW + 12)
  try Test.eq(written(empty), ["1 BasicCancel"])

  # A cancel of it is answered at once, as the one of the session is on its way.
  Test.eq(answers(Channels.cancel(late.state, 1, 1, "acks", 9, LATER, NOW)), ["9: answered BasicCancelOk"])
end

# The same for a `consume-ok` that was in time but whose caller was gone when the session gave it (`untaken`), and
# for a `get-ok`: the message goes back, unless the get had `no_ack`.
def test_an_answer_that_its_caller_did_not_take_leaves_nothing_with_the_broker() -> Result[Void]
  state = opened()
  consuming = try Channels.consume(state, 1, 1, consume_of("c1"), 3, LATER, 100, NOW)
  answered = try Channels.on_method(consuming.step.state, 1, Frames.Method.BasicConsumeOk("c1"), NOW)
  try Test.eq(answers(answered), ["3: started 1 c1"])
  left = Channels.untaken(answered.state, answered.answers[0])
  try Test.eq(written(left), ["1 BasicCancel"])
  back = try Channels.on_command(left.state, 1, deliver_of("c1", 4), NOW)
  try Test.eq(written(back), [])
  cancelled = try Channels.on_method(back.state, 1, Frames.Method.BasicCancelOk("c1"), NOW)
  try Test.eq(written(cancelled), ["1 BasicReject 4 requeue true"])

  asked = Channels.call(state, 1, 1, call_on(get_for(false), 3, LATER), NOW)
  got = try Channels.on_command(asked.state, 1, get_ok_command(21), NOW)
  gone = Channels.untaken(got.state, got.answers[0])
  try Test.eq(written(gone), ["1 BasicReject 21 requeue true"])
  try Test.eq(
    kind_of(settle(gone.state, Frames.Method.BasicAck(Frames.Ack(tag: 21, multiple: false)))),
    "amqp.argument none",
  )

  quiet = Channels.call(state, 1, 1, call_on(get_for(true), 3, LATER), NOW)
  taken = try Channels.on_command(quiet.state, 1, get_ok_command(22), NOW)
  Test.eq(written(Channels.untaken(taken.state, taken.answers[0])), [])
end

# Two consumers on one channel: `c2` has the tags `waiting` and `acks` is an orphan that holds `held` (its cancel is
# in flight).
def with_orphan(held: Int, waiting: List[Int]) -> Channels.State[Int]
  state = started(opened(), "c2")
  for number in waiting
    state = Channels.on_command(state, 1, deliver_of("c2", number), NOW).unwrap!.state
  end

  acks = Channels.consume(state, 1, 1, consume_of("acks"), 3, NOW + 10, 100, NOW).unwrap!
  late = Channels.on_method(acks.step.state, 1, Frames.Method.BasicConsumeOk("acks"), NOW + 10).unwrap!
  Channels.on_command(late.state, 1, deliver_of("acks", held), NOW + 11).unwrap!.state
end

# An ack of all up to a tag must not settle the tag that an orphan holds, or its `reject` at `cancel-ok` closes the
# channel (406): the tags that wait are settled one by one. When no held tag is covered, the method is written
# as given.
def test_a_multiple_ack_or_nack_does_not_cover_the_tag_that_an_orphan_holds() -> Result[Void]
  state = with_orphan(5, [7, 8])
  ack = try settle(state, Frames.Method.BasicAck(Frames.Ack(tag: 8, multiple: true)))
  try Test.eq(written(ack), ["1 BasicAck 7 multiple false", "1 BasicAck 8 multiple false"])
  done = try Channels.on_method(ack.state, 1, Frames.Method.BasicCancelOk("acks"), NOW + 12)
  try Test.eq(written(done), ["1 BasicReject 5 requeue true"])

  nack = try settle(state, Frames.Method.BasicNack(Frames.Nack(tag: 8, multiple: true, requeue: false)))
  try Test.eq(
    written(nack),
    ["1 BasicNack 7 multiple false requeue false", "1 BasicNack 8 multiple false requeue false"],
  )

  all = try settle(state, Frames.Method.BasicAck(Frames.Ack(tag: 0, multiple: true)))
  try Test.eq(written(all), ["1 BasicAck 7 multiple false", "1 BasicAck 8 multiple false"])
  last = try Channels.on_method(all.state, 1, Frames.Method.BasicCancelOk("acks"), NOW + 12)
  try Test.eq(written(last), ["1 BasicReject 5 requeue true"])

  above = try settle(with_orphan(20, [7, 8]), Frames.Method.BasicAck(Frames.Ack(tag: 8, multiple: true)))
  Test.eq(written(above), ["1 BasicAck 8 multiple true"])
end

# A held tag between two waiting ones is skipped, and a nack keeps its `requeue`, with the tag 0 too.
def test_a_held_tag_between_waiting_ones_is_skipped_and_a_nack_keeps_its_requeue() -> Result[Void]
  state = with_orphan(5, [7, 8])
  between = try settle(with_orphan(8, [7, 9]), Frames.Method.BasicAck(Frames.Ack(tag: 9, multiple: true)))
  try Test.eq(written(between), ["1 BasicAck 7 multiple false", "1 BasicAck 9 multiple false"])
  freed = try Channels.on_method(between.state, 1, Frames.Method.BasicCancelOk("acks"), NOW + 12)
  try Test.eq(written(freed), ["1 BasicReject 8 requeue true"])

  requeued = try settle(state, Frames.Method.BasicNack(Frames.Nack(tag: 8, multiple: true, requeue: true)))
  try Test.eq(
    written(requeued),
    ["1 BasicNack 7 multiple false requeue true", "1 BasicNack 8 multiple false requeue true"],
  )

  zero = try settle(state, Frames.Method.BasicNack(Frames.Nack(tag: 0, multiple: true, requeue: false)))
  Test.eq(written(zero), ["1 BasicNack 7 multiple false requeue false", "1 BasicNack 8 multiple false requeue false"])
end

# The broker cancels an orphan that holds tags: `cancel-ok`, then the rejects, and no `Ended`. Our own cancel, which is
# queued, is answered by a `cancel-ok` that rejects nothing more and tells nobody.
def test_a_cancel_of_the_broker_puts_back_what_an_orphan_holds() -> Result[Void]
  state = with_orphan(5, [7, 8])
  theirs = try Channels.on_method(
    state,
    1,
    Frames.Method.BasicCancel(Frames.Cancel(consumer_tag: "acks", nowait: false)),
    NOW + 12,
  )

  try Test.eq(written(theirs), ["1 BasicCancelOk acks", "1 BasicReject 5 requeue true"])
  try Test.eq(ended(theirs), [])
  ours = try Channels.on_method(theirs.state, 1, Frames.Method.BasicCancelOk("acks"), NOW + 13)
  try Test.eq(written(ours), [])
  try Test.eq(answers(ours), [])
  Test.eq(ended(ours), [])
end

# A message that its consumer cannot take (its events are full): it goes back to its queue and its tag no longer waits,
# the consumer is cancelled as one that nobody takes, and what comes before `cancel-ok` is held and put back at it. The
# consumer is told to the session as dropped, for it to forget what it set up. With `no_ack` the message is lost.
def test_a_message_that_the_consumer_cannot_take_goes_back_and_the_consumer_is_cancelled() -> Result[Void]
  state = started(started(opened(), "acks"), "quiet", true)
  first = try Channels.on_command(state, 1, deliver_of("acks", 5), NOW)
  unread = Channels.unread(first.state, 1, first.deliveries[0], [], NOW)
  try Test.eq(written(unread), ["1 BasicReject 5 requeue true", "1 BasicCancel"])
  try Test.eq(unread.dropped.map { |gone| "#{gone.id} #{gone.tag}" }, ["1 acks"])
  try Test.eq(
    kind_of(settle(unread.state, Frames.Method.BasicAck(Frames.Ack(tag: 5, multiple: false)))),
    "amqp.argument none",
  )

  more = try Channels.on_command(unread.state, 1, deliver_of("acks", 6), NOW)
  try Test.eq(written(more) + delivered(more), [])
  done = try Channels.on_method(more.state, 1, Frames.Method.BasicCancelOk("acks"), NOW)
  try Test.eq(written(done), ["1 BasicReject 6 requeue true"])
  try Test.eq(ended(done), [])

  quiet = try Channels.on_command(state, 1, deliver_of("quiet", 7), NOW)
  Test.eq(written(Channels.unread(quiet.state, 1, quiet.deliveries[0], [], NOW)), ["1 BasicCancel"])
end

# A channel gets `basic.qos` 100 before its first consumer unless a `qos` of the channel (not `global`) was answered:
# what is queued or dropped for its time does not count, and a retry of the consume sends no second one while one is
# queued.
def test_a_consume_sets_the_default_prefetch_until_a_qos_of_the_channel_is_answered() -> Result[Void]
  first = try Channels.consume(bare(), 1, 1, consume_of("c1"), 1, LATER, 100, NOW)
  try Test.eq(written(first.step), ["1 BasicQos"])
  second = try Channels.consume(first.step.state, 1, 1, consume_of("c2"), 2, LATER, 100, NOW)
  try Test.eq(written(second.step), [])
  qos_ok = try Channels.on_method(second.step.state, 1, Frames.Method.BasicQosOk, NOW)
  try Test.eq(written(qos_ok), ["1 BasicConsume"])
  one_ok = try Channels.on_method(qos_ok.state, 1, Frames.Method.BasicConsumeOk("c1"), NOW)
  try Test.eq(written(one_ok), ["1 BasicConsume"])
  two_ok = try Channels.on_method(one_ok.state, 1, Frames.Method.BasicConsumeOk("c2"), NOW)
  third = try Channels.consume(two_ok.state, 1, 1, consume_of("c3"), 3, LATER, 100, NOW)
  try Test.eq(written(third.step), ["1 BasicConsume"])

  # The two frames wait behind a call that is not answered in the time of the consume: they are dropped, and
  # nothing was
  # answered for the channel, so the next consume writes the `qos` again.
  slow = Channels.call(bare(), 1, 1, call_on(get_for(true), 5, LATER), NOW)
  late = try Channels.consume(slow.state, 1, 1, consume_of("c1"), 6, NOW + 10, 100, NOW)
  try Test.eq(written(late.step), [])
  dropped = try Channels.on_method(late.step.state, 1, Frames.Method.BasicGetEmpty, NOW + 20)
  try Test.eq(written(dropped), [])
  again = try Channels.consume(dropped.state, 1, 1, consume_of("c1"), 7, LATER, 100, NOW + 21)
  try Test.eq(written(again.step), ["1 BasicQos"])
  try Test.eq(Channels.consumer?(again.step.state, 1, "c1"), true)
  Test.eq(Channels.consumer?(dropped.state, 1, "c1"), false)
end

def answered_qos(count: Int, global: Bool) -> Channels.State[Int]
  asked = Channels.call(bare(), 1, 1, call_on(qos_of(count, global), 9, LATER), NOW)
  Channels.on_method(asked.state, 1, Frames.Method.BasicQosOk, NOW).unwrap!.state
end

# The prefetch of a consumer is what the broker had answered when it answered the `consume` (it answers in order): a
# `qos` that was in flight when the consume was queued counts, and one with `global` raises it without deciding the
# default, which still goes out.
def test_the_prefetch_of_a_consumer_is_what_the_broker_answered_before_its_consume_ok() -> Result[Void]
  seven = try Channels.consume(answered_qos(7, false), 1, 1, consume_of("c"), 1, LATER, 100, NOW)
  try Test.eq(written(seven.step), ["1 BasicConsume"])
  try Test.eq(Channels.prefetch_of(seven.step.state, 1, 100), 7)
  try Test.eq(Channels.prefetch_of(answered_qos(0, false), 1, 100), 0)
  try Test.eq(Channels.prefetch_of(bare(), 1, 100), 100)
  try Test.eq(Channels.prefetch_of(bare(), 9, 100), 100)

  # `qos(10)` answered, then `qos(500)` in flight: the consume waits behind it, and the answer is the one that counts.
  slow = Channels.call(answered_qos(10, false), 1, 1, call_on(qos_of(500, false), 7, LATER), NOW)
  waiting = try Channels.consume(slow.state, 1, 1, consume_of("c"), 8, LATER, 100, NOW)
  try Test.eq(written(waiting.step), [])
  try Test.eq(Channels.prefetch_of(waiting.step.state, 1, 100), 10)
  answered = try Channels.on_method(waiting.step.state, 1, Frames.Method.BasicQosOk, NOW)
  try Test.eq(Channels.prefetch_of(answered.state, 1, 100), 500)

  wide = try Channels.consume(answered_qos(500, true), 1, 1, consume_of("c"), 1, LATER, 100, NOW)
  try Test.eq(written(wide.step), ["1 BasicQos"])
  one = try Channels.on_method(wide.step.state, 1, Frames.Method.BasicQosOk, NOW)
  try Test.eq(Channels.prefetch_of(one.state, 1, 100), 500)
  try Test.eq(Channels.prefetch_of(answered_qos(0, true), 1, 100), 0)
  stale = Channels.consume(answered_qos(7, false), 1, 2, consume_of("c"), 1, LATER, 100, NOW)
  Test.eq(kind_of(stale), "amqp.closed.channel none")
end

# A consumer whose events are full while our cancel is in flight is not cancelled twice, and the tags that its events
# held go back with the message: a `cancel` of it is `ok` at once, and a second one of a consumer being cancelled
# by the
# caller is still an argument error.
def test_an_overflow_rejects_the_buffered_tags_and_never_cancels_a_consumer_twice() -> Result[Void]
  state = started(opened(), "acks")
  with_two = (try Channels.on_command(state, 1, deliver_of("acks", 1), NOW)).state
  with_both = (try Channels.on_command(with_two, 1, deliver_of("acks", 2), NOW)).state
  third = try Channels.on_command(with_both, 1, deliver_of("acks", 3), NOW)
  unread = Channels.unread(third.state, 1, third.deliveries[0], [1, 2], NOW)
  try Test.eq(
    written(unread),
    ["1 BasicReject 3 requeue true", "1 BasicReject 1 requeue true", "1 BasicReject 2 requeue true", "1 BasicCancel"],
  )

  try Test.eq(
    kind_of(settle(unread.state, Frames.Method.BasicAck(Frames.Ack(tag: 1, multiple: false)))),
    "amqp.argument none",
  )

  answered = Channels.cancel(unread.state, 1, 1, "acks", 4, LATER, NOW)
  try Test.eq(answered.frames.size, 0)
  try Test.eq(answered.answers.size, 1)

  # The caller cancelled first: the overflow does not write a second cancel.
  cancelling = Channels.cancel(started(opened(), "acks"), 1, 1, "acks", 5, LATER, NOW)
  delivered = try Channels.on_command(cancelling.state, 1, deliver_of("acks", 9), NOW)
  again = Channels.unread(delivered.state, 1, delivered.deliveries[0], [], NOW)
  Test.eq(written(again), ["1 BasicReject 9 requeue true"])
end

def test_a_delivery_tag_is_settled_once_and_multiple_settles_all_up_to_it() -> Result[Void]
  state = started(started(opened(), "c1"), "noack", true)
  for number in [1, 2, 3, 4]
    state = (try Channels.on_command(state, 1, deliver_of("c1", number), NOW)).state
  end

  state = (try Channels.on_command(state, 1, deliver_of("noack", 5), NOW)).state
  acked = try settle(state, Frames.Method.BasicAck(Frames.Ack(tag: 2, multiple: false)))
  try Test.eq(written(acked), ["1 BasicAck 2 multiple false"])

  # 2 is settled: again is an argument error and nothing is written; so is the tag of a consumer with no_ack.
  try Test.eq(
    kind_of(settle(acked.state, Frames.Method.BasicAck(Frames.Ack(tag: 2, multiple: false)))),
    "amqp.argument none",
  )

  try Test.eq(
    kind_of(settle(acked.state, Frames.Method.BasicAck(Frames.Ack(tag: 5, multiple: false)))),
    "amqp.argument none",
  )

  try Test.eq(
    kind_of(settle(acked.state, Frames.Method.BasicAck(Frames.Ack(tag: 9, multiple: true)))),
    "amqp.argument none",
  )

  nacked = try settle(acked.state, Frames.Method.BasicNack(Frames.Nack(tag: 3, multiple: true, requeue: true)))
  try Test.eq(written(nacked), ["1 BasicNack 3 multiple true requeue true"])
  try Test.eq(
    kind_of(settle(nacked.state, Frames.Method.BasicAck(Frames.Ack(tag: 1, multiple: false)))),
    "amqp.argument none",
  )

  rejected = try settle(nacked.state, Frames.Method.BasicReject(Frames.Reject(tag: 4, requeue: false)))
  try Test.eq(written(rejected), ["1 BasicReject 4 requeue false"])
  try Test.eq(kind_of(settle(rejected.state, Frames.Method.BasicAck(Frames.Ack(tag: 0, multiple: true)))), "ok")

  # The tag 0 with `multiple` settles everything that waits, and a method that does not settle is refused.
  all = try settle(state, Frames.Method.BasicAck(Frames.Ack(tag: 0, multiple: true)))
  try Test.eq(
    kind_of(settle(all.state, Frames.Method.BasicAck(Frames.Ack(tag: 1, multiple: false)))),
    "amqp.argument none",
  )

  Test.eq(kind_of(settle(state, Frames.Method.ConfirmSelect)), "amqp.argument none")
end

def test_the_end_of_a_channel_or_a_connection_ends_every_consumer_with_its_error_and_forgets_its_tags() -> Result[Void]
  state = started(started(opened(), "a"), "b")
  state = (try Channels.on_command(state, 1, deliver_of("a", 1), NOW)).state

  closed = Channels.close(state, 1, 1, none)
  try Test.eq(ended(closed), ["1 a failed amqp.closed.channel", "1 b failed amqp.closed.channel"])
  try Test.eq(
    kind_of(settle(closed.state, Frames.Method.BasicAck(Frames.Ack(tag: 1, multiple: false)))),
    "amqp.closed.channel none",
  )

  by_broker = try Channels.on_method(
    state,
    1,
    Frames.Method.ChannelClose(Frames.Close(code: 404, text: "NOT_FOUND", class_id: 60, method_id: 20)),
    NOW,
  )

  try Test.eq(ended(by_broker), ["1 a failed amqp.closed.channel", "1 b failed amqp.closed.channel"])

  gone: Result[Void] = error("the socket ended", kind: "amqp.closed.connection", code: 320)
  case gone
    error(e) ->
      lost = Channels.fail_all(state, e)
      try Test.eq(ended(lost), ["1 a failed amqp.closed.connection", "1 b failed amqp.closed.connection"])
      Test.eq(
        kind_of(Channels.consume(lost.state, 1, 1, consume_of("c"), 0, LATER, 100, NOW)),
        "amqp.closed.channel some(320)",
      )
    ok(_) -> ok()
  end
end

def get_for(no_ack: Bool) -> Frames.Method = Frames.Method.BasicGet(Frames.Get(queue: "q", no_ack: no_ack))

def get_ok_command(tag: Int) -> Content.Command
  found = Frames.GetOk(tag: tag, redelivered: false, exchange: "x", routing_key: "k", messages: 0)
  Content.Command(
    method: Frames.Method.BasicGetOk(found),
    content: Content.Content(body: "hi".bytes, properties: Content.Properties()),
  )
end

def test_a_get_ok_that_comes_after_its_get_gave_up_goes_back_to_its_queue_and_one_in_time_waits_for_its_ack() -> Result[Void]
  state = opened()
  asked = Channels.call(state, 1, 1, call_on(get_for(false), 3, LATER), NOW)
  behind = Channels.call(asked.state, 1, 1, call_on(get_for(true), 4, LATER + 5_000), NOW)

  # In time, with an ack to give: the caller has the message and the tag waits for its ack.
  in_time = try Channels.on_command(behind.state, 1, get_ok_command(11), LATER - 1)
  try Test.eq(answers(in_time), ["3: got BasicGetOk"])
  try Test.eq(written(in_time), ["1 BasicGet"])
  try Test.eq(kind_of(settle(in_time.state, Frames.Method.BasicAck(Frames.Ack(tag: 11, multiple: false)))), "ok")

  # Late: the caller is told it timed out, the message is not given, and `basic.reject` with requeue goes out first.
  late = try Channels.on_command(behind.state, 1, get_ok_command(12), LATER)
  try Test.eq(answers(late), ["3: amqp.timeout"])
  try Test.eq(written(late), ["1 BasicReject 12 requeue true", "1 BasicGet"])
  try Test.eq(
    kind_of(settle(late.state, Frames.Method.BasicAck(Frames.Ack(tag: 12, multiple: false)))),
    "amqp.argument none",
  )

  # With `no_ack` the broker took it as delivered: nothing can be saved, and nothing is written.
  quiet = Channels.call(state, 1, 1, call_on(get_for(true), 5, NOW + 10), NOW)
  lost = try Channels.on_command(quiet.state, 1, get_ok_command(13), NOW + 10)
  try Test.eq(answers(lost), ["5: amqp.timeout"])
  Test.eq(written(lost), [])
end

def test_qos_is_a_call_of_the_channel_answered_by_qos_ok() -> Result[Void]
  state = opened()
  qos = Frames.Method.BasicQos(Frames.Qos(prefetch_size: 0, prefetch_count: 10, global: false))
  asked = Channels.call(state, 1, 1, call_on(qos, 6, LATER), NOW)
  try Test.eq(written(asked), ["1 BasicQos"])
  done = try Channels.on_method(asked.state, 1, Frames.Method.BasicQosOk, NOW)
  Test.eq(answers(done), ["6: answered BasicQosOk"])
end
