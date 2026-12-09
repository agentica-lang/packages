## Where the messages of the consumers go: the events channel of each consumer of each channel, which the caller of
## `consume` reads. The session writes to it with no wait (a slow reader never holds the session), so a message that
## does not fit is refused (`deliver` is false) and the consumer is over. The end of a consumer is told as an event
## when it fits and as the reason of the close when it does not, so a reader always learns it: `recv` gives the events
## that were in, and then the error.

import Errors from "../errors"
import Failure from "../protocol/failure"
import Messages from "../message"
import Replies from "../channels/replies"
import Watch from "watch"

## The messages that the events of a consumer hold when its channel has no limit (0), besides the 2 that every events
## has for its end.
UNLIMITED_EVENTS = 1_000

## How the caller of `consume` gets its events (the channel that the events are sent through) and, with `Link`, the
## channel of the watcher of its reader.
struct Handoff
  events: Channel[Channel[Messages.Event]]
  signal: Optional[Channel[Watch.Signal]]
end

## A consumer whose `consume-ok` was not given to its caller yet: where its events go when it starts (`handoff`).
struct Waiting
  id: Int
  tag: String
  handoff: Handoff
end

## The events of a consumer, the monitor that tells them that the session ended, and with `Link` a second monitor that
## tells the watcher of the reader; both are removed when the consumer is over.
struct Sink
  events: Channel[Messages.Event]
  monitor: Ref
  watcher: Optional[Ref]
  signal: Optional[Channel[Watch.Signal]]
end

## The events channels, by channel id and consumer tag, and the consumers that wait to start.
struct Sinks
  private

  by_channel: Map[Int, Map[String, Sink]]
  starting: List[Waiting]
end

## No consumer.
def new() -> Sinks = Sinks(by_channel: {}, starting: [])

## The channel ids that have a consumer, lowest first.
def ids(sinks: Sinks) -> List[Int] = sinks.by_channel.keys.sort()

## A consumer that waits for its `consume-ok`: its events are made when it comes (`begin`), for the prefetch that the
## broker applies by then, and `stale` forgets it when it never does.
def wait(sinks: Sinks, waiting: Waiting) -> Sinks = sinks.with(starting: sinks.starting.push(waiting))

## Whether a consumer waits to start.
def starting?(sinks: Sinks) -> Bool = not sinks.starting.empty?

## The consumer `tag` of the channel `id` starts: its events hold the `prefetch` and 2 more (1000 and 2 more with no
## limit), so a reader that acks what it reads never fills them, and go to its caller through the handoff of its
## `consume`. The events are told when the session ends, even by a cancel or a crash, which run no code of the session: a
## monitor of the session task sends `Ended` after the messages that were in (the events are not closed by it, so `Ended`
## is the last event to read). With `Link` a second monitor tells the watcher of the reader, which cancels it: the events
## are told too, for another task that reads them.
def begin(sinks: Sinks, id: Int, tag: String, prefetch: Int) -> Sinks
  case waiting_for(sinks, id, tag)
    some(waiting) ->
      capacity = prefetch + 2
      if prefetch < 1
        capacity = UNLIMITED_EVENTS + 2
      end

      events: Channel[Messages.Event] = Channel.new(capacity)
      monitor = Task.monitor(Task.current(), events) do |_| session_ended() end
      watcher = watching(waiting.handoff.signal)
      _ = waiting.handoff.events.send(events, 0)
      sink = Sink(events: events, monitor: monitor, watcher: watcher, signal: waiting.handoff.signal)
      consumers = sinks.by_channel.get(id).unwrap_or({})
      left = sinks.starting.select { |other| other.id != id or other.tag != tag }
      Sinks(by_channel: sinks.by_channel.put(id, consumers.put(tag, sink)), starting: left)
    none -> sinks
  end
end

## The consumers that wait to start and are not `alive` any more (their `consume` was dropped for its time, or its
## channel is gone) are forgotten: nobody has their events yet.
def stale(sinks: Sinks, alive: Fn[Int, String, Bool]) -> Sinks
  sinks.with(starting: sinks.starting.select { |waiting| alive.call(waiting.id, waiting.tag) })
end

## Gives the message to its consumer: true when it was taken, false when the consumer has no events (it is over, or
## nobody started it) or they are full or closed (the reader left, or does not read).
def deliver(sinks: Sinks, delivered: Replies.Delivered) -> Bool
  case events_of(sinks, delivered.id, delivered.deliver.consumer_tag)
    some(events) ->
      delivery = Messages.delivery_of(
        delivered.deliver,
        delivered.content,
        Task.current().id,
        delivered.id,
        delivered.serial,
      )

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

## The delivery tags of the messages that the events of the consumer still hold, which are taken out of them: the reader
## never gets them, so the session rejects them with `requeue` (a consumer with `no_ack` loses them).
def drain(sinks: Sinks, id: Int, tag: String) -> List[Int]
  taken: List[Int] = []
  case events_of(sinks, id, tag)
    some(events) ->
      while true
        case events.recv(0)
          ok(Messages.Event.Delivered(delivery)) -> taken = taken.push(delivery.delivery_tag)
          ok(_) -> nil
          error(_) -> break
        end
      end

    none -> nil
  end

  taken
end

## The consumer `tag` of the channel `id` did not read its events (`drain` took what was in): they close with
## `amqp.limit`, and that is all the reader gets.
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

  left = sinks
  for tag in sinks.by_channel.get(id).unwrap_or({}).keys.sort()
    left = forget(left, id, tag)
  end

  left
end

## Every consumer of every channel ends with `e`: the connection is over.
def release_all(sinks: Sinks, e: Error) -> Void
  for id in ids(sinks)
    _ = release(sinks, id, e)
  end
end

private

def events_of(sinks: Sinks, id: Int, tag: String) -> Optional[Channel[Messages.Event]]
  sinks.by_channel.get(id).unwrap_or({}).get(tag).map { |sink| sink.events }
end

def waiting_for(sinks: Sinks, id: Int, tag: String) -> Optional[Waiting]
  case sinks.starting.find { |waiting| waiting.id == id and waiting.tag == tag }
    ok(waiting) -> some(waiting)
    error(_) -> none
  end
end

# What the events tell a reader of a session that ended in a way that told nothing (a crash or a cancel): the end
# of the connection, after the messages that were in.
def session_ended() -> Messages.Event
  gone: Result[Void] = Errors.closed("the connection ended")
  case gone
    error(e) -> Messages.Event.Ended(e)
    ok(_) -> Messages.Event.Cancelled("")
  end
end

# The monitor of the session task (a `TaskRef`, so a crash of the session is not counted as observed by it).
def watching(signal: Optional[Channel[Watch.Signal]]) -> Optional[Ref]
  case signal
    some(watcher) -> some(Task.monitor(Task.current(), watcher) do |_| Watch.Signal.SessionEnded end)
    none -> none
  end
end

# The consumer is over: the session no longer tells its events (or the watcher of its reader) when it ends, and the
# watcher ends.
def retire(sink: Sink) -> Void
  _ = Task.demonitor(sink.monitor)
  case sink.watcher
    some(watching) -> _ = Task.demonitor(watching)
    none -> nil
  end

  case sink.signal
    some(watcher) -> watcher.close
    none -> nil
  end
end

def forget(sinks: Sinks, id: Int, tag: String) -> Sinks
  case sinks.by_channel.get(id)
    some(consumers) ->
      case consumers.get(tag)
        some(sink) -> retire(sink)
        none -> nil
      end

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
