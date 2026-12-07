import Channels from "../src/channels"
import Methods from "../src/methods"
import Types from "../src/types"
import Wire from "../src/wire"

# The rules of the channels with no socket and no clock: the time is an argument. A step is read as text, so a test
# says what was written (`1 ChannelOpen`: the channel and the method) and what each caller got.
struct Caller
  reply: Channel[Result[Channels.Reply]]
end

private

LIMIT = 3
NOW = 1_000
LATER = 2_000

def fresh() -> Channels.State = Channels.new(LIMIT, Types.DEFAULT_FRAME_MAX)

def caller() -> Caller
  reply: Channel[Result[Channels.Reply]] = Channel.new(2)
  Caller(reply: reply)
end

def request(name: String) -> Types.Method = Types.Method.QueuePurge(name)

def call_on(id: Int, who: Caller, method: Types.Method, deadline: Int) -> Channels.Call
  frame = Methods.frame(id, method, Types.DEFAULT_FRAME_MAX).unwrap!
  Channels.Call(request: method, frame: frame, reply: who.reply, deadline: deadline)
end

def broker_close(code: Int) -> Types.Method
  Types.Method.ChannelClose(Types.Close(code: code, text: "NOT_FOUND - no queue", class_id: 50, method_id: 10))
end

# `id Method` for each frame of the step.
def written(step: Channels.Step) -> List[String]
  step.frames.map do |bytes|
    frame = Wire.decode(bytes, Types.DEFAULT_FRAME_MAX).unwrap!
    "#{frame.channel} #{Methods.decode(frame.payload).unwrap!.name}"
  end
end

def show(outcome: Result[Channels.Reply]) -> String
  case outcome
    ok(Channels.Reply.Opened(id, serial)) -> "opened #{id} #{serial}"
    ok(Channels.Reply.Answered(method)) -> "answered #{method.name}"
    error(e) -> "#{e.kind} #{e.code} cause #{e.cause.map { |cause| cause.kind }}"
  end
end

# What each answer says, in order, with who it is for (the index in `who`).
def answers(step: Channels.Step, who: List[Caller]) -> List[String]
  step.answers.map do |answer|
    index = who.find_index { |candidate| candidate.reply.address == answer.to.address }
    "#{index.unwrap_or(-1)}: #{show(answer.outcome)}"
  end
end

# Opens `count` channels for new callers and answers each `open-ok`: the state with them all open.
def opened(count: Int) -> Result[Channels.State]
  state = fresh()
  for id in 1..count
    state = Channels.open(state, caller().reply).state
    state = (try Channels.on_method(state, id, Types.Method.ChannelOpenOk, NOW)).state
  end

  ok(state)
end

def test_ids_are_the_lowest_free_one_and_a_closed_id_is_free_again_with_a_new_serial() -> Result[Void]
  first = caller()
  step = Channels.open(fresh(), first.reply)
  try Test.eq(written(step), ["1 ChannelOpen"])
  state = (try Channels.on_method(step.state, 1, Types.Method.ChannelOpenOk, NOW)).state
  try Test.eq(Channels.open?(state, 1), true)
  try Test.eq(Channels.open?(step.state, 1), false)
  state = try opened(3)
  try Test.eq(written(Channels.open(state, first.reply)), [])
  limit = Channels.open(state, first.reply)
  try Test.eq(answers(limit, [first]), ["0: amqp.limit none cause none"])

  # Channel 2 is closed by us; its id is free once `close-ok` is in, and not before.
  closing = Channels.close(state, 2, 2, none)
  try Test.eq(written(closing), ["2 ChannelClose"])
  try Test.eq(written(Channels.open(closing.state, first.reply)), [])
  closed = (try Channels.on_method(closing.state, 2, Types.Method.ChannelCloseOk, NOW)).state
  again = Channels.open(closed, first.reply)
  try Test.eq(written(again), ["2 ChannelOpen"])

  # The handle of the old channel 2 (serial 2) does not reach the new one (serial 4).
  open_again = (try Channels.on_method(again.state, 2, Types.Method.ChannelOpenOk, NOW)).state
  old = Channels.call(open_again, 2, 2, call_on(2, first, request("q"), LATER), NOW)
  try Test.eq(answers(old, [first]), ["0: amqp.closed.channel none cause none"])
  current = Channels.call(open_again, 2, 4, call_on(2, first, request("q"), LATER), NOW)
  Test.eq(written(current), ["2 QueuePurge"])
