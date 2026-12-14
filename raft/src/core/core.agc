## The pure core of a member: one input in, the next node and its effects out. No task, no I/O, no clock.
##
## Time comes in as `Tick(now)`, a count of ticks that never goes back, and the randomness of the election timeouts
## from the seed that the node carries, so the same inputs always give the same outputs. A node that crashes and comes
## back with `recover` has only what `SaveVote` told the shell to keep.
##
## `Core` is the front of the parts: `node` has the state and its words (re-exported here), `election` the elections of
## sections 5.2 and 5.4.1 of the Raft paper, `replication` the log (5.3), the commit rule of 5.4.2 and the durability of
## the replies, and `reads` the reads of the leader (thesis 6.4). The order of the effects (`SaveVote`, `Deposed`,
## `Persist`, `Send`, `Apply`, then the reads) is made in three places: `step` puts `SaveVote` first, `received` puts
## `Deposed` before what the message did (the `Apply` of its entries), and `Replication.serve` puts the sends of a read
## round ahead of what the step did and `ReadReady` after it.

import Ports from "../ports"
import Types from "../types"
import Compaction from "compaction"
import Election from "election"
import Log from "log"
import Nodes from "node"
import Reads from "reads"
import Replication from "replication"
import Rng from "rng"
import Rpc from "rpc"
import Versions from "versions"
import {Config, Effect, Node, Role, Stepped, advance, arm, idle} from "node"

export Ports.Saved
export Nodes.Ack
export Nodes.Config
export Nodes.Effect
export Nodes.Node
export Nodes.Progress
export Nodes.Read
export Nodes.Role
export Nodes.Stepped

## What a node is told: the clock reached `now` ticks (never backwards: an earlier `now` changes nothing), a message
## came from a member, a command to put in the log (only a leader takes it), or the disk is caught up to the entry at
## an index and term. The shell reports each `Persist` with the index and term of its last entry, in the order it wrote
## them, and drops the reports that are still to come when it calls `recover` (a node that came back has what the disk
## has, and nothing else is on the way). A report for an entry that the log has since replaced changes nothing.
## `Read(id)` is a read that a caller asks for, whose `id` the shell chooses and keeps apart from the others, and
## `Abandon(ids)` drops the reads that nobody waits for any more, without an effect. `Reached(peer)` says that the way
## to a member came up: a leader sends it what it lacks at once, to it alone, and does not move the next heartbeat.
enum Input
  Tick(Int)
  Received(String, Rpc.Message)
  Propose(Bytes)
  Persisted(Int, Int)
  Read(Int)
  Abandon(List[Int])
  Reached(String)
  Snapshotted(Types.Snapshot)
end

## A node that starts at tick `now` with an empty log, as a follower in term 0. An error of kind `raft.argument` when
## the options do not hold: `me` is not one of the `members`, a member is twice in them, or the times are not
## `0 < heartbeat < election_min <= election_max`.
def start(config: Config, now: Int) -> Result[Node]
  recover(config, now, Ports.Saved(term: 0, voted_for: none, log: Log.empty()))
end

## A node that comes back after a crash: a follower with what it had saved, and a new election timeout. An error of
## kind `raft.corrupt` when what was saved cannot be: a vote for a node that is not a member, a term below the last
## term of the log, or an entry that cannot be encoded.
##
## Its commit index is the end of its snapshot (0 with none), where the state machine of the shell starts from (the
## shell restores the snapshot), and the shell applies the entries after it again as they are committed.
##
## The core does not keep its random numbers across a crash, so the member passes fresh entropy as `config.seed` on
## every start and every recover (a time or a random number, never a constant). The same seed gives the same
## timeouts as before the crash, and members that restart together would then tie again.
def recover(config: Config, now: Int, saved: Ports.Saved) -> Result[Node]
  try check(config)
  try verify(config, saved)
  node = Node(
    config: config,
    peers: config.members.select(->(member) { member != config.me }),
    term: saved.term,
    voted_for: saved.voted_for,
    role: Role.Follower(none),
    log: saved.log,
    commit_index: Log.base_index(saved.log),
    persisted: Log.last_index(saved.log),
    progress: {},
    ack: none,
    round: 0,
    queued: [],
    reads: [],
    snapshot: saved.snapshot,
    incoming: none,
    logged_version: Types.MACHINE_VERSION,
    now: now,
    deadline: now,
    heartbeat_at: now,
    rng: Rng.seed(config.seed, config.me),
  )

  ok(arm(node))
