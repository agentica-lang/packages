## The publisher confirms of one channel as pure rules. After `confirm.select` the publishes are numbered from 1; the
## broker answers each number with `basic.ack` or `basic.nack`, one number or all up to one (`multiple`), and says
## before the ack of an unroutable message that it was returned (`basic.return`). This state keeps what is outstanding,
## the outcomes that nobody has read yet, and who waits for which number. Nothing here reads a clock or does I/O: the
## time is an argument, and what a caller is to be told comes back as answers, which the session gives.
##
## A return says where the message was published, not which number it has, and the same exchange and routing key can
## be routed one way for a number and another way for the next (a binding removed between them, a headers exchange). So
## `publish` gives a `mandatory` message its number in a header (`PUBLISH_NUMBER_HEADER`), in the properties that it
## returns for the caller to publish with, and the tracker joins a return to exactly the number in the header of the
## message that comes back. The name belongs to this package: a value that the caller has under it is replaced, and the
## other headers stay. A header that is missing or malformed, a number that is not an unreturned `mandatory` publish,
## or another exchange or key is a breach, like a confirm of a number twice or of one that was never published: the
## error is `amqp.protocol` with the reply code to tell the broker. A caller that gives up (`expire`) loses nothing:
## the number stays, so a later ack is taken and the outcome can be read with another `await`. An outcome is kept for
## the last `limit` numbers: one that nobody reads (a publisher that does not wait for its confirms) is dropped when
## the number `limit` after it is published, so it never fills the tracker.
##
## `W` is what names a caller, to give it its answer: the session uses the reply of an actor, and a test a number.

import Content from "../protocol/content"
import Errors from "../errors"
import Failure from "../protocol/failure"
import Frames from "../protocol/frames"

## The largest number of a publish: the delivery tag is a 64-bit unsigned field and an `Int` here.
MAX_NUMBER = 9_223_372_036_854_775_807
## The header of a `mandatory` publish that has its number, in the namespace of this package. A consumer of the message
## sees it.
PUBLISH_NUMBER_HEADER = "x-amqp-publish-number"

## What the broker said of a publish: it took the message, it refused it, or it could not route it (`mandatory`).
enum Outcome
  Acked
  Nacked
  Returned(Frames.Return)
end

## A publish that waits for its confirm.
struct Entry
  exchange: String
  routing_key: String
  mandatory: Bool
  returned: Optional[Frames.Return]
end

## A caller that waits for a number until `deadline` (monotonic ms).
struct Waiter[W]
  number: Int
  who: W
  deadline: Int
end

## A caller that waits for every number in `numbers` to settle, until `deadline` (monotonic ms). `pending` is the
## numbers of the batch that still wait for the broker: the batch is complete when it is empty.
struct Batch[W]
  numbers: List[Int]
  pending: Map[Int, Bool]
  who: W
  deadline: Int
end

## What a caller of a batch is told: the outcomes of the numbers that it waited for, by number, or the error that ended
## the wait. A number that somebody else read meanwhile, or whose outcome was dropped, is not in the map.
struct Gathered[W]
  to: W
  outcomes: Result[Map[Int, Outcome]]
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
  gathered: List[Gathered[W]] = []
end

## The state after a publish, the number it was given, and the properties to publish with: those of the caller, and
## for a `mandatory` publish with the number in the header too.
struct Published[W]
  state: State[W]
  number: Int
  properties: Content.Properties
end

struct State[W]
  private

  last: Int
  limit: Int
  outstanding: Map[Int, Entry]
  settled: Map[Int, Outcome]
  waiters: List[Waiter[W]]
  batches: List[Batch[W]]
  dropped: Int
  closed: Optional[Error]
end

## A channel in confirm mode with nothing published. `limit` is the most numbers that wait for the broker, and how many
## numbers an outcome is kept for. `first` is the number of the first publish (only a test starts anywhere but 1).
def begin[W](limit: Int, first: Int = 1) -> Result[State[W]]
  return Errors.argument("the limit of confirms is #{limit}, and it must be over 0") if limit <= 0

  return Errors.argument("the first number of a publish is #{first}, and it must be at least 1") if first < 1

  ok(
    State(
      last: first - 1,
      limit: limit,
      outstanding: {},
      settled: {},
      waiters: [],
      batches: [],
      dropped: 0,
      closed: none,
    ),
  )
end

