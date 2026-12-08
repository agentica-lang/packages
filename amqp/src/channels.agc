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
## `W` is what names a caller, to give it its answer: the session uses the reply of an actor, and a test a number.

import Content from "content"
import Errors from "errors"
import Failure from "failure"
import Methods from "methods"
import Types from "types"

## What a caller gets back: the channel it opened (its id and its serial), the method that answered, or the method that
## answered with its message (`get-ok`).
enum Reply
  Opened(Int, Int)
  Answered(Types.Method)
  Got(Content.Command)
end

## A call on a channel: the request (to know its answer), its frame, where the answer goes, and the time (monotonic
## ms) after which nobody waits for it: the caller stops waiting at `deadline`, and the call is dropped if it still
## waits behind another one then. The session derives the caller's wait limit and this `deadline` from one value.
struct Call[W]
  request: Types.Method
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

struct State[W]
  private

  slots: Map[Int, Slot[W]]
  limit: Int
  frame_max: Int
  serial: Int
  lowest: Int
end

## No channel is open. `limit` is the most ids (1 to `limit`) and `frame_max` the size of the frames made here.
def new[W](limit: Int, frame_max: Int) -> State[W]
  State(slots: {}, limit: limit, frame_max: frame_max, serial: 0, lowest: 1)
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
  Step(state: opened, frames: [method_frame(state, id, Types.Method.ChannelOpen)], answers: [])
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
def on_method[W](state: State[W], id: Int, method: Types.Method, now: Int) -> Result[Step[W]]
  case state.slots.get(id)
    some(slot) -> on_slot(state, id, slot, method, now)
    none -> Errors.breach("a method arrives on channel #{id}, which is not open", Errors.CHANNEL_ERROR)
  end
end

## A method of the broker that comes with a message, once the message is whole: the answer of a `basic.get` that is in
## flight. Any other is a breach, with the same codes as a method with no place there.
def on_command[W](state: State[W], id: Int, command: Content.Command, now: Int) -> Result[Step[W]]
  case state.slots.get(id)
    some(slot) -> on_command_slot(state, id, slot, command, now)
    none -> Errors.breach("a message arrives on channel #{id}, which is not open", Errors.CHANNEL_ERROR)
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

## The connection ended with the error `e`: every channel is closed and every call that waits fails with it.
def fail_all[W](state: State[W], e: Error) -> Step[W]
  answers: List[Answer[W]] = []
  slots = state.slots
  for id in state.slots.keys
    slot = state.slots.get(id).unwrap!
    answers = answers + ended_answers(slot.life, e)
    slots = slots.put(id, slot.with(life: Life.Closed(some(e))))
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

GOODBYE = Types.Close(code: 200, text: "Goodbye", class_id: 0, method_id: 0)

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
end

# A method without a long argument fits in any frame the broker can have agreed to.
def method_frame[W](state: State[W], id: Int, method: Types.Method) -> Bytes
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
  put(state, id, slot.with(life: Life.Closed(cause))).with(lowest: [state.lowest, id].min.unwrap!)
end

def refuse[W](state: State[W], call: Call[W], outcome: Result[Reply]) -> Step[W]
  Step(state: state, frames: [], answers: [Answer(to: call.reply, outcome: outcome)])
end

def closed_answer[W](waiter: Optional[W]) -> List[Answer[W]]
  case waiter
    some(reply) -> [Answer(to: reply, outcome: ok(Reply.Answered(Types.Method.ChannelCloseOk)))]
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
        state: put(state, id, slot.with(life: Life.Closing(waiter))),
        frames: [method_frame(state, id, Types.Method.ChannelClose(GOODBYE))],
        answers: fail_calls(calls_of(flight), gone, gone),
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

def on_slot[W](state: State[W], id: Int, slot: Slot[W], method: Types.Method, now: Int) -> Result[Step[W]]
  case slot.life
    Life.Opening(reply) -> on_opening(state, id, slot, reply, method)
    Life.Open(flight) -> on_open(state, id, slot, flight, method, now)
    Life.Closing(waiter) -> on_closing(state, id, slot, waiter, method)
    Life.Closed(_) -> Errors.breach("a method arrives on channel #{id}, which is closed", Errors.CHANNEL_ERROR)
  end
