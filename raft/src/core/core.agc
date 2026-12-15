## The pure core of a member: one input in, the next node and its effects out. No task, no I/O, no clock.
##
## Time comes in as `Tick(now)`, a count of ticks that never goes back, and the randomness of the election timeouts
## from the seed that the node carries, so the same inputs always give the same outputs. A node that crashes and comes
## back with `recover` has only what `SaveVote` told the shell to keep.
##
## `Core` is the front of the parts: `node` has the state and its words (re-exported here), `election` the elections of
## sections 5.2 and 5.4.1 of the Raft paper, `replication` the log (5.3), the commit rule of 5.4.2 and the durability of
## the replies, and `reads` the reads of the leader (thesis 6.4). The order of the effects (`SaveVote`, `Deposed`,
## `Persist`, `Send`, the replay of a recover, `Apply`, then the reads, then `SaveCommit` and `Snapshot`) is made in
## four places: `step` puts `SaveVote` first, the replay before the first `Apply` and `SaveCommit` after the step,
## `received` puts `Deposed` before what the message did (the `Apply` of its entries), and `Replication.serve` puts the
## sends of a read round ahead of what the step did and `ReadReady` after it.

import Ports from "../ports"
import Types from "../types"
import Compaction from "compaction"
import Election from "election"
import Log from "log"
import Members from "members"
import Nodes from "node"
import Reads from "reads"
import Replication from "replication"
import Rng from "rng"
import Rpc from "rpc"
import Versions from "versions"
import {
  Config, Effect, Node, Role, Stepped, advance, arm, foreign?, idle, non_voting?, peers, voter_peers, voting?,
} from "node"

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
## `Change(members)` is a change of the group that a caller asks for: the members that it has with one added or one
## removed or altered (a `Types.Member` each, all as they are but the one). A leader that may start it (see
## `Members.permitted`) appends a `Config` entry and says `Accepted` with its place, else says `Rejected` with the
## error kind; any other node says `NotLeader`. A member that is added as a `Promotable` with no `target` gets the
## index of the entry as its target, and once the leader has the log of that member up to it, on a reply that says its
## machine supports the version of the group, the leader makes the change that makes it a voter. A change may remove
## the leader: it leads until the entry commits, counts no vote of its own, and steps down then.
enum Input
  Tick(Int)
  Received(String, Rpc.Message)
  Propose(Bytes)
  Persisted(Int, Int)
  Read(Int)
  Abandon(List[Int])
  Reached(String)
  Snapshotted(Types.Snapshot)
  Change(List[Types.Member])
end

## A node that starts at tick `now` with an empty log, as a follower in term 0. A `me` that is not one of the voters of
## its members (a node that is to join a group) never campaigns, and does not vote when it is a member that does not
## vote; `Member.start` is what refuses a `me` that is not in the options. An error of kind `raft.argument` when the options do not hold: a member is twice in
## `members`, or the times are not `0 < heartbeat < election_min <= election_max`.
def start(config: Config, now: Int) -> Result[Node]
  recover(config, now, Ports.Saved(term: 0, voted_for: none, log: Log.empty()))
end

