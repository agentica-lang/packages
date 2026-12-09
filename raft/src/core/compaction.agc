## The snapshots of the node itself (section 7 of the Raft paper): when to ask the shell for one, and the log after it. A
## snapshot that came from the leader is `Replication.installing`.

import Types from "../types"
import Log from "log"
import {Effect, Node, Progress, Stepped, idle} from "node"

## The `Snapshot` effect, when the commit index is `snapshot_every` entries past the base of the log: the state machine
## has applied up to it by the time the shell gets there.
def wanted(node: Node) -> List[Effect]
  if node.commit_index - Log.base_index(node.log) >= node.config.snapshot_every
    [Effect.Snapshot(node.commit_index, Log.term_at(node.log, node.commit_index).unwrap_or(0))]
  else
    []
  end
end

## The shell's snapshot of the state at an index that the node has committed: the log keeps what follows it, and the
## storage is told to do the same. A snapshot of an index that is not in the log, or of another term, is late and
## changes nothing.
def taken(node: Node, snapshot: Types.Snapshot) -> Stepped
  if (
    snapshot.index <= Log.base_index(node.log) or
    snapshot.index > node.commit_index or
    Log.term_at(node.log, snapshot.index) != some(snapshot.term)
  )
    idle(node)
  else
    restarted: Map[String, Progress] = {}
    for peer in node.progress.keys
      restarted = restarted.put(peer, node.progress[peer].with(offset: 0))
    end

    kept = node.with(
      log: Log.compact(node.log, snapshot.index, snapshot.term),
      snapshot: some(snapshot),
      progress: restarted,
    )

    Stepped(node: kept, effects: [Effect.SaveSnapshot(snapshot, Types.Tail.Keep)])
  end
end
