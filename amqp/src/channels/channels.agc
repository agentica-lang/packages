## The channels of a connection as pure rules: which ids are free, the one call that each channel has in flight (the
## broker answers the calls of a channel in order, so a second call waits behind the first), and what a method of the
## broker does to a channel and to its calls. Nothing here reads a clock or does I/O: every function takes the state
## and the time, and gives the next state, the frames to write and the answers to give, which the session does.
##
## A channel has a serial, which is never used again, besides its id: the id is free again once the channel is closed,
## and a handle that still has the old serial must not reach the new channel.
##
## A channel is `Opening` until `open-ok`, `Open` (one call in flight, the others waiting), `Closing` after we sent
## `channel.close` (what the broker sends before `close-ok` is ignored) and `Closed`, with the error that closed it
## when the broker did. A call whose caller gave up stays in flight until the broker answers it, so the answer is not
## taken for a breach; the calls behind it wait for their own time.
##
## After `confirm.select-ok` a channel has the tracker of its publisher confirms (`Confirms`): a publish is numbered
## here, the `ack`, `nack` and `basic.return` of the broker are routed to it, and a caller that waits for a number is
## told with the outcome. When the channel closes, or the connection ends, the callers that wait are told with the error,
## and a number that nobody waits for fails at its next wait.
##
## `basic.consume` starts a consumer (`Consumers`): after its `consume-ok` the `basic.deliver` of the broker, with its
## message, comes out of a step as a `Delivered`, and the end of a consumer (the broker cancelled it, our `basic.cancel`
## was answered, or the channel or the connection ended) as an `Ended` with its reason. What the broker had sent for a
## consumer that we cancelled is still delivered until `cancel-ok`. A message that nobody can take goes back to its queue
## with `basic.reject` (and is lost with `no_ack`): that of a consumer whose `consume-ok` came after its caller left, and
## the `get-ok` that comes after its `get` timed out. A message that needs an ack has its delivery tag kept until
## `acknowledge` settles it.
##
## `W` is what names a caller, to give it its answer: the session uses the reply of an actor, and a test a number.

import Calls from "calls"
import Confirms from "confirms"
import Consumers from "consumers"
import Content from "../protocol/content"
import Errors from "../errors"
import Failure from "../protocol/failure"
import Methods from "../protocol/methods"
import Frames from "../protocol/frames"
import Replies from "replies"

export Replies.Reply
export Replies.Answer
export Replies.Reason
export Replies.Ended
export Replies.Delivered

## The most channels that a connection uses, whatever `channel_max` it agreed (the size of the outbox follows it).
MAX_CHANNELS = 4_096
## The most publishes of a channel that wait for the broker at once, and the number of publishes an outcome is kept for.
CONFIRM_LIMIT = 10_000

## A call on a channel: the request (to know its answer), its frame, where the answer goes, and the time (monotonic
## ms) after which nobody waits for it: the caller stops waiting at `deadline`, and the call is dropped if it still
## waits behind another one then. The session derives the caller's wait limit and this `deadline` from one value.
struct Call[W]
  request: Frames.Method
  frame: Bytes
  reply: Optional[W]
  deadline: Int
end

## What a rule decided: the next state, the frames to write (in order) and the answers to give, the messages for the
## consumers, the consumers that are over, and the consumers that started for nobody (`dropped`: no caller knew them, so
## the session sets nothing up for them, and what it set up for the start goes, as for a consumer that was cancelled).
struct Step[W]
  state: State[W]
  frames: List[Bytes]
  answers: List[Replies.Answer[W]]
  deliveries: List[Replies.Delivered] = []
  ended: List[Replies.Ended] = []
  dropped: List[Replies.Ended] = []
end

## A consumer that is starting: the step of its `basic.consume` (written now or queued behind the call in flight) and
## the tag that names it.
struct Consuming[W]
  step: Step[W]
  tag: String
end

## What a publish gets from its channel: the state with the number registered (a channel in confirm mode), the number,
## and the properties to publish with (those of the caller, and the number in the header of a `mandatory` message).
struct Numbered[W]
  state: State[W]
  number: Optional[Int]
  properties: Content.Properties
end

struct State[W]
  private

  slots: Map[Int, Slot[W]]
  limit: Int
  frame_max: Int
  serial: Int
  lowest: Int
  confirm_limit: Int
end

## The channels that a connection uses: the `channel_max` that was agreed, and at most `MAX_CHANNELS`.
def limit_of(tune: Frames.Tune) -> Int = [tune.channel_max, MAX_CHANNELS].min.unwrap!

## No channel is open. `limit` is the most ids (1 to `limit`) and `frame_max` the size of the frames made here;
## `confirm_limit` is the `limit` of the tracker of each channel that goes into confirm mode: under 1 is `amqp.argument`.
def new[W](limit: Int, frame_max: Int, confirm_limit: Int = CONFIRM_LIMIT) -> Result[State[W]]
  return Errors.argument("the limit of confirms is #{confirm_limit}, and it must be over 0") if confirm_limit < 1

  ok(State(slots: {}, limit: limit, frame_max: frame_max, serial: 0, lowest: 1, confirm_limit: confirm_limit))
end

## Opens the lowest free id: its `channel.open` is the frame, and `reply` gets `Reply.Opened` at `open-ok`. No free id
## is `amqp.limit`.
def open[W](state: State[W], reply: W) -> Step[W]
  id = free_id(state)
  if id > state.limit
    refused: Result[Replies.Reply] = Errors.limit("all #{state.limit} channels are in use")
    return Step(state: state, frames: [], answers: [Replies.Answer(to: reply, outcome: refused)])
  end

  serial = state.serial + 1
  slot = Slot(serial: serial, life: Life.Opening(reply), consumers: Consumers.new())
  opened = state.with(slots: state.slots.put(id, slot), serial: serial, lowest: id + 1)
  Step(state: opened, frames: [method_frame(state, id, Frames.Method.ChannelOpen)], answers: [])
end

## A call on the channel of a handle: written now when the channel has none in flight, else queued behind it. A
## channel that is closed or closing, or that the handle does not name any more, fails the call.
def call[W](state: State[W], id: Int, serial: Int, call: Call[W], now: Int) -> Step[W]
  case named(state, id, serial)
    some(slot) -> place(state, id, slot, call, now)
    none -> refuse(state, call, Errors.closed_channel("the channel is closed", none))
  end
end

## Closes a channel for the caller (`waiter`, when there is one): `channel.close` goes out, the calls of the channel
## fail with `amqp.closed.channel`, and the id is free again at `close-ok`. A channel that is closed or closing, or
## that the handle does not name, has nothing to close: the waiter is answered at once.
def close[W](state: State[W], id: Int, serial: Int, waiter: Optional[W]) -> Step[W]
  case named(state, id, serial)
    some(slot) -> closing(state, id, slot, waiter)
    none -> Step(state: state, frames: [], answers: closed_answer(waiter))
  end
end