## A node that comes back after a crash: a follower with what it had saved, and a new election timeout. An error of
## kind `raft.corrupt` when what was saved cannot be: a vote for a node that is not a member, a term below the last
## term of the log, or an entry that cannot be encoded.
##
## Its commit index is the one that the storage kept (`Saved.commit`, never past the log: that is `raft.corrupt`, as
## durable entries are gone), or the end of its snapshot (0 with none) when that is below it. The state machine of the
## shell starts from the snapshot (the shell restores it), and the first step applies the entries after it up to the
## commit index (`Node.resume`); the commit index of a storage that keeps none is the snapshot's, and they are applied as
## they are committed again.
##
## The core does not keep its random numbers across a crash, so the member passes fresh entropy as `config.seed` on
## every start and every recover (a time or a random number, never a constant). The same seed gives the same
## timeouts as before the crash, and members that restart together would then tie again.
def recover(config: Config, now: Int, saved: Ports.Saved) -> Result[Node]
  try check(config)
  members = Members.at(saved.log, Log.last_index(saved.log), saved.snapshot, Nodes.starting(config))
  try verify(saved)
  node = Node(
    config: config,
    members: members,
    term: saved.term,
    voted_for: saved.voted_for,
    role: Role.Follower(none),
    log: saved.log,
    commit_index: [saved.commit, Log.base_index(saved.log)].max.unwrap!,
    persisted: Log.last_index(saved.log),
    progress: {},
    ack: none,
    round: 0,
    queued: [],
    reads: [],
    snapshot: saved.snapshot,
    incoming: none,
    logged_version: Types.MACHINE_VERSION,
    outpaced: false,
    removed: removed_at(config, saved),
    resume: resumed(saved),
    refused: 0,
    given: [saved.commit, Log.base_index(saved.log)].max.unwrap!,
    now: now,
    deadline: now,
    heartbeat_at: now,
    rng: Rng.seed(config.seed, config.me),
  )

  ok(arm(node))
end

## What `recover` needs to bring the node back: the log starts at the snapshot, as the storage gives it (the entries
## that the node keeps before it are for the followers of a leader that is up), and the commit index is the last one
## that a `SaveCommit` gave the storage.
def saved(node: Node) -> Ports.Saved
  log = case node.snapshot
    some(snapshot) -> Log.compact(node.log, snapshot.index, snapshot.term)
    none -> node.log
  end

  Ports.Saved(
    term: node.term,
    voted_for: node.voted_for,
    log: log,
    snapshot: node.snapshot,
    commit: node.given,
    removed: node.removed,
  )
end

## The members of the group, as the node knows them.
def members(node: Node) -> List[Types.Member] = node.members

## The members that the group had at `index`, which the node has in its log or in its snapshot: what a snapshot of the
## state at `index` holds.
def members_at(node: Node, index: Int) -> List[Types.Member]
  Members.at(node.log, index, node.snapshot, Nodes.starting(node.config))
end

## The members that caught up and are not made voters because their machine is older than the group's version.
def outdated(node: Node) -> List[String] = Members.outdated(node)

## The members that have the log up to their target and are not made voters, and why (`Types.Blocker`).
def blocked(node: Node) -> List[Types.Blocked] = Replication.blocked(node)

## How many messages the node dropped because their `uid` is not the one of the record of their sender.
def refused(node: Node) -> Int = node.refused

## Whether the storage `saved` holds a list that has the member `me` with the data `uid`, which a member that joins has
## to see before it is held by the lists of the group.
def listed?(me: String, uid: String, saved: Ports.Saved) -> Bool
  Members.listed_with?(me, uid, saved.log, saved.snapshot)
end

## Whether the record of the node's own name in its members is of other data than its own (see `Node.foreign?`).
def stranger?(node: Node) -> Bool = foreign?(node)

## Whether a committed change took the node out of the group (see `Node.removed`).
def removed?(node: Node) -> Bool = node.removed

## The name of the node in its group.
def me(node: Node) -> String = node.config.me

def term(node: Node) -> Int = node.term

## The tick that the node has reached.
def now(node: Node) -> Int = node.now

## Whether `peer` is a member of the group other than the node itself.
def knows?(node: Node, peer: String) -> Bool = peers(node).include?(peer)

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
    blocked: blocked(node),
    refused: node.refused,
    joined: Members.holds?(node.config, node.members),
  )
end

## The next node and the effects of one input. The first step after a `recover` that has a commit index past the base
## of the log has the `Apply` of the entries between them (the replay) after the sends of the step and before what the
## step applied itself, and none when the step restores a snapshot. The shell does the replay in one go, so a log of
## many entries keeps the member from answering until the machine has applied them all.
def step(start: Node, input: Input) -> Stepped
  case start.resume
    none -> advanced(start, input)
    some(_) -> resuming(start, input)
  end
