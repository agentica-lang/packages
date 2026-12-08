## The publisher confirms of one channel as pure rules. After `confirm.select` the publishes are numbered from 1; the
## broker answers each number with `basic.ack` or `basic.nack`, one number or all up to one (`multiple`), and says
## before the ack of an unroutable message that it was returned (`basic.return`). This state keeps what is outstanding,
## the outcomes that nobody has read yet, and who waits for which number. Nothing here reads a clock or does I/O: the
## time is an argument, and what a caller is to be told comes back as answers, which the session gives.
##
## A return says where the message was published, not which number it has, so it is joined to the lowest outstanding
## `mandatory` publish with the same exchange and routing key that was not returned yet. A broker that confirms a
## number twice, a number that was never published, or returns a message that nobody waits for has broken the
## protocol: the error is `amqp.protocol` with the reply code to tell the broker. A caller that gives up (`expire`)
## loses nothing: the number stays, so a later ack is taken and the outcome can be read with another `await`.
##
## `W` is what names a caller, to give it its answer: the session uses the reply of an actor, and a test a number.

import Errors from "errors"
import Types from "types"

## The largest number of a publish: the delivery tag is a 64-bit unsigned field and an `Int` here.
MAX_NUMBER = 9_223_372_036_854_775_807

## What the broker said of a publish: it took the message, it refused it, or it could not route it (`mandatory`).
enum Outcome
  Acked
  Nacked
  Returned(Types.Return)
end

## A publish that waits for its confirm.
struct Entry
  exchange: String
  routing_key: String
  mandatory: Bool
  returned: Optional[Types.Return]
end

## A caller that waits for a number until `deadline` (monotonic ms).
struct Waiter[W]
  number: Int
  who: W
  deadline: Int
end

## What a caller is told: the outcome of its number, or the error that ended the wait.
struct Answer[W]
  to: W
  outcome: Result[Outcome]
end

## The next state and the answers to give.
struct Step[W]
  state: State[W]
  answers: List[Answer[W]]
end

## The state after a publish, and the number it was given.
struct Published[W]
  state: State[W]
  number: Int
end

struct State[W]
  private

  last: Int
  limit: Int
  outstanding: Map[Int, Entry]
  settled: Map[Int, Outcome]
  waiters: List[Waiter[W]]
  closed: Optional[Error]
end

## A channel in confirm mode with nothing published. `limit` is the most numbers that are outstanding or settled and not
## read yet, and `first` the number of the first publish (only a test starts anywhere but 1).
def begin[W](limit: Int, first: Int = 1) -> State[W]
  State(last: first - 1, limit: limit, outstanding: {}, settled: {}, waiters: [], closed: none)
end

## The next number, given to a publish. A channel that is closed is `amqp.closed.channel`, more than `limit` numbers
## that wait or are not read is `amqp.limit`, and so is a channel that has used the last number.
def publish[W](state: State[W], exchange: String, routing_key: String, mandatory: Bool) -> Result[Published[W]]
  return Errors.closed_channel("the channel is closed", state.closed) if state.closed.some?

  return Errors.limit("the channel has used the last number of a publish") if state.last == MAX_NUMBER

  if state.outstanding.size + state.settled.size >= state.limit
    return Errors.limit("#{state.limit} confirms are waiting or are not read")
  end

  number = state.last + 1
  entry = Entry(exchange: exchange, routing_key: routing_key, mandatory: mandatory, returned: none)
  ok(Published(state: state.with(last: number, outstanding: state.outstanding.put(number, entry)), number: number))
end

## What a method of the broker does: only `ack`, `nack` and `return` are the business of the confirms.
def on_method[W](state: State[W], method: Types.Method) -> Result[Step[W]]
  case method
    Types.Method.BasicAck(ack) -> settle(state, ack.tag, ack.multiple, Outcome.Acked)
    Types.Method.BasicNack(nack) -> settle(state, nack.tag, nack.multiple, Outcome.Nacked)
    Types.Method.BasicReturn(returned) -> on_return(state, returned)
    _ -> Errors.breach("#{method.name} is not a confirm", Errors.COMMAND_INVALID)
  end
end

## Waits for the confirm of `number` until `deadline`: an outcome that came already is answered at once (and read), one
## that has not comes with the ack. A number that was never published, or whose outcome was read, is `amqp.argument`.
## On a channel that is closed an outstanding number is answered at once with the error that closed it.
def await[W](state: State[W], number: Int, who: W, deadline: Int) -> Result[Step[W]]
  settled = state.settled.get(number)
  return ok(read(state, number, who, settled.unwrap!)) if settled.some?

  if not state.outstanding.has_key?(number)
    return Errors.argument("no publish waits for a confirm with the number #{number}")
  end

  waiting(state, number, who, deadline)
