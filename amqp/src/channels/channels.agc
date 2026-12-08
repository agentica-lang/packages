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
## `W` is what names a caller, to give it its answer: the session uses the reply of an actor, and a test a number.

import Confirms from "confirms"
import Content from "../protocol/content"
import Errors from "../errors"
import Failure from "../protocol/failure"
import Methods from "../protocol/methods"
import Frames from "../protocol/frames"

## The most publishes of a channel that wait for the broker at once, and the number of publishes an outcome is kept for.
CONFIRM_LIMIT = 10_000

## What a caller gets back: the channel it opened (its id and its serial), the method that answered, or the method that
## answered with its message (`get-ok`), or what the broker said of a publish.
enum Reply
  Opened(Int, Int)
  Answered(Frames.Method)
  Got(Content.Command)
  Settled(Confirms.Outcome)
  SettledAll(Int, Map[Int, Confirms.Outcome])
end

## A call on a channel: the request (to know its answer), its frame, where the answer goes, and the time (monotonic
## ms) after which nobody waits for it: the caller stops waiting at `deadline`, and the call is dropped if it still
## waits behind another one then. The session derives the caller's wait limit and this `deadline` from one value.
struct Call[W]
  request: Frames.Method
  frame: Bytes
  reply: W
  deadline: Int
end

## An outcome for a caller.
struct Answer[W]
  to: W
  outcome: Result[Reply]
end

## What a rule decided: the next state, the frames to write (in order) and the answers to give.
struct Step[W]
  state: State[W]
  frames: List[Bytes]
  answers: List[Answer[W]]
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
    refused: Result[Reply] = Errors.limit("all #{state.limit} channels are in use")
    return Step(state: state, frames: [], answers: [Answer(to: reply, outcome: refused)])
  end

  serial = state.serial + 1
  slot = Slot(serial: serial, life: Life.Opening(reply))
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

## What a method of the broker on a channel means. A method that has no place there (an answer to nothing, a method on
## a channel that is not open) is a breach: the error is `amqp.protocol` with the reply code to tell the broker.
def on_method[W](state: State[W], id: Int, method: Frames.Method, now: Int) -> Result[Step[W]]
  case state.slots.get(id)
    some(slot) -> on_slot(state, id, slot, method, now)
    none -> Errors.breach("a method arrives on channel #{id}, which is not open", Failure.CHANNEL_ERROR)
  end
end

## A method of the broker that comes with a message, once the message is whole: the answer of a `basic.get` that is in
## flight, or a `basic.return` on a channel in confirm mode (the message itself is not kept: the caller has it). Any
## other is a breach, with the same codes as a method with no place there.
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
      case slot.life
        Life.Open(_) -> ok()
        Life.Opening(_) -> Errors.closed_channel("the channel is not open yet", none)
        Life.Closing(_) -> Errors.closed_channel("the channel is closing", none)
        Life.Closed(cause) -> Errors.closed_channel("the channel is closed", cause)
      end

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
def give_back[W](state: State[W], id: Int, outcomes: Map[Int, Confirms.Outcome]) -> State[W]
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
  answers: List[Answer[W]] = []
  slots = state.slots
  for id in state.slots.keys
    slot = state.slots.get(id).unwrap!
    case slot.confirms
      some(tracker) ->
        expired = Confirms.expire(tracker, now)
        answers = answers + confirm_replies(id, expired)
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
  answers: List[Answer[W]] = []
  slots = state.slots
  for id in state.slots.keys
    slot = state.slots.get(id).unwrap!
    answers = answers + ended_answers(slot.life, e) + confirm_answers(slot, Errors.ended(e))
    slots = slots.put(id, slot.with(life: Life.Closed(some(e)), confirms: none))
  end

  Step(state: state.with(slots: slots), frames: [], answers: answers)
end

## True when the id is an open channel, for the session to tell a content frame that is out of turn from one on a
## channel that does not exist.
def open?[W](state: State[W], id: Int) -> Bool
  case state.slots.get(id)
    some(slot) -> open_life?(slot.life)
    none -> false
  end
end

private

GOODBYE = Frames.Close(code: 200, text: "Goodbye", class_id: 0, method_id: 0)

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
  put(state, id, slot.with(life: Life.Closed(cause), confirms: none)).with(lowest: [state.lowest, id].min.unwrap!)
end

def refuse[W](state: State[W], call: Call[W], outcome: Result[Reply]) -> Step[W]
  Step(state: state, frames: [], answers: [Answer(to: call.reply, outcome: outcome)])
end

def closed_answer[W](waiter: Optional[W]) -> List[Answer[W]]
  case waiter
    some(reply) -> [Answer(to: reply, outcome: ok(Reply.Answered(Frames.Method.ChannelCloseOk)))]
    none -> []
  end
end

