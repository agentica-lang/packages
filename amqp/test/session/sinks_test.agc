import Errors from "../../src/errors"
import Frames from "../../src/protocol/frames"
import Content from "../../src/protocol/content"
import Messages from "../../src/message"
import Replies from "../../src/channels/replies"
import Sinks from "../../src/session/sinks"

# The events of the consumers: a message that does not fit is refused (the session never waits for a reader), and the
# end of a consumer reaches its reader as an event when it fits and as the reason of the close when it does not.
private

struct Opened
  sinks: Sinks.Sinks
  events: Channel[Messages.Event]
end

# A consumer that started with events for `prefetch` (and 2 more): the session gave them through the handoff.
def started(sinks: Sinks.Sinks, id: Int, tag: String, prefetch: Int) -> Opened
  handoff: Channel[Channel[Messages.Event]] = Channel.new(1)
  waiting = Sinks.Waiting(id: id, tag: tag, handoff: Sinks.Handoff(events: handoff, signal: none))
  begun = Sinks.begin(Sinks.wait(sinks, waiting), id, tag, prefetch)
  Opened(sinks: begun, events: handoff.recv(0).unwrap!)
end

def delivered(tag: String, number: Int) -> Replies.Delivered
  deliver = Frames.Deliver(consumer_tag: tag, tag: number, redelivered: false, exchange: "x", routing_key: "k")
  Replies.Delivered(
    id: 1,
    serial: 1,
    deliver: deliver,
    content: Content.Content(body: "b".bytes, properties: Content.Properties()),
  )
end

def ended(tag: String, reason: Replies.Reason) -> Replies.Ended = Replies.Ended(id: 1, tag: tag, reason: reason)

# Runs `check` with the error of a connection that ended.
def failing(check: Fn[Error, Result[Void]]) -> Result[Void]
  broken: Result[Void] = Errors.closed("the connection ended")
  case broken
    error(e) -> check.call(e)
    ok(_) -> ok()
  end
end

# What the reader gets: a message by its tag, `cancelled`, `ended`, and then the close (its error kind, or `closed`).
def read(channel: Channel[Messages.Event]) -> List[String]
  seen: List[String] = []
  for _ in 1..10
    case channel.recv(50)
      ok(Messages.Event.Delivered(delivery)) -> seen = seen.push("m#{delivery.delivery_tag}")
      ok(Messages.Event.Cancelled(_)) -> seen = seen.push("cancelled")
      ok(Messages.Event.Ended(_)) -> seen = seen.push("ended")
      error(e) ->
        seen = seen.push(e.kind)
        break
    end
  end

  seen
end

def test_a_message_is_taken_while_there_is_room_and_refused_when_the_events_are_full_or_closed() -> Result[Void]
  opened = started(Sinks.new(), 1, "c", 1)
  sinks = opened.sinks
  sent = (1..4).map { |number| Sinks.deliver(sinks, delivered("c", number)) }
  try Test.eq(sent, [true, true, true, false])
  try Test.eq(Sinks.deliver(sinks, delivered("other", 4)), false)
  closed = started(Sinks.new(), 1, "d", 1)
  closed.events.close
  try Test.eq(Sinks.deliver(closed.sinks, delivered("d", 5)), false)
  Test.eq(Sinks.ids(sinks), [1])
end

# The events hold the prefetch and 2 more, and 1000 and 2 more with no limit.
def test_the_events_hold_the_prefetch_and_two_more() -> Result[Void]
  limited = started(Sinks.new(), 1, "c", 3)
  sent = (1..6).map { |number| Sinks.deliver(limited.sinks, delivered("c", number)) }
  try Test.eq(sent, [true, true, true, true, true, false])
  unlimited = started(Sinks.new(), 1, "c", 0)
  Test.eq(
    (1..1_003)
      .map { |number| Sinks.deliver(unlimited.sinks, delivered("c", number)) }
      .select { |accepted| not accepted }
      .size,
    1,
  )
end

def test_the_end_of_a_consumer_is_an_event_that_fits_and_then_the_events_close() -> Result[Void]
  opened = started(Sinks.new(), 1, "c", 2)
  _ = Sinks.deliver(opened.sinks, delivered("c", 1))
  after = Sinks.finish(opened.sinks, ended("c", Replies.Reason.CancelledByBroker))
  try Test.eq(read(opened.events).take(2), ["m1", "cancelled"])
  try Test.eq(Sinks.ids(after), [])

  # A consumer that the caller cancelled just closes.
  ours = started(Sinks.new(), 1, "c", 2)
  _ = Sinks.finish(ours.sinks, ended("c", Replies.Reason.Cancelled))
  try Test.eq(read(ours.events).size, 1)
  failing do |e|
    failed = started(Sinks.new(), 1, "c", 2)
    _ = Sinks.finish(failed.sinks, ended("c", Replies.Reason.Failed(e)))
    Test.eq(read(failed.events).take(1), ["ended"])
  end
end

# A reader that did not read: what its events held is taken out for the session to put back, and the events close with
# `amqp.limit`, which is all the reader gets. The end of a consumer whose events are full is the reason of the close.
def test_an_overflow_drains_the_events_and_closes_them_with_the_limit() -> Result[Void]
  slow = started(Sinks.new(), 1, "c", 1)
  for number in [7, 8, 9]
    _ = Sinks.deliver(slow.sinks, delivered("c", number))
  end

  try Test.eq(Sinks.drain(slow.sinks, 1, "c"), [7, 8, 9])
  _ = Sinks.overflow(slow.sinks, 1, "c")
  try Test.eq(read(slow.events), ["amqp.limit"])
  failing do |e|
    full = started(Sinks.new(), 1, "c", 0)
    _ = Sinks.deliver(full.sinks, delivered("c", 1))
    _ = Sinks.finish(full.sinks, ended("c", Replies.Reason.Failed(e)))
    Test.eq(read(full.events).take(2), ["m1", "ended"])
  end
end

# A consumer that never started (its `consume` was dropped for its time) is forgotten once nothing makes it alive, and
# its events are never made; one that started is left to its own end.
def test_a_consumer_that_never_started_is_forgotten_and_one_that_started_is_kept() -> Result[Void]
  mine = started(Sinks.new(), 1, "mine", 1)
  handoff: Channel[Channel[Messages.Event]] = Channel.new(1)
  late = Sinks.Waiting(id: 1, tag: "late", handoff: Sinks.Handoff(events: handoff, signal: none))
  waiting = Sinks.wait(mine.sinks, late)
  try Test.eq(Sinks.starting?(waiting), true)
  left = Sinks.stale(waiting, ->(_: Int, _: String) { false })
  try Test.eq(Sinks.starting?(left), false)
  try Test.eq(handoff.empty?, true)
  try Test.eq(Sinks.deliver(left, delivered("mine", 1)), true)
  Test.eq(Sinks.deliver(left, delivered("late", 2)), false)
end

def test_the_consumers_of_a_channel_that_is_gone_end_together() -> Result[Void]
  failing do |e|
    first = started(Sinks.new(), 1, "a", 1)
    second = started(first.sinks, 1, "b", 1)
    other = started(second.sinks, 2, "c", 1)
    left = Sinks.release(other.sinks, 1, e)
    try Test.eq([read(first.events).take(1), read(second.events).take(1)], [["ended"], ["ended"]])
    try Test.eq(Sinks.ids(left), [2])
    Sinks.release_all(left, e)
    Test.eq(read(other.events).take(1), ["ended"])
  end
end