## The next number, given to a publish. A channel that is closed is `amqp.closed.channel`, `limit` numbers that wait
## for the broker is `amqp.limit`, and so is a channel that has used the last number. The outcome of the number
## `limit` before it is dropped, read or not (when nobody read it, `await_all` tells).
def publish[W](
  state: State[W],
  exchange: String,
  routing_key: String,
  mandatory: Bool,
  properties: Content.Properties = Content.Properties(),
) -> Result[Published[W]]
  return Errors.closed_channel("the channel is closed", state.closed) if state.closed.some?

  return Errors.limit("the channel has used the last number of a publish") if state.last == MAX_NUMBER

  return Errors.limit("#{state.limit} confirms are waiting for the broker") if state.outstanding.size >= state.limit

  number = state.last + 1
  forgotten = state.settled.has_key?(number - state.limit)
  entry = Entry(exchange: exchange, routing_key: routing_key, mandatory: mandatory, returned: none)
  stamped = choose(mandatory, with_number(properties, number), properties)
  moved = state.with(
    last: number,
    outstanding: state.outstanding.put(number, entry),
    settled: state.settled.delete(number - state.limit),
    dropped: state.dropped + one_if(forgotten),
  )

  ok(Published(state: moved, number: number, properties: stamped))
end

## The properties of a delivery without the header of `publish`: the message is for the application, which did not put
## that number there. A table that has nothing else left is none, as a publish with no headers had it.
def without_number(properties: Content.Properties) -> Content.Properties
  case properties.headers
    some(table) if table.has_key?(PUBLISH_NUMBER_HEADER) ->
      rest = table.delete(PUBLISH_NUMBER_HEADER)
      return properties.with(headers: none) if rest.size == 0

      properties.with(headers: some(rest))
    _ -> properties
  end
end

## What `ack` and `nack` of the broker do. A return comes with its message: it is `on_return`.
def on_method[W](state: State[W], method: Frames.Method) -> Result[Step[W]]
  case method
    Frames.Method.BasicAck(ack) -> settle(state, ack.tag, ack.multiple, Outcome.Acked)
    Frames.Method.BasicNack(nack) -> settle(state, nack.tag, nack.multiple, Outcome.Nacked)
    _ -> Errors.breach("#{method.name} is not an ack or a nack", Failure.COMMAND_INVALID)
  end
end

## A message that the broker returns, with the properties that came with it: it is the publish that its header names,
## which is acked later as `Returned`. The header must be an `Int64` that names an unreturned `mandatory` publish with
## this exchange and routing key, else it is a breach (503) and nothing changes.
def on_return[W](state: State[W], returned: Frames.Return, properties: Content.Properties) -> Result[Step[W]]
  number = try number_of(properties)
  entry = try waiting_for_return(state, number, returned)
  marked = state.outstanding.put(number, entry.with(returned: some(returned)))
  ok(Step(state: state.with(outstanding: marked), answers: []))
end

## Waits for the confirm of `number` until `deadline`: an outcome that came already is answered at once (and read), one
## that has not comes with the ack, also for a number older than `limit` that still waits. A number that was never
## published, or one among the last `limit` whose outcome was read, is `amqp.argument`; an older one that has no
## outcome to read (it was read, or it was dropped because `limit` more publishes came after it) is `amqp.limit`: read
## the outcomes as you go, the last `limit` are kept. On a channel that is closed an outstanding number is answered at
## once with the error that closed it.
def await[W](state: State[W], number: Int, who: W, deadline: Int) -> Result[Step[W]]
  settled = state.settled.get(number)
  return ok(read(state, number, who, settled.unwrap!)) if settled.some?

  return not_kept(state, number) if not state.outstanding.has_key?(number)

  waiting(state, number, who, deadline)
end

## The earliest time (monotonic ms) at which a caller that waits is to be answered with a timeout, when one waits.
def next_deadline[W](state: State[W]) -> Optional[Int]
  state.waiters.map { |waiter| waiter.deadline }.concat(state.batches.map { |batch| batch.deadline }).min
end

## A caller waits for the outcome of every number that has one to wait for or to read, until `deadline`: it is answered
## when all of them are settled, with all their outcomes read in that one step, and with `amqp.timeout` or the error
## that closed the channel when they are not (then nothing was read: a later call gets them all). A number that
## somebody else reads before the last one settles is left out of the map. A channel with nothing to wait for gives an
## empty map. An outcome that was dropped unread (see `publish`) is a loss that the map would not show: the call is
## answered with `amqp.limit` and reads nothing, once for all the outcomes dropped so far, and the next call gets the
## map.
def await_all[W](state: State[W], who: W, deadline: Int) -> Step[W]
  case state.closed
    some(e) -> return Step(state: state, answers: [], gathered: [Gathered(to: who, outcomes: error(e))])
    none -> nil
  end

  if state.dropped > 0
    told = [Gathered(to: who, outcomes: lost_all(state))]
    return Step(state: state.with(dropped: 0), answers: [], gathered: told)
  end

  wait = Batch(numbers: numbers(state), pending: pending_of(state), who: who, deadline: deadline)
  finished(Step(state: state.with(batches: state.batches.push(wait)), answers: []))