end

## The callers whose time is over are answered with `amqp.timeout` and stop waiting; their numbers stay outstanding.
def expire[W](state: State[W], now: Int) -> Step[W]
  late = state.waiters.select { |waiter| waiter.deadline <= now }
  keep = state.waiters.select { |waiter| waiter.deadline > now }
  answers = late.map { |waiter| Answer(to: waiter.who, outcome: timed_out(waiter.number)) }
  Step(state: state.with(waiters: keep), answers: answers)
end

## The channel or the connection ended with the error `e`: every caller that waits is answered with it, once, and
## every outstanding number is answered the same way at its next `await`. A publish is refused from now on.
def close[W](state: State[W], e: Error) -> Step[W]
  return Step(state: state, answers: []) if state.closed.some?

  answers = state.waiters.map { |waiter| Answer(to: waiter.who, outcome: failed(e)) }
  forgotten = state.waiters.map { |waiter| waiter.number }
  outstanding = state.outstanding
  for number in forgotten
    outstanding = outstanding.delete(number)
  end

  Step(state: state.with(waiters: [], outstanding: outstanding, closed: some(e)), answers: answers)
end

## The numbers that are outstanding or settled and not read, lowest first: what `await_confirms` waits for.
def numbers[W](state: State[W]) -> List[Int] = (state.outstanding.keys + state.settled.keys).sort()

## The numbers that wait for the broker, lowest first.
def outstanding[W](state: State[W]) -> List[Int] = state.outstanding.keys.sort()

private

def failed(e: Error) -> Result[Outcome] = error(e)

def timed_out(number: Int) -> Result[Outcome]
  Errors.timeout("the confirm of the publish #{number} did not come in time")
end

def read[W](state: State[W], number: Int, who: W, outcome: Outcome) -> Step[W]
  Step(state: state.with(settled: state.settled.delete(number)), answers: [Answer(to: who, outcome: ok(outcome))])
end

def waiting[W](state: State[W], number: Int, who: W, deadline: Int) -> Result[Step[W]]
  case state.closed
    some(e) ->
      gone = state.with(outstanding: state.outstanding.delete(number))
      ok(Step(state: gone, answers: [Answer(to: who, outcome: failed(e))]))
    none ->
      waiter = Waiter(number: number, who: who, deadline: deadline)
      ok(Step(state: state.with(waiters: state.waiters.push(waiter)), answers: []))
  end
end

def on_return[W](state: State[W], returned: Types.Return) -> Result[Step[W]]
  for number in state.outstanding.keys.sort()
    entry = state.outstanding.get(number).unwrap!
    if (
      entry.mandatory and
      entry.returned.none? and
      entry.exchange == returned.exchange and
      entry.routing_key == returned.routing_key
    )
      marked = state.outstanding.put(number, entry.with(returned: some(returned)))
      return ok(Step(state: state.with(outstanding: marked), answers: []))
    end
  end

  Errors.breach(
    "a message is returned from #{returned.exchange} with #{returned.routing_key} and none waits for it",
    Errors.COMMAND_INVALID,
  )
end

# The numbers that an ack or a nack settles: one that is outstanding, or all that are up to a tag that was published.
def covered[W](state: State[W], tag: Int, multiple: Bool) -> Result[List[Int]]
  return Errors.breach("the tag #{tag} was never published", Errors.PRECONDITION_FAILED) if tag < 0 or tag > state.last

  return ok(state.outstanding.keys.select { |number| number <= tag }) if multiple

  if not state.outstanding.has_key?(tag)
    return Errors.breach("the tag #{tag} is not waiting for a confirm", Errors.PRECONDITION_FAILED)
  end

  ok([tag])
end

def settle[W](state: State[W], tag: Int, multiple: Bool, outcome: Outcome) -> Result[Step[W]]
  numbers = try covered(state, tag, multiple)
  current = state
  answers: List[Answer[W]] = []
  for number in numbers
    entry = current.outstanding.get(number).unwrap!
    told = outcome_of(entry, outcome)
    asked = current.waiters.select { |waiter| waiter.number == number }
    answers = answers + asked.map { |waiter| Answer(to: waiter.who, outcome: ok(told)) }
    rest = current.waiters.select { |waiter| waiter.number != number }
    kept = current.settled
    if asked.empty?
      kept = kept.put(number, told)
    end

    current = current.with(outstanding: current.outstanding.delete(number), settled: kept, waiters: rest)
  end

  ok(Step(state: current, answers: answers))
end

# A message that was returned is `Returned` when it is acked; a nack is a nack.
def outcome_of(entry: Entry, outcome: Outcome) -> Outcome
  case entry.returned
    some(returned) if outcome == Outcome.Acked -> Outcome.Returned(returned)
    _ -> outcome
  end
end
