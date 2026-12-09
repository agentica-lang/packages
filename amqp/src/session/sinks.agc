## Where the messages of the consumers go: the events channel of each consumer of each channel, which the caller of
## `consume` reads. The session writes to it with no wait (a slow reader never holds the session), so a message that
## does not fit is refused (`deliver` is false) and the consumer is over. The end of a consumer is told as an event
## when it fits and as the reason of the close when it does not, so a reader always learns it: `recv` gives the events
## that were in, and then the error.

import Errors from "../errors"
import Failure from "../protocol/failure"
import Messages from "../message"
import Replies from "../channels/replies"

## The messages that the events of a consumer hold when its channel has no limit (0), besides the 2 that every events has
## for its end.
UNLIMITED_EVENTS = 1_000

## A consumer whose `consume-ok` was not given to its caller yet.
struct Waiting
  id: Int
  tag: String
end

## The events channels, by channel id and consumer tag, and the consumers that wait to start.
struct Sinks
  private

  by_channel: Map[Int, Map[String, Channel[Messages.Event]]]
  starting: List[Waiting]
end

## The events that `open` made, and the sinks with them.
struct Opened
  sinks: Sinks
  events: Channel[Messages.Event]
end

## No consumer.
def new() -> Sinks = Sinks(by_channel: {}, starting: [])

## The channel ids that have a consumer, lowest first.
def ids(sinks: Sinks) -> List[Int] = sinks.by_channel.keys.sort()

## The events of the consumer `tag` of the channel `id`, made for the `prefetch` that the broker applies to it. The
## consumer waits to start: `started` tells that its caller has it, and `stale` closes it when it never will.
def open(sinks: Sinks, id: Int, tag: String, prefetch: Int) -> Opened
  capacity = prefetch + 2
  if prefetch < 1
    capacity = UNLIMITED_EVENTS + 2
  end

  events: Channel[Messages.Event] = Channel.new(capacity)
  held = add(sinks, id, tag, events)
  Opened(sinks: held.with(starting: held.starting.push(Waiting(id: id, tag: tag))), events: events)
end

## The events of the consumer `tag` of the channel `id`, as they are (the caller has them already).
def add(sinks: Sinks, id: Int, tag: String, events: Channel[Messages.Event]) -> Sinks
  consumers = sinks.by_channel.get(id).unwrap_or({})
  sinks.with(by_channel: sinks.by_channel.put(id, consumers.put(tag, events)))
end

## The consumer `tag` of the channel `id` was given to its caller.
def started(sinks: Sinks, id: Int, tag: String) -> Sinks
  sinks.with(starting: sinks.starting.select { |waiting| waiting.id != id or waiting.tag != tag })
end

## Whether a consumer waits to start.
def starting?(sinks: Sinks) -> Bool = not sinks.starting.empty?

## The consumers that wait to start and are not `alive` any more (their `consume` was dropped for its time, or its
## channel is gone) close with no event: nobody has their events.
def stale(sinks: Sinks, alive: Fn[Int, String, Bool]) -> Sinks
  left = sinks
  for waiting in sinks.starting
    next if alive.call(waiting.id, waiting.tag)

    case events_of(left, waiting.id, waiting.tag)
      some(events) -> events.close
      none -> nil
    end

    left = started(forget(left, waiting.id, waiting.tag), waiting.id, waiting.tag)
  end

  left
end

## Gives the message to its consumer: true when it was taken, false when the consumer has no events (it is over, or
## nobody started it) or they are full or closed (the reader left, or does not read).
def deliver(sinks: Sinks, delivered: Replies.Delivered) -> Bool
  case events_of(sinks, delivered.id, delivered.deliver.consumer_tag)
    some(events) ->
      delivery = Messages.delivery_of(delivered.deliver, delivered.content)
      events.send(Messages.Event.Delivered(delivery), 0).ok?
    none -> false
  end
end

## The consumer is over (or started for nobody, as one that the caller cancelled): its end is an event (for the broker's
## cancel and for an error), and its events close. One that the caller cancelled just closes, and a reader that did not
## take what was in (the events are full) gets the end as the reason of the close.
def finish(sinks: Sinks, ended: Replies.Ended) -> Sinks
  case events_of(sinks, ended.id, ended.tag)
    some(events) ->
      case ended.reason
        Replies.Reason.Cancelled -> events.close
        Replies.Reason.CancelledByBroker -> told(events, Messages.Event.Cancelled(ended.tag), broker_cancel(ended.tag))
        Replies.Reason.Failed(e) -> told(events, Messages.Event.Ended(e), some(e))
      end

      forget(sinks, ended.id, ended.tag)
    none -> sinks
  end
end

## The consumer `tag` of the channel `id` did not read its events: they close with `amqp.limit`, after what is in.
def overflow(sinks: Sinks, id: Int, tag: String) -> Sinks
  full: Result[Void] = Errors.limit("the consumer #{Failure.printable(tag)} does not read its messages")
  case events_of(sinks, id, tag)
    some(events) ->
      case full
        error(e) -> events.close(e)
        ok(_) -> events.close
      end

    none -> nil
  end

  forget(sinks, id, tag)
end

## Every consumer of the channel `id` ends with `e` (the channel is gone, and no consumer of it was told yet).
def release(sinks: Sinks, id: Int, e: Error) -> Sinks
  for tag in sinks.by_channel.get(id).unwrap_or({}).keys.sort()
    case events_of(sinks, id, tag)
      some(events) -> told(events, Messages.Event.Ended(e), some(e))
      none -> nil
    end
  end

  sinks.with(by_channel: sinks.by_channel.delete(id))
end

## Every consumer of every channel ends with `e`: the connection is over.
def release_all(sinks: Sinks, e: Error) -> Void
  for id in ids(sinks)
    _ = release(sinks, id, e)
  end
end

private

def events_of(sinks: Sinks, id: Int, tag: String) -> Optional[Channel[Messages.Event]]
  sinks.by_channel.get(id).unwrap_or({}).get(tag)
end

def forget(sinks: Sinks, id: Int, tag: String) -> Sinks
  case sinks.by_channel.get(id)
    some(consumers) ->
      left = consumers.delete(tag)
      return sinks.with(by_channel: sinks.by_channel.delete(id)) if left.empty?

      sinks.with(by_channel: sinks.by_channel.put(id, left))
    none -> sinks
  end
end

# The end as an event; when the events are full, as the reason of the close.
def told(events: Channel[Messages.Event], event: Messages.Event, reason: Optional[Error]) -> Void
  if events.send(event, 0).ok?
    events.close
    return
  end

  case reason
    some(e) -> events.close(e)
    none -> events.close
  end
end

# The error that a reader of full events gets when the broker cancelled its consumer.
def broker_cancel(tag: String) -> Optional[Error]
  cancelled: Result[Void] = Errors.closed_channel("the broker cancelled the consumer #{Failure.printable(tag)}", none)
  case cancelled
    error(e) -> some(e)
    ok(_) -> none
  end
end