end

def test_a_channel_has_one_call_in_flight_and_the_others_wait_in_order() -> Result[Void]
  state = try opened(1)
  one = caller()
  two = caller()
  three = caller()
  who = [one, two, three]
  first = Channels.call(state, 1, 1, call_on(1, one, request("one"), LATER), NOW)
  try Test.eq(written(first), ["1 QueuePurge"])
  second = Channels.call(first.state, 1, 1, call_on(1, two, request("two"), LATER), NOW)
  third = Channels.call(second.state, 1, 1, call_on(1, three, request("three"), LATER), NOW)
  try Test.eq(written(second) + written(third), [])
  try Test.eq(answers(third, who), [])

  # Each answer releases the next call, in the order they came.
  answered_one = try Channels.on_method(third.state, 1, Types.Method.QueuePurgeOk(7), NOW)
  try Test.eq(answers(answered_one, who), ["0: answered QueuePurgeOk"])
  try Test.eq(written(answered_one), ["1 QueuePurge"])
  answered_two = try Channels.on_method(answered_one.state, 1, Types.Method.QueuePurgeOk(0), NOW)
  try Test.eq(answers(answered_two, who), ["1: answered QueuePurgeOk"])
  answered_three = try Channels.on_method(answered_two.state, 1, Types.Method.QueuePurgeOk(0), NOW)
  try Test.eq(answers(answered_three, who), ["2: answered QueuePurgeOk"])
  try Test.eq(written(answered_three), [])

  # With nothing in flight the next call goes at once.
  Test.eq(
    written(Channels.call(answered_three.state, 1, 1, call_on(1, one, request("four"), LATER), NOW)),
    ["1 QueuePurge"],
  )
end

# A caller that gave up leaves its call in flight, so its late answer is taken, and the calls behind it that nobody
# waits for any more are dropped.
def test_a_call_that_nobody_waits_for_is_still_answered_and_the_expired_ones_behind_it_are_dropped() -> Result[Void]
  state = try opened(1)
  gave_up = caller()
  patient = caller()
  late = caller()
  who = [gave_up, patient, late]
  first = Channels.call(state, 1, 1, call_on(1, gave_up, request("one"), NOW + 10), NOW)
  expiring = Channels.call(first.state, 1, 1, call_on(1, late, request("two"), NOW + 10), NOW)
  waiting = Channels.call(expiring.state, 1, 1, call_on(1, patient, request("three"), LATER), NOW)
  answered = try Channels.on_method(waiting.state, 1, Types.Method.QueuePurgeOk(1), NOW + 500)
  try Test.eq(answers(answered, who), ["0: answered QueuePurgeOk"])
  try Test.eq(written(answered), ["1 QueuePurge"])
  next = try Channels.on_method(answered.state, 1, Types.Method.QueuePurgeOk(2), NOW + 500)
  try Test.eq(answers(next, who), ["1: answered QueuePurgeOk"])

  # A call that comes behind a stuck one drops the expired calls that wait there.
  stuck = Channels.call(state, 1, 1, call_on(1, gave_up, request("one"), NOW + 10), NOW)
  a = Channels.call(stuck.state, 1, 1, call_on(1, late, request("two"), NOW + 10), NOW)
  b = Channels.call(a.state, 1, 1, call_on(1, patient, request("three"), LATER), NOW + 500)
  lost: Result[Void] = error("lost", kind: "amqp.closed.connection")
  case lost
    error(e) ->
      Test.eq(
        answers(Channels.fail_all(b.state, e), who),
        ["0: amqp.closed.connection none cause none", "1: amqp.closed.connection none cause none"],
      )
    ok(_) -> error("a failure was expected")
  end
end

