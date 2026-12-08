## The messages that wait for one peer: a bounded queue that never makes its sender wait. When it is full the oldest
## message goes, since Raft sends again what it needs and the newest message is the one that says what is true now.

import Types from "types"

struct Outbox
  queue: Channel[Bytes]
  counts: ATS[String, Int]
end

## An outbox that holds `capacity` messages, from 1.
def new(capacity: Int) -> Outbox
  queue: Channel[Bytes] = Channel.new(capacity)
  Outbox(queue: queue, counts: ATS.new())
end

## Queues `bytes` after the ones that wait. A message that does not fit takes the place of the oldest, which is counted
## as dropped. An error says the outbox is closed.
def push(outbox: Outbox, bytes: Bytes) -> Result[Void]
  for _ in 1..ATTEMPTS
    case outbox.queue.send(bytes, 0)
      ok(_) -> return ok()
      error(_) -> return closed() if outbox.queue.closed?
    end

    if outbox.queue.recv(0).ok?
      _ = outbox.counts.add(DROPPED, 1)
    end
  end

  # Other senders took the room again and again: this message is the one that is lost.
  _ = outbox.counts.add(DROPPED, 1)
  ok()
end

## The oldest message, waiting up to `wait_ms` for one. An error is a timeout, or the end: `done?` tells them apart.
def take(outbox: Outbox, wait_ms: Int) -> Result[Bytes] = outbox.queue.recv(wait_ms)

## Closed and with nothing left to take.
def done?(outbox: Outbox) -> Bool = outbox.queue.closed? and outbox.queue.empty?

## Refuses later pushes. What waits can still be taken.
def close(outbox: Outbox) -> Void
  outbox.queue.close
end

## How many messages were dropped for lack of room.
def dropped(outbox: Outbox) -> Int = outbox.counts.get(DROPPED).unwrap_or(0)

private

DROPPED = "dropped"
# A push that loses the room to another sender this many times gives up: the senders are in the same actor or few, so
# it is rare.
ATTEMPTS = 4

def closed() -> Result[Void] = error("raft: the outbox is closed", kind: Types.CLOSED)
