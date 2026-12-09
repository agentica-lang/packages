## The phases of a connection as pure rules: opening, open, closing (a `connection.close` of ours is sent) and draining
## (the last frame is queued and the socket closes after it). What the link says, a call to `close`, a clock and the end
## of the link go in, and what the session must do comes out as data; the session writes the frames, answers the callers
## and stops the tasks. The phases are generic in what the session keeps while the connection is open (`W`) and in how it
## answers a caller of `close` (`C`), so nothing here knows an actor or a channel.

import Errors from "../errors"

## Where a connection is. `Closing` has the wires, the time (monotonic ms) that the latest caller of `close` waits
## until, and the callers. `Draining` has the deadline of the last frame and the callers.
enum Phase[W, C]
  Opening
  Open(W)
  Closing(W, Int, List[C])
  Draining(Int, List[C])
end

## What the link told, as the phases see it. `Traffic` is any other frame of the link: a method or a content of a
## channel, or a method of the connection that these rules do not name.
enum Event
  Opened
  Failed(Error)
  Ended(Error)
  CloseOk
  BrokerClose
  Traffic
end

## What the session does next. `Stay`: nothing. `Start`: the connection opened. `Handle`: the connection is open, the
## frame is the session's. `Lose`: the connection ended with no call to `close`. `Tell`: the connection broke the
## protocol, and is told with the code and the text before it ends. `Finish`: the close that was asked for is over.
## `Cross`: the broker closed while a close of ours waits, and is answered with `close-ok` before the end.
enum Move[W, C]
  Stay
  Start
  Handle(W)
  Lose(Error)
  Tell(W, Error, Int, String)
  Finish(List[C])
  Cross(W, List[C])
end

## What a call to `close` does. `Answer`: nothing to close, the caller gets `ok` at once. `Begin`: the connection is
## open and `connection.close` goes out. `Join`: a close is in flight, and this caller waits with it (the new phase).
enum Close[W, C]
  Answer
  Begin(W)
  Join(Phase[W, C])
end

## What the end tells, and to whom. `Refuse`: the call to `connect` gets the error. `End`: the connection was open: the
## owner is told, the channels and the consumers end with the error. `Answered`: the callers of `close` get the outcome.
enum Conclusion[W, C]
  Refuse(Error)
  End(W, Error)
  Answered(List[C], Result[Void])
end

## What to do with an error that the link found on an open connection: a protocol error that has a reply code is told to
## the broker with it, and any other ends the connection.
enum Verdict
  Tell(Int, String)
  Lose
end

def verdict(e: Error) -> Verdict
  case e.code
    some(code) if e.is_a?(Errors.PROTOCOL) -> Verdict.Tell(code, e.message)
    _ -> Verdict.Lose
  end
end

## The move for an event of the link. While the connection opens only its opening or its failure count. While it is
## open every frame goes to the session, and the end of the link is a verdict. Once `connection.close` is sent,
## everything but its answer, the close of the broker that crosses it and the end of the link is ignored; once the last
## frame is queued, only the end of the link counts.
def react[W, C](phase: Phase[W, C], event: Event) -> Move[W, C]
  case phase
    Phase.Opening -> while_opening(event)
    Phase.Open(wires) -> while_open(wires, event)
    Phase.Closing(wires, _, closers) -> while_closing(wires, closers, event)
    Phase.Draining(_, closers) -> while_draining(closers, event)
  end
end

## What a call to `close` does in the phase. The latest deadline of the callers that wait is the one that holds.
def close[W, C](phase: Phase[W, C], reply: C, deadline: Int) -> Close[W, C]
  case phase
    Phase.Opening -> Close.Answer
    Phase.Open(wires) -> Close.Begin(wires)
    Phase.Closing(wires, current, closers) ->
      Close.Join(Phase.Closing(wires, [current, deadline].max.unwrap!, closers.push(reply)))
    Phase.Draining(_, _) -> Close.Answer
  end
end

## `connection.close` is queued: the connection waits for its answer until `deadline`.
def closing[W, C](wires: W, deadline: Int, reply: C) -> Phase[W, C] = Phase.Closing(wires, deadline, [reply])

