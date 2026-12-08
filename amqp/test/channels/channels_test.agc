import Channels from "../../src/channels/channels"
import Confirms from "../../src/channels/confirms"
import Content from "../../src/protocol/content"
import Methods from "../../src/protocol/methods"
import Frames from "../../src/protocol/frames"
import Wire from "../../src/protocol/wire"

# The rules of the channels with no socket and no clock: the time is an argument. A step is read as text, so a test
# says what was written (`1 ChannelOpen`: the channel and the method) and what each caller got. A caller is a number.
private

LIMIT = 3
NOW = 1_000
LATER = 2_000

def fresh(confirm_limit: Int = 10) -> Channels.State[Int]
  made: Result[Channels.State[Int]] = Channels.new(LIMIT, Frames.DEFAULT_FRAME_MAX, confirm_limit)
  made.unwrap!
end

def request(name: String) -> Frames.Method = Frames.Method.QueuePurge(name)

def call_on(id: Int, who: Int, method: Frames.Method, deadline: Int) -> Channels.Call[Int]
  frame = Methods.frame(id, method, Frames.DEFAULT_FRAME_MAX).unwrap!
  Channels.Call(request: method, frame: frame, reply: some(who), deadline: deadline)
end

def broker_close(code: Int) -> Frames.Method
  Frames.Method.ChannelClose(Frames.Close(code: code, text: "NOT_FOUND - no queue", class_id: 50, method_id: 10))
end

# `id Method` for each frame of the step.
def written(step: Channels.Step[Int]) -> List[String]
  step.frames.map do |bytes|
    frame = Wire.decode(bytes, Frames.DEFAULT_FRAME_MAX).unwrap!
    "#{frame.channel} #{Methods.decode(frame.payload).unwrap!.name}"
  end
end

def outcome_text(outcome: Confirms.Outcome) -> String
  case outcome
    Confirms.Outcome.Acked -> "acked"
    Confirms.Outcome.Nacked -> "nacked"
    Confirms.Outcome.Returned(returned) -> "returned #{returned.code}"
  end
end

def show(outcome: Result[Channels.Reply]) -> String
  case outcome
    ok(Channels.Reply.Opened(id, serial)) -> "opened #{id} #{serial}"
    ok(Channels.Reply.Answered(method)) -> "answered #{method.name}"
    ok(Channels.Reply.Got(_, _, command)) -> "got #{command.method.name}"
    ok(Channels.Reply.Started(id, _, tag)) -> "started #{id} #{tag}"
    ok(Channels.Reply.Settled(settled)) -> "settled #{outcome_text(settled)}"
    ok(Channels.Reply.SettledAll(_, all)) -> "settled all #{all.keys}"
    error(e) -> "#{e.kind} #{e.code} cause #{e.cause.map { |cause| cause.kind }}"
  end
end

# What each answer says, in order, with who it is for.
def answers(step: Channels.Step[Int]) -> List[String]
  step.answers.map { |answer| "#{answer.to}: #{show(answer.outcome)}" }
end

# Opens `count` channels for new callers and answers each `open-ok`: the state with them all open.
def opened(count: Int) -> Result[Channels.State[Int]]
  state = fresh()
  for id in 1..count
    state = Channels.open(state, 0).state
    state = (try Channels.on_method(state, id, Frames.Method.ChannelOpenOk, NOW)).state
  end

  ok(state)
end