end

## The outcomes that were read for a caller who was gone: they are unread again, as before the read (the same step, so
## the window has not moved).
def give_back[W](state: State[W], outcomes: Map[Int, Outcome]) -> State[W]
  settled = state.settled
  for number in outcomes.keys
    settled = settled.put(number, outcomes.get(number).unwrap!)
  end

  state.with(settled: settled)
end

## The outcomes that were dropped unread since the last `await_all` that told.
def dropped[W](state: State[W]) -> Int = state.dropped

## The callers whose time is over are answered with `amqp.timeout` and stop waiting; their numbers stay outstanding.
def expire[W](state: State[W], now: Int) -> Step[W]
  late = state.waiters.select { |waiter| waiter.deadline <= now }
  keep = state.waiters.select { |waiter| waiter.deadline > now }
  slow = state.batches.select { |batch| batch.deadline <= now }
  quick = state.batches.select { |batch| batch.deadline > now }
  answers = late.map { |waiter| Answer(to: waiter.who, outcome: timed_out(waiter.number)) }
  told = slow.map { |batch| Gathered(to: batch.who, outcomes: timed_out_all()) }
  Step(state: state.with(waiters: keep, batches: quick), answers: answers, gathered: told)
end

## The channel or the connection ended with the error `e`: every caller that waits is answered with it, once, and
## every outstanding number is answered the same way at its next `await`. A publish is refused from now on.
def close[W](state: State[W], e: Error) -> Step[W]
  return Step(state: state, answers: []) if state.closed.some?

  answers = state.waiters.map { |waiter| Answer(to: waiter.who, outcome: failed(e)) }
  told = state.batches.map { |batch| Gathered(to: batch.who, outcomes: error(e)) }
  forgotten = state.waiters.map { |waiter| waiter.number }
  outstanding = state.outstanding
  for number in forgotten
    outstanding = outstanding.delete(number)
  end

  closed = state.with(waiters: [], batches: [], outstanding: outstanding, closed: some(e))
  Step(state: closed, answers: answers, gathered: told)
end

## The numbers that are outstanding or settled and not read, lowest first: what `await_confirms` waits for.
def numbers[W](state: State[W]) -> List[Int] = (state.outstanding.keys + state.settled.keys).sort()

## The numbers that wait for the broker, lowest first.
def outstanding[W](state: State[W]) -> List[Int] = state.outstanding.keys.sort()

private

# What a batch reads: the outcomes of its numbers that are still there, taken out of `settled`.
struct Taken
  outcomes: Map[Int, Outcome]
  settled: Map[Int, Outcome]
end

def choose(usual: Bool, first: Content.Properties, second: Content.Properties) -> Content.Properties
  return first if usual

  second
end

# The number goes in the header next to the headers of the caller, which stay. A value that the caller has under that
# name is replaced: a message that is published again from a delivery, or that went through a Shovel, a Federation or a
# dead-letter exchange, still has the number of its first publish.
def with_number(properties: Content.Properties, number: Int) -> Content.Properties
  headers = properties.headers.unwrap_or({})
  properties.with(headers: some(headers.put(PUBLISH_NUMBER_HEADER, Frames.Value.Int64(number))))
end

def failed(e: Error) -> Result[Outcome] = error(e)

def not_kept[T](state: State[T], number: Int) -> Result[Step[T]]
  return Errors.argument("no publish with the number #{number} was made") if number < 1 or number > state.last

  return Errors.argument("the outcome of the publish #{number} was read already") if number > state.last - state.limit

  Errors.limit("the outcome of the publish #{number} was read or dropped: the last #{state.limit} outcomes are kept")
end

def timed_out_all() -> Result[Map[Int, Outcome]]
  Errors.timeout("the confirms of the publishes did not all come in time")
end

def lost_all[W](state: State[W]) -> Result[Map[Int, Outcome]]
  Errors.limit(
    "#{state.dropped} outcomes were dropped unread, as more than #{state.limit} publishes came after them: " +
    "read the outcomes as you go",
  )
end

def one_if(counted: Bool) -> Int
  return 1 if counted

  0
end

def pending_of[W](state: State[W]) -> Map[Int, Bool]
  pending: Map[Int, Bool] = {}
  for number in state.outstanding.keys
    pending = pending.put(number, true)
  end

  pending
end

# The numbers that were settled no longer wait in the batches: a batch is complete when none is left.
def settled_in[W](batches: List[Batch[W]], numbers: List[Int]) -> List[Batch[W]]
  batches.map { |batch| batch.with(pending: without(batch.pending, numbers)) }
end

def without(pending: Map[Int, Bool], numbers: List[Int]) -> Map[Int, Bool]
  for number in numbers
    pending = pending.delete(number)
  end

  pending
