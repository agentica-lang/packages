## The side of a caller that asks an actor and waits for the answer: the request is sent with `Actor.send`, the wait
## looks at the actor in slices, and a wait that ends gives the request up, so the actor knows that nobody reads a
## later answer (its `Actor.reply` is false) and an answer that landed as the wait ended is returned, never lost.

import Actor from "std/actor"
import Errors from "../errors"
import Connect from "../connect"

## The actor that is asked, and how a caller knows that it ended: `watch` closes when the actor ends in any way (it
## cannot be answered then), and `ended` holds the error of its end, when it had one.
struct Callee[M]
  address: Address[M]
  watch: Channel[Connect.Notice]
  ended: ATS[String, Error]
end

## Sends the message that `make` builds around a reply and waits for the answer until the monotonic `deadline`. An
## actor that does not take the message in time (its inbox is full), or does not answer in time, is `amqp.timeout`; one
## that is gone is the error of its end.
def ask[M, R](callee: Callee[M], deadline: Int, make: Fn[Actor.Reply[R], M]) -> Result[R]
  left = deadline - Time.monotonic_ms()
  return Errors.timeout("the call did not start in time") if left <= 0

  case Actor.send(callee.address, make, left)
    ok(request) -> wait(callee, request, deadline)
    error(e) if e.is_a?("channel.timeout") -> Errors.timeout("the connection did not take the call in time")
    error(_) -> gone(callee)
  end
end

## Keeps the error that ended the actor, for the callers that ask it afterwards.
def record_end(ended: ATS[String, Error], e: Error) -> Void
  ended.put(ENDED, e)
end

## The error of an actor that ended: the error that ended it (its reply code is the code), or `amqp.closed.connection`
## with the message when it ended with none (the caller closed it).
def ending[T](ended: ATS[String, Error], message: String) -> Result[T]
  case ended.get(ENDED)
    ok(e) -> Errors.ended(e)
    error(_) -> Errors.closed(message)
  end
end

private

# How often a caller looks whether the actor is still there.
WATCH_MS = 500
# The key of the error that ended the actor, in the table that its callers read.
ENDED = "ended"

# The actor answers every caller that waits when it ends in a way that it can, and the channel of the notices closes
# when it ends in any way, so a caller looks at that channel between the slices of its wait: a monitor of the actor for
# each call cannot be taken away and would stay for the life of the connection.
def wait[M, R](callee: Callee[M], request: Actor.Request[R], deadline: Int) -> Result[R]
  while true
    left = deadline - Time.monotonic_ms()
    return settle(request, Errors.timeout("the broker did not answer in time")) if left <= 0

    case Actor.poll(request, [left, WATCH_MS].min.unwrap!)
      ok(some(answer)) -> return ok(answer)
      ok(none) -> nil
      error(_) -> return Errors.timeout("the broker did not answer in time")
    end

    return settle(request, gone(callee)) if callee.watch.closed?
  end

  Errors.timeout("the broker did not answer in time")
end

def settle[R](request: Actor.Request[R], failed: Result[R]) -> Result[R]
  case Actor.give_up(request)
    ok(answer) -> ok(answer)
    error(_) -> failed
  end
end

def gone[M, R](callee: Callee[M]) -> Result[R] = ending(callee.ended, "the connection is closed")