def test_ids_are_the_lowest_free_one_and_a_closed_id_is_free_again_with_a_new_serial() -> Result[Void]
  first = 0
  step = Channels.open(fresh(), first)
  try Test.eq(written(step), ["1 ChannelOpen"])
  state = (try Channels.on_method(step.state, 1, Frames.Method.ChannelOpenOk, NOW)).state
  try Test.eq(Channels.open?(state, 1), true)
  try Test.eq(Channels.open?(step.state, 1), false)
  state = try opened(3)
  try Test.eq(written(Channels.open(state, first)), [])
  limit = Channels.open(state, first)
  try Test.eq(answers(limit), ["0: amqp.limit none cause none"])

  # Channel 2 is closed by us; its id is free once `close-ok` is in, and not before.
  closing = Channels.close(state, 2, 2, none)
  try Test.eq(written(closing), ["2 ChannelClose"])
  try Test.eq(written(Channels.open(closing.state, first)), [])
  closed = (try Channels.on_method(closing.state, 2, Frames.Method.ChannelCloseOk, NOW)).state
  again = Channels.open(closed, first)
  try Test.eq(written(again), ["2 ChannelOpen"])

  # The handle of the old channel 2 (serial 2) does not reach the new one (serial 4).
  open_again = (try Channels.on_method(again.state, 2, Frames.Method.ChannelOpenOk, NOW)).state
  old = Channels.call(open_again, 2, 2, call_on(2, first, request("q"), LATER), NOW)
  try Test.eq(answers(old), ["0: amqp.closed.channel none cause none"])
  current = Channels.call(open_again, 2, 4, call_on(2, first, request("q"), LATER), NOW)
  Test.eq(written(current), ["2 QueuePurge"])
end

def test_a_channel_has_one_call_in_flight_and_the_others_wait_in_order() -> Result[Void]
  state = try opened(1)
  one = 0
  two = 1
  three = 2
  first = Channels.call(state, 1, 1, call_on(1, one, request("one"), LATER), NOW)
  try Test.eq(written(first), ["1 QueuePurge"])
  second = Channels.call(first.state, 1, 1, call_on(1, two, request("two"), LATER), NOW)
  third = Channels.call(second.state, 1, 1, call_on(1, three, request("three"), LATER), NOW)
  try Test.eq(written(second) + written(third), [])
  try Test.eq(answers(third), [])

  # Each answer releases the next call, in the order they came.
  answered_one = try Channels.on_method(third.state, 1, Frames.Method.QueuePurgeOk(7), NOW)
  try Test.eq(answers(answered_one), ["0: answered QueuePurgeOk"])
  try Test.eq(written(answered_one), ["1 QueuePurge"])
  answered_two = try Channels.on_method(answered_one.state, 1, Frames.Method.QueuePurgeOk(0), NOW)
  try Test.eq(answers(answered_two), ["1: answered QueuePurgeOk"])
  answered_three = try Channels.on_method(answered_two.state, 1, Frames.Method.QueuePurgeOk(0), NOW)
  try Test.eq(answers(answered_three), ["2: answered QueuePurgeOk"])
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
  gave_up = 0
  patient = 1
  late = 2
  first = Channels.call(state, 1, 1, call_on(1, gave_up, request("one"), NOW + 10), NOW)
  expiring = Channels.call(first.state, 1, 1, call_on(1, late, request("two"), NOW + 10), NOW)
  waiting = Channels.call(expiring.state, 1, 1, call_on(1, patient, request("three"), LATER), NOW)
  answered = try Channels.on_method(waiting.state, 1, Frames.Method.QueuePurgeOk(1), NOW + 500)
  try Test.eq(answers(answered), ["0: answered QueuePurgeOk"])
  try Test.eq(written(answered), ["1 QueuePurge"])
  next = try Channels.on_method(answered.state, 1, Frames.Method.QueuePurgeOk(2), NOW + 500)
  try Test.eq(answers(next), ["1: answered QueuePurgeOk"])

  # A call that comes behind a stuck one drops the expired calls that wait there.
  stuck = Channels.call(state, 1, 1, call_on(1, gave_up, request("one"), NOW + 10), NOW)
  a = Channels.call(stuck.state, 1, 1, call_on(1, late, request("two"), NOW + 10), NOW)
  b = Channels.call(a.state, 1, 1, call_on(1, patient, request("three"), LATER), NOW + 500)
  lost: Result[Void] = error("lost", kind: "amqp.closed.connection")
  case lost
    error(e) ->
      Test.eq(
        answers(Channels.fail_all(b.state, e)),
        ["0: amqp.closed.connection none cause none", "1: amqp.closed.connection none cause none"],
      )
    ok(_) -> error("a failure was expected")
  end