def test_the_broker_closing_a_channel_fails_its_calls_with_the_reply_code_and_frees_the_id() -> Result[Void]
  state = try opened(2)
  one = caller()
  two = caller()
  who = [one, two]
  first = Channels.call(state, 1, 1, call_on(1, one, request("missing"), LATER), NOW)
  second = Channels.call(first.state, 1, 1, call_on(1, two, request("other"), LATER), NOW)
  closed = try Channels.on_method(second.state, 1, broker_close(404), NOW)
  try Test.eq(written(closed), ["1 ChannelCloseOk"])
  try Test.eq(
    answers(closed, who),
    [
      "0: amqp.closed.not_found some(404) cause none",
      "1: amqp.closed.channel some(404) cause some(\"amqp.closed.not_found\")",
    ],
  )

  # Later calls fail the same way, with the error that closed it, and only that channel is closed.
  later = Channels.call(closed.state, 1, 1, call_on(1, one, request("q"), LATER), NOW)
  try Test.eq(answers(later, who), ["0: amqp.closed.channel some(404) cause some(\"amqp.closed.not_found\")"])
  try Test.eq(written(Channels.call(closed.state, 2, 2, call_on(2, two, request("q"), LATER), NOW)), ["2 QueuePurge"])
  try Test.eq(Channels.open?(closed.state, 2), true)
  try Test.eq(Channels.open?(closed.state, 1), false)

  # The id is free again; a 403 on a channel has its own kind.
  reopened = Channels.open(closed.state, one.reply)
  try Test.eq(written(reopened), ["1 ChannelOpen"])
  denied = try Channels.on_method(reopened.state, 1, broker_close(403), NOW)
  Test.eq(answers(denied, who), ["0: amqp.closed.access_refused some(403) cause none"])
end

# The reply code 200 is a close like the others: `amqp.closed.channel` with the code, and a late answer for the
# call that
# was in flight finds no channel.
def test_a_broker_close_with_the_code_200_is_a_closed_channel_and_a_late_answer_is_a_breach() -> Result[Void]
  state = try opened(1)
  one = caller()
  two = caller()
  who = [one, two]
  first = Channels.call(state, 1, 1, call_on(1, one, request("q"), LATER), NOW)
  second = Channels.call(first.state, 1, 1, call_on(1, two, request("q"), LATER), NOW)
  closed = try Channels.on_method(second.state, 1, broker_close(200), NOW)
  try Test.eq(written(closed), ["1 ChannelCloseOk"])
  try Test.eq(
    answers(closed, who),
    [
      "0: amqp.closed.channel some(200) cause none",
      "1: amqp.closed.channel some(200) cause some(\"amqp.closed.channel\")",
    ],
  )

  try Test.eq(Channels.open?(closed.state, 1), false)
  late = Channels.on_method(closed.state, 1, Types.Method.QueuePurgeOk(0), NOW)
  Test.eq(code_of(late), "amqp.protocol some(504)")
end

# After `channel.close` the answers that were in flight are dropped and only `close-ok`, or the close of the broker
# that crosses ours, ends it.
def test_a_channel_that_we_close_ignores_the_broker_until_close_ok_or_its_own_close() -> Result[Void]
  state = try opened(2)
  one = caller()
  closer = caller()
  who = [one, closer]
  flight = Channels.call(state, 1, 1, call_on(1, one, request("q"), LATER), NOW)
  closing = Channels.close(flight.state, 1, 1, some(closer.reply))
  try Test.eq(written(closing), ["1 ChannelClose"])
  try Test.eq(answers(closing, who), ["0: amqp.closed.channel none cause none"])
  late = try Channels.on_method(closing.state, 1, Types.Method.QueuePurgeOk(3), NOW)
  try Test.eq(written(late) + answers(late, who), [])
  flow = try Channels.on_method(late.state, 1, Types.Method.ChannelFlow(false), NOW)
  try Test.eq(written(flow) + answers(flow, who), [])
  try Test.eq(answers(Channels.close(flow.state, 1, 1, some(one.reply)), who), ["0: answered ChannelCloseOk"])
  try Test.eq(written(Channels.call(flow.state, 1, 1, call_on(1, one, request("q"), LATER), NOW)), [])

  done = try Channels.on_method(flow.state, 1, Types.Method.ChannelCloseOk, NOW)
  try Test.eq(answers(done, who), ["1: answered ChannelCloseOk"])
  try Test.eq(written(Channels.open(done.state, one.reply)), ["1 ChannelOpen"])

  # The broker closes at the same moment: it is answered, and ours is over.
  crossed = try Channels.on_method(flow.state, 1, broker_close(404), NOW)
  try Test.eq(written(crossed), ["1 ChannelCloseOk"])
  try Test.eq(answers(crossed, who), ["1: answered ChannelCloseOk"])
  try Test.eq(written(Channels.open(crossed.state, one.reply)), ["1 ChannelOpen"])

  # Nothing to close: a channel that is closed, or that the handle does not name, answers at once.
  nothing = Channels.close(done.state, 1, 1, some(closer.reply))
  try Test.eq(written(nothing), [])
  try Test.eq(answers(nothing, who), ["1: answered ChannelCloseOk"])
  stranger = Channels.close(state, 2, 99, some(closer.reply))
  Test.eq(answers(stranger, who), ["1: answered ChannelCloseOk"])
