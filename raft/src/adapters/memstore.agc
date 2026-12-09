## The disk of a member, in memory: what `Raft.stop` and a crash leave is what the next member of the same store
## finds. A write is whole and durable when `write` returns, and `done` is called then, so the reports of the writes
## are in the order of the writes. After `close` of a storage, its `write` and `save_vote` are `raft.closed`; a new
## storage of the store has what it holds. For tests and for a group that does not need to survive its program.

import Log from "../core/log"
import Ports from "../ports"
import Types from "../types"

## What a member keeps: its term and vote, and its log.
struct Store
  saved: ATS[String, Ports.Saved]
end

def new() -> Store
  saved: ATS[String, Ports.Saved] = ATS.new()
  saved.put(KEY, Ports.Saved(term: 0, voted_for: none, log: Log.empty()))
  Store(saved: saved)
end

## What the store holds now.
def saved(store: Store) -> Ports.Saved = store.saved.get(KEY).unwrap!

## The storage port of the store. A store belongs to one member at a time.
def storage(store: Store) -> Ports.Storage
  closed: ATS[String, Int] = ATS.new()
  Ports.Storage(
    load: -> { ok(saved(store)) },
    save_vote: ->(term: Int, vote: Optional[String]) { save_vote(store, closed, term, vote) },
    write: ->(cut: Optional[Int], entries: List[Types.Entry], done: Fn[Void]) {
      write(store, closed, cut, entries, done)
    },
    failed: -> { false },
    close: -> { closed.put(CLOSED, 1) },
  )
end

private

KEY = "saved"
CLOSED = "closed"

def ensure_open(closed: ATS[String, Int]) -> Result[Void]
  return error("raft: the memory store is closed", kind: Types.CLOSED) if closed.get(CLOSED).ok?

  ok()
end

def save_vote(store: Store, closed: ATS[String, Int], term: Int, vote: Optional[String]) -> Result[Void]
  try ensure_open(closed)
  store.saved.put(KEY, saved(store).with(term: term, voted_for: vote))
  ok()
end

def write(
  store: Store,
  closed: ATS[String, Int],
  after: Optional[Int],
  entries: List[Types.Entry],
  done: Fn[Void],
) -> Result[Void]
  try ensure_open(closed)
  held = saved(store)
  cut = after.unwrap_or(Log.last_index(held.log))
  if cut < 0 or cut > Log.last_index(held.log) or not Log.consecutive?(cut, entries)
    return error("raft: a write of #{entries.size} entries after #{cut} does not follow the log", kind: Types.ARGUMENT)
  end

  kept = Log.truncate_after(held.log, cut)
  store.saved.put(KEY, held.with(log: Log.append(kept, entries)))
  done.call()
  ok()
end
