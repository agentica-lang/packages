## The consumers of one channel and the deliveries that wait for an ack, as pure rules. A consumer is `Active` from its
## `consume-ok` until the broker cancels it, or until we send `basic.cancel`; then it is `Cancelling` until `cancel-ok`,
## and what the broker had already sent for it is still given to it (and can be acked): only what comes after `cancel-ok`
## is a breach. A consumer is `Orphaned` when nobody can take its messages (its `consume-ok` came after the caller left,
## or went to nobody): a message for it that needs an ack is held, given to nobody (`Route.Hold`), and goes back to its
## queue (`basic.reject` with `requeue`) when the consumer is over, so the broker does not hand it back to the same
## consumer while our cancel waits; one that does not need an ack is lost (`Route.Drop`: the broker took it as
## delivered, so it cannot be saved). A delivery for a tag that is not a consumer is a breach: the error is
## `amqp.protocol` with the reply code to tell the broker.
##
## The delivery tags that wait for an ack, per channel, are kept here too: a tag is acked, nacked or rejected once, and
## the broker closes the channel (406) for one that it does not know, so a second ack is `amqp.argument` and nothing is
## sent. A consumer with `no_ack` has no tags to settle.

import Errors from "../errors"
import Failure from "../protocol/failure"
import Frames from "../protocol/frames"

## Where a consumer is: it gets its deliveries; we asked the broker to cancel it and wait for the answer, and it still
## gets what was sent before; or nobody takes its deliveries.
enum Phase
  Active
  Cancelling
  Orphaned
end

struct Consumer
  no_ack: Bool
  phase: Phase
  held: List[Int]
end

struct State
  private

  consumers: Map[String, Consumer]
  outstanding: Map[Int, Bool]
  counter: Int
end

## What to do with a delivery: give it to its consumer, hold it for a consumer that nobody takes, or let it go.
enum Route
  Accept(State)
  Hold(State)
  Drop
end

## A consumer tag, and the state that has used it.
struct Named
  state: State
  tag: String
end

## The state without a consumer, whether a caller took it (an `Orphaned` one was never known to a caller, and has no
## end to tell), and the delivery tags that it held, which go back to their queue.
struct Finished
  state: State
  taken: Bool
  held: List[Int]
end

## No consumer and no tag that waits for an ack.
def new() -> State = State(consumers: {}, outstanding: {}, counter: 0)

## The tags of the consumers that a caller took (not the `Orphaned` ones), in no order.
def tags(state: State) -> List[String]
  state.consumers.keys.select { |tag| state.consumers.get(tag).unwrap!.phase != Phase.Orphaned }
end

## Whether the tag is a consumer, in any phase.
def known?(state: State, tag: String) -> Bool = state.consumers.has_key?(tag)

## Whether the consumer is not `Active` any more: a cancel was written for it, or nobody takes its messages.
def leaving?(state: State, tag: String) -> Bool
  case state.consumers.get(tag)
    some(consumer) -> consumer.phase != Phase.Active
    none -> false
  end
end

## Whether nobody takes the messages of the consumer (the session cancelled it for its reader, or it started for
## nobody).
def orphaned?(state: State, tag: String) -> Bool
  case state.consumers.get(tag)
    some(consumer) -> consumer.phase == Phase.Orphaned
    none -> false
  end
end

## The delivery tags that wait for an ack, lowest first.
def outstanding(state: State) -> List[Int] = state.outstanding.keys.sort()

## The delivery tags that `Orphaned` consumers hold, lowest first: they are unacked at the broker, but nobody can ack
## them, so an ack of all up to a tag must not cover them.
def held(state: State) -> List[Int]
  state.consumers.keys.flat_map { |tag| state.consumers.get(tag).unwrap!.held }.sort()
end

## The tags that wait for an ack that `ack`, `nack` or `reject` of `tag` with `multiple` settles, lowest first (the tag 0
## with `multiple` is all of them).
def covered(state: State, tag: Int, multiple: Bool) -> List[Int]
  return [tag] if not multiple

  state.outstanding.keys.select { |waiting| tag == 0 or waiting <= tag }.sort()
end

## A tag for a consumer that none of `taken` (the tags of the consumers that are about to start) and no consumer has.
def generate(state: State, taken: List[String]) -> Named
  counter = state.counter
  tag = "agentica.#{counter + 1}"
  while state.consumers.has_key?(tag) or taken.include?(tag)
    counter += 1
    tag = "agentica.#{counter + 1}"
  end

  Named(state: state.with(counter: counter + 1), tag: tag)