end

def test_the_broker_closing_a_channel_fails_its_calls_with_the_reply_code_and_frees_the_id() -> Result[Void]
  state = try opened(2)
  one = 0
  two = 1
  first = Channels.call(state, 1, 1, call_on(1, one, request("missing"), LATER), NOW)
  second = Channels.call(first.state, 1, 1, call_on(1, two, request("other"), LATER), NOW)
  closed = try Channels.on_method(second.state, 1, broker_close(404), NOW)
  try Test.eq(written(closed), ["1 ChannelCloseOk"])
  try Test.eq(
    answers(closed),
    [
      "0: amqp.closed.not_found some(404) cause none",
      "1: amqp.closed.channel some(404) cause some(\"amqp.closed.not_found\")",
    ],
  )

  # Later calls fail the same way, with the error that closed it, and only that channel is closed.
  later = Channels.call(closed.state, 1, 1, call_on(1, one, request("q"), LATER), NOW)
  try Test.eq(answers(later), ["0: amqp.closed.channel some(404) cause some(\"amqp.closed.not_found\")"])
  try Test.eq(written(Channels.call(closed.state, 2, 2, call_on(2, two, request("q"), LATER), NOW)), ["2 QueuePurge"])
  try Test.eq(Channels.open?(closed.state, 2), true)
  try Test.eq(Channels.open?(closed.state, 1), false)

  # The id is free again; a 403 on a channel has its own kind.
  reopened = Channels.open(closed.state, one)
  try Test.eq(written(reopened), ["1 ChannelOpen"])
  denied = try Channels.on_method(reopened.state, 1, broker_close(403), NOW)
  Test.eq(answers(denied), ["0: amqp.closed.access_refused some(403) cause none"])
end

# The reply code 200 is a close like the others: `amqp.closed.channel` with the code, and a late answer for the
# call that
# was in flight finds no channel.
def test_a_broker_close_with_the_code_200_is_a_closed_channel_and_a_late_answer_is_a_breach() -> Result[Void]
  state = try opened(1)
  one = 0
  two = 1
  first = Channels.call(state, 1, 1, call_on(1, one, request("q"), LATER), NOW)
  second = Channels.call(first.state, 1, 1, call_on(1, two, request("q"), LATER), NOW)
  closed = try Channels.on_method(second.state, 1, broker_close(200), NOW)
  try Test.eq(written(closed), ["1 ChannelCloseOk"])
  try Test.eq(
    answers(closed),
    [
      "0: amqp.closed.channel some(200) cause none",
      "1: amqp.closed.channel some(200) cause some(\"amqp.closed.channel\")",
    ],
  )

  try Test.eq(Channels.open?(closed.state, 1), false)
  late = Channels.on_method(closed.state, 1, Frames.Method.QueuePurgeOk(0), NOW)
  Test.eq(code_of(late), "amqp.protocol some(504)")
end