def place[W](state: State[W], id: Int, slot: Slot[W], call: Call[W], now: Int) -> Step[W]
  case slot.life
    Life.Open(flight) -> queued(state, id, slot, flight, call, now)
    Life.Opening(_) -> refuse(state, call, Errors.closed_channel("the channel is not open yet", none))
    Life.Closing(_) -> refuse(state, call, Errors.closed_channel("the channel is closing", none))
    Life.Closed(cause) -> refuse(state, call, Errors.closed_channel("the channel is closed", cause))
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
      first = slot.with(life: Life.Open(Flight(current: some(call), waiting: [])))
      Step(state: put(state, id, first), frames: [call.frame], answers: [])
  end
end

def closing[W](state: State[W], id: Int, slot: Slot[W], waiter: Optional[W]) -> Step[W]
  case slot.life
    Life.Open(flight) ->
      gone: Result[Reply] = Errors.closed_channel("the channel was closed", none)
      Step(
        state: put(state, id, slot.with(life: Life.Closing(waiter), confirms: none)),
        frames: [method_frame(state, id, Frames.Method.ChannelClose(GOODBYE))],
        answers: fail_calls(calls_of(flight), gone, gone) + confirm_answers(slot, gone),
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
def fail_calls[W](calls: List[Call[W]], head: Result[Reply], rest: Result[Reply]) -> List[Answer[W]]
  first = calls.take(1).map { |call| Answer(to: call.reply, outcome: head) }
  others = calls.drop(1).map { |call| Answer(to: call.reply, outcome: rest) }
  first + others
end

def ended_answers[W](life: Life[W], e: Error) -> List[Answer[W]]
  failed: Result[Reply] = Errors.ended(e)
  case life
    Life.Opening(reply) -> [Answer(to: reply, outcome: failed)]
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
      opened = Answer(to: reply, outcome: ok(Reply.Opened(id, slot.serial)))
      ok(Step(state: put(state, id, open_slot), frames: [], answers: [opened]))
    Frames.Method.ChannelClose(close) -> closed_by_broker(state, id, slot, close, [opener_call(reply)])
    _ -> Errors.breach("#{method.name} is not expected while channel #{id} opens", Failure.COMMAND_INVALID)
  end
end

# The caller of `open` is a call with no frame, for the answers of a broker close.
def opener_call[W](reply: W) -> Call[W]
  Call(request: Frames.Method.ChannelOpen, frame: "".bytes, reply: reply, deadline: 0)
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
      ok(Step(state: kept, frames: [], answers: confirm_replies(id, expired) + confirm_replies(id, step)))
    none -> Errors.breach("#{method.name} arrives on channel #{id}, which has no confirms", Failure.COMMAND_INVALID)
  end
end

# The answer to the call in flight, by the table `answers_of`.
def answered[W](
  state: State[W],
  id: Int,
  slot: Slot[W],
  flight: Flight[W],
  method: Frames.Method,
  now: Int,
) -> Result[Step[W]]
  case flight.current
    some(call) if answers?(call.request, method) ->
      ok(given(state, id, selected(state, slot, call.request), flight, call, Reply.Answered(method), now))
    _ -> Errors.breach("#{method.name} is not expected on channel #{id}", Failure.COMMAND_INVALID)
  end
end

# The call in flight is over: its caller gets `reply`, and the next call that is still waited for goes out.
def given[W](
  state: State[W],
  id: Int,
  slot: Slot[W],
  flight: Flight[W],
  call: Call[W],
  reply: Reply,
  now: Int,
) -> Step[W]
  next = advance(flight.waiting, now)
  answer = Answer(to: call.reply, outcome: ok(reply))
  Step(state: put(state, id, slot.with(life: Life.Open(next))), frames: started(next), answers: [answer])
end

# The methods that answer a request, by name: the calls of a channel and their answers. A request that is not here has
# no answer, so what arrives for it is a breach. `get-ok` comes with its message, so it is not an answer as a
# method alone.
def answers_of(request: Frames.Method) -> List[String]
  case request
    Frames.Method.ExchangeDeclare(_) -> ["ExchangeDeclareOk"]
    Frames.Method.ExchangeDelete(_) -> ["ExchangeDeleteOk"]
    Frames.Method.QueueDeclare(_) -> ["QueueDeclareOk"]
    Frames.Method.QueueBind(_) -> ["QueueBindOk"]
    Frames.Method.QueueUnbind(_) -> ["QueueUnbindOk"]
    Frames.Method.QueuePurge(_) -> ["QueuePurgeOk"]
    Frames.Method.QueueDelete(_) -> ["QueueDeleteOk"]
    Frames.Method.BasicGet(_) -> ["BasicGetOk", "BasicGetEmpty"]
    Frames.Method.ConfirmSelect -> ["ConfirmSelectOk"]
    _ -> []
  end
end

def answers?(request: Frames.Method, method: Frames.Method) -> Bool
  not Content.carries?(method) and answers_of(request).include?(method.name)
end

# `confirm.select-ok` puts the channel in confirm mode, and one more changes nothing.
def selected[W](state: State[W], slot: Slot[W], request: Frames.Method) -> Slot[W]
  return slot if slot.confirms.some? or request.name != "ConfirmSelect"

  # `new` checked the limit, so the tracker begins.
  begun: Result[Confirms.State[W]] = Confirms.begin(state.confirm_limit)
  slot.with(confirms: some(begun.unwrap!))
end

# The first `confirm.select` is in flight when it was written and has no answer yet: a second one, on a channel that is
# in confirm mode already, does not stop the publishes, since the numbers go on.
def selecting?[W](slot: Slot[W]) -> Bool
  case slot.life
    Life.Open(flight) ->
      case flight.current
        some(call) -> call.request.name == "ConfirmSelect" and slot.confirms.none?
        none -> false
      end

    _ -> false
  end
end

def awaiting[W](state: State[W], id: Int, slot: Slot[W], number: Int, who: W, deadline: Int) -> Step[W]
  case slot.life
    Life.Open(_) -> awaiting_open(state, id, slot, number, who, deadline)
    Life.Opening(_) -> answer_with(state, who, Errors.closed_channel("the channel is not open yet", none))
    Life.Closing(_) -> answer_with(state, who, Errors.closed_channel("the channel is closing", none))
    Life.Closed(cause) -> answer_with(state, who, Errors.closed_channel("the channel is closed", cause))
  end
end

def awaiting_open[W](state: State[W], id: Int, slot: Slot[W], number: Int, who: W, deadline: Int) -> Step[W]
  case slot.confirms
    some(tracker) ->
      case Confirms.await(tracker, number, who, deadline)
        ok(step) ->
          kept = put(state, id, slot.with(confirms: some(step.state)))
          Step(state: kept, frames: [], answers: confirm_replies(id, step))
        error(e) -> answer_with(state, who, error(e))
      end

    none -> answer_with(state, who, Errors.argument("the channel is not in confirm mode"))
  end
end

def answer_with[W](state: State[W], who: W, outcome: Result[Reply]) -> Step[W]
  Step(state: state, frames: [], answers: [Answer(to: who, outcome: outcome)])
end

def gathering[W](state: State[W], id: Int, slot: Slot[W], who: W, deadline: Int) -> Step[W]
  case slot.life
    Life.Open(_) -> gathering_open(state, id, slot, who, deadline)
    Life.Opening(_) -> answer_with(state, who, Errors.closed_channel("the channel is not open yet", none))
    Life.Closing(_) -> answer_with(state, who, Errors.closed_channel("the channel is closing", none))
    Life.Closed(cause) -> answer_with(state, who, Errors.closed_channel("the channel is closed", cause))
  end
end

def gathering_open[W](state: State[W], id: Int, slot: Slot[W], who: W, deadline: Int) -> Step[W]
  case slot.confirms
    some(tracker) ->
      step = Confirms.await_all(tracker, who, deadline)
      kept = put(state, id, slot.with(confirms: some(step.state)))
      Step(state: kept, frames: [], answers: confirm_replies(id, step))
    none -> answer_with(state, who, Errors.argument("the channel is not in confirm mode"))
  end
end

# What the callers of a tracker step are told, as the answers of the channel `id`.
def confirm_replies[W](id: Int, step: Confirms.Step[W]) -> List[Answer[W]]
  gathered = step.gathered.map { |told| gathered_answer(id, told) }
  step.answers.map { |told| settled_answer(told) } + gathered
end

def gathered_answer[W](id: Int, told: Confirms.Gathered[W]) -> Answer[W]
  outcome: Result[Reply] = case told.outcomes
    ok(found) -> ok(Reply.SettledAll(id, found))
    error(e) -> error(e)
  end

  Answer(to: told.to, outcome: outcome)
end

def settled_answer[W](told: Confirms.Answer[W]) -> Answer[W]
  outcome: Result[Reply] = case told.outcome
    ok(found) -> ok(Reply.Settled(found))
    error(e) -> error(e)
  end

  Answer(to: told.to, outcome: outcome)
end

# What the callers that wait for a confirm are told when the channel ends with the error of `failed`: all errors, so no
# outcome is read and the channel id is not needed.
def confirm_answers[W](slot: Slot[W], failed: Result[Reply]) -> List[Answer[W]]
  case slot.confirms
    some(tracker) ->
      case failed
        error(e) -> confirm_replies(0, Confirms.close(tracker, e))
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
    some(call) if answers_of(call.request).include?(command.method.name) ->
      ok(given(state, id, slot, flight, call, Reply.Got(command), now))
    _ -> Errors.breach("#{command.method.name} is not expected on channel #{id}", Failure.COMMAND_INVALID)
  end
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
  head: Result[Reply] = Failure.of_close(close, Failure.Scope.Channel)
  cause: Optional[Error] = case head
    error(e) -> some(e)
    ok(_) -> none
  end

  rest: Result[Reply] = Errors.closed_channel("the channel was closed by the broker", cause)
  ok(
    Step(
      state: release(state, id, slot, cause),
      frames: [method_frame(state, id, Frames.Method.ChannelCloseOk)],
      answers: fail_calls(calls, head, rest) + confirm_answers(slot, rest),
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
