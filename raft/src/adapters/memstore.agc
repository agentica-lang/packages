## The disk of a member, in memory: what `Raft.stop` and a crash leave is what the next member of the same store
## finds. A write is whole and durable when `write` returns, and `done` is called then, so the reports of the writes
## are in the order of the writes. After `close` of a storage, its `write` and `save_vote` are `raft.closed`; a new
## storage of the store has what it holds. For tests and for a group that does not need to survive its program.

import Log from "../core/log"
import Ports from "../ports"
import Types from "../types"

## What a member keeps: its term and vote, its snapshot and the log after it, and its commit index.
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
    save_snapshot: ->(snapshot: Types.Snapshot, tail: Types.Tail, done: Fn[Void]) {
      save_snapshot(store, closed, snapshot, tail, done)
    },
    save_commit: ->(index: Int, removed: Bool) { save_commit(store, closed, index, removed) },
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

def save_commit(store: Store, closed: ATS[String, Int], index: Int, removed: Bool) -> Void
  if not closed.get(CLOSED).ok?
    held = saved(store)
    store.saved.put(KEY, held.with(commit: [held.commit, index].max.unwrap!, removed: removed))
  end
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
  if cut < Log.base_index(held.log) or cut > Log.last_index(held.log) or not Log.consecutive?(cut, entries)
    return error("raft: a write of #{entries.size} entries after #{cut} does not follow the log", kind: Types.ARGUMENT)
  end

  kept = Log.truncate_after(held.log, cut)
  store.saved.put(KEY, held.with(log: Log.append(kept, entries)))
  done.call()
  ok()
end

def save_snapshot(
  store: Store,
  closed: ATS[String, Int],
  snapshot: Types.Snapshot,
  tail: Types.Tail,
  done: Fn[Void],
) -> Result[Void]
  try ensure_open(closed)
  held = saved(store)
  if snapshot.index <= Log.base_index(held.log)
    return error(
      "raft: a snapshot at #{snapshot.index} is not past the one at #{Log.base_index(held.log)}",
      kind: Types.ARGUMENT,
    )
  end

  log = case tail
    Types.Tail.Keep ->
      if Log.last_index(held.log) < snapshot.index
        return error(
          "raft: the log ends at #{Log.last_index(held.log)}, so the entries after a snapshot at #{snapshot.index} cannot be kept",
          kind: Types.ARGUMENT,
        )
      end

      Log.compact(held.log, snapshot.index, snapshot.term)

    Types.Tail.Drop -> Log.based(snapshot.index, snapshot.term)
  end

  store.saved.put(KEY, held.with(log: log, snapshot: some(snapshot)))
  done.call()
  ok()
end