end

private

# The first step after a `recover` that has a commit index past the base of the log: the step of a node that has
# nothing to resume, with the replay put in its effects.
def resuming(start: Node, input: Input) -> Stepped
  stepped = advanced(start.with(resume: none), input)
  Stepped(node: stepped.node, effects: replayed(start, stepped.effects))
end

# One step. The flag changes only with the commit index, and what is durable of it only with that or `persisted`: a
# step that moves neither, which is most of them, looks at neither.
def advanced(node: Node, input: Input) -> Stepped
  stepped = case input
    Input.Tick(now) -> tick(advance(node, now))
    Input.Received(from, message) -> received(node, from, message)
    Input.Propose(data) -> Replication.propose(node, data)
    Input.Persisted(index, term) -> Replication.written(node, index, term)
    Input.Read(id) -> Replication.serve(Reads.read(node, id))
    Input.Abandon(ids) -> Reads.abandoned(node, ids)
    Input.Reached(peer) -> reached(node, peer)
    Input.Snapshotted(snapshot) -> Compaction.taken(node, snapshot)
    Input.Change(members) -> Replication.change(node, members)
  end

  same = stepped.node
  case same.commit_index == node.commit_index and same.persisted == node.persisted
    true -> Stepped(node: same, effects: saving(node, same) + stepped.effects + snapshotting(input, same))
    _ -> committing(node, input, stepped)
  end
end

# A step that moved the commit index or what the disk has of the log: the flag, and the pair for the storage.
def committing(node: Node, input: Input, stepped: Stepped) -> Stepped
  marked_node = marked(node, stepped.node)
  commit_step = keeping(node, marked_node)
  Stepped(
    node: commit_step.node,
    effects: (
      saving(node, commit_step.node) +
      stepped.effects +
      commit_step.effects +
      snapshotting(input, commit_step.node)
    ),
  )
end

# The pair of the commit file may be older than the snapshot that the node holds, which cut the entry that listed the
# node or removed it: the list of the snapshot then says what the flag would. A node that is not joining is in the
# group from the start, so a snapshot that lacks it removed it; one that is joining may not be listed yet.
def removed_at(config: Config, saved: Ports.Saved) -> Bool
  base = Log.base_index(saved.log)
  if saved.commit >= base
    saved.removed
  else
    listed = Members.holds?(config, Members.at(saved.log, base, saved.snapshot, Nodes.starting(config)))
    not listed and (saved.removed or not config.joining)
  end
end

def resumed(saved: Ports.Saved) -> Optional[Int]
  if saved.commit > Log.base_index(saved.log)
    some(Log.base_index(saved.log))
  else
    none
  end
end

# The effects of a step with the replay of a recover put in: after the sends, so that a long log delays no vote or
# reply, and before the entries that the step applies, which follow it in the log. A snapshot from the leader replaces
# the state that the replay would build.
def replayed(start: Node, effects: List[Effect]) -> List[Effect]
  if effects.any?(->(effect) { restores?(effect) })
    effects
  else
    before = effects.take_while(->(effect) { not applies?(effect) })
    before + replay(start) + effects.drop(before.size)
  end
end

def restores?(effect: Effect) -> Bool
  case effect
    Effect.Restore(_) -> true
    _ -> false
  end
end

def applies?(effect: Effect) -> Bool
  case effect
    Effect.Apply(_) -> true
    Effect.ReadReady(_, _) -> true
    Effect.ReadFailed(_, _) -> true
    Effect.SaveCommit(_, _) -> true
    Effect.Snapshot(_, _) -> true
    _ -> false
  end
end

# The entries that the state machine lacks after a recover, from its snapshot to the commit index.
def replay(node: Node) -> List[Effect]
  case node.resume
    some(at) -> [Effect.Apply(Log.from(node.log, at + 1).take(node.commit_index - at))]
    none -> []
  end