## Starts a consumer: `basic.consume` is a call of the channel, answered with `consume-ok`, from which the consumer gets
## its deliveries. The tag is the one of `request`, or one that this makes when it is empty; one that a consumer (or a
## consume that is waiting) has already is `amqp.argument`, and so is `nowait`, which has no answer to start the
## consumer from. The frame is made here, so one over `frame_max` is `amqp.too_large` with nothing sent, and a channel
## that is not open is `amqp.closed.channel`. A channel whose `qos` has not been answered (a `qos` with `global` is not
## one) gets `basic.qos` with `default_prefetch` first, as a call that nobody waits for, unless one is queued already:
## it has the time of the consume, so it never goes out after the consume is dropped.
def consume[W](
  state: State[W],
  id: Int,
  serial: Int,
  request: Frames.Consume,
  reply: W,
  deadline: Int,
  default_prefetch: Int,
  now: Int,
) -> Result[Consuming[W]]
  return Errors.argument("a consume with nowait has no answer to start the consumer from") if request.nowait

  slot = try usable_slot(state, id, serial)
  chosen = try choose_tag(slot, request.consumer_tag)
  method = Frames.Method.BasicConsume(request.with(consumer_tag: chosen.tag))
  frame = try Methods.frame(id, method, state.frame_max)
  call = Call(request: method, frame: frame, reply: some(reply), deadline: deadline)
  held = slot.with(consumers: chosen.state)
  first = defaulted(state, id, held, default_prefetch, deadline, now)
  step = place(first.state, id, first.state.slots.get(id).unwrap!, call, now)
  ok(Consuming(step: step.with(frames: first.frames + step.frames), tag: chosen.tag))
end

## The prefetch that the broker applies to a consumer that starts now on the channel `id`: what its answers have set so
## far (the broker answers in order, so a `consume-ok` has them all), the `default` before any, and the widest of them
## when a `qos` with `global` was answered too (RabbitMQ 4.3 and later apply it to each consumer). 0 is no limit.
def prefetch_of[W](state: State[W], id: Int, default: Int) -> Int
  case state.slots.get(id)
    some(slot) ->
      base = slot.prefetch.unwrap_or(default)
      case slot.wide
        some(wide) ->
          return 0 if base == 0 or wide == 0

          return wide if wide > base

          base
        none -> base
      end

    none -> default
  end
end

## Cancels a consumer: `basic.cancel` is a call of the channel, answered with `cancel-ok`. What the broker sent before
## it answers is still delivered, and can be acked. A tag that is not a consumer of the channel (it never was, or the
## broker cancelled it) and one that is being cancelled already are `amqp.argument`, and a channel that is not open
## `amqp.closed.channel`. A consumer that the session cancelled itself (its reader left or did not read) is answered
## `ok` at once, as its cancel is on its way.
def cancel[W](state: State[W], id: Int, serial: Int, tag: String, reply: W, deadline: Int, now: Int) -> Step[W]
  case usable_slot(state, id, serial)
    error(e) -> answer_with(state, reply, error(e))
    ok(slot) ->
      if not Consumers.known?(slot.consumers, tag)
        return answer_with(
          state,
          reply,
          Errors.argument("the channel has no consumer named #{Failure.printable(tag)}"),
        )
      end

      if Consumers.orphaned?(slot.consumers, tag)
        return answer_with(state, reply, ok(Replies.Reply.Answered(Frames.Method.BasicCancelOk(tag))))
      end

      if Consumers.leaving?(slot.consumers, tag) or cancelling_tags(slot).include?(tag)
        return answer_with(state, reply, Errors.argument("the consumer #{Failure.printable(tag)} is being cancelled"))
      end

      method = Frames.Method.BasicCancel(Frames.Cancel(consumer_tag: tag, nowait: false))
      call = Call(request: method, frame: method_frame(state, id, method), reply: some(reply), deadline: deadline)
      place(state, id, slot, call, now)
  end
end

## `basic.ack`, `basic.nack` or `basic.reject` (the `method`): its frame, written now, and the delivery tags that it
## settles are no longer kept. A tag that does not wait for an ack on the channel (settled, a consumer with `no_ack`,
## never delivered) is `amqp.argument` with nothing sent, since the broker closes the channel for it. A channel that
## is not open is `amqp.closed.channel`, and any other method `amqp.argument`.
def acknowledge[W](state: State[W], id: Int, serial: Int, method: Frames.Method) -> Result[Step[W]]
  slot = try usable_slot(state, id, serial)
  settled = try settling(slot.consumers, method)
  frames = settle_frames(state, id, slot.consumers, method)
  ok(Step(state: put(state, id, slot.with(consumers: settled)), frames: frames, answers: []))
end

## What a method of the broker on a channel means. A method that has no place there (an answer to nothing, a method on
## a channel that is not open) is a breach: the error is `amqp.protocol` with the reply code to tell the broker.
def on_method[W](state: State[W], id: Int, method: Frames.Method, now: Int) -> Result[Step[W]]
  case state.slots.get(id)
    some(slot) -> on_slot(state, id, slot, method, now)
    none -> Errors.breach("a method arrives on channel #{id}, which is not open", Failure.CHANNEL_ERROR)
  end
end

## A method of the broker that comes with a message, once the message is whole: the answer of a `basic.get` that is in
## flight, a `basic.deliver` for a consumer, or a `basic.return` on a channel in confirm mode (the message itself is not
## kept: the caller has it). Any other is a breach, with the same codes as a method with no place there. A `get-ok` that
## comes at or after the `deadline` of its call is not given to the caller (who is answered with `amqp.timeout`): it is
## rejected with `requeue`, unless the get had `no_ack`, and then it is lost.
def on_command[W](state: State[W], id: Int, command: Content.Command, now: Int) -> Result[Step[W]]
  case state.slots.get(id)
    some(slot) -> on_command_slot(state, id, slot, command, now)
    none -> Errors.breach("a message arrives on channel #{id}, which is not open", Failure.CHANNEL_ERROR)
  end
end

## Whether a call can be written on the channel of a handle without waiting for an answer (a publish): the channel is
## open. One that is closed, closing or not open yet, or that the handle does not name any more, is
## `amqp.closed.channel`.
def writable[W](state: State[W], id: Int, serial: Int) -> Result[Void]
  case named(state, id, serial)
    some(slot) ->
      _ = try usable(slot)
      ok()
    none -> Errors.closed_channel("the channel is closed", none)
  end
end

