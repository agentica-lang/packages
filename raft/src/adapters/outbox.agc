## The messages that wait for one peer: a bounded queue that never makes its sender wait. When it is full the oldest
## message goes, since Raft sends again what it needs and the newest message is the one that says what is true now.

import Types from "../types"

struct Outbox
  queue: Channel[Bytes]
  counts: ATS[String, Int]
  lock: Channel[Bool]
end

## An outbox that holds `capacity` messages, from 1. It counts what it drops in `counts` (under "dropped"), which a
## transport shares among its outboxes, so that the count of the whole is one number that is right at every moment.
def new(capacity: Int, counts: ATS[String, Int]) -> Outbox
  queue: Channel[Bytes] = Channel.new(capacity)
  lock: Channel[Bool] = Channel.new(1)
  _ = lock.send(true, 0)
  Outbox(queue: queue, counts: counts, lock: lock)
end

## Counts a message that was dropped for another reason than room, as one that the writer did not send.
def count_dropped(outbox: Outbox) -> Int = outbox.counts.add(DROPPED, 1)

## Queues `bytes` after the ones that wait. A message that does not fit takes the place of the oldest, which is counted
## as dropped, so the newest message always stays in. Many tasks may push: one at a time makes room and fills it, and a
## task that is cancelled while it pushes leaves the outbox stuck (`raft.busy`), so a member never pushes: the transport
## has one task that does. An error says the outbox is closed.
def push(outbox: Outbox, bytes: Bytes) -> Result[Void]
  if not outbox.lock.recv(LOCK_MS).ok?
    # Only a pusher that was cancelled while it held the lock leaves it taken: the message is lost and counted.
    _ = outbox.counts.add(DROPPED, 1)
    return error("raft: the outbox is stuck", kind: Types.BUSY)
  end

  pushed = place(outbox, bytes)
  _ = outbox.lock.send(true, 0)
  pushed
end

## The oldest message, waiting up to `wait_ms` for one. An error is a timeout, or the end: `done?` tells them apart.
def take(outbox: Outbox, wait_ms: Int) -> Result[Bytes] = outbox.queue.recv(wait_ms)

## Whether it refuses pushes.
def closed?(outbox: Outbox) -> Bool = outbox.queue.closed?

## Closed and with nothing left to take.
def done?(outbox: Outbox) -> Bool = outbox.queue.closed? and outbox.queue.empty?

## Refuses later pushes. What waits can still be taken.
def close(outbox: Outbox) -> Void
  outbox.queue.close
end

## How many messages were dropped for lack of room, among all the outboxes that share the count.
def dropped(outbox: Outbox) -> Int = outbox.counts.get(DROPPED).unwrap_or(0)

private

DROPPED = "dropped"
# The wait for the lock is for the time of a pusher that is not run for a moment: what it holds takes no wait.
LOCK_MS = 1_000

def closed() -> Result[Void] = error("raft: the outbox is closed", kind: Types.CLOSED)

# With the lock the only other task that touches the queue is its reader, which only takes: after the oldest message
# is dropped there is room, so the second attempt is the last that is ever needed.
def place(outbox: Outbox, bytes: Bytes) -> Result[Void]
  for _ in 1..2
    case outbox.queue.send(bytes, 0)
      ok(_) -> return ok()
      error(_) -> return closed() if outbox.queue.closed?
    end

    if outbox.queue.recv(0).ok?
      _ = outbox.counts.add(DROPPED, 1)
    end
  end

  # Not reached, as the queue has room for what it just made room for. If it ever is, the newest message is the one
  # that is lost, which the sender is told.
  _ = outbox.counts.add(DROPPED, 1)
  error("raft: the outbox could not take a message", kind: Types.BUSY)
end