end

def take[W](batch: Batch[W], settled: Map[Int, Outcome]) -> Taken
  outcomes: Map[Int, Outcome] = {}
  for number in batch.numbers
    case settled.get(number)
      some(outcome) ->
        outcomes = outcomes.put(number, outcome)
        settled = settled.delete(number)
      none -> nil
    end
  end

  Taken(outcomes: outcomes, settled: settled)
end

# The batches whose numbers have all settled are read in this step and answered, unless an outcome was dropped unread
# meanwhile: then the first of them is answered with that loss and reads nothing.
def finished[W](step: Step[W]) -> Step[W]
  state = step.state
  told = step.gathered
  waiting: List[Batch[W]] = []
  for batch in state.batches
    if batch.pending.size > 0
      waiting = waiting.push(batch)
    elsif state.dropped > 0
      told = told.push(Gathered(to: batch.who, outcomes: lost_all(state)))
      state = state.with(dropped: 0)
    else
      taken = take(batch, state.settled)
      state = state.with(settled: taken.settled)
      told = told.push(Gathered(to: batch.who, outcomes: ok(taken.outcomes)))
    end
  end

  Step(state: state.with(batches: waiting), answers: step.answers, gathered: told)
end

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

def number_of(properties: Content.Properties) -> Result[Int]
  case properties.headers.unwrap_or({}).get(PUBLISH_NUMBER_HEADER)
    some(Frames.Value.Int64(number)) -> ok(number)
    some(_) ->
      Errors.breach("the header #{PUBLISH_NUMBER_HEADER} of a return is not an Int64", Failure.COMMAND_INVALID)
    none -> Errors.breach("a return has no header #{PUBLISH_NUMBER_HEADER}", Failure.COMMAND_INVALID)
  end
end

def waiting_for_return[W](state: State[W], number: Int, returned: Frames.Return) -> Result[Entry]
  case state.outstanding.get(number)
    some(entry) if entry.mandatory and entry.returned.none? and same_place(entry, returned) -> ok(entry)
    _ -> Errors.breach("the publish #{number} does not wait for a return from there", Failure.COMMAND_INVALID)
  end
end

def same_place(entry: Entry, returned: Frames.Return) -> Bool
  entry.exchange == returned.exchange and entry.routing_key == returned.routing_key
end

# The numbers that an ack or a nack settles: one that is outstanding, or all that are up to a tag that was published.
def covered[W](state: State[W], tag: Int, multiple: Bool) -> Result[List[Int]]
  if tag < 0 or tag > state.last
    return Errors.breach("the tag #{tag} was never published", Failure.PRECONDITION_FAILED)
  end

  return ok(state.outstanding.keys.select { |number| number <= tag }) if multiple

  if not state.outstanding.has_key?(tag)
    return Errors.breach("the tag #{tag} is not waiting for a confirm", Failure.PRECONDITION_FAILED)
  end

  ok([tag])
end

def settle[W](state: State[W], tag: Int, multiple: Bool, outcome: Outcome) -> Result[Step[W]]
  numbers = try covered(state, tag, multiple)
  told: Map[Int, Outcome] = {}
  outstanding = state.outstanding
  for number in numbers
    told = told.put(number, outcome_of(outstanding.get(number).unwrap!, outcome))
    outstanding = outstanding.delete(number)
  end

  # One pass over the callers: those that wait for a settled number are answered, the others keep waiting.
  answers: List[Answer[W]] = []
  waiters: List[Waiter[W]] = []
  waited: Map[Int, Bool] = {}
  for waiter in state.waiters
    case told.get(waiter.number)
      some(found) ->
        answers = answers.push(Answer(to: waiter.who, outcome: ok(found)))
        waited = waited.put(waiter.number, true)
      none -> waiters = waiters.push(waiter)
    end
  end

  # An outcome is kept for the last `limit` numbers: an older one would stay for ever, since `publish` drops by number.
  settled = state.settled
  dropped = state.dropped
  for number in numbers
    if waited.has_key?(number)
      nil
    elsif number > state.last - state.limit
      settled = settled.put(number, told.get(number).unwrap!)
    else
      dropped += 1
    end
  end

  batches = settled_in(state.batches, numbers)
  moved = state.with(outstanding: outstanding, settled: settled, waiters: waiters, batches: batches, dropped: dropped)
  ok(finished(Step(state: moved, answers: answers)))
end

# A message that was returned is `Returned` when it is acked; a nack is a nack.
def outcome_of(entry: Entry, outcome: Outcome) -> Outcome
  case entry.returned
    some(returned) if outcome == Outcome.Acked -> Outcome.Returned(returned)
    _ -> outcome
  end
end