## The number for a publish, which the caller writes at once: the state is the one to keep only if the message is
## written. A channel that is not open is `amqp.closed.channel`; a `mandatory` publish on a channel that is not in confirm
## mode is `amqp.argument` (a return could not be joined to its publish), and `limit` publishes that wait for the broker
## are `amqp.limit`. While a `confirm.select` is in flight the answer is none, for the publish to come later: the broker
## numbers what it reads after that call, so a message that is written then must have a number. The number is given
## and the message queued in one step of the caller: whoever fails before the caller has been told the number (a header
## over `frame_max`, a caller that left) must drop the returned state, or the number would be used and never
## published; once the caller holds the number, a failed write keeps the state and ends the connection, which fails the
## confirm of that number.
def publish[W](
  state: State[W],
  id: Int,
  serial: Int,
  publication: Frames.Publication,
  properties: Content.Properties,
) -> Result[Optional[Numbered[W]]]
  try writable(state, id, serial)
  slot = named(state, id, serial).unwrap!
  return ok(none) if selecting?(slot)

  case slot.confirms
    some(tracker) ->
      published = try Confirms.publish(
        tracker,
        publication.exchange,
        publication.routing_key,
        publication.mandatory,
        properties,
      )

      kept = put(state, id, slot.with(confirms: some(published.state)))
      ok(some(Numbered(state: kept, number: some(published.number), properties: published.properties)))
    none ->
      return Errors.argument("a mandatory publish needs the channel in confirm mode") if publication.mandatory

      ok(some(Numbered(state: state, number: none, properties: properties)))
  end
end

## A caller waits for the outcome of `number` until `deadline`: it is answered when the broker settles the number, with
## `amqp.timeout` (the number stays, for a later wait) when the time is over (`expire`), and with the error that closed
## the channel when it closes. A channel that is not in confirm mode, and a number that was never published or whose
## outcome was read or dropped, are `amqp.argument`.
def await[W](state: State[W], id: Int, serial: Int, number: Int, who: W, deadline: Int) -> Step[W]
  case named(state, id, serial)
    some(slot) -> awaiting(state, id, slot, number, who, deadline)
    none -> answer_with(state, who, Errors.closed_channel("the channel is closed", none))
  end
end

## A caller waits for the outcome of every publish of the channel that has one to wait for or to read, until
## `deadline`: it is answered with all of them, by number, when all are settled (they are read in that one step), and
## with `amqp.timeout` or the error that closed the channel when they are not, with nothing read. A number that
## somebody else reads meanwhile is left out of the map. A channel that is not in confirm mode is `amqp.argument`,
## and one that is not open `amqp.closed.channel`.
def await_all[W](state: State[W], id: Int, serial: Int, who: W, deadline: Int) -> Step[W]
  case named(state, id, serial)
    some(slot) -> gathering(state, id, slot, who, deadline)
    none -> answer_with(state, who, Errors.closed_channel("the channel is closed", none))
  end
end

## The outcomes of a wait for all the confirms that the caller did not take (it gave up as it was answered) are unread
## again on the channel `id`, as they were before the read.
def give_back[W](state: State[W], id: Int, outcomes: Map[Int, Replies.Outcome]) -> State[W]
  case state.slots.get(id)
    some(slot) ->
      case slot.confirms
        some(tracker) -> put(state, id, slot.with(confirms: some(Confirms.give_back(tracker, outcomes))))
        none -> state
      end

    none -> state
  end
end

## The callers whose time is over are answered with `amqp.timeout`.
def expire[W](state: State[W], now: Int) -> Step[W]
  answers: List[Replies.Answer[W]] = []
  slots = state.slots
  for id in state.slots.keys
    slot = state.slots.get(id).unwrap!
    case slot.confirms
      some(tracker) ->
        expired = Confirms.expire(tracker, now)
        answers = answers + expired.answers
        slots = slots.put(id, slot.with(confirms: some(expired.state)))
      none -> nil
    end
  end

  Step(state: state.with(slots: slots), frames: [], answers: answers)
end

## The earliest time (monotonic ms) at which a caller that waits for a confirm is to be answered with a timeout.
def next_deadline[W](state: State[W]) -> Optional[Int]
  deadlines: List[Int] = []
  for slot in state.slots.values
    case slot.confirms
      some(tracker) -> deadlines = deadlines + Confirms.next_deadline(tracker).to_a
      none -> nil
    end
  end

  deadlines.min
end

## The connection ended with the error `e`: every channel is closed and every call that waits fails with it.
def fail_all[W](state: State[W], e: Error) -> Step[W]
  answers: List[Replies.Answer[W]] = []
  ended: List[Replies.Ended] = []
  failed: Result[Replies.Reply] = Errors.ended(e)
  slots = state.slots
  for id in state.slots.keys
    slot = state.slots.get(id).unwrap!
    ended = ended + ended_consumers(id, slot, failed)
    answers = answers + ended_answers(slot.life, e) + confirm_answers(slot, failed)
    slots = slots.put(id, slot.with(life: Life.Closed(some(e)), confirms: none, consumers: Consumers.new()))
  end

  Step(state: state.with(slots: slots), frames: [], answers: answers, ended: ended)
end

## True when the id is an open channel, for the session to tell a content frame that is out of turn from one on a
## channel that does not exist.
def open?[W](state: State[W], id: Int) -> Bool
  case state.slots.get(id)
    some(slot) -> open_life?(slot.life)
    none -> false
  end
end

## Whether `tag` is a consumer of the channel `id`, started or starting (its `consume` is in flight or waits).
def consumer?[W](state: State[W], id: Int, tag: String) -> Bool
  case state.slots.get(id)
    some(slot) -> Consumers.known?(slot.consumers, tag) or starting_tags(slot).include?(tag)
    none -> false
  end
end

## A message that its consumer cannot take (the reader of its events left, or does not read) and the `buffered` tags
## that its events held, which the reader never gets: they go back to their queue (`basic.reject` with `requeue`, unless
## the consumer has `no_ack`, and then they are lost), and the consumer is cancelled as one that nobody takes, so the
## messages that come before `cancel-ok` go back too. A consumer that we cancelled already is not cancelled again.
def unread[W](state: State[W], id: Int, delivered: Replies.Delivered, buffered: List[Int], now: Int) -> Step[W]
  tag = delivered.deliver.consumer_tag
  found = state.slots.get(id)
  case found
    some(slot) ->
      tags: List[Int] = []
      consumers = slot.consumers
      for number in [delivered.deliver.tag] + buffered
        case Consumers.settle(consumers, number, false)
          ok(left) ->
            consumers = left
            tags = tags.push(number)
          error(_) -> nil
        end
      end

      back = put_back(state, id, tags)
      kept = put(state, id, slot.with(consumers: consumers))

      step = orphaning(kept, id, kept.slots.get(id), tag)
      step.with(frames: back + step.frames)
    none -> Step(state: state, frames: [], answers: [])
  end
end

## What an answer that its caller did not take (it gave up as it was answered) leaves to do: a channel opened for nobody
## is closed at once, or its id would be lost, and the outcomes read for a wait for all the confirms are unread again
## (`give_back`). A consumer that started for nobody is cancelled, and its messages go back to their queue until then,
## and so does the message of a `get` (`basic.reject` with `requeue`, unless the get had `no_ack`). Any other answer is
## dropped.
def untaken[W](state: State[W], answer: Replies.Answer[W]) -> Step[W]
  case answer.outcome
    ok(Replies.Reply.Opened(id, serial)) -> close(state, id, serial, none)
    ok(Replies.Reply.SettledAll(id, found)) -> Step(state: give_back(state, id, found), frames: [], answers: [])
    ok(Replies.Reply.Started(id, serial, tag)) -> abandon_started(state, id, serial, tag)
    ok(Replies.Reply.Got(id, serial, command)) -> reject_got(state, id, serial, command)
    _ -> Step(state: state, frames: [], answers: [])
  end