end

## What `recover` needs to bring the node back: the log starts at the snapshot, as the storage gives it (the entries
## that the node keeps before it are for the followers of a leader that is up).
def saved(node: Node) -> Ports.Saved
  log = case node.snapshot
    some(snapshot) -> Log.compact(node.log, snapshot.index, snapshot.term)
    none -> node.log
  end

  Ports.Saved(term: node.term, voted_for: node.voted_for, log: log, snapshot: node.snapshot)
end

## The members of the group.
def members(node: Node) -> List[String] = node.config.members

## The name of the node in its group.
def me(node: Node) -> String = node.config.me

def term(node: Node) -> Int = node.term

## The tick that the node has reached.
def now(node: Node) -> Int = node.now

## Whether `peer` is a member of the group other than the node itself.
def knows?(node: Node, peer: String) -> Bool = node.peers.include?(peer)

## The tick at which `timeouts` election timeouts (the longest) have passed since now.
def expiry(node: Node, timeouts: Int) -> Int = node.now + timeouts * node.config.election_max

## What the node is in the group, without the data that its `Role` keeps.
def role(node: Node) -> Types.Role
  case node.role
    Role.Follower(_) -> Types.Role.Follower
    Role.Candidate(_) -> Types.Role.Candidate
    Role.Leader -> Types.Role.Leader
  end
end

## The leader that the node knows: itself when it leads, none during an election.
def leader(node: Node) -> Optional[String]
  case node.role
    Role.Leader -> some(node.config.me)
    Role.Follower(known) -> known
    Role.Candidate(_) -> none
  end
end

## The leader that a call would be forwarded to: the one a follower follows, never the node itself.
def forward_to(node: Node) -> Optional[String]
  case node.role
    Role.Follower(known) -> known
    _ -> none
  end
end

## A look at the node for an operator, with the last index that the state machine of the shell applied and the version
## of the group there.
def status(node: Node, applied: Int, version: Int) -> Types.Status
  Types.Status(
    role: role(node),
    term: node.term,
    leader: leader(node),
    commit: node.commit_index,
    applied: applied,
    version: version,
  )
end

## The next node and the effects of one input.
def step(node: Node, input: Input) -> Stepped
  stepped = case input
    Input.Tick(now) -> tick(advance(node, now))
    Input.Received(from, message) -> received(node, from, message)
    Input.Propose(data) -> Replication.propose(node, data)
    Input.Persisted(index, term) -> Replication.written(node, index, term)
    Input.Read(id) -> Replication.serve(Reads.read(node, id))
    Input.Abandon(ids) -> Reads.abandoned(node, ids)
    Input.Reached(peer) -> reached(node, peer)
    Input.Snapshotted(snapshot) -> Compaction.taken(node, snapshot)
  end

  Stepped(
    node: stepped.node,
    effects: saving(node, stepped.node) + stepped.effects + snapshotting(input, stepped.node),
  )
end

private

def check(config: Config) -> Result[Void]
  if not config.members.include?(config.me)
    error("raft: #{config.me} is not one of the members #{config.members}", kind: Types.ARGUMENT)
  elsif config.members.uniq.size != config.members.size
    error("raft: a member is twice in #{config.members}", kind: Types.ARGUMENT)
  elsif config.max_entries < 1 or config.max_bytes < 1 or config.snapshot_every < 1
    error("raft: max_entries, max_bytes and snapshot_every must be at least 1", kind: Types.ARGUMENT)
  elsif config.version < 0
    error("raft: the version of the machine must not be negative, not #{config.version}", kind: Types.ARGUMENT)
  elsif config.heartbeat < 1 or config.heartbeat >= config.election_min or config.election_min > config.election_max
    error(
      "raft: the times must be 0 < heartbeat < election_min <= election_max, not " +
      "#{config.heartbeat}, #{config.election_min}, #{config.election_max}",
      kind: Types.ARGUMENT,
    )
  else
    ok()
  end
end