end

def code_of(result: Result[Channels.Step]) -> String
  case result
    error(e) -> "#{e.kind} #{e.code}"
    ok(_) -> "taken"
  end
end

# `channel.flow` is answered whatever its value; every other method that has no place is a breach with the reply code
# to tell the broker.
def test_a_method_with_no_place_is_a_breach_and_flow_is_answered() -> Result[Void]
  state = try opened(1)
  one = caller()
  flow = try Channels.on_method(state, 1, Types.Method.ChannelFlow(true), NOW)
  try Test.eq(written(flow), ["1 ChannelFlowOk"])
  flight = Channels.call(state, 1, 1, call_on(1, one, request("q"), LATER), NOW)
  opening = Channels.open(fresh(), one.reply)
  closed = (try Channels.on_method(state, 1, broker_close(404), NOW)).state
  breaches = [
    Channels.on_method(state, 2, Types.Method.QueueBindOk, NOW),
    Channels.on_method(state, 1, Types.Method.QueuePurgeOk(0), NOW),
    Channels.on_method(flight.state, 1, Types.Method.QueueBindOk, NOW),
    Channels.on_method(state, 1, Types.Method.ChannelCloseOk, NOW),
    Channels.on_method(state, 1, Types.Method.ChannelOpenOk, NOW),
    Channels.on_method(opening.state, 1, Types.Method.QueueBindOk, NOW),
    Channels.on_method(closed, 1, Types.Method.QueueBindOk, NOW),
  ]

  Test.eq(
    breaches.map { |result| code_of(result) },
    [
      "amqp.protocol some(504)",
      "amqp.protocol some(503)",
      "amqp.protocol some(503)",
      "amqp.protocol some(503)",
      "amqp.protocol some(503)",
      "amqp.protocol some(503)",
      "amqp.protocol some(504)",
    ],
  )
end

def test_a_channel_that_the_broker_closes_while_it_opens_fails_the_open_and_frees_the_id() -> Result[Void]
  one = caller()
  step = Channels.open(fresh(), one.reply)
  denied = try Channels.on_method(step.state, 1, broker_close(403), NOW)
  try Test.eq(answers(denied, [one]), ["0: amqp.closed.access_refused some(403) cause none"])
  try Test.eq(written(denied), ["1 ChannelCloseOk"])
  try Test.eq(written(Channels.open(denied.state, one.reply)), ["1 ChannelOpen"])
  Test.eq(Channels.open?(denied.state, 1), false)
end

# The end of the connection answers every caller that waits, whatever the state of its channel, and leaves the channels
# closed.
def test_the_end_of_the_connection_fails_every_waiting_caller_and_closes_every_channel() -> Result[Void]
  runner = caller()
  waiter = caller()
  closer = caller()
  opener = caller()
  who = [runner, waiter, closer, opener]
  state = try opened(2)
  flight = Channels.call(state, 1, 1, call_on(1, runner, request("q"), LATER), NOW)
  queued = Channels.call(flight.state, 1, 1, call_on(1, waiter, request("q"), LATER), NOW)
  closing = Channels.close(queued.state, 2, 2, some(closer.reply))
  opening = Channels.open(closing.state, opener.reply)
  lost: Result[Void] = error("the socket ended", kind: "amqp.closed.connection", code: 320)
  case lost
    error(e) ->
      ended = Channels.fail_all(opening.state, e)
      try Test.eq(
        answers(ended, who),
        [
          "0: amqp.closed.connection some(320) cause none",
          "1: amqp.closed.connection some(320) cause none",
          "2: answered ChannelCloseOk",
          "3: amqp.closed.connection some(320) cause none",
        ],
      )

      try Test.eq(written(ended), [])
      later = Channels.call(ended.state, 1, 1, call_on(1, runner, request("q"), LATER), NOW)
      try Test.eq(answers(later, who), ["0: amqp.closed.channel some(320) cause some(\"amqp.closed.connection\")"])
      Test.eq(Channels.open?(ended.state, 1), false)
    ok(_) -> error("a failure was expected")
  end
end