end

private

GOODBYE = Frames.Close(code: 200, text: "Goodbye", class_id: 0, method_id: 0)
# The cancel of a consumer that nobody takes is not dropped for its time: no caller waits for it.
NEVER = 9_223_372_036_854_775_807

struct Flight[W]
  current: Optional[Call[W]]
  waiting: List[Call[W]]
end

enum Life[W]
  Opening(W)
  Open(Flight[W])
  Closing(Optional[W])
  Closed(Optional[Error])
end

struct Slot[W]
  serial: Int
  life: Life[W]
  confirms: Optional[Confirms.State[W]] = none
  consumers: Consumers.State
  prefetch: Optional[Int] = none
  wide: Optional[Int] = none
end

# The slot after an answer, and the consumers that the answer ended.
struct Applied[W]
  slot: Slot[W]
  ended: List[String]
  released: List[Int] = []
end

# `basic.reject` with `requeue` for each of the delivery tags: the messages go back to their queue.
def put_back[W](state: State[W], id: Int, tags: List[Int]) -> List[Bytes]
  tags.map { |tag| method_frame(state, id, Frames.Method.BasicReject(Frames.Reject(tag: tag, requeue: true))) }
end

# A method without a long argument fits in any frame the broker can have agreed to.
def method_frame[W](state: State[W], id: Int, method: Frames.Method) -> Bytes
  Methods.frame(id, method, state.frame_max).unwrap!
end

def free_id[W](state: State[W]) -> Int
  id = state.lowest
  while id <= state.limit and in_use?(state, id)
    id += 1
  end

  id
end

def in_use?[W](state: State[W], id: Int) -> Bool
  case state.slots.get(id)
    some(slot) -> not closed_life?(slot.life)
    none -> false
  end
end

def closed_life?[W](life: Life[W]) -> Bool
  case life
    Life.Closed(_) -> true
    Life.Opening(_) -> false
    Life.Open(_) -> false
    Life.Closing(_) -> false
  end
end

def open_life?[W](life: Life[W]) -> Bool
  case life
    Life.Open(_) -> true
    Life.Opening(_) -> false
    Life.Closing(_) -> false
    Life.Closed(_) -> false
  end
end

def named[W](state: State[W], id: Int, serial: Int) -> Optional[Slot[W]]
  case state.slots.get(id)
    some(slot) if slot.serial == serial -> some(slot)
    _ -> none
  end
end

def put[W](state: State[W], id: Int, slot: Slot[W]) -> State[W] = state.with(slots: state.slots.put(id, slot))

# The id is free again.
def release[W](state: State[W], id: Int, slot: Slot[W], cause: Optional[Error]) -> State[W]
  closed = slot.with(life: Life.Closed(cause), confirms: none, consumers: Consumers.new())
  put(state, id, closed).with(lowest: [state.lowest, id].min.unwrap!)
end

def refuse[W](state: State[W], call: Call[W], outcome: Result[Replies.Reply]) -> Step[W]
  Step(state: state, frames: [], answers: answers_to(call, outcome))
end

def closed_answer[W](waiter: Optional[W]) -> List[Replies.Answer[W]]
  case waiter
    some(reply) -> [Replies.Answer(to: reply, outcome: ok(Replies.Reply.Answered(Frames.Method.ChannelCloseOk)))]
    none -> []
  end
end

# A call can be made on a channel that is open: one that is closed, closing or not open yet is `amqp.closed.channel`.
def usable[W](slot: Slot[W]) -> Result[Flight[W]]
  case slot.life
    Life.Open(flight) -> ok(flight)
    Life.Opening(_) -> Errors.closed_channel("the channel is not open yet", none)
    Life.Closing(_) -> Errors.closed_channel("the channel is closing", none)
    Life.Closed(cause) -> Errors.closed_channel("the channel is closed", cause)
  end
end

# The slot of a handle that can take a call or a frame now: the channel is open.
def usable_slot[W](state: State[W], id: Int, serial: Int) -> Result[Slot[W]]
  case named(state, id, serial)
    some(slot) ->
      _ = try usable(slot)
      ok(slot)
    none -> Errors.closed_channel("the channel is closed", none)
  end
end

# The tag of a consumer to start: the one asked for when no consumer and no consume that waits has it, else one made.
def choose_tag[W](slot: Slot[W], requested: String) -> Result[Consumers.Named]
  taken = starting_tags(slot)
  return ok(Consumers.generate(slot.consumers, taken)) if requested.empty?

  if Consumers.known?(slot.consumers, requested) or taken.include?(requested)
    return Errors.argument("the channel has a consumer named #{Failure.printable(requested)} already")
  end

  ok(Consumers.Named(state: slot.consumers, tag: requested))
end

# The tags of the `basic.consume` calls that are in flight or wait.
def starting_tags[W](slot: Slot[W]) -> List[String]
  tags: List[String] = []
  case slot.life
    Life.Open(flight) ->
      for call in calls_of(flight)
        case call.request
          Frames.Method.BasicConsume(consume) -> tags = tags.push(consume.consumer_tag)
          _ -> nil
        end
      end

    _ -> nil
  end

  tags
end

# The `basic.qos` that a channel gets before its first consumer when no `qos` was answered for it: a call that nobody
# waits for, and not one more while it is queued (a consume that is tried again does not send another).
def defaulted[W](state: State[W], id: Int, slot: Slot[W], count: Int, deadline: Int, now: Int) -> Step[W]
  return Step(state: put(state, id, slot), frames: [], answers: []) if slot.prefetch.some? or default_queued?(slot)

  method = Frames.Method.BasicQos(Frames.Qos(prefetch_size: 0, prefetch_count: count, global: false))
  nobody: Optional[W] = none
  call = Call(request: method, frame: method_frame(state, id, method), reply: nobody, deadline: deadline)
  place(state, id, slot, call, now)
end

def default_queued?[W](slot: Slot[W]) -> Bool
  case slot.life
    Life.Open(flight) ->
      calls_of(flight).any? do |call|
        case call.request
          Frames.Method.BasicQos(qos) -> not qos.global and call.reply.none?
          _ -> false
        end
      end

    _ -> false
  end
end

# The `qos` that the broker answered sets the prefetch of the consumers that start after it, when it is not `global`;
# one with `global` limits the channel and is kept apart, since RabbitMQ 4.3 and later apply it to each consumer and a
# consumer must have room for it. It does not decide whether the default `qos` is written.
def prefetched[W](slot: Slot[W], request: Frames.Method) -> Slot[W]
  case request
    Frames.Method.BasicQos(qos) if qos.global -> slot.with(wide: some(qos.prefetch_count))
    Frames.Method.BasicQos(qos) -> slot.with(prefetch: some(qos.prefetch_count))
    _ -> slot
  end
end