end

def on_opening[W](state: State[W], id: Int, slot: Slot[W], reply: W, method: Types.Method) -> Result[Step[W]]
  case method
    Types.Method.ChannelOpenOk ->
      open_slot = slot.with(life: Life.Open(Flight(current: none, waiting: [])))
      opened = Answer(to: reply, outcome: ok(Reply.Opened(id, slot.serial)))
      ok(Step(state: put(state, id, open_slot), frames: [], answers: [opened]))
    Types.Method.ChannelClose(close) -> closed_by_broker(state, id, slot, close, [opener_call(reply)])
    _ -> Errors.breach("#{method.name} is not expected while channel #{id} opens", Errors.COMMAND_INVALID)
  end
end

# The caller of `open` is a call with no frame, for the answers of a broker close.
def opener_call[W](reply: W) -> Call[W]
  Call(request: Types.Method.ChannelOpen, frame: "".bytes, reply: reply, deadline: 0)
end

def on_open[W](
  state: State[W],
  id: Int,
  slot: Slot[W],
  flight: Flight[W],
  method: Types.Method,
  now: Int,
) -> Result[Step[W]]
  case method
    Types.Method.ChannelClose(close) -> closed_by_broker(state, id, slot, close, calls_of(flight))
    Types.Method.ChannelFlow(active) ->
      ok(Step(state: state, frames: [method_frame(state, id, Types.Method.ChannelFlowOk(active))], answers: []))
    _ -> answered(state, id, slot, flight, method, now)
  end
end

# The answer to the call in flight. Each request has its own answer, named like it with `Ok` after (`QueueDeclare` and
# `QueueDeclareOk`).
def answered[W](
  state: State[W],
  id: Int,
  slot: Slot[W],
  flight: Flight[W],
  method: Types.Method,
  now: Int,
) -> Result[Step[W]]
  case flight.current
    some(call) if answers?(call.request, method) ->
      ok(given(state, id, slot, flight, call, Reply.Answered(method), now))
    _ -> Errors.breach("#{method.name} is not expected on channel #{id}", Errors.COMMAND_INVALID)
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

# A method that is not the one that a request names after itself is the answer too when it is the other end of a
# `basic.get`: `get-empty`. `get-ok` comes with its message, so it is not an answer as a method alone.
def answers?(request: Types.Method, method: Types.Method) -> Bool
  case method
    Types.Method.BasicGetEmpty -> request.name == "BasicGet"
    _ -> not Content.carries?(method) and method.name == "#{request.name}Ok"
  end
end

def on_command_slot[W](state: State[W], id: Int, slot: Slot[W], command: Content.Command, now: Int) -> Result[Step[W]]
  case slot.life
    Life.Open(flight) -> command_answered(state, id, slot, flight, command, now)
    Life.Closing(_) -> ok(Step(state: state, frames: [], answers: []))
    Life.Opening(_) -> Errors.breach("a message arrives while channel #{id} opens", Errors.COMMAND_INVALID)
    Life.Closed(_) -> Errors.breach("a message arrives on channel #{id}, which is closed", Errors.CHANNEL_ERROR)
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
    some(call) if command.method.name == "#{call.request.name}Ok" ->
      ok(given(state, id, slot, flight, call, Reply.Got(command), now))
    _ -> Errors.breach("#{command.method.name} is not expected on channel #{id}", Errors.COMMAND_INVALID)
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
  close: Types.Close,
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
      frames: [method_frame(state, id, Types.Method.ChannelCloseOk)],
      answers: fail_calls(calls, head, rest),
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
  method: Types.Method,
) -> Result[Step[W]]
  case method
    Types.Method.ChannelCloseOk -> ok(closed_for_caller(state, id, slot, waiter))
    Types.Method.ChannelClose(_) ->
      closed = closed_for_caller(state, id, slot, waiter)
      ok(closed.with(frames: [method_frame(state, id, Types.Method.ChannelCloseOk)]))
    _ -> ok(Step(state: state, frames: [], answers: []))
  end
end

def closed_for_caller[W](state: State[W], id: Int, slot: Slot[W], waiter: Optional[W]) -> Step[W]
  Step(state: release(state, id, slot, none), frames: [], answers: closed_answer(waiter))
end