# After `channel.close` the answers that were in flight are dropped and only `close-ok`, or the close of the broker
# that crosses ours, ends it.
def test_a_channel_that_we_close_ignores_the_broker_until_close_ok_or_its_own_close() -> Result[Void]
  state = try opened(2)
  one = 0
  closer = 1
  flight = Channels.call(state, 1, 1, call_on(1, one, request("q"), LATER), NOW)
  closing = Channels.close(flight.state, 1, 1, some(closer))
  try Test.eq(written(closing), ["1 ChannelClose"])
  try Test.eq(answers(closing), ["0: amqp.closed.channel none cause none"])
  late = try Channels.on_method(closing.state, 1, Frames.Method.QueuePurgeOk(3), NOW)
  try Test.eq(written(late) + answers(late), [])
  flow = try Channels.on_method(late.state, 1, Frames.Method.ChannelFlow(false), NOW)
  try Test.eq(written(flow) + answers(flow), [])
  try Test.eq(answers(Channels.close(flow.state, 1, 1, some(one))), ["0: answered ChannelCloseOk"])
  try Test.eq(written(Channels.call(flow.state, 1, 1, call_on(1, one, request("q"), LATER), NOW)), [])

  done = try Channels.on_method(flow.state, 1, Frames.Method.ChannelCloseOk, NOW)
  try Test.eq(answers(done), ["1: answered ChannelCloseOk"])
  try Test.eq(written(Channels.open(done.state, one)), ["1 ChannelOpen"])

  # The broker closes at the same moment: it is answered, and ours is over.
  crossed = try Channels.on_method(flow.state, 1, broker_close(404), NOW)
  try Test.eq(written(crossed), ["1 ChannelCloseOk"])
  try Test.eq(answers(crossed), ["1: answered ChannelCloseOk"])
  try Test.eq(written(Channels.open(crossed.state, one)), ["1 ChannelOpen"])

  # Nothing to close: a channel that is closed, or that the handle does not name, answers at once.
  nothing = Channels.close(done.state, 1, 1, some(closer))
  try Test.eq(written(nothing), [])
  try Test.eq(answers(nothing), ["1: answered ChannelCloseOk"])
  stranger = Channels.close(state, 2, 99, some(closer))
  Test.eq(answers(stranger), ["1: answered ChannelCloseOk"])
end

def code_of(result: Result[Channels.Step[Int]]) -> String
  case result
    error(e) -> "#{e.kind} #{e.code}"
    ok(_) -> "taken"
  end
end