# The tags of the `basic.cancel` calls that are in flight or wait.
def cancelling_tags[W](slot: Slot[W]) -> List[String]
  tags: List[String] = []
  case slot.life
    Life.Open(flight) ->
      for call in calls_of(flight)
        case call.request
          Frames.Method.BasicCancel(cancel) -> tags = tags.push(cancel.consumer_tag)
          _ -> nil
        end
      end

    _ -> nil
  end

  tags
end

# The frames of an `ack` or a `nack` of all up to a tag cover every tag of the channel that is not settled, the ones
# that a consumer nobody takes holds too (the broker would settle them, and their `reject` at `cancel-ok` would close
# the channel with 406): when a held tag is covered, the tags that wait are settled one by one. While an orphan holds a
# tag below the tag, a multiple settle is one frame per waiting tag (bounded by the outstanding set, until
# `cancel-ok`). Any other method is written as it is.
def settle_frames[W](state: State[W], id: Int, consumers: Consumers.State, method: Frames.Method) -> List[Bytes]
  case method
    Frames.Method.BasicAck(ack) if ack.multiple and holds_below?(consumers, ack.tag) ->
      Consumers.covered(consumers, ack.tag, true).map do |tag|
        method_frame(state, id, Frames.Method.BasicAck(Frames.Ack(tag: tag, multiple: false)))
      end

    Frames.Method.BasicNack(nack) if nack.multiple and holds_below?(consumers, nack.tag) ->
      Consumers.covered(consumers, nack.tag, true).map do |tag|
        single = Frames.Nack(tag: tag, multiple: false, requeue: nack.requeue)
        method_frame(state, id, Frames.Method.BasicNack(single))
      end

    _ -> [method_frame(state, id, method)]
  end
end

# Whether a tag that an `Orphaned` consumer holds is up to `tag` (the tag 0 is all of them).
def holds_below?(consumers: Consumers.State, tag: Int) -> Bool
  Consumers.held(consumers).any? { |held| tag == 0 or held <= tag }
end

def settling(consumers: Consumers.State, method: Frames.Method) -> Result[Consumers.State]
  case method
    Frames.Method.BasicAck(ack) -> Consumers.settle(consumers, ack.tag, ack.multiple)
    Frames.Method.BasicNack(nack) -> Consumers.settle(consumers, nack.tag, nack.multiple)
    Frames.Method.BasicReject(reject) -> Consumers.settle(consumers, reject.tag, false)
    _ -> Errors.argument("#{method.name} does not settle a delivery")
  end
end

def place[W](state: State[W], id: Int, slot: Slot[W], call: Call[W], now: Int) -> Step[W]
  case usable(slot)
    ok(flight) -> queued(state, id, slot, flight, call, now)
    error(e) -> refuse(state, call, error(e))
  end
end

# The calls that nobody waits for any more are dropped, so a caller that gives up again and again behind a call that
# the broker does not answer cannot make the queue grow.
def queued[W](state: State[W], id: Int, slot: Slot[W], flight: Flight[W], call: Call[W], now: Int) -> Step[W]
  waiting = flight.waiting.select { |waits| waits.deadline > now }
  case flight.current
    some(_) ->
      later = slot.with(life: Life.Open(Flight(current: flight.current, waiting: waiting.push(call))))
      Step(state: put(state, id, later), frames: [], answers: [])
    none ->
      first = in_flight(slot, Flight(current: some(call), waiting: []))
      Step(state: put(state, id, first), frames: [call.frame], answers: [])
  end
end

def closing[W](state: State[W], id: Int, slot: Slot[W], waiter: Optional[W]) -> Step[W]
  case slot.life
    Life.Open(flight) ->
      gone: Result[Replies.Reply] = Errors.closed_channel("the channel was closed", none)
      Step(
        state: put(state, id, slot.with(life: Life.Closing(waiter), confirms: none, consumers: Consumers.new())),
        frames: [method_frame(state, id, Frames.Method.ChannelClose(GOODBYE))],
        answers: fail_calls(calls_of(flight), gone, gone) + confirm_answers(slot, gone),
        ended: ended_consumers(id, slot, gone),
      )
    Life.Opening(_) -> Step(state: state, frames: [], answers: closed_answer(waiter))
    # Answered at once, though the id is not free until `close-ok` or the close of the broker.
    Life.Closing(_) -> Step(state: state, frames: [], answers: closed_answer(waiter))
    Life.Closed(_) -> Step(state: state, frames: [], answers: closed_answer(waiter))
  end
end

def calls_of[W](flight: Flight[W]) -> List[Call[W]]
  case flight.current
    some(call) -> [call] + flight.waiting
    none -> flight.waiting
  end
end

# The call in flight gets `head` and the ones behind it `rest`.
def fail_calls[W](
  calls: List[Call[W]],
  head: Result[Replies.Reply],
  rest: Result[Replies.Reply],
) -> List[Replies.Answer[W]]
  first = calls.take(1).flat_map { |call| answers_to(call, head) }
  others = calls.drop(1).flat_map { |call| answers_to(call, rest) }
  first + others
end

# The answer of a call to its caller; a call with no caller (the `basic.cancel` of a consumer that nobody took)
# has none.
def answers_to[W](call: Call[W], outcome: Result[Replies.Reply]) -> List[Replies.Answer[W]]
  case call.reply
    some(to) -> [Replies.Answer(to: to, outcome: outcome)]
    none -> []
  end
end

def ended_answers[W](life: Life[W], e: Error) -> List[Replies.Answer[W]]
  failed: Result[Replies.Reply] = Errors.ended(e)
  case life
    Life.Opening(reply) -> [Replies.Answer(to: reply, outcome: failed)]
    Life.Open(flight) -> fail_calls(calls_of(flight), failed, failed)
    Life.Closing(waiter) -> closed_answer(waiter)
    Life.Closed(_) -> []
  end
end

def on_slot[W](state: State[W], id: Int, slot: Slot[W], method: Frames.Method, now: Int) -> Result[Step[W]]
  case slot.life
    Life.Opening(reply) -> on_opening(state, id, slot, reply, method)
    Life.Open(flight) -> on_open(state, id, slot, flight, method, now)
    Life.Closing(waiter) -> on_closing(state, id, slot, waiter, method)
    Life.Closed(_) -> Errors.breach("a method arrives on channel #{id}, which is closed", Failure.CHANNEL_ERROR)
  end
end

def on_opening[W](state: State[W], id: Int, slot: Slot[W], reply: W, method: Frames.Method) -> Result[Step[W]]
  case method
    Frames.Method.ChannelOpenOk ->
      open_slot = slot.with(life: Life.Open(Flight(current: none, waiting: [])))
      opened = Replies.Answer(to: reply, outcome: ok(Replies.Reply.Opened(id, slot.serial)))
      ok(Step(state: put(state, id, open_slot), frames: [], answers: [opened]))
    Frames.Method.ChannelClose(close) -> closed_by_broker(state, id, slot, close, [opener_call(reply)])
    _ -> Errors.breach("#{method.name} is not expected while channel #{id} opens", Failure.COMMAND_INVALID)
  end
end

