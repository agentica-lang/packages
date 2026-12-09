## The disk of a member, in memory: what `Raft.stop` and a crash leave is what the next member of the same store
## finds. A write is whole and durable when `write` returns, and `done` is called then, so the reports of the writes
## are in the order of the writes. For tests and for a group that does not need to survive its program.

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
  Ports.Storage(
    load: -> { ok(saved(store)) },
    save_vote: ->(term: Int, vote: Optional[String]) { save_vote(store, term, vote) },
    write: ->(cut: Optional[Int], entries: List[Types.Entry], done: Fn[Void]) { write(store, cut, entries, done) },
    close: -> { nil },
  )
end

private

KEY = "saved"

def save_vote(store: Store, term: Int, vote: Optional[String]) -> Result[Void]
  store.saved.put(KEY, saved(store).with(term: term, voted_for: vote))
  ok()
end

def write(store: Store, after: Optional[Int], entries: List[Types.Entry], done: Fn[Void]) -> Result[Void]
  held = saved(store)
  kept = Log.truncate_after(held.log, after.unwrap_or(Log.last_index(held.log)))
  store.saved.put(KEY, held.with(log: Log.append(kept, entries)))
  done.call()
  ok()
end