# `channel.flow` is answered whatever its value; every other method that has no place is a breach with the reply code
# to tell the broker.
def test_a_method_with_no_place_is_a_breach_and_flow_is_answered() -> Result[Void]
  state = try opened(1)
  one = 0
  flow = try Channels.on_method(state, 1, Frames.Method.ChannelFlow(true), NOW)
  try Test.eq(written(flow), ["1 ChannelFlowOk"])
  flight = Channels.call(state, 1, 1, call_on(1, one, request("q"), LATER), NOW)
  opening = Channels.open(fresh(), one)
  closed = (try Channels.on_method(state, 1, broker_close(404), NOW)).state
  breaches = [
    Channels.on_method(state, 2, Frames.Method.QueueBindOk, NOW),
    Channels.on_method(state, 1, Frames.Method.QueuePurgeOk(0), NOW),
    Channels.on_method(flight.state, 1, Frames.Method.QueueBindOk, NOW),
    Channels.on_method(state, 1, Frames.Method.ChannelCloseOk, NOW),
    Channels.on_method(state, 1, Frames.Method.ChannelOpenOk, NOW),
    Channels.on_method(opening.state, 1, Frames.Method.QueueBindOk, NOW),
    Channels.on_method(closed, 1, Frames.Method.QueueBindOk, NOW),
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
  one = 0
  step = Channels.open(fresh(), one)
  denied = try Channels.on_method(step.state, 1, broker_close(403), NOW)
  try Test.eq(answers(denied), ["0: amqp.closed.access_refused some(403) cause none"])
  try Test.eq(written(denied), ["1 ChannelCloseOk"])
  try Test.eq(written(Channels.open(denied.state, one)), ["1 ChannelOpen"])
  Test.eq(Channels.open?(denied.state, 1), false)
end

# The end of the connection answers every caller that waits, whatever the state of its channel, and leaves the channels
# closed.
def test_the_end_of_the_connection_fails_every_waiting_caller_and_closes_every_channel() -> Result[Void]
  runner = 0
  waiter = 1
  closer = 2
  opener = 3
  state = try opened(2)
  flight = Channels.call(state, 1, 1, call_on(1, runner, request("q"), LATER), NOW)
  queued = Channels.call(flight.state, 1, 1, call_on(1, waiter, request("q"), LATER), NOW)
  closing = Channels.close(queued.state, 2, 2, some(closer))
  opening = Channels.open(closing.state, opener)
  lost: Result[Void] = error("the socket ended", kind: "amqp.closed.connection", code: 320)
  case lost
    error(e) ->
      ended = Channels.fail_all(opening.state, e)
      try Test.eq(
        answers(ended),
        [
          "0: amqp.closed.connection some(320) cause none",
          "1: amqp.closed.connection some(320) cause none",
          "2: answered ChannelCloseOk",
          "3: amqp.closed.connection some(320) cause none",
        ],
      )

      try Test.eq(written(ended), [])
      later = Channels.call(ended.state, 1, 1, call_on(1, runner, request("q"), LATER), NOW)
      try Test.eq(answers(later), ["0: amqp.closed.channel some(320) cause some(\"amqp.closed.connection\")"])
      Test.eq(Channels.open?(ended.state, 1), false)
    ok(_) -> error("a failure was expected")
  end
end

def get_ok() -> Frames.Method
  Frames.Method.BasicGetOk(Frames.GetOk(tag: 1, redelivered: false, exchange: "x", routing_key: "k", messages: 0))
end

def message(method: Frames.Method) -> Content.Command
  Content.Command(method: method, content: Content.Content(body: "hi".bytes, properties: Content.Properties()))
end

def kind_of[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> "#{e.kind} #{e.code}"
  end
end

# A `basic.get` is answered by `get-empty` or by `get-ok` with its message, and by nothing else.
def test_a_get_is_answered_by_get_empty_or_by_get_ok_with_its_message() -> Result[Void]
  get = Frames.Method.BasicGet(Frames.Get(queue: "q", no_ack: true))
  state = try opened(1)
  asked = Channels.call(state, 1, 1, call_on(1, 0, get, LATER), NOW)
  behind = Channels.call(asked.state, 1, 1, call_on(1, 1, get, LATER), NOW)
  try Test.eq(written(asked), ["1 BasicGet"])
  empty = try Channels.on_method(behind.state, 1, Frames.Method.BasicGetEmpty, NOW)
  try Test.eq(answers(empty), ["0: answered BasicGetEmpty"])
  try Test.eq(written(empty), ["1 BasicGet"])
  full = try Channels.on_command(empty.state, 1, message(get_ok()), NOW)
  try Test.eq(answers(full), ["1: got BasicGetOk"])
  try Test.eq(written(full), [])

  # `get-ok` is not an answer without its message, and `get-empty` answers only a get.
  try Test.eq(kind_of(Channels.on_method(asked.state, 1, get_ok(), NOW)), "amqp.protocol some(503)")
  purge = Channels.call(state, 1, 1, call_on(1, 0, request("q"), LATER), NOW)
  Test.eq(kind_of(Channels.on_method(purge.state, 1, Frames.Method.BasicGetEmpty, NOW)), "amqp.protocol some(503)")
end

# A method with a message that no call waits for, or that is not the answer of the call in flight, is a breach, and so
# is one on a channel that does not exist.
def test_a_message_that_no_call_asked_for_is_a_breach() -> Result[Void]
  get = Frames.Method.BasicGet(Frames.Get(queue: "q", no_ack: true))
  unroutable = Frames.Return(code: 312, text: "NO_ROUTE", exchange: "", routing_key: "q")
  state = try opened(1)
  asked = Channels.call(state, 1, 1, call_on(1, 0, get, LATER), NOW)
  bad = [
    Channels.on_command(state, 1, message(get_ok()), NOW),
    Channels.on_command(asked.state, 1, message(Frames.Method.BasicReturn(unroutable)), NOW),
    Channels.on_command(asked.state, 2, message(get_ok()), NOW),
  ]

  try Test.eq(
    bad.map { |result| kind_of(result) },
    ["amqp.protocol some(503)", "amqp.protocol some(503)", "amqp.protocol some(504)"],
  )

  # After our close the message that was on its way is dropped.
  closing = Channels.close(asked.state, 1, 1, none)
  Test.eq(answers(try Channels.on_command(closing.state, 1, message(get_ok()), NOW)), [])
end

# A publish is written on an open channel only.
def test_a_channel_is_writable_when_it_is_open_and_the_handle_names_it() -> Result[Void]
  state = try opened(1)
  try Test.eq(kind_of(Channels.writable(state, 1, 1)), "ok")
  try Test.eq(kind_of(Channels.writable(state, 1, 9)), "amqp.closed.channel none")
  try Test.eq(kind_of(Channels.writable(state, 2, 1)), "amqp.closed.channel none")
  try Test.eq(kind_of(Channels.writable(Channels.open(fresh(), 0).state, 1, 1)), "amqp.closed.channel none")
  closing = Channels.close(state, 1, 1, none)
  Test.eq(kind_of(Channels.writable(closing.state, 1, 1)), "amqp.closed.channel none")
end

# The message of a `get-ok` comes without the header that numbers a publish, and with the other headers of the caller.
def test_a_get_gives_the_message_without_the_number_of_its_publish() -> Result[Void]
  get = Frames.Method.BasicGet(Frames.Get(queue: "q", no_ack: true))
  empty: Map[String, Frames.Value] = {}
  numbered = empty.put(Confirms.PUBLISH_NUMBER_HEADER, Frames.Value.Int64(7))
  headers = [numbered, numbered.put("app", Frames.Value.Text("kept"))]
  expected: List[Optional[Map[String, Frames.Value]]] = [none, some(empty.put("app", Frames.Value.Text("kept")))]
  for index in 0..1
    state = try opened(1)
    asked = Channels.call(state, 1, 1, call_on(1, 0, get, LATER), NOW)
    properties = Content.Properties(headers: some(headers[index]))
    sent = Content.Command(method: get_ok(), content: Content.Content(body: "hi".bytes, properties: properties))
    full = try Channels.on_command(asked.state, 1, sent, NOW)
    case full.answers[0].outcome
      ok(Channels.Reply.Got(_, _, command)) -> try Test.eq(command.content.properties.headers, expected[index])
      _ -> return error("a get-ok was expected")
    end
  end

  ok()
end

# An answer that its caller did not take: a channel opened for nobody is closed at once, and any other answer that is
# not a wait for all the confirms changes nothing.
def test_an_answer_that_nobody_takes_closes_an_opened_channel_and_drops_the_rest() -> Result[Void]
  opening = Channels.open(fresh(), 0)
  opened_now = try Channels.on_method(opening.state, 1, Frames.Method.ChannelOpenOk, NOW)
  left = Channels.untaken(opened_now.state, opened_now.answers[0])
  try Test.eq(written(left), ["1 ChannelClose"])
  try Test.eq(answers(left), [])
  try Test.eq(Channels.open?(left.state, 1), false)

  state = try opened(1)
  asked = Channels.call(state, 1, 1, call_on(1, 0, request("q"), LATER), NOW)
  purged = try Channels.on_method(asked.state, 1, Frames.Method.QueuePurgeOk(3), NOW)
  dropped = Channels.untaken(purged.state, purged.answers[0])
  try Test.eq(written(dropped), [])
  Test.eq(answers(Channels.call(dropped.state, 1, 1, call_on(1, 1, request("q"), LATER), NOW)), [])
end

# A connection uses the `channel_max` that was agreed, and at most `MAX_CHANNELS` (4096).
def test_the_channels_of_a_connection_are_its_channel_max_and_at_most_4096() -> Result[Void]
  limits = [10, 4_096, 65_535].map do |channel_max|
    Channels.limit_of(Frames.Tune(channel_max: channel_max, frame_max: Frames.DEFAULT_FRAME_MAX, heartbeat: 0))
  end

  Test.eq(limits, [10, 4_096, 4_096])
end