# The caller of `open` is a call with no frame, for the answers of a broker close.
def opener_call[W](reply: W) -> Call[W]
  Call(request: Frames.Method.ChannelOpen, frame: "".bytes, reply: some(reply), deadline: 0)
end

def on_open[W](
  state: State[W],
  id: Int,
  slot: Slot[W],
  flight: Flight[W],
  method: Frames.Method,
  now: Int,
) -> Result[Step[W]]
  case method
    Frames.Method.ChannelClose(close) -> closed_by_broker(state, id, slot, close, calls_of(flight))
    Frames.Method.ChannelFlow(active) ->
      ok(Step(state: state, frames: [method_frame(state, id, Frames.Method.ChannelFlowOk(active))], answers: []))
    Frames.Method.BasicAck(_) -> on_confirm(state, id, slot, method, now)
    Frames.Method.BasicNack(_) -> on_confirm(state, id, slot, method, now)
    Frames.Method.BasicCancel(cancel) -> ok(cancelled_by_broker(state, id, slot, cancel))
    _ -> answered(state, id, slot, flight, method, now)
  end
end

# An `ack` or a `nack` goes to the tracker of the channel: the callers whose time is over are answered first, so an
# outcome that comes after their time is kept for the next wait and not given to a caller that left.
def on_confirm[W](state: State[W], id: Int, slot: Slot[W], method: Frames.Method, now: Int) -> Result[Step[W]]
  case slot.confirms
    some(tracker) ->
      expired = Confirms.expire(tracker, now)
      step = try Confirms.on_method(expired.state, method)
      kept = put(state, id, slot.with(confirms: some(step.state)))
      ok(Step(state: kept, frames: [], answers: expired.answers + step.answers))
    none -> Errors.breach("#{method.name} arrives on channel #{id}, which has no confirms", Failure.COMMAND_INVALID)
  end
end

# The answer to the call in flight, by the table of `Calls`.
def answered[W](
  state: State[W],
  id: Int,
  slot: Slot[W],
  flight: Flight[W],
  method: Frames.Method,
  now: Int,
) -> Result[Step[W]]
  case flight.current
    some(call) if Calls.answers?(call.request, method) ->
      late = now >= call.deadline
      applied = try applying(state, id, slot, call.request, method, late)
      step = given(state, id, applied.slot, flight, call, answer_of(id, slot.serial, method, late), now)
      ended = applied.ended.map { |tag| Replies.Ended(id: id, tag: tag, reason: Replies.Reason.Cancelled) }
      released = step.with(ended: ended, frames: step.frames + put_back(state, id, applied.released))
      ok(abandoning(released, id, method, late, now))
    _ -> Errors.breach("#{method.name} is not expected on channel #{id}", Failure.COMMAND_INVALID)
  end
end

# What the caller of a call is told by its answer. A `consume-ok` that comes after the caller stopped waiting is not
# given to it: the caller is told `amqp.timeout`, and the consumer is cancelled (`abandoning`).
def answer_of(id: Int, serial: Int, method: Frames.Method, late: Bool) -> Result[Replies.Reply]
  case method
    Frames.Method.BasicConsumeOk(tag) ->
      return Errors.timeout("the consume-ok came after the consume timed out") if late

      ok(Replies.Reply.Started(id, serial, tag))
    _ -> ok(Replies.Reply.Answered(method))
  end
end

# A consumer that started for a caller that had left: `basic.cancel` is queued, and what the broker sends for the
# consumer before it answers goes back to its queue (the consumer is `Orphaned`).
def abandoning[W](step: Step[W], id: Int, method: Frames.Method, late: Bool, now: Int) -> Step[W]
  case method
    Frames.Method.BasicConsumeOk(tag) if late -> cancel_orphan(step, id, tag, now)
    _ -> step
  end
end

def cancel_orphan[W](step: Step[W], id: Int, tag: String, now: Int) -> Step[W]
  method = Frames.Method.BasicCancel(Frames.Cancel(consumer_tag: tag, nowait: false))
  nobody: Optional[W] = none
  cancel = Call(request: method, frame: method_frame(step.state, id, method), reply: nobody, deadline: NEVER)
  slot = step.state.slots.get(id).unwrap!
  queued = place(step.state, id, slot, cancel, now)
  step.with(
    state: queued.state,
    frames: step.frames + queued.frames,
    dropped: step.dropped + [Replies.Ended(id: id, tag: tag, reason: Replies.Reason.Cancelled)],
  )
end

# The consumer of a `consume-ok` that nobody took (`untaken`): nobody takes its messages, and it is cancelled.
def abandon_started[W](state: State[W], id: Int, serial: Int, tag: String) -> Step[W]
  orphaning(state, id, named(state, id, serial), tag)
end

# The consumer `tag` of a slot, when it is one and the channel is open: nobody takes its messages from now on, and
# `basic.cancel` is queued.
def orphaning[W](state: State[W], id: Int, found: Optional[Slot[W]], tag: String) -> Step[W]
  case found
    some(slot) ->
      if Consumers.known?(slot.consumers, tag) and usable(slot).ok?
        waiting = Consumers.orphaned?(slot.consumers, tag) or cancelling_tags(slot).include?(tag)
        orphaned = put(state, id, slot.with(consumers: Consumers.orphan(slot.consumers, tag)))
        step = Step(state: orphaned, frames: [], answers: [])
        return step if waiting

        return cancel_orphan(step, id, tag, 0)
      end

      Step(state: state, frames: [], answers: [])
    none -> Step(state: state, frames: [], answers: [])
  end
end

# A `get-ok` that nobody took: its tag no longer waits for an ack, and the message goes back (a get with `no_ack` left
# no tag, and its message cannot be saved).
def reject_got[W](state: State[W], id: Int, serial: Int, command: Content.Command) -> Step[W]
  nothing = Step(state: state, frames: [], answers: [])
  case named(state, id, serial)
    some(slot) ->
      case command.method
        Frames.Method.BasicGetOk(found) ->
          case Consumers.settle(slot.consumers, found.tag, false)
            ok(settled) ->
              Step(
                state: put(state, id, slot.with(consumers: settled)),
                frames: put_back(state, id, [found.tag]),
                answers: [],
              )
            error(_) -> nothing
          end

        _ -> nothing
      end

    none -> nothing
  end
end

# The call in flight is over: its caller gets `reply`, and the next call that is still waited for goes out.
def given[W](
  state: State[W],
  id: Int,
  slot: Slot[W],
  flight: Flight[W],
  call: Call[W],
  outcome: Result[Replies.Reply],
  now: Int,
) -> Step[W]
  next = advance(flight.waiting, now)
  Step(state: put(state, id, in_flight(slot, next)), frames: started(next), answers: answers_to(call, outcome))
end

# The slot with `next` in flight: a `basic.cancel` that is written stops the deliveries to its consumer.
def in_flight[W](slot: Slot[W], next: Flight[W]) -> Slot[W]
  moved = slot.with(life: Life.Open(next))
  case next.current
    some(call) ->
      case call.request
        Frames.Method.BasicCancel(cancel) ->
          moved.with(consumers: Consumers.cancelling(slot.consumers, cancel.consumer_tag))
        _ -> moved
      end

    none -> moved
  end
