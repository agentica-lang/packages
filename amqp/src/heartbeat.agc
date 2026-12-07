## The heartbeat rules, as pure functions of the clock: the caller reads a monotonic clock (one that never goes back
## when the wall clock is set) and passes it in as milliseconds, so nothing here sleeps or reads a clock. A connection
## with a negotiated heartbeat of `timeout` seconds sends a heartbeat frame when nothing was written for half of it,
## and takes the peer for dead when nothing at all was read for two timeouts. Any frame counts, not only a heartbeat
## frame. A heartbeat of 0 is off.

MS_PER_SECOND = 1_000
# The peer is dead after this many silent timeouts.
MISSED_TIMEOUTS = 2

## What to do now: write a heartbeat, give the connection up, wait that many milliseconds before asking again, or
## nothing, since the heartbeat is off.
enum Action
  Send
  Dead
  Wait(Int)
  Off
end

## When the connection last wrote and last read, with its timeout in milliseconds (0 when off).
struct State
  timeout_ms: Int
  last_sent_ms: Int
  last_received_ms: Int
end

## The state of a connection that opens at `now_ms`, with the negotiated heartbeat in seconds. A heartbeat of 0 or
## less is off.
def start(heartbeat_s: Int, now_ms: Int) -> State
  timeout_ms = 0
  if heartbeat_s > 0
    timeout_ms = heartbeat_s * MS_PER_SECOND
  end

  State(timeout_ms: timeout_ms, last_sent_ms: now_ms, last_received_ms: now_ms)
end

## The state after any frame was written.
def sent(state: State, now_ms: Int) -> State = state.with(last_sent_ms: now_ms)

## The state after any frame was read.
def received(state: State, now_ms: Int) -> State = state.with(last_received_ms: now_ms)

## What to do at `now_ms`. A clock that went back counts as no time passed.
def step(state: State, now_ms: Int) -> Action
  return Action.Off if state.timeout_ms == 0

  silent_for = elapsed(now_ms, state.last_received_ms)
  return Action.Dead if silent_for >= MISSED_TIMEOUTS * state.timeout_ms

  quiet_for = elapsed(now_ms, state.last_sent_ms)
  send_after = state.timeout_ms / 2
  return Action.Send if quiet_for >= send_after

  until_send = send_after - quiet_for
  until_dead = MISSED_TIMEOUTS * state.timeout_ms - silent_for
  return Action.Wait(until_send) if until_send < until_dead

  Action.Wait(until_dead)
end

private

def elapsed(now_ms: Int, since_ms: Int) -> Int
  return 0 if now_ms < since_ms

  now_ms - since_ms
end
