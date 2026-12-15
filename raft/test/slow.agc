## A disk that a test can slow down: after `pause`, a write is held until the test flushes the disk, and only then
## does it reach the store and tell the member. A disk that was not paused writes at once. The vote is always saved
## at once. The writes are flushed in the order they were made.

import Memstore from "../src/adapters/memstore"
import Raft from "../src/raft"
import Registry from "../src/adapters/registry"
import Types from "../src/types"

struct Slow
  store: Memstore.Store
  queue: Registry.Registry[Fn[Void]]
  count: ATS[String, Int]
end

def new(store: Memstore.Store) -> Slow = Slow(store: store, queue: Registry.new(), count: ATS.new())

def storage(slow: Slow) -> Raft.Storage
  inner = Memstore.storage(slow.store)
  Raft.Storage(
    load: inner.load,
    save_vote: inner.save_vote,
    save_commit: inner.save_commit,
    close: inner.close,
    failed: inner.failed,
    write: ->(after: Optional[Int], entries: List[Raft.Entry], done: Fn[Void]) {
      hold(slow, inner, after, entries, done)
    },
    save_snapshot: ->(snapshot: Types.Snapshot, tail: Types.Tail, done: Fn[Void]) {
      hold_snapshot(slow, inner, snapshot, tail, done)
    },
  )
end

## From now on the writes wait.
def pause(slow: Slow) -> Void
  slow.count.put("paused", 1)
end

## The writes that wait.
def held(slow: Slow) -> Int = Registry.names(slow.queue).size

## Makes the writes that wait.
def flush(slow: Slow) -> Void
  for name in Registry.names(slow.queue)
    case Registry.get(slow.queue, name)
      some(write) -> write.call()
      none -> nil
    end

    Registry.delete(slow.queue, name)
  end
end

private

def hold(
  slow: Slow,
  inner: Raft.Storage,
  after: Optional[Int],
  entries: List[Raft.Entry],
  done: Fn[Void],
) -> Result[Void]
  return inner.write.call(after, entries, done) if slow.count.get("paused").unwrap_or(0) == 0

  later(slow, -> { _ = inner.write.call(after, entries, done) })
end

# A snapshot is one more write: it waits behind the writes that were held before it.
def hold_snapshot(
  slow: Slow,
  inner: Raft.Storage,
  snapshot: Types.Snapshot,
  tail: Types.Tail,
  done: Fn[Void],
) -> Result[Void]
  return inner.save_snapshot.call(snapshot, tail, done) if slow.count.get("paused").unwrap_or(0) == 0

  later(slow, -> { _ = inner.save_snapshot.call(snapshot, tail, done) })
end

def later(slow: Slow, write: Fn[Void]) -> Result[Void]
  number = slow.count.add("writes", 1)
  _ = Registry.put_new(slow.queue, "#{1_000_000 + number}", write)
  ok()
end