end

# What an answer does to the channel besides telling its caller: `confirm.select-ok` puts it in confirm mode,
# `consume-ok` starts the consumer and `cancel-ok` ends it, when the broker did not.
def applying[W](
  state: State[W],
  id: Int,
  slot: Slot[W],
  request: Frames.Method,
  method: Frames.Method,
  late: Bool,
) -> Result[Applied[W]]
  case method
    Frames.Method.ConfirmSelectOk -> ok(Applied(slot: selected(state, id, slot, request), ended: []))
    Frames.Method.BasicConsumeOk(tag) -> starting_consumer(slot, request, tag, late)
    Frames.Method.BasicCancelOk(tag) -> ending_consumer(slot, request, tag)
    Frames.Method.BasicQosOk -> ok(Applied(slot: prefetched(slot, request), ended: []))
    _ -> ok(Applied(slot: slot, ended: []))
  end
end

def starting_consumer[W](slot: Slot[W], request: Frames.Method, tag: String, late: Bool) -> Result[Applied[W]]
  case request
    Frames.Method.BasicConsume(consume) ->
      if consume.consumer_tag != tag
        return Errors.breach(
          "consume-ok names another consumer than #{Failure.printable(consume.consumer_tag)}",
          Failure.COMMAND_INVALID,
        )
      end

      consumers = try Consumers.begin(slot.consumers, tag, consume.no_ack, late)
      ok(Applied(slot: slot.with(consumers: consumers), ended: []))
    _ -> ok(Applied(slot: slot, ended: []))
  end
end

# The broker may have cancelled the consumer first: its cancel and ours cross, and the answer is for ours.
def ending_consumer[W](slot: Slot[W], request: Frames.Method, tag: String) -> Result[Applied[W]]
  case request
    Frames.Method.BasicCancel(cancel) ->
      if cancel.consumer_tag != tag
        return Errors.breach(
          "cancel-ok names another consumer than #{Failure.printable(cancel.consumer_tag)}",
          Failure.COMMAND_INVALID,
        )
      end

      finished = Consumers.finish(slot.consumers, tag)
      ended: List[String] = []
      if finished.taken
        ended = [tag]
      end

      ok(Applied(slot: slot.with(consumers: finished.state), ended: ended, released: finished.held))
    _ -> ok(Applied(slot: slot, ended: []))
  end
end

# `confirm.select-ok` puts the channel in confirm mode, and one more changes nothing.
def selected[W](state: State[W], id: Int, slot: Slot[W], request: Frames.Method) -> Slot[W]
  return slot if slot.confirms.some? or request != Frames.Method.ConfirmSelect

  # `new` checked the limit, so the tracker begins.
  begun: Result[Confirms.State[W]] = Confirms.begin(state.confirm_limit, id)
  slot.with(confirms: some(begun.unwrap!))
end

# The first `confirm.select` is in flight when it was written and has no answer yet: a second one, on a channel that is
# in confirm mode already, does not stop the publishes, since the numbers go on.
def selecting?[W](slot: Slot[W]) -> Bool
  case slot.life
    Life.Open(flight) ->
      case flight.current
        some(call) -> call.request == Frames.Method.ConfirmSelect and slot.confirms.none?
        none -> false
      end

    _ -> false
  end
end

def awaiting[W](state: State[W], id: Int, slot: Slot[W], number: Int, who: W, deadline: Int) -> Step[W]
  case usable(slot)
    ok(_) -> awaiting_open(state, id, slot, number, who, deadline)
    error(e) -> answer_with(state, who, error(e))
  end
end

def awaiting_open[W](state: State[W], id: Int, slot: Slot[W], number: Int, who: W, deadline: Int) -> Step[W]
  case slot.confirms
    some(tracker) ->
      case Confirms.await(tracker, number, who, deadline)
        ok(step) ->
          kept = put(state, id, slot.with(confirms: some(step.state)))
          Step(state: kept, frames: [], answers: step.answers)
        error(e) -> answer_with(state, who, error(e))
      end

    none -> answer_with(state, who, Errors.argument("the channel is not in confirm mode"))
  end
end

def answer_with[W](state: State[W], who: W, outcome: Result[Replies.Reply]) -> Step[W]
  Step(state: state, frames: [], answers: [Replies.Answer(to: who, outcome: outcome)])
end

def gathering[W](state: State[W], id: Int, slot: Slot[W], who: W, deadline: Int) -> Step[W]
  case usable(slot)
    ok(_) -> gathering_open(state, id, slot, who, deadline)
    error(e) -> answer_with(state, who, error(e))
  end
end

def gathering_open[W](state: State[W], id: Int, slot: Slot[W], who: W, deadline: Int) -> Step[W]
  case slot.confirms
    some(tracker) ->
      step = Confirms.await_all(tracker, who, deadline)
      kept = put(state, id, slot.with(confirms: some(step.state)))
      Step(state: kept, frames: [], answers: step.answers)
    none -> answer_with(state, who, Errors.argument("the channel is not in confirm mode"))
  end
end

# What the callers that wait for a confirm are told when the channel ends with the error of `failed`: all errors, so no
# outcome is read and the channel id is not needed.
def confirm_answers[W](slot: Slot[W], failed: Result[Replies.Reply]) -> List[Replies.Answer[W]]
  case slot.confirms
    some(tracker) ->
      case failed
        error(e) -> Confirms.close(tracker, e).answers
        ok(_) -> []
      end

    none -> []
  end
end

def on_command_slot[W](state: State[W], id: Int, slot: Slot[W], command: Content.Command, now: Int) -> Result[Step[W]]
  case slot.life
    Life.Open(flight) -> command_in_open(state, id, slot, flight, command, now)
    Life.Closing(_) -> ok(Step(state: state, frames: [], answers: []))
    Life.Opening(_) -> Errors.breach("a message arrives while channel #{id} opens", Failure.COMMAND_INVALID)
    Life.Closed(_) -> Errors.breach("a message arrives on channel #{id}, which is closed", Failure.CHANNEL_ERROR)
  end
end

def command_in_open[W](
  state: State[W],
  id: Int,
  slot: Slot[W],
  flight: Flight[W],
  command: Content.Command,
  now: Int,
) -> Result[Step[W]]
  case command.method
    Frames.Method.BasicReturn(returned) -> on_return(state, id, slot, returned, command.content.properties)
    Frames.Method.BasicDeliver(deliver) -> on_delivery(state, id, slot, deliver, command.content)
    _ -> command_answered(state, id, slot, flight, command, now)
  end
end

# A message that the broker returns, for the publish that its header names. The message is not kept: the caller has it.
def on_return[W](
  state: State[W],
  id: Int,
  slot: Slot[W],
  returned: Frames.Return,
  properties: Content.Properties,
) -> Result[Step[W]]
  case slot.confirms
    some(tracker) ->
      step = try Confirms.on_return(tracker, returned, properties)
      ok(Step(state: put(state, id, slot.with(confirms: some(step.state))), frames: [], answers: []))
    none -> Errors.breach("a message is returned on channel #{id}, which has no confirms", Failure.COMMAND_INVALID)
  end
