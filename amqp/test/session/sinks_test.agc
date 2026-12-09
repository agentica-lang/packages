import Errors from "../../src/errors"
import Frames from "../../src/protocol/frames"
import Content from "../../src/protocol/content"
import Messages from "../../src/message"
import Replies from "../../src/channels/replies"
import Sinks from "../../src/session/sinks"

# The events of the consumers: a message that does not fit is refused (the session never waits for a reader), and
# the end
# of a consumer reaches its reader as an event when it fits and as the reason of the close when it does not.
private

def events(capacity: Int) -> Channel[Messages.Event] = Channel.new(capacity)

def delivered(tag: String, number: Int) -> Replies.Delivered
  deliver = Frames.Deliver(consumer_tag: tag, tag: number, redelivered: false, exchange: "x", routing_key: "k")
  Replies.Delivered(
    id: 1,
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
  room = events(2)
  sinks = Sinks.add(Sinks.new(), 1, "c", room)
  try Test.eq([Sinks.deliver(sinks, delivered("c", 1)), Sinks.deliver(sinks, delivered("c", 2))], [true, true])
  try Test.eq(Sinks.deliver(sinks, delivered("c", 3)), false)
  try Test.eq(Sinks.deliver(sinks, delivered("other", 4)), false)
  room.close
  try Test.eq(Sinks.deliver(Sinks.add(Sinks.new(), 1, "d", room), delivered("d", 5)), false)
  Test.eq(Sinks.ids(sinks), [1])
end

def test_the_end_of_a_consumer_is_an_event_that_fits_and_then_the_events_close() -> Result[Void]
  room = events(4)
  sinks = Sinks.add(Sinks.new(), 1, "c", room)
  _ = Sinks.deliver(sinks, delivered("c", 1))
  after = Sinks.finish(sinks, ended("c", Replies.Reason.CancelledByBroker))
  try Test.eq(read(room).take(2), ["m1", "cancelled"])
  try Test.eq(Sinks.ids(after), [])

  # A consumer that the caller cancelled just closes.
  ours = events(4)
  _ = Sinks.finish(Sinks.add(Sinks.new(), 1, "c", ours), ended("c", Replies.Reason.Cancelled))
  try Test.eq(read(ours).size, 1)
  failing do |e|
    failed = events(4)
    _ = Sinks.finish(Sinks.add(Sinks.new(), 1, "c", failed), ended("c", Replies.Reason.Failed(e)))
    Test.eq(read(failed).take(1), ["ended"])
  end
end

# A reader that left the events full is told by the close: the messages that were in, then the error of the end.
def test_the_end_of_a_consumer_with_full_events_is_the_reason_of_the_close() -> Result[Void]
  slow = events(1)
  slower = Sinks.add(Sinks.new(), 1, "c", slow)
  _ = Sinks.deliver(slower, delivered("c", 1))
  _ = Sinks.overflow(slower, 1, "c")
  try Test.eq(read(slow), ["m1", "amqp.limit"])
  failing do |e|
    full = events(1)
    sinks = Sinks.add(Sinks.new(), 1, "c", full)
    _ = Sinks.deliver(sinks, delivered("c", 1))
    _ = Sinks.finish(sinks, ended("c", Replies.Reason.Failed(e)))
    Test.eq(read(full), ["m1", "amqp.closed.connection"])
  end
end

# A consumer that never started (its `consume` was dropped for its time) closes with no event once nothing makes it
# alive; one that started is left to its own end.
def test_a_consumer_that_never_started_is_closed_and_one_that_started_is_kept() -> Result[Void]
  opened = Sinks.open(Sinks.new(), 1, "late", 1)
  mine = Sinks.open(opened.sinks, 1, "mine", 1)
  taken = Sinks.started(mine.sinks, 1, "mine")
  try Test.eq(Sinks.starting?(taken), true)
  left = Sinks.stale(taken, ->(_: Int, _: String) { false })
  try Test.eq(Sinks.starting?(left), false)
  try Test.eq(read(opened.events), ["channel.closed"])
  try Test.eq(Sinks.deliver(left, delivered("mine", 1)), true)
  try Test.eq(Sinks.deliver(left, delivered("late", 2)), false)

  # Capacity: the prefetch and 2 more; 1000 and 2 more with no limit.
  limited = Sinks.open(Sinks.new(), 1, "c", 3)
  sent = (1..6).map { |number| Sinks.deliver(limited.sinks, delivered("c", number)) }
  try Test.eq(sent, [true, true, true, true, true, false])
  unlimited = Sinks.open(Sinks.new(), 1, "c", 0)
  Test.eq(
    (1..1_003)
      .map { |number| Sinks.deliver(unlimited.sinks, delivered("c", number)) }
      .select { |accepted| not accepted }
      .size,
    1,
  )
end

def test_the_consumers_of_a_channel_that_is_gone_end_together() -> Result[Void]
  failing do |e|
    first = events(2)
    second = events(2)
    other = events(2)
    sinks = Sinks.add(Sinks.add(Sinks.add(Sinks.new(), 1, "a", first), 1, "b", second), 2, "c", other)
    left = Sinks.release(sinks, 1, e)
    try Test.eq([read(first).take(1), read(second).take(1)], [["ended"], ["ended"]])
    try Test.eq(Sinks.ids(left), [2])
    Sinks.release_all(left, e)
    Test.eq(read(other).take(1), ["ended"])
  end
end
