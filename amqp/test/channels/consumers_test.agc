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

# One channel, open: id 1, serial 1.
def opened() -> Channels.State[Int]
  state = Channels.open(fresh(), 0).state
  Channels.on_method(state, 1, Frames.Method.ChannelOpenOk, NOW).unwrap!.state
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
  Channels.Call(request: method, frame: frame, reply: who, deadline: deadline)
end

# The channel with a consumer `tag` started: its consume written and its `consume-ok` read.
def started(state: Channels.State[Int], tag: String, no_ack: Bool = false) -> Channels.State[Int]
  consuming = Channels.consume(state, 1, 1, consume_of(tag, no_ack), 0, LATER, NOW).unwrap!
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
  step.ended.map { |item| "#{item.id} #{item.tag} #{item.cause.map { |cause| cause.kind }}" }
end

def answers(step: Channels.Step[Int]) -> List[String]
  step.answers.map { |answer| "#{answer.to}: #{shown(answer.outcome)}" }
end

def shown(outcome: Result[Channels.Reply]) -> String
  case outcome
    ok(Channels.Reply.Answered(method)) -> "answered #{method.name}"
    ok(Channels.Reply.Got(command)) -> "got #{command.method.name}"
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
  consuming = try Channels.consume(state, 1, 1, consume_of("c1"), 7, LATER, NOW)
  try Test.eq(consuming.tag, "c1")
  try Test.eq(written(consuming.step), ["1 BasicConsume"])

  # Until `consume-ok` there is no consumer: a message for the tag is a breach.
  try Test.eq(kind_of(Channels.on_command(consuming.step.state, 1, deliver_of("c1", 1), NOW)), CLOSE_TO)
  answered = try Channels.on_method(consuming.step.state, 1, Frames.Method.BasicConsumeOk("c1"), NOW)
  try Test.eq(answers(answered), ["7: answered BasicConsumeOk"])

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
  first = try Channels.consume(state, 1, 1, consume_of(""), 0, LATER, NOW)
  second = try Channels.consume(first.step.state, 1, 1, consume_of(""), 1, LATER, NOW)
  try Test.eq(first.tag != second.tag, true)
  try Test.eq(written(second.step), [])

  named = try Channels.consume(second.step.state, 1, 1, consume_of("mine"), 2, LATER, NOW)
  try Test.eq(
    kind_of(Channels.consume(named.step.state, 1, 1, consume_of("mine"), 3, LATER, NOW)),
    "amqp.argument none",
  )

  try Test.eq(
    kind_of(Channels.consume(named.step.state, 1, 1, consume_of(first.tag), 3, LATER, NOW)),
    "amqp.argument none",
  )

  try Test.eq(
    kind_of(Channels.consume(state, 1, 1, consume_of("c", nowait: true), 0, LATER, NOW)),
    "amqp.argument none",
  )

  try Test.eq(kind_of(Channels.consume(state, 1, 9, consume_of("c"), 0, LATER, NOW)), "amqp.closed.channel none")

  # A consumer that started keeps its tag taken.
  running = started(state, "c1")
  Test.eq(kind_of(Channels.consume(running, 1, 1, consume_of("c1"), 0, LATER, NOW)), "amqp.argument none")
end

def test_a_cancel_of_the_broker_ends_the_consumer_and_is_answered_unless_it_says_nowait() -> Result[Void]
  state = started(opened(), "c1")
  asked = try Channels.on_method(
    state,
    1,
    Frames.Method.BasicCancel(Frames.Cancel(consumer_tag: "c1", nowait: false)),
    NOW,
  )

  try Test.eq(ended(asked), ["1 c1 none"])
  try Test.eq(written(asked), ["1 BasicCancelOk c1"])

  quiet = try Channels.on_method(
    state,
    1,
    Frames.Method.BasicCancel(Frames.Cancel(consumer_tag: "c1", nowait: true)),
    NOW,
  )

  try Test.eq(ended(quiet), ["1 c1 none"])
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

def test_what_arrives_for_a_consumer_being_cancelled_goes_back_to_its_queue_unless_it_needs_no_ack() -> Result[Void]
  state = opened()
  state = started(state, "acks")
  state = started(state, "quiet", true)
  cancel = Channels.cancel(state, 1, 1, "acks", 4, LATER, NOW)
  try Test.eq(written(cancel), ["1 BasicCancel"])
  other = Channels.cancel(cancel.state, 1, 1, "quiet", 5, LATER, NOW)

  # The cancel of "acks" is written; the one of "quiet" waits behind it, so "quiet" still takes its messages.
  try Test.eq(
    delivered(try Channels.on_command(other.state, 1, deliver_of("quiet", 8), NOW)),
    ["1 quiet 8 redelivered false"],
  )

  rejected = try Channels.on_command(other.state, 1, deliver_of("acks", 9), NOW)
  try Test.eq(written(rejected), ["1 BasicReject 9 requeue true"])
  try Test.eq(delivered(rejected), [])

  # The answer ends the consumer, and writes the cancel of the next one, which then drops what it was sent.
  done = try Channels.on_method(rejected.state, 1, Frames.Method.BasicCancelOk("acks"), NOW)
  try Test.eq(answers(done), ["4: answered BasicCancelOk"])
  try Test.eq(ended(done), ["1 acks none"])
  try Test.eq(written(done), ["1 BasicCancel"])
  dropped = try Channels.on_command(done.state, 1, deliver_of("quiet", 10), NOW)
  try Test.eq(written(dropped) + delivered(dropped), [])
  try Test.eq(kind_of(Channels.on_command(done.state, 1, deliver_of("acks", 11), NOW)), CLOSE_TO)

  # A cancel that gives a wrong tag back is a breach.
  Test.eq(kind_of(Channels.on_method(cancel.state, 1, Frames.Method.BasicCancelOk("other"), NOW)), CLOSE_TO)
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
  try Test.eq(ended(closed), ["1 a some(\"amqp.closed.channel\")", "1 b some(\"amqp.closed.channel\")"])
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

  try Test.eq(ended(by_broker), ["1 a some(\"amqp.closed.channel\")", "1 b some(\"amqp.closed.channel\")"])

  gone: Result[Void] = error("the socket ended", kind: "amqp.closed.connection", code: 320)
  case gone
    error(e) ->
      lost = Channels.fail_all(state, e)
      try Test.eq(ended(lost), ["1 a some(\"amqp.closed.connection\")", "1 b some(\"amqp.closed.connection\")"])
      Test.eq(
        kind_of(Channels.consume(lost.state, 1, 1, consume_of("c"), 0, LATER, NOW)),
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