end

def command_answered[W](
  state: State[W],
  id: Int,
  slot: Slot[W],
  flight: Flight[W],
  command: Content.Command,
  now: Int,
) -> Result[Step[W]]
  case flight.current
    some(call) if Calls.answers_command?(call.request, command.method) ->
      ok(got(state, id, slot, flight, call, command, now))
    _ -> Errors.breach("#{command.method.name} is not expected on channel #{id}", Failure.COMMAND_INVALID)
  end
end

# The `get-ok` of the call in flight. One that comes after the caller stopped waiting is not given to it (the caller is
# told `amqp.timeout`): the message goes back to its queue, unless the get had `no_ack` and the broker took it as
# delivered. One in time waits for its ack, unless the get had `no_ack`.
def got[W](
  state: State[W],
  id: Int,
  slot: Slot[W],
  flight: Flight[W],
  call: Call[W],
  command: Content.Command,
  now: Int,
) -> Step[W]
  needs_ack = wants_ack?(call.request)
  case command.method
    Frames.Method.BasicGetOk(found) if now >= call.deadline ->
      lost: Result[Replies.Reply] = Errors.timeout("the message came after the get timed out")
      step = given(state, id, slot, flight, call, lost, now)
      return step if not needs_ack

      back = Frames.Method.BasicReject(Frames.Reject(tag: found.tag, requeue: true))
      step.with(frames: [method_frame(state, id, back)] + step.frames)
    Frames.Method.BasicGetOk(found) ->
      tracked = slot.with(consumers: Consumers.track(slot.consumers, found.tag, not needs_ack))
      given(state, id, tracked, flight, call, ok(Replies.Reply.Got(id, slot.serial, stripped(command))), now)
    _ -> given(state, id, slot, flight, call, ok(Replies.Reply.Got(id, slot.serial, stripped(command))), now)
  end
end

def wants_ack?(request: Frames.Method) -> Bool
  case request
    Frames.Method.BasicGet(get) -> not get.no_ack
    _ -> false
  end
end

# A message for a consumer: given to it, put back in its queue (the consumer is being cancelled) or lost.
def on_delivery[W](
  state: State[W],
  id: Int,
  slot: Slot[W],
  deliver: Frames.Deliver,
  content: Content.Content,
) -> Result[Step[W]]
  case try Consumers.route(slot.consumers, deliver)
    Consumers.Route.Accept(consumers) ->
      delivered = Replies.Delivered(id: id, serial: slot.serial, deliver: deliver, content: stripped_content(content))
      ok(
        Step(state: put(state, id, slot.with(consumers: consumers)), frames: [], answers: [], deliveries: [delivered]),
      )
    Consumers.Route.Hold(consumers) ->
      ok(Step(state: put(state, id, slot.with(consumers: consumers)), frames: [], answers: []))
    Consumers.Route.Drop -> ok(Step(state: state, frames: [], answers: []))
  end
end

# The broker cancelled a consumer (its queue was deleted, a failover): it is over, and `cancel-ok` answers a cancel
# that does not say `nowait`. A tag that is not a consumer is the crossing of our own cancel, answered the same.
def cancelled_by_broker[W](state: State[W], id: Int, slot: Slot[W], cancel: Frames.Cancel) -> Step[W]
  finished = Consumers.finish(slot.consumers, cancel.consumer_tag)
  frames: List[Bytes] = []
  if not cancel.nowait
    frames = [method_frame(state, id, Frames.Method.BasicCancelOk(cancel.consumer_tag))]
  end

  ended: List[Replies.Ended] = []
  if finished.taken
    ended = [Replies.Ended(id: id, tag: cancel.consumer_tag, reason: Replies.Reason.CancelledByBroker)]
  end

  Step(
    state: put(state, id, slot.with(consumers: finished.state)),
    frames: frames + put_back(state, id, finished.held),
    answers: [],
    ended: ended,
  )
end

# The consumers of a channel that ends with `failed` (always an error): each is over with it.
def ended_consumers[W](id: Int, slot: Slot[W], failed: Result[Replies.Reply]) -> List[Replies.Ended]
  case failed
    error(e) ->
      Consumers.tags(slot.consumers)
        .sort()
        .map { |tag| Replies.Ended(id: id, tag: tag, reason: Replies.Reason.Failed(e)) }
    ok(_) -> []
  end
end

# The message is for the application, without the header that numbers a publish (`Confirms.without_number`).
def stripped(command: Content.Command) -> Content.Command = command.with(content: stripped_content(command.content))

def stripped_content(content: Content.Content) -> Content.Content
  content.with(properties: Confirms.without_number(content.properties))
end

# The first call that is still waited for goes next.
def advance[W](waiting: List[Call[W]], now: Int) -> Flight[W]
  live = waiting.select { |call| call.deadline > now }
  return Flight(current: none, waiting: []) if live.empty?

  Flight(current: some(live.first), waiting: live.drop(1))
end

def started[W](flight: Flight[W]) -> List[Bytes]
  case flight.current
    some(call) -> [call.frame]
    none -> []
  end
end

# The broker closed the channel: `close-ok`, the error of its reply code (200 too) for the call in flight,
# and `amqp.closed.channel` (with that error as the cause) for the ones behind it.
def closed_by_broker[W](
  state: State[W],
  id: Int,
  slot: Slot[W],
  close: Frames.Close,
  calls: List[Call[W]],
) -> Result[Step[W]]
  head: Result[Replies.Reply] = Failure.of_close(close, Failure.Scope.Channel)
  cause: Optional[Error] = case head
    error(e) -> some(e)
    ok(_) -> none
  end

  rest: Result[Replies.Reply] = Errors.closed_channel("the channel was closed by the broker", cause)
  ok(
    Step(
      state: release(state, id, slot, cause),
      frames: [method_frame(state, id, Frames.Method.ChannelCloseOk)],
      answers: fail_calls(calls, head, rest) + confirm_answers(slot, rest),
      ended: ended_consumers(id, slot, rest),
    ),
  )
end

# After `channel.close` only its answer, or the close of the broker that crosses it, matters: the answers to the calls
# that were in flight come first and are dropped.
def on_closing[W](
  state: State[W],
  id: Int,
  slot: Slot[W],
  waiter: Optional[W],
  method: Frames.Method,
) -> Result[Step[W]]
  case method
    Frames.Method.ChannelCloseOk -> ok(closed_for_caller(state, id, slot, waiter))
    Frames.Method.ChannelClose(_) ->
      closed = closed_for_caller(state, id, slot, waiter)
      ok(closed.with(frames: [method_frame(state, id, Frames.Method.ChannelCloseOk)]))
    _ -> ok(Step(state: state, frames: [], answers: []))
  end
end

def closed_for_caller[W](state: State[W], id: Int, slot: Slot[W], waiter: Optional[W]) -> Step[W]
  Step(state: release(state, id, slot, none), frames: [], answers: closed_answer(waiter))
end
