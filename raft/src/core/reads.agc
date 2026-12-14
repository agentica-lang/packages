## The reads of a leader (thesis 6.4). A leaf of the core: it never sends, so a round of heartbeats that a read needs
## comes back as `start_round` for the replication to send.
##
## A read does not touch the log. The leader takes its commit index as the read index, once an entry of its term is
## committed, confirms that it still leads with a round of heartbeats that it sends after the read came, and tells the
## shell that the read may go ahead once the state machine has applied up to the read index. Reads that come while a
## round is out share the next.

import Log from "log"
import {Effect, Node, Read, Role, Stepped, idle, own_votes, progress_of, quorum, voter_peers} from "node"

## What the reads of a leader asked for: the node, the effects that go ahead of the `ready` ones (`ReadReady`), and
## whether a round of heartbeats must start, whose sends go before both. `node.round` already holds its number.
struct Served
  node: Node
  effects: List[Effect]
  ready: List[Effect]
  start_round: Bool
end

def read(node: Node, id: Int) -> Stepped
  case node.role
    Role.Leader -> idle(node.with(queued: node.queued.push(id)))
    Role.Follower(leader) -> Stepped(node: node, effects: [Effect.ReadFailed(id, leader)])
    Role.Candidate(_) -> Stepped(node: node, effects: [Effect.ReadFailed(id, none)])
  end
end

def abandoned(node: Node, ids: List[Int]) -> Stepped
  # The next round, if reads wait for it, starts with the next ack: the heartbeats are answered every time.
  idle(
    node.with(
      queued: node.queued.select(->(id) { not ids.include?(id) }),
      reads: node.reads.select(->(read) { not ids.include?(read.id) }),
    ),
  )
end

## What the reads of a leader can do now: those that wait for the entry of its term get their read index once one is
## committed, those that a majority has confirmed are ready, and the next round of heartbeats is due for the reads that
## wait for it. `ReadReady` goes after the effects of `stepped`, which end with `Apply`.
def serving(stepped: Stepped) -> Served
  return held(stepped) if stepped.node.role != Role.Leader

  freed = release(index(stepped.node))
  if round_due?(freed.node)
    Served(
      node: freed.node.with(round: freed.node.round + 1),
      effects: stepped.effects,
      ready: freed.effects,
      start_round: true,
    )
  else
    Served(node: freed.node, effects: stepped.effects, ready: freed.effects, start_round: false)
  end
end

private

def held(stepped: Stepped) -> Served
  Served(node: stepped.node, effects: stepped.effects, ready: [], start_round: false)
end

# The commit index is the read index only after an entry of the term is committed, as an earlier leader may have
# committed more than this one knows until then (thesis 6.4).
def index(node: Node) -> Node
  if node.queued.empty? or Log.term_at(node.log, node.commit_index) != some(node.term)
    node
  else
    taken = node.queued.map(->(id) { Read(id: id, index: node.commit_index, round: node.round + 1) })
    node.with(queued: [], reads: node.reads + taken)
  end
end

def release(node: Node) -> Stepped
  ready = node.reads.select(->(read) { confirmed?(node, read.round) })
  Stepped(
    node: node.with(reads: node.reads.select(->(read) { not confirmed?(node, read.round) })),
    effects: ready.map(->(read) { Effect.ReadReady(read.id, read.index) }),
  )
end

# A majority of the voters, the leader among them when it is one, has acked a round of this number or a later one.
def confirmed?(node: Node, round: Int) -> Bool
  acked = voter_peers(node).select(->(peer) { progress_of(node, peer).acked_round >= round }).size
  acked + own_votes(node) >= quorum(node)
end

# A round starts only when none is out, so the reads that come meanwhile share the next one.
def round_due?(node: Node) -> Bool
  out = node.reads.any?(->(read) { read.round <= node.round })
  not out and not node.reads.empty?
end