end

# Whether the commits of this step took the node out of the group, or put it back: by the last committed list that the
# step went through, and by whether any list before it had the node, as one step may commit the entry that adds a node
# and the one that removes it.
def marked(before: Node, after: Node) -> Node
  return after if after.commit_index == before.commit_index

  verdicts = Members.committed_verdicts(before, after)
  if verdicts.empty?
    after
  elsif verdicts.last
    after.with(removed: false)
  elsif Members.committed_has?(before) or verdicts.any?(->(listed) { listed })
    after.with(removed: true)
  else
    after
  end
end

# The commit index that the storage may keep: what the disk has reported of the log, up to the commit index; and the
# fact that the node was removed, which a snapshot would otherwise cut with the entry. Only what changes is said, and
# never an index below the last one given: `persisted` is 0 for a step while a snapshot of the leader replaces the log.
def keeping(before: Node, after: Node) -> Stepped
  grown = kept(after)
  if grown > before.given
    Stepped(node: after.with(given: grown), effects: [Effect.SaveCommit(grown, after.removed)])
  elsif after.removed != before.removed
    Stepped(node: after, effects: [Effect.SaveCommit(before.given, after.removed)])
  else
    Stepped(node: after, effects: [])
  end
end

def kept(node: Node) -> Int
  if node.commit_index < node.persisted
    node.commit_index
  else
    node.persisted
  end
end

def check(config: Config) -> Result[Void]
  if config.members.uniq.size != config.members.size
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

# A vote is for any name: the member it was for may have left since, and the `Config` entries that had it are gone.
def verify(saved: Ports.Saved) -> Result[Void]
  if saved.voted_for.some? and saved.voted_for.unwrap!.empty?
    error("raft: the saved vote is for no name", kind: Types.CORRUPT)
  elsif not snapshot_listed?(saved)
    error("raft: the saved snapshot holds members that no group has", kind: Types.CORRUPT)
  elsif not snapshot_fits?(saved)
    error("raft: the saved snapshot is not the base of the saved log", kind: Types.CORRUPT)
  elsif saved.commit > Log.last_index(saved.log)
    error(
      "raft: the saved commit index #{saved.commit} is past the log, which ends at #{Log.last_index(saved.log)}",
      kind: Types.CORRUPT,
    )
  elsif saved.term < Log.last_term(saved.log)
    error("raft: the saved term #{saved.term} is below the last term of the log", kind: Types.CORRUPT)
  elsif Log.to_list(saved.log).any?(->(entry) { not Rpc.entry_size(entry).ok? })
    error("raft: the saved log has an entry that cannot be encoded", kind: Types.CORRUPT)
  elsif Versions.corrupt?(saved.log)
    error("raft: the saved log has a version entry that does not hold a version", kind: Types.CORRUPT)
  elsif Members.corrupt?(saved.log)
    error("raft: the saved log has a config entry that does not hold members", kind: Types.CORRUPT)
  elsif Versions.of_snapshot(saved.snapshot) < 0
    error("raft: the saved snapshot has a version below 0", kind: Types.CORRUPT)
  else
    ok()
  end
end

def snapshot_listed?(saved: Ports.Saved) -> Bool
  saved.snapshot.map(->(snapshot) { Members.listed?(snapshot.members) }).unwrap_or(true)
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
  elsif not campaigns?(node)
    # A node that is not a voter asks for no votes: it waits for a `Config` entry that has it, or for its leader.
    idle(arm(node))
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
    Role.Leader if knows?(node, peer) -> Replication.send_to(node, peer)
    _ -> idle(node)
  end
end

# A leader goes on, and a voter or a member that a change took out and the group may need, and a member that does
# not vote and that refused a voter because its own log is ahead, campaign.
def campaigns?(node: Node) -> Bool
  node.role == Role.Leader or voting?(node) or Members.removal_pending?(node) or outpaced?(node)
end

