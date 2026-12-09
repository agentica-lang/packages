## The ticks of the members: the clock of a group. Every time in the core is a count of ticks, and a tick is the
## `Every(ms)` of a timer, or a call of `advance` on a manual source that a test moves by hand, so that it never
## waits for time.
##
## A manual source also knows when the group is quiet. Each message that is on its way to a member (from the
## network, from a disk, from the source itself) counts from the moment it is sent to the moment its member has
## handled it and whatever it did is on its way in turn, so `advance` and `settle` return when no message is left
## anywhere: what a tick caused, an election, a replication, a commit, has happened.

import Ports from "../ports"
import Types from "../types"
import Registry from "registry"

## Where the ticks come from. `Every` is one tick each `ms` of real time. `Manual` is a source made by `manual`.
enum Ticks
  Every(Int)
  Manual(Gate)
end

## The count of the messages on their way to each member (by its name), the signal that a count fell to 0, and the
## members that a tick goes to. A member of a manual source gives its tick function to `join`.
struct Gate
  busy: ATS[String, Int]
  idle: Channel[Bool]
  members: Registry.Registry[Fn[Result[Void]]]
  wait_ms: Int
end

## A source that a test moves. `advance(n)` gives `n` ticks to every member, one at a time, and returns when the
## group is quiet after each; `settle` returns when it is quiet. Both fail with `raft.timeout` when messages are
## still on their way after `wait_ms` (a member that crashed with some in its inbox, or a state machine that is very
## slow).
struct Manual
  ticks: Ticks
  advance: Fn[Int, Result[Void]]
  settle: Fn[Result[Void]]
end

def manual(wait_ms: Int = 5_000) -> Manual
  idle: Channel[Bool] = Channel.new(1)
  gate = Gate(busy: ATS.new(), idle: idle, members: Registry.new(), wait_ms: wait_ms)
  Manual(ticks: Ticks.Manual(gate), advance: ->(count: Int) { advance(gate, count) }, settle: -> { settle(gate) })
end

## The clock port of a source: the member joins it and leaves it, and counts what is on its way.
def clock(ticks: Ticks) -> Ports.Clock
  Ports.Clock(
    every_ms: every_ms(ticks),
    join: ->(name: String, tick: Fn[Result[Void]]) { join(ticks, name, tick) },
    leave: ->(name: String) {
      leave(ticks, name)
      forget(ticks, name)
    },
    began: ->(name: String) { began(ticks, name) },
    ended: ->(name: String) { ended(ticks, name) },
  )
end

## The member `name` of a manual source gets its ticks by `tick`, which gives an error when the member is gone.
def join(ticks: Ticks, name: String, tick: Fn[Result[Void]]) -> Void
  case ticks
    Ticks.Manual(gate) -> _ = Registry.put_new(gate.members, name, tick)
    Ticks.Every(_) -> nil
  end
end

def leave(ticks: Ticks, name: String) -> Void
  case ticks
    Ticks.Manual(gate) -> Registry.delete(gate.members, name)
    Ticks.Every(_) -> nil
  end
end

## A message is about to be sent to the member `name` of the source, and `ended` is the call that follows when it
## has been handled or when it could not be sent. A message in the inbox of a member that ended is never handled:
## `forget` drops the count of that member.
def began(ticks: Ticks, name: String) -> Void
  case ticks
    Ticks.Manual(gate) -> _ = gate.busy.add(name, 1)
    Ticks.Every(_) -> nil
  end
end

def ended(ticks: Ticks, name: String) -> Void
  case ticks
    Ticks.Manual(gate) ->
      if gate.busy.add(name, -1) <= 0
        _ = gate.idle.send(true, 0)
      end

    Ticks.Every(_) -> nil
  end
end

def forget(ticks: Ticks, name: String) -> Void
  case ticks
    Ticks.Manual(gate) ->
      gate.busy.delete(name)
      _ = gate.idle.send(true, 0)

    Ticks.Every(_) -> nil
  end
end

private

def every_ms(ticks: Ticks) -> Optional[Int]
  case ticks
    Ticks.Every(ms) -> some(ms)
    Ticks.Manual(_) -> none
  end
end

def advance(gate: Gate, count: Int) -> Result[Void]
  for _ in 1..count
    for name in Registry.names(gate.members)
      case Registry.get(gate.members, name)
        some(tick) -> _ = tick.call()
        none -> nil
      end
    end

    try settle(gate)
  end

  ok()
end

# The count of a member may dip below 0 when a member is forgotten while a message to it is on its way: it counts as
# 0.
def on_their_way(gate: Gate) -> Int = gate.busy.to_map.values.map(->(count) { max(count, 0) }).sum

def max(a: Int, b: Int) -> Int
  if a > b
    a
  else
    b
  end
end

# A signal may be left from an earlier fall to 0, so the count is read again after each wake.
def settle(gate: Gate) -> Result[Void]
  deadline = Time.monotonic_ms() + gate.wait_ms
  while on_their_way(gate) > 0
    left = deadline - Time.monotonic_ms()
    return error("raft: messages are still on their way after #{gate.wait_ms} ms", kind: Types.TIMEOUT) if left <= 0

    _ = gate.idle.recv(left)
  end

  ok()
end