## The last frame is queued at `now`: the writer has `flush_ms` to send it.
def draining[W, C](now: Int, flush_ms: Int, closers: List[C]) -> Phase[W, C] = Phase.Draining(now + flush_ms, closers)

## The callers of `close` that wait for the link to return, when it does: the end of the last frame going out. None when
## the connection was not draining, and the end of the link is a loss.
def drained[W, C](phase: Phase[W, C]) -> Optional[List[C]]
  case phase
    Phase.Draining(_, closers) -> some(closers)
    _ -> none
  end
end

## Who is told of the end `e`, in the phase. The callers of `close` asked for the end, so they get an error only when
## the broker could not be told in time.
def conclude[W, C](phase: Phase[W, C], e: Error) -> Conclusion[W, C]
  case phase
    Phase.Opening -> Conclusion.Refuse(e)
    Phase.Open(wires) -> Conclusion.End(wires, e)
    Phase.Closing(_, _, closers) -> Conclusion.Answered(closers, closing_outcome(e))
    Phase.Draining(_, closers) -> Conclusion.Answered(closers, ok())
  end
end

## The time (monotonic ms) by which the phase must have ended, when it has a limit: the answer to `connection.close`, or
## the write of the last frame. An open connection has the heartbeat instead, and an opening one the deadline of the
## link.
def deadline_ms[W, C](phase: Phase[W, C]) -> Optional[Int]
  case phase
    Phase.Closing(_, deadline, _) -> some(deadline)
    Phase.Draining(deadline, _) -> some(deadline)
    _ -> none
  end
end

## The error of a phase that is over its limit at `now`, as `amqp.timeout`, or `ok` while there is time (and for the
## phases with no limit here).
def overdue[W, C](phase: Phase[W, C], now: Int) -> Result[Void]
  case phase
    Phase.Closing(_, deadline, _) ->
      return Errors.timeout("the broker did not answer connection.close in time") if now >= deadline

      ok()
    Phase.Draining(deadline, _) ->
      return Errors.timeout("the last frame was not written in time") if now >= deadline

      ok()
    _ -> ok()
  end
end

## What the session holds while the connection can be written to (open or closing), which it releases when it stops.
def wired[W, C](phase: Phase[W, C]) -> Optional[W]
  case phase
    Phase.Open(wires) -> some(wires)
    Phase.Closing(wires, _, _) -> some(wires)
    _ -> none
  end
end

private

def while_opening[W, C](event: Event) -> Move[W, C]
  case event
    Event.Opened -> Move.Start
    Event.Failed(e) -> Move.Lose(e)
    Event.Ended(e) -> Move.Lose(e)
    Event.CloseOk -> Move.Stay
    Event.BrokerClose -> Move.Stay
    Event.Traffic -> Move.Stay
  end
end

def while_open[W, C](wires: W, event: Event) -> Move[W, C]
  case event
    Event.Ended(e) ->
      case verdict(e)
        Verdict.Tell(code, text) -> Move.Tell(wires, e, code, text)
        Verdict.Lose -> Move.Lose(e)
      end

    Event.Opened -> Move.Stay
    Event.Failed(_) -> Move.Stay
    Event.CloseOk -> Move.Handle(wires)
    Event.BrokerClose -> Move.Handle(wires)
    Event.Traffic -> Move.Handle(wires)
  end
end

def while_closing[W, C](wires: W, closers: List[C], event: Event) -> Move[W, C]
  case event
    Event.CloseOk -> Move.Finish(closers)
    Event.BrokerClose -> Move.Cross(wires, closers)
    Event.Ended(_) -> Move.Finish(closers)
    Event.Opened -> Move.Stay
    Event.Failed(_) -> Move.Stay
    Event.Traffic -> Move.Stay
  end
end

def while_draining[W, C](closers: List[C], event: Event) -> Move[W, C]
  case event
    Event.Ended(_) -> Move.Finish(closers)
    Event.Opened -> Move.Stay
    Event.Failed(_) -> Move.Stay
    Event.CloseOk -> Move.Stay
    Event.BrokerClose -> Move.Stay
    Event.Traffic -> Move.Stay
  end
end

def closing_outcome(e: Error) -> Result[Void]
  return error(e) if e.is_a?(Errors.TIMEOUT)

  ok()
end