def outpaced?(node: Node) -> Bool = node.outpaced and non_voting?(node) and not foreign?(node)

def due?(node: Node) -> Bool
  case node.role
    Role.Leader -> node.now >= node.heartbeat_at
    Role.Follower(_) -> node.now >= node.deadline
    Role.Candidate(_) -> node.now >= node.deadline
  end
end

def received(node: Node, from: String, message: Rpc.Message) -> Stepped
  return Stepped(node: counted(node, from, message), effects: []) if not heard_from?(node, from, message)

  current = Election.catch_up(node, message_term(message))
  stepped = dispatch(current, from, message)
  Stepped(node: stepped.node, effects: deposition(node, current) + stepped.effects)
end

# What a node listens to. Hearing an AppendEntries or a chunk from a name that it does not know is on purpose, a wider
# trust than a vote: a node that is behind may not know yet that its leader is a member, and the transport is what says
# who a sender is. A message that holds members that no group has is dropped whole, as one of a peer that does not
# follow the protocol. A RequestVote counts from a voter that the node knows and, for the liveness of a group
# that grew,
# from a candidate whose log is more up to date than ours, which a member of the group of the latest `Config` entry may
# be before this node has the entry (thesis 4.1: without it, the new voters could not be elected by the old ones that
# lack the entry). A leader hears only the voters that it knows, as ra's does: a claim that nobody checks must not
# depose it. A node that was removed and does not know it has a log that is not ahead, so its votes and their replies
# move no term (the disruption of 4.2.3). A vote or a reply that is of other data than the record of its sender holds
# (`Members.trusts?`) is not heard at all, its term included: the node that sent it lost its data, so it may have
# voted twice in the term, or have forgotten entries that it acked, and a leader or a candidate must count neither. It
# moves no term either, so a wiped node that campaigns for ever cannot depose the leader. A request of other data is
# heard only as a request of an unknown candidate is, when its log is ahead and this node is not the leader: the
# record here may be older than the member (a voter that lags the removal and the re-adding of a name), and the log of
# a wiped node is never ahead.
def heard_from?(node: Node, from: String, message: Rpc.Message) -> Bool
  case message
    Rpc.Message.Append(append) -> Members.sound?(append.entries)
    Rpc.Message.Install(install) -> Members.listed?(install.members)
    Rpc.Message.Request(request) ->
      (Members.trusts?(node, from, request.uid) and voter_peers(node).include?(from)) or unknown_ahead?(node, request)

    Rpc.Message.Voted(reply) -> voter_peers(node).include?(from) and Members.trusts?(node, from, reply.uid)
    Rpc.Message.Appended(reply) -> answers?(node, from) and Members.trusts?(node, from, reply.uid)
    Rpc.Message.Installed(reply) -> answers?(node, from) and Members.trusts?(node, from, reply.uid)
    _ -> knows?(node, from)
  end
end

# A leader hears a member that a change removes as long as it sends it the log, until the change commits.
def answers?(node: Node, from: String) -> Bool = knows?(node, from) or node.progress.has_key?(from)

def unknown_ahead?(node: Node, request: Rpc.RequestVote) -> Bool
  node.role != Role.Leader and Election.ahead?(node.log, request)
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

# A message dropped for its `uid` is counted, so that an operator sees a node that talks as a member that it is not.
def counted(node: Node, from: String, message: Rpc.Message) -> Node
  if strange?(node, from, message)
    node.with(refused: node.refused + 1)
  else
    node
  end
end

def strange?(node: Node, from: String, message: Rpc.Message) -> Bool
  case message
    Rpc.Message.Request(request) -> not Members.trusts?(node, from, request.uid)
    Rpc.Message.Voted(reply) -> not Members.trusts?(node, from, reply.uid)
    Rpc.Message.Appended(reply) -> not Members.trusts?(node, from, reply.uid)
    Rpc.Message.Installed(reply) -> not Members.trusts?(node, from, reply.uid)
    _ -> false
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