end

## The consumer of `consume-ok`, `Active` or, when nobody takes it, `Orphaned`. A tag that is a consumer already is a
## breach.
def begin(state: State, tag: String, no_ack: Bool, orphaned: Bool = false) -> Result[State]
  if state.consumers.has_key?(tag)
    return Errors.breach(
      "consume-ok names the consumer #{Failure.printable(tag)}, which exists",
      Failure.COMMAND_INVALID,
    )
  end

  phase = Phase.Active
  if orphaned
    phase = Phase.Orphaned
  end

  ok(state.with(consumers: state.consumers.put(tag, Consumer(no_ack: no_ack, phase: phase, held: []))))
end

## `basic.cancel` was written for the consumer: it waits for `cancel-ok`, and gets what was sent before.
def cancelling(state: State, tag: String) -> State = moved(state, tag, Phase.Cancelling, true)

## Nobody takes the messages of the consumer from now on.
def orphan(state: State, tag: String) -> State = moved(state, tag, Phase.Orphaned, false)

## The consumer is over (the broker cancelled it or answered our cancel): the state without it.
def finish(state: State, tag: String) -> Finished
  without = state.with(consumers: state.consumers.delete(tag))
  case state.consumers.get(tag)
    some(consumer) -> Finished(state: without, taken: consumer.phase != Phase.Orphaned, held: consumer.held)
    none -> Finished(state: without, taken: false, held: [])
  end
end

## What a delivery is for. The tag of a message that needs an ack waits for it from now on.
def route(state: State, deliver: Frames.Deliver) -> Result[Route]
  case state.consumers.get(deliver.consumer_tag)
    some(consumer) ->
      case consumer.phase
        Phase.Orphaned -> ok(holding(state, deliver, consumer))
        Phase.Active -> ok(Route.Accept(track(state, deliver.tag, consumer.no_ack)))
        Phase.Cancelling -> ok(Route.Accept(track(state, deliver.tag, consumer.no_ack)))
      end

    none ->
      Errors.breach(
        "a message arrives for the consumer #{Failure.printable(deliver.consumer_tag)}, which does not exist",
        Failure.COMMAND_INVALID,
      )
  end
end

## The tag of a message that a caller got (`basic.get`) waits for its ack, unless the get had `no_ack`.
def track(state: State, tag: Int, no_ack: Bool) -> State
  return state if no_ack

  state.with(outstanding: state.outstanding.put(tag, true))
end

## `ack`, `nack` or `reject` of a tag, or of all up to it (`multiple`; the tag 0 is all of them): the state without
## the tags that it settles. A tag that does not wait for an ack (settled, no_ack, never delivered) is `amqp.argument`.
def settle(state: State, tag: Int, multiple: Bool) -> Result[State]
  return ok(state.with(outstanding: {})) if multiple and tag == 0

  if not state.outstanding.has_key?(tag)
    return Errors.argument("the delivery tag #{tag} does not wait for an ack on this channel")
  end

  return ok(state.with(outstanding: state.outstanding.delete(tag))) if not multiple

  remaining = state.outstanding
  for waiting in state.outstanding.keys
    if waiting <= tag
      remaining = remaining.delete(waiting)
    end
  end

  ok(state.with(outstanding: remaining))
end

## The channel ended: no consumer, no tag.
def clear(state: State) -> State = state.with(consumers: {}, outstanding: {})

private

# The consumer in another phase. A cancel that is written only moves an `Active` consumer, so one that nobody takes
# stays so.
def moved(state: State, tag: String, phase: Phase, only_active: Bool) -> State
  case state.consumers.get(tag)
    some(consumer) ->
      return state if only_active and consumer.phase != Phase.Active

      state.with(consumers: state.consumers.put(tag, consumer.with(phase: phase)))
    none -> state
  end
end

# A message for a consumer that nobody takes: lost when the broker took it as delivered, else held.
def holding(state: State, deliver: Frames.Deliver, consumer: Consumer) -> Route
  return Route.Drop if consumer.no_ack

  held = consumer.with(held: consumer.held + [deliver.tag])
  Route.Hold(state.with(consumers: state.consumers.put(deliver.consumer_tag, held)))
end
