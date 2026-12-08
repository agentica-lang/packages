import Channels from "../../src/channels/channels"
import Confirms from "../../src/channels/confirms"
import Content from "../../src/protocol/content"
import Methods from "../../src/protocol/methods"
import Frames from "../../src/protocol/frames"

# The confirms of a channel inside the rules of the channels, with no socket and no clock: the time is an
# argument. A caller is a number. The tracker itself is proven in confirms_test.agc; these tests prove how
# the channel routes what the broker says to it and what its callers are told.
private

LIMIT = 3
NOW = 1_000
LATER = 2_000
BROKER_BAD = Frames.Close(code: 404, text: "NOT_FOUND - no exchange 'x'", class_id: 60, method_id: 40)

def fresh(confirm_limit: Int = 10) -> Channels.State[Int]
  made: Result[Channels.State[Int]] = Channels.new(LIMIT, Frames.DEFAULT_FRAME_MAX, confirm_limit)
  made.unwrap!
end

def kind_of[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> "#{e.kind} #{e.code}"
  end
end

def show(outcome: Result[Channels.Reply]) -> String
  case outcome
    ok(Channels.Reply.Settled(Confirms.Outcome.Acked)) -> "acked"
    ok(Channels.Reply.Settled(Confirms.Outcome.Nacked)) -> "nacked"
    ok(Channels.Reply.Settled(Confirms.Outcome.Returned(returned))) -> "returned #{returned.code}"
    ok(Channels.Reply.SettledAll(_, all)) -> "settled all #{all.keys}"
    ok(_) -> "another reply"
    error(e) -> "#{e.kind} #{e.code} cause #{e.cause.map { |cause| cause.kind }.unwrap_or("none")}"
  end
end

def answers(step: Channels.Step[Int]) -> List[String]
  step.answers.map { |answer| "#{answer.to}: #{show(answer.outcome)}" }
end

def publication(mandatory: Bool = false) -> Frames.Publication
  Frames.Publication(exchange: "x", routing_key: "k1", mandatory: mandatory)
end

def unroutable() -> Frames.Return = Frames.Return(code: 312, text: "NO_ROUTE", exchange: "x", routing_key: "k1")

def select_call() -> Channels.Call[Int]
  frame = Methods.frame(1, Frames.Method.ConfirmSelect, Frames.DEFAULT_FRAME_MAX).unwrap!
  Channels.Call(request: Frames.Method.ConfirmSelect, frame: frame, reply: some(0), deadline: LATER)
end

# One channel, open, with the call of `confirm.select` in flight when `answer` is false.
def selecting(answer: Bool, confirm_limit: Int = 10) -> Channels.State[Int]
  state = Channels.open(fresh(confirm_limit), 0).state
  state = Channels.on_method(state, 1, Frames.Method.ChannelOpenOk, NOW).unwrap!.state
  state = Channels.call(state, 1, 1, select_call(), NOW).state
  return state if not answer

  Channels.on_method(state, 1, Frames.Method.ConfirmSelectOk, NOW).unwrap!.state
end

# The state after `count` publishes (the second one `mandatory`, the others not).
def published(state: Channels.State[Int], count: Int) -> Channels.State[Int]
  for n in 1..count
    numbered = Channels.publish(state, 1, 1, publication(n == 2), Content.Properties()).unwrap!.unwrap!
    state = numbered.state
  end

  state
end

def published2(state: Channels.State[Int]) -> Channels.State[Int]
  Channels.publish(state, 1, 1, publication(), Content.Properties()).unwrap!.unwrap!.state
end

def waiting(state: Channels.State[Int], number: Int, who: Int, deadline: Int = LATER) -> Channels.State[Int]
  Channels.await(state, 1, 1, number, who, deadline).state
end

def ack(state: Channels.State[Int], tag: Int, multiple: Bool = false) -> Result[Channels.Step[Int]]
  Channels.on_method(state, 1, Frames.Method.BasicAck(Frames.Ack(tag: tag, multiple: multiple)), NOW)
end

def nack(state: Channels.State[Int], tag: Int, multiple: Bool = false) -> Result[Channels.Step[Int]]
  nacked = Frames.Nack(tag: tag, multiple: multiple, requeue: false)
  Channels.on_method(state, 1, Frames.Method.BasicNack(nacked), NOW)
end

def returned_with(headers: Optional[Map[String, Frames.Value]]) -> Content.Command
  properties = Content.Properties(headers: headers)
  Content.Command(
    method: Frames.Method.BasicReturn(unroutable()),
    content: Content.Content(body: "back".bytes, properties: properties),
  )
end

def returned(number: Int) -> Content.Command
  returned_with(some({Confirms.PUBLISH_NUMBER_HEADER: Frames.Value.Int64(number)}))
end

# A publish has no number until the channel is in confirm mode, and no `mandatory` publish is possible
# before it. While the call of `confirm.select` has no answer the publish waits (none): the broker numbers
# what it reads after that call, so a message written then needs its number. A second `confirm.select`, on a
# channel in confirm mode, does not stop the publishes. The number of a `mandatory` publish goes into its
# headers.
def test_a_channel_numbers_its_publishes_after_confirm_select_and_a_mandatory_one_needs_it() -> Result[Void]
  state = selecting(false)
  early = Channels.publish(
    Channels.close(selecting(false), 1, 1, none).state,
    1,
    1,
    publication(),
    Content.Properties(),
  )

  try Test.eq(kind_of(early), "amqp.closed.channel none")
  waits = try Channels.publish(state, 1, 1, publication(), Content.Properties())
  try Test.eq(waits.none?, true)

  # Before the first `confirm.select` is sent a publish has no number and `mandatory` is refused.
  open = Channels.open(fresh(), 0).state
  open = Channels.on_method(open, 1, Frames.Method.ChannelOpenOk, NOW).unwrap!.state
  plain = (try Channels.publish(open, 1, 1, publication(), Content.Properties())).unwrap!
  try Test.eq(plain.number, none)
  try Test.eq(kind_of(Channels.publish(open, 1, 1, publication(true), Content.Properties())), "amqp.argument none")

  answered = selecting(true)
  first = (try Channels.publish(answered, 1, 1, publication(), Content.Properties())).unwrap!
  second = (try Channels.publish(first.state, 1, 1, publication(true), Content.Properties())).unwrap!
  try Test.eq([first.number, second.number], [some(1), some(2)])
  try Test.eq(first.properties, Content.Properties())
  try Test.eq(second.properties.headers, some({Confirms.PUBLISH_NUMBER_HEADER: Frames.Value.Int64(2)}))

  again = Channels.call(second.state, 1, 1, select_call(), NOW).state
  third = (try Channels.publish(again, 1, 1, publication(), Content.Properties())).unwrap!
  Test.eq(third.number, some(3))
end

# The limit of confirms is a limit of the tracker of each channel: a value under 1 is refused at the start.
# With 2, a third publish that waits for the broker is `amqp.limit` until the broker answers one. An outcome
# is kept for the last 2 numbers: the number 2 is dropped by the 4th publish, and waiting for it is
# `amqp.limit` too (a number that was published and has no outcome), where one that was never published is
# `amqp.argument`. A number that still waits can be awaited however old it is.
def test_the_confirm_limit_bounds_the_waiting_publishes_and_an_outcome_that_was_dropped_is_not_a_bad_number() -> Result[Void]
  refused: Result[Channels.State[Int]] = Channels.new(LIMIT, Frames.DEFAULT_FRAME_MAX, 0)
  try Test.eq(kind_of(refused), "amqp.argument none")

  full = published(selecting(true, 2), 2)
  try Test.eq(kind_of(Channels.publish(full, 1, 1, publication(), Content.Properties())), "amqp.limit none")
  state = (try ack(full, 2)).state
  state = published2(state)
  state = (try ack(state, 3)).state
  state = published2(state)
  try Test.eq(answers(Channels.await(state, 1, 1, 2, 7, LATER)), ["7: amqp.limit none cause none"])
  try Test.eq(answers(Channels.await(state, 1, 1, 9, 7, LATER)), ["7: amqp.argument none cause none"])
  try Test.eq(answers(Channels.await(state, 1, 1, 0, 7, LATER)), ["7: amqp.argument none cause none"])

  # The number 1 waits since the start, and is older than the last 2.
  old = waiting(state, 1, 8)
  try Test.eq(answers(try ack(old, 1)), ["8: acked"])
  try Test.eq(answers(Channels.await(state, 1, 1, 4, 9, LATER)), [])
  ok()
end

# Acks out of order, a `multiple` nack, and a return that is acked: each caller gets the outcome of its
# number.
def test_acks_out_of_order_a_multiple_nack_and_a_return_then_its_ack_settle_each_number() -> Result[Void]
  state = published(selecting(true), 3)
  for number in 1..3
    state = waiting(state, number, 9 + number)
  end

  third = try ack(state, 3)
  try Test.eq(answers(third), ["12: acked"])
  both = try nack(third.state, 2, true)
  try Test.eq(answers(both), ["10: nacked", "11: nacked"])
  try Test.eq(kind_of(ack(both.state, 3)), "amqp.protocol some(406)")

  # A return does not settle: the ack that follows does, as `Returned`, and the same number is not told twice.
  fourth = (try Channels.publish(both.state, 1, 1, publication(true), Content.Properties())).unwrap!
  back = try Channels.on_command(waiting(fourth.state, 4, 13), 1, returned(4), NOW)
  try Test.eq(answers(back), [])
  settled = try ack(back.state, 4)
  try Test.eq(answers(settled), ["13: returned 312"])
  Test.eq(kind_of(ack(settled.state, 4)), "amqp.protocol some(406)")
end

# A caller whose time is over is told `amqp.timeout`, the number stays, and the tracker goes on: the ack
# that comes late is kept for the next wait, and the later numbers settle as before.
def test_a_wait_that_times_out_leaves_the_number_and_the_tracker_settles_the_later_ones() -> Result[Void]
  state = published(selecting(true), 2)
  state = waiting(state, 1, 7, 1_500)
  try Test.eq(Channels.next_deadline(state), some(1_500))
  timed_out = Channels.expire(state, 1_500)
  try Test.eq(answers(timed_out), ["7: amqp.timeout none cause none"])
  try Test.eq(Channels.next_deadline(timed_out.state), none)

  late = try ack(timed_out.state, 2, true)
  try Test.eq(answers(late), [])
  try Test.eq(answers(Channels.await(late.state, 1, 1, 1, 8, LATER)), ["8: acked"])
  try Test.eq(answers(Channels.await(late.state, 1, 1, 2, 9, LATER)), ["9: acked"])

  # An ack that comes after the time of a caller, and before the look for it, is for the next wait too.
  waited = waiting(timed_out.state, 1, 6, 900)
  after = try ack(waited, 1)
  try Test.eq(answers(after), ["6: amqp.timeout none cause none"])
  Test.eq(answers(Channels.await(after.state, 1, 1, 1, 5, LATER)), ["5: acked"])
end

# A channel that closes, in any way, tells every caller that waits with the error of its end, once; a number
# that nobody waits for fails at its next wait, and so does a number whose channel is gone.
def test_a_channel_that_closes_fails_every_confirm_that_waits() -> Result[Void]
  state = published(selecting(true), 3)
  state = waiting(waiting(state, 1, 1), 2, 2)

  ours = Channels.close(state, 1, 1, none)
  try Test.eq(answers(ours), ["1: amqp.closed.channel none cause none", "2: amqp.closed.channel none cause none"])
  try Test.eq(answers(Channels.await(ours.state, 1, 1, 3, 3, LATER)), ["3: amqp.closed.channel none cause none"])
  try Test.eq(answers(Channels.close(ours.state, 1, 1, none)), [])

  theirs = try Channels.on_method(state, 1, Frames.Method.ChannelClose(BROKER_BAD), NOW)
  try Test.eq(
    answers(theirs),
    [
      "1: amqp.closed.channel some(404) cause amqp.closed.not_found",
      "2: amqp.closed.channel some(404) cause amqp.closed.not_found",
    ],
  )

  try Test.eq(
    answers(Channels.await(theirs.state, 1, 1, 3, 3, LATER)),
    ["3: amqp.closed.channel some(404) cause amqp.closed.not_found"],
  )

  # The connection ends: the callers are told with the end of the connection, which is its error.
  lost: Result[Void] = error("the socket ended", kind: "amqp.closed.connection", code: 320)
  case lost
    error(e) ->
      Test.eq(
        answers(Channels.fail_all(state, e)),
        ["1: amqp.closed.connection some(320) cause none", "2: amqp.closed.connection some(320) cause none"],
      )
    ok(_) -> error("not an error")
  end
end

# A return whose header is missing or is not an `Int64`, or that nobody published, a return and an ack on a
# channel that is not in confirm mode, and a return for a number that was returned already are breaches: the
# connection is told 503. A return that arrives while we close the channel is dropped, with the channel's
# own ack and nack.
def test_what_the_confirms_of_a_channel_do_not_expect_is_a_breach_and_a_closing_channel_drops_it() -> Result[Void]
  state = published(selecting(true), 2)
  text = some({Confirms.PUBLISH_NUMBER_HEADER: Frames.Value.Text("2")})
  bad = [
    Channels.on_command(state, 1, returned_with(none), NOW),
    Channels.on_command(state, 1, returned_with(text), NOW),
    Channels.on_command(state, 1, returned(1), NOW),
    Channels.on_command(state, 1, returned(9), NOW),
  ]

  try Test.eq(
    bad.map { |result| kind_of(result) },
    ["amqp.protocol some(503)", "amqp.protocol some(503)", "amqp.protocol some(503)", "amqp.protocol some(503)"],
  )

  once = try Channels.on_command(state, 1, returned(2), NOW)
  try Test.eq(kind_of(Channels.on_command(once.state, 1, returned(2), NOW)), "amqp.protocol some(503)")

  plain = Channels.on_method(Channels.open(fresh(), 0).state, 1, Frames.Method.ChannelOpenOk, NOW).unwrap!.state
  try Test.eq(kind_of(ack(plain, 1)), "amqp.protocol some(503)")
  try Test.eq(kind_of(Channels.on_command(plain, 1, returned(1), NOW)), "amqp.protocol some(503)")

  closing = Channels.close(state, 1, 1, none).state
  try Test.eq(kind_of(Channels.on_command(closing, 1, returned(2), NOW)), "ok")
  Test.eq(kind_of(ack(closing, 1)), "ok")
end

# The answer to a request is the one its table row names: another method that has the same shape is a
# breach.
def test_a_method_that_answers_another_request_is_a_breach() -> Result[Void]
  pairs = [
    [Frames.Method.ConfirmSelect, Frames.Method.QueuePurgeOk(1)],
    [Frames.Method.QueuePurge("q"), Frames.Method.ConfirmSelectOk],
    [Frames.Method.QueuePurge("q"), Frames.Method.QueueDeleteOk(1)],
    [
      Frames.Method.ExchangeDelete(Frames.ExchangeRemoval(exchange: "x", if_unused: false)),
      Frames.Method.ExchangeDeclareOk,
    ],
  ]

  for pair in pairs
    frame = Methods.frame(1, pair[0], Frames.DEFAULT_FRAME_MAX).unwrap!
    call = Channels.Call(request: pair[0], frame: frame, reply: some(0), deadline: LATER)
    asked = Channels.call(selecting(true), 1, 1, call, NOW)
    try Test.eq(kind_of(Channels.on_method(asked.state, 1, pair[1], NOW)), "amqp.protocol some(503)")
  end

  ok()
end

# A caller that waits for all the confirms gets them together when the last one settles, with nothing read before; a
# channel that is not in confirm mode is an argument, and one that is closed is not open.
def test_a_caller_that_waits_for_all_the_confirms_gets_them_together() -> Result[Void]
  state = published(selecting(true), 3)
  waits = Channels.await_all(state, 1, 1, 7, LATER)
  try Test.eq(answers(waits), [])
  half = try ack(waits.state, 2, true)
  try Test.eq(answers(half), [])
  whole = try ack(half.state, 3)
  try Test.eq(answers(whole), ["7: settled all [1, 2, 3]"])
  try Test.eq(answers(Channels.await_all(whole.state, 1, 1, 8, LATER)), ["8: settled all []"])
  plain = Channels.on_method(Channels.open(fresh(), 0).state, 1, Frames.Method.ChannelOpenOk, NOW).unwrap!.state
  try Test.eq(answers(Channels.await_all(plain, 1, 1, 9, LATER)), ["9: amqp.argument none cause none"])
  closed = Channels.close(state, 1, 1, none)
  try Test.eq(answers(Channels.await_all(closed.state, 1, 1, 9, LATER)), ["9: amqp.closed.channel none cause none"])
  gone = Channels.await_all(waits.state, 1, 9, 9, LATER)
  try Test.eq(answers(gone), ["9: amqp.closed.channel none cause none"])

  # The time of the caller is over: `amqp.timeout`, and every outcome is still there for the next call.
  late = Channels.expire(half.state, 3_000)
  try Test.eq(answers(late), ["7: amqp.timeout none cause none"])
  try Test.eq(Channels.next_deadline(waits.state), some(LATER))
  try Test.eq(Channels.next_deadline(late.state), none)
  again = Channels.await_all(late.state, 1, 1, 6, LATER)
  try Test.eq(answers(again), [])
  Test.eq(answers(try ack(again.state, 3)), ["6: settled all [1, 2, 3]"])
end

# A caller that waits for all the confirms is not given a map that lacks the outcomes that were dropped unread (here,
# with a limit of 3, the nacks of 1 and 2 and the ack of 3, when the number 6 is published): it is told `amqp.limit`
# once and reads nothing, and the next call gets the kept ones. This is the layer where the limit is small; the
# session has 10 000.
def test_a_caller_that_waits_for_all_the_confirms_is_told_the_outcomes_dropped_unread() -> Result[Void]
  state = published(selecting(true, 3), 3)
  state = (try nack(state, 2, true)).state
  state = (try ack(state, 3)).state
  state = published2(published2(published2(state)))
  lost = Channels.await_all(state, 1, 1, 7, LATER)
  try Test.eq(answers(lost), ["7: amqp.limit none cause none"])
  again = Channels.await_all(lost.state, 1, 1, 8, LATER)
  try Test.eq(answers(again), [])
  done = try ack(again.state, 6, true)
  Test.eq(answers(done), ["8: settled all [4, 5, 6]"])
end

# A caller that gave up as its outcomes were read for it (`Actor.reply` is false) does not lose them: the session gives
# them back, and the next wait for all the confirms gets them again.
def test_the_outcomes_that_a_caller_that_left_did_not_take_are_unread_again() -> Result[Void]
  state = (try ack(published(selecting(true), 2), 2, true)).state
  first = Channels.await_all(state, 1, 1, 7, LATER)
  try Test.eq(answers(first), ["7: settled all [1, 2]"])
  taken = first.answers[0].outcome
  case taken
    ok(Channels.Reply.SettledAll(id, found)) ->
      empty = Channels.await_all(first.state, 1, 1, 8, LATER)
      try Test.eq(answers(empty), ["8: settled all []"])
      back = Channels.give_back(first.state, id, found)
      try Test.eq(answers(Channels.await_all(back, 1, 1, 9, LATER)), ["9: settled all [1, 2]"])
    _ -> return error("the answer is not a wait for all the confirms")
  end

  ok()
end

# The outcomes that a caller that left did not take are given back through `untaken`, as the session does with them.
def test_an_untaken_wait_for_all_the_confirms_gives_its_outcomes_back() -> Result[Void]
  state = (try ack(published(selecting(true), 2), 2, true)).state
  first = Channels.await_all(state, 1, 1, 7, LATER)
  try Test.eq(answers(first), ["7: settled all [1, 2]"])
  left = Channels.untaken(first.state, first.answers[0])
  try Test.eq(answers(left), [])
  try Test.eq(left.frames.size, 0)
  Test.eq(answers(Channels.await_all(left.state, 1, 1, 9, LATER)), ["9: settled all [1, 2]"])
end
