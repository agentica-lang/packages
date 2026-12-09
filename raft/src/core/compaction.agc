## The snapshots of the node itself (section 7 of the Raft paper): when to ask the shell for one, and the log after it. A
## snapshot that came from the leader is `Replication.installing`.

import Types from "../types"
import Log from "log"
import {Effect, Node, Progress, Stepped, idle} from "node"

## The `Snapshot` effect, when the commit index is `snapshot_every` entries past the last snapshot: the state machine
## has applied up to it by the time the shell gets there.
def wanted(node: Node) -> List[Effect]
  if node.commit_index - snapshot_index(node) >= node.config.snapshot_every
    [Effect.Snapshot(node.commit_index, Log.term_at(node.log, node.commit_index).unwrap_or(0))]
  else
    []
  end
end

## The shell's snapshot of the state at an index that the node has committed. The storage drops the entries up to it,
## but the log of the node keeps the last `snapshot_every` of them in memory, so that a follower that is a little
## behind (a slow link, a restart) gets entries and not the whole state. A snapshot of an index that is not in the log,
## or of another term, is late and changes nothing.
def taken(node: Node, snapshot: Types.Snapshot) -> Stepped
  if (
    snapshot.index <= snapshot_index(node) or
    snapshot.index > node.commit_index or
    Log.term_at(node.log, snapshot.index) != some(snapshot.term)
  )
    idle(node)
  else
    restarted: Map[String, Progress] = {}
    for peer in node.progress.keys
      restarted = restarted.put(peer, node.progress[peer].with(offset: 0))
    end

    trail = max(Log.base_index(node.log), snapshot.index - node.config.snapshot_every)
    kept = node.with(
      log: Log.compact(node.log, trail, Log.term_at(node.log, trail).unwrap_or(0)),
      snapshot: some(snapshot),
      progress: restarted,
    )

    Stepped(node: kept, effects: [Effect.SaveSnapshot(snapshot, Types.Tail.Keep)])
  end
end

private

def snapshot_index(node: Node) -> Int
  case node.snapshot
    some(snapshot) -> snapshot.index
    none -> Log.base_index(node.log)
  end
end

def max(a: Int, b: Int) -> Int
  if a > b
    a
  else
    b
  end
end
