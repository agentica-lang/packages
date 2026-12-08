## `flush`: a barrier through the queue of every handler. The handler answers it after the events that were queued
## before it, so when it is answered those events were handled.

import Actor from "std/actor"
import Hub from "hub"
import Routes from "routes"
import Types from "types"

## An error when the caller is a handler: a wait for the handlers would be a wait for itself.
def outside_handler(call: String) -> Result[Void]
  if Routes.in_handler?()
    return error("telemetry error: #{call} from a handler would wait for itself", kind: "telemetry.in_handler")
  end

  ok()
end

## Waits at most `timeout_ms` until each handler has handled what was queued when the barrier reached it, and the hub
## has handled what they told it (a handler that failed is then detached). A handler that is detached in the meantime
## has nothing to wait for, and neither has a hub that ended: its tables are cleared and this gives `ok`.
def barrier(timeout_ms: Int) -> Result[Void]
  try outside_handler("flush")
  return ok() if Routes.HANDLERS.size == 0

  deadline = Time.monotonic_ms + timeout_ms
  return ok() if Hub.gone?(timeout_ms)

  waiting: List[Pending] = []
  for id in Routes.handler_ids()
    case Routes.HANDLERS.get(id)
      ok(address) ->
        case queue(id, address, deadline)
          ok(pending) -> waiting = waiting.push(pending)
          error(e) ->
            leave(waiting)
            return error(e)
        end

      error(_) -> nil
    end
  end

  for pending in waiting
    outcome = answered(pending, deadline)
    if not outcome.ok?
      leave(waiting)
      return outcome
    end
  end

  Hub.sync(deadline - Time.monotonic_ms)
  ok()
end

private

# How long to wait for an answer before looking again whether the handler is still attached.
LOOK_MS = 20

# The request is none when the inbox of the handler is closed: its actor ended, and only the tables tell when the hub
# has noticed.
struct Pending
  id: String
  request: Optional[Actor.Request[Bool]]
end

def queue(id: String, address: Address[Types.Msg], deadline: Int) -> Result[Pending]
  left = [deadline - Time.monotonic_ms, 0].max.unwrap!
  case Actor.send(address, ->(reply) { Types.Msg.Barrier(reply) }, left)
    ok(request) -> ok(Pending(id: id, request: some(request)))
    error(e) if e.is_a?("channel.timeout") -> late(deadline)
    error(_) -> ok(Pending(id: id, request: none))
  end
end

# `poll` cannot see an actor that ended, so the answer is waited for in slices, and between them the table says whether
# the hub still has the handler: the hub monitors the task of each handler and detaches the one that ended.
def answered(pending: Pending, deadline: Int) -> Result[Void]
  while Routes.HANDLERS.has_key?(pending.id)
    left = deadline - Time.monotonic_ms
    if left <= 0
      return ok() if give_up(pending)

      return late(deadline)
    end

    slice = [left, LOOK_MS].min.unwrap!
    case pending.request
      some(request) ->
        case Actor.poll(request, slice)
          ok(some(_)) -> return ok()
          ok(none) -> nil
          error(_) -> return late(deadline)
        end

      none -> Task.sleep(slice)
    end
  end

  give_up(pending)
  ok()
end

# Gives up the barrier of every handler that is still waited for, so none can be answered after `flush` returned an
# error: a request that was answered or given up already is left alone.
def leave(waiting: List[Pending]) -> Void
  for pending in waiting
    _ = give_up(pending)
  end
end

# Closes the reply channel of a barrier that nobody waits for, so it cannot be answered later. True when its answer
# had landed at the last moment: it is not lost, and the handler caught up.
def give_up(pending: Pending) -> Bool
  case pending.request
    some(request) -> Actor.give_up(request).ok?
    none -> false
  end
end

def late[T](deadline: Int) -> Result[T]
  error("telemetry error: a handler did not catch up in time", kind: "telemetry.timeout")
end