def verify(config: Config, saved: Ports.Saved) -> Result[Void]
  if saved.voted_for.some? and not config.members.include?(saved.voted_for.unwrap!)
    error("raft: the saved vote #{saved.voted_for} is not a member of #{config.members}", kind: Types.CORRUPT)
  elsif not snapshot_fits?(saved)
    error("raft: the saved snapshot is not the base of the saved log", kind: Types.CORRUPT)
  elsif saved.term < Log.last_term(saved.log)
    error("raft: the saved term #{saved.term} is below the last term of the log", kind: Types.CORRUPT)
  elsif Log.to_list(saved.log).any?(->(entry) { not Rpc.entry_size(entry).ok? })
    error("raft: the saved log has an entry that cannot be encoded", kind: Types.CORRUPT)
  elsif Versions.corrupt?(saved.log)
    error("raft: the saved log has a version entry that does not hold a version", kind: Types.CORRUPT)
  elsif Versions.of_snapshot(saved.snapshot) < 0
    error("raft: the saved snapshot has a version below 0", kind: Types.CORRUPT)
  else
    ok()
  end
end

# The snapshot is the base of the log, whose entries start after it.
def snapshot_fits?(saved: Ports.Saved) -> Bool
  case saved.snapshot
    some(snapshot) -> snapshot.index == Log.base_index(saved.log) and snapshot.term == Log.base_term(saved.log)
    none -> Log.base_index(saved.log) == 0
  end
end

# The `Snapshot` effect goes last, after the step's own effects and the reads, and not after the snapshot that it
# asked for.
def snapshotting(input: Input, node: Node) -> List[Effect]
  case input
    Input.Snapshotted(_) -> []
    _ -> Compaction.wanted(node)
  end
end

# The term and the vote are saved once per step, with their final values and ahead of every message.
def saving(before: Node, after: Node) -> List[Effect]
  if before.term == after.term and before.voted_for == after.voted_for
    []
  else
    [Effect.SaveVote(after.term, after.voted_for)]
  end
end

def tick(node: Node) -> Stepped
  if not due?(node)
    idle(node)
  else
    case node.role
      Role.Leader -> Replication.heartbeat(node)
      Role.Follower(_) -> Election.campaign(node)
      Role.Candidate(_) -> Election.campaign(node)
    end
  end
end

# What a leader sends a peer whose link is new is what it sends at a heartbeat, to that peer only.
def reached(node: Node, peer: String) -> Stepped
  case node.role
    Role.Leader if node.peers.include?(peer) -> Replication.send_to(node, peer)
    _ -> idle(node)
  end
end

def due?(node: Node) -> Bool
  case node.role
    Role.Leader -> node.now >= node.heartbeat_at
    Role.Follower(_) -> node.now >= node.deadline
    Role.Candidate(_) -> node.now >= node.deadline
  end
end

def received(node: Node, from: String, message: Rpc.Message) -> Stepped
  return idle(node) if not node.peers.include?(from)

  current = Election.catch_up(node, message_term(message))
  stepped = dispatch(current, from, message)
  Stepped(node: stepped.node, effects: deposition(node, current) + stepped.effects)
end

def dispatch(node: Node, from: String, message: Rpc.Message) -> Stepped
  case message
    Rpc.Message.Request(request) -> Election.vote(node, from, request)
    Rpc.Message.Voted(reply) -> Election.counted(node, from, reply)
    Rpc.Message.Append(append) -> Replication.heard(node, from, append)
    Rpc.Message.Appended(reply) -> Replication.acked(node, from, reply)
    Rpc.Message.Install(install) -> Replication.installing(node, from, install)
    Rpc.Message.Installed(reply) -> Replication.chunk_acked(node, from, reply)
    # The forwarded calls are the shell's: it handles them before they reach the core.
    Rpc.Message.Forward(_) -> idle(node)
    Rpc.Message.Forwarded(_) -> idle(node)
  end
end

def message_term(message: Rpc.Message) -> Int
  case message
    Rpc.Message.Request(request) -> request.term
    Rpc.Message.Voted(reply) -> reply.term
    Rpc.Message.Append(append) -> append.term
    Rpc.Message.Appended(reply) -> reply.term
    Rpc.Message.Install(install) -> install.term
    Rpc.Message.Installed(reply) -> reply.term
    # The forwarded calls are the shell's and carry no term.
    Rpc.Message.Forward(_) -> 0
    Rpc.Message.Forwarded(_) -> 0
  end
end

# A leader that stopped leading says so once, for what the shell holds for its callers.
def deposition(before: Node, after: Node) -> List[Effect]
  if before.role == Role.Leader and after.role != Role.Leader
    [Effect.Deposed]
  else
    []
  end
end
