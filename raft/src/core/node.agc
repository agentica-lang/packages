## The state of a node and the words of the core: the options, the roles, what a leader knows of a peer, the input
## and the effects, and the few functions that every part of the core shares. No task, no I/O.

import Types from "../types"
import Log from "log"
import Rng from "rng"
import Rpc from "rpc"
import Snapshots from "snapshots"

## The options of a node. The times are in ticks: a follower that hears nothing for a time between `election_min` and
## `election_max` (drawn again each time) starts an election, and a leader sends a heartbeat every `heartbeat`. For the
## paper's rule that the heartbeat is much shorter than the timeout, `heartbeat` must be below `election_min`.
##
## `members` lists every member of the group once, as the node knows it at the start, all voters: a log or a snapshot
## that holds a `Config` entry gives the members that the group has then (`Node.members`). A `me` that is not a voter
## there is a node that is not one yet or any more: it never starts an election. A node that is `joining` a group
## starts with no members at all, whatever `members` says (the join path lists the group, or only itself, there): a
## group of one made from its own options would elect it, and it would lead a group that is not the one it joins. It
## learns the members from the `Config` entry or the snapshot that its leader sends, which has it as a `Promotable`
## and then as a voter. A node that is not `joining` is a member from the start: one that joins and is started without
## it can be taken for a removed member, when a snapshot that lacks it commits before its own entry does (its storage
## then says `removed`, and `Raft.start` is `raft.removed`). A node must be started as `joining` on every start, for
## good (`Raft.Config.join`): the lists that it replays before its own entry hold the data that had its name, a cut of
## the log can take its entry out again, and a node that knows its `uid` is held only by a record with that `uid`
## (`own?`; one that knows none, only tests, is held by its name). `seed` starts the random numbers of the
## timeouts; only its low 32 bits count, and the name `me` is mixed in. See `recover` for what to pass.
##
## An AppendEntries carries at most `max_entries` entries and, after the first, at most `max_bytes` of their `Term` bytes.
## The shell sets `max_bytes` to what one frame can hold (see `Rpc.append_frames` and `Rpc.install_overhead`), and a
## leader refuses a command whose entry is over it, so that no entry is too large to send. With a `frame_bytes` (the
## bytes of a frame of the transport, of the `group`) a chunk of a snapshot is what the frame leaves after the other
## bytes of its message, whose members grow with the group (`Rpc.install_overhead`), and a leader refuses a change that
## leaves no room; with none (0) a chunk is `max_bytes`.
##
## When the commit index is `snapshot_every` entries or more past the snapshot (the log base), the node asks for a new
## snapshot (the `Snapshot` effect), which replaces the entries up to it.
##
## `version` is the newest version of the state machine that this node supports (0, the one before any `Version` entry,
## is supported by all). A leader raises the version of the group only to the newest that every member supports.
##
## `uid` names the data of this node, which it puts in every message that votes or answers (`Raft.start` takes it from
## the storage). The record of its own name in its members that has another `uid` is of another member (the data of this
## one was lost): the node does not campaign nor vote as it, and a node that is `joining` is held only by a record with
## its `uid` (`own?`). A record with no `uid` is not checked, so a node with none (a storage of raft 0.2.0) checks
## nothing.
struct Config
  me: String
  members: List[String]
  election_min: Int
  election_max: Int
  heartbeat: Int
  seed: Int
  max_entries: Int = 64
  max_bytes: Int = 262_144
  snapshot_every: Int = 4_096
  version: Int = 0
  group: String = ""
  frame_bytes: Int = 0
  joining: Bool = false
  uid: String = ""
end

## `Follower` holds the leader it follows, when it knows one; `Candidate` holds the members that voted for it, itself
## included.
enum Role
  Follower(Optional[String])
  Candidate(List[String])
  Leader
end

## What a leader knows of a peer: the next index to send it, the last index known to be the same in its log and in the
## leader's, and whether a message of it is out without a reply: a new entry is sent only to a peer that has none, and
## the heartbeat sends again whatever the reply. A peer whose next index is at or below the base of the log gets the
## snapshot, and `offset` is how many bytes of it the peer holds. `version` is the newest version of the machine that
## the peer said it supports in this term, once it has.
struct Progress
  next_index: Int
  match_index: Int
  inflight: Bool = false
  acked_round: Int = 0
  offset: Int = 0
  version: Optional[Int] = none
  leaves_at: Int = 0
  farewell: Int = 0
  record: Optional[Types.Member] = none
end

## The success reply of a follower that waits for its disk: the leader, the index that the reply vouches for and the
## round of the message it answers.
struct Ack
  leader: String
  match_index: Int
  round: Int
end

## A read that waits for a majority to confirm the leader: it may go ahead at `index` once the round of heartbeats of
## that number, or a later one, is acked by a majority.
struct Read
  id: Int
  index: Int
  round: Int
end

## `members` are the members of the group, as the last `Config` entry of the log says (thesis 4.1: it takes
## effect when it is appended, not when it commits, and a log that is cut goes back to the one before it), else the
## snapshot, else the options. `deadline` is the tick at which a follower or a candidate starts an election and
## `heartbeat_at` the tick of the next heartbeat of a leader. `commit_index` is the last entry known to be committed
## and `persisted` the last index such that the disk has the log up to it. A leader has a `progress` for each peer, and
## a follower may have an `ack` to send; both go when the term changes. `round` is the last round of heartbeats that a
## leader started for its reads, `queued` are the reads that wait for an entry of its term to be committed and `reads`
## those that wait for a majority; they are failed, and the round starts over, when it steps down. `snapshot` is the
## latest snapshot (the log starts after it, so it is there whenever the log has a base) and `incoming` the chunks of one
## that a leader is sending; the term changing drops them. `logged_version` is the version of the last `Version` entry
## of the log, or of the snapshot when it has none, that a leader keeps to raise it and never lower it: it is only
## kept up to date while the node leads. `outpaced` is set when a node that does not vote refused the request of a voter
## because its own log is ahead of the voter's, and it is cleared by the election that it starts, by the next leader
## that the node hears and when it steps down: it is the leave to ask for votes without being a voter, once for each
## request that a voter makes (`Election.vote`). `removed` says that a committed change took this node out of the group
## (it was listed and no longer is), until a committed change lists it again: the storage keeps it, since a snapshot
## cuts the entries that say it. `resume` is, after a `recover` whose commit index is past the log base, the index that
## the state machine is at (the base): the first step applies the entries after it up to the commit index, then it is
## none. `refused` counts the messages dropped because their `uid` is not the one of the record of their sender.
## `given` is the last commit index that a `SaveCommit` carried, or the commit index at the start: the next one is never
## below it.
struct Node
  config: Config
  members: List[Types.Member]
  term: Int
  voted_for: Optional[String]
  role: Role
  log: Log.Log
  commit_index: Int
  persisted: Int
  progress: Map[String, Progress]
  ack: Optional[Ack]
  round: Int
  queued: List[Int]
  reads: List[Read]
  snapshot: Optional[Types.Snapshot]
  incoming: Optional[Snapshots.Incoming]
  logged_version: Int
  outpaced: Bool
  removed: Bool
  resume: Optional[Int]
  refused: Int
  given: Int
  now: Int
  deadline: Int
  heartbeat_at: Int
  rng: Int
end

## `SaveVote` is the term and the vote to write to disk. The shell writes it before it carries out the effects that
## follow it, so a message never leaves before the term and vote it depends on are safe. `SaveCommit(index, removed)` is
## the commit index to keep, never past what the disk has reported (`Persisted`) nor below the last one given, and
## whether a committed change took the node out of the group, given when the index goes past the last one given or the
## flag changes: the shell hands it to the storage, which writes it when it is cheap to. `Persist` is the
## entries to write to the disk after cutting the log after an index, when there is one: the shell does not wait for it
## to carry out the effects that follow, and tells the core with `Persisted` when it is done. `Send` is a message to
## send to a member, at most once. `Apply(entries)` are the entries that are now committed and that the state machine
## applies in order, none empty and the indexes consecutive: the shell does it after the sends, so a slow state machine
## never delays a reply. `Snapshot(index, term)` asks the shell for the state of the machine, which has applied up to
## `index` (the entry's term is `term`), and it answers with `Snapshotted`; `SaveSnapshot(snapshot, tail)` is that
## snapshot, or one that came from the leader, to hand to the storage, which drops the entries up to it (and the ones
## after it when the `tail` says so) and reports in the order of the writes with `Persisted(index, term)` of the
## snapshot; `Restore(snapshot)` says that the state machine is replaced by the snapshot from the leader, so that it has
## applied up to `snapshot.index`. `Accepted(index, term)` is where a command went in the log of the leader that took
## it, `NotLeader(leader)` that the node is not the leader, and who it follows, if it knows, and `Rejected(kind, text)` that
## the leader did not take the command or the change, with the error kind: `raft.too_large` for an entry over
## `max_bytes`. `Settled(index)` says that an edit asks for what the leader's list has already, in the `Config` entry at
## `index` (0 when the list is the snapshot's or the options'): the shell answers it as a read, once a majority has
## confirmed that the leader still leads and that entry is applied.
## `ReadReady(id, index)` says that a read may be answered with the state of the machine once it has applied up to
## `index` (a majority has confirmed that the leader still led after the read came), and `ReadFailed(id, leader)` that
## it cannot be: the node does not lead (`leader` is who it follows, if it knows). `Deposed` says that the node stopped
## leading in this step: everything that it held for its callers, the reads that it had not answered and the commands
## whose entries were not applied, is lost to it. A read has no effect to undo, so the caller may ask again. `Deposed`
## comes right after `SaveVote`, before the entries of the node that replaces it are applied, so that a command that it
## took is never answered with the reply of another. The order of the effects of a step is `SaveVote`, `Deposed`,
## `Persist` or `SaveSnapshot`, `Send`, `Apply` or `Restore`, then the reads, then `SaveCommit`, and `Snapshot` after
## all, as it needs what `Apply` did. The first step after a `recover` that has a commit index past the base of the log
## puts the `Apply` of the entries between them (the replay) after the `Send` and before its own `Apply`, and has none
## when it has a `Restore`. The one exception is a leader that its own removal took out of the voters: it leads until
## the `Config` entry is committed and says `Deposed` after the `Apply` of that commit, so that the commands it applies
## are answered and the others (and the reads) are not.
##
## A follower that is asked to delete a committed entry refuses with a failure reply and keeps its log, with no effect
## of its own: the sender is wrong, which Raft cannot make happen, and only its replies show it.
enum Effect
  SaveVote(Int, Optional[String])
  SaveCommit(Int, Bool)
  Persist(Optional[Int], List[Types.Entry])
  Send(String, Rpc.Message)
  Apply(List[Types.Entry])
  Snapshot(Int, Int)
  SaveSnapshot(Types.Snapshot, Types.Tail)
  Restore(Types.Snapshot)
  Accepted(Int, Int)
  NotLeader(Optional[String])
  Rejected(String, String)
  Settled(Int)
  ReadReady(Int, Int)
  ReadFailed(Int, Optional[String])
  Deposed
end

## The node after an input, and what the shell must do, in order.
struct Stepped
  node: Node
  effects: List[Effect]
end

## The names that the members are before any `Config` entry or snapshot: the options, none for a node that is joining.
def starting(config: Config) -> List[String]
  if config.joining
    []
  else
    config.members
  end
end

## The node after an input that changes nothing.
def idle(node: Node) -> Stepped = Stepped(node: node, effects: [])

## The clock reaches `now`; it never goes back.
def advance(node: Node, now: Int) -> Node
  if now > node.now
    node.with(now: now)
  else
    node
  end
end

## A new election timeout from now, drawn from the seed of the node.
def arm(node: Node) -> Node
  draw = Rng.between(node.rng, node.config.election_min, node.config.election_max)
  node.with(deadline: node.now + draw.value, rng: draw.state)
end

## The members but the node itself, whatever their `membership`: the ones that a leader sends the log to and that
## apply it, so the ones that the version of the group waits for.
def peers(node: Node) -> List[String] = Types.names(node.members).select(->(name) { name != node.config.me })

## The peers that vote: the ones whose votes are counted, and that are counted in a commit and a read.
def voter_peers(node: Node) -> List[String]
  Types.names(node.members.select(&Types.voter?)).select(->(name) { name != node.config.me })
end

## Whether `member` is the node of `config`: its record, and not only a record of its name. A node that is `joining` and
## knows its `uid` is held only by a record with that `uid`: the lists of the group before its own `Add` hold the data
## that had the name before, whose record has another `uid` or none (a member of the options has none), and the
## entries of that history reach it when its leader sends it the log. A joiner that knows no `uid` is held by the name,
## but its messages carry none, so a node whose record of it has a `uid` refuses them (`Members.trusts?`): only tests
## make one. A node that is not joining is held by a record with its `uid` or with none. A record with no `uid` never
## holds a joiner that has one, so whoever adds a node must write the `uid` of the node into its record. This is the one
## rule for every question about the record of the node.
def own?(config: Config, member: Types.Member) -> Bool
  return false if member.name != config.me
  return member.uid == config.uid if config.joining and not config.uid.empty?

  config.joining or Types.same_data?(member, config.uid)
end

## Whether the node is a voter of its members, by a record that is its own: it starts no election if not.
def voting?(node: Node) -> Bool = node.members.any?(->(member) { own?(node.config, member) and Types.voter?(member) })

## Whether the record of the node's own name is not its own: it is not that member, so it neither campaigns nor votes.
def foreign?(node: Node) -> Bool
  node.members.any?(->(member) { member.name == node.config.me and not own?(node.config, member) })
end

## Whether the node is a member that does not vote (a `NonVoter` or a `Promotable`), by a record that is its own: it
## grants no vote. A node that is in no list yet may be a voter by an entry that it has not got, and the group may need
## its vote to elect a leader that has that entry, so it votes.
def non_voting?(node: Node) -> Bool
  node.members.any?(->(member) { own?(node.config, member) and not Types.voter?(member) })
end

## How many voters make a majority: the one rule for elections, commits and reads.
def quorum(node: Node) -> Int = Types.voter_count(node.members) / 2 + 1

## The ballots that the node casts for itself: its own name when it is a voter, none for a leader that a change took
## out of the voters and that leads until the change commits (thesis 4.2.2) or a node that campaigns for it.
def own_ballots(node: Node) -> List[String]
  if voting?(node)
    [node.config.me]
  else
    []
  end
end

## What the node adds to a majority of its own.
def own_votes(node: Node) -> Int = own_ballots(node).size

## A follower that keeps nothing of what it held as a leader or a candidate, in the term it is in.
def relinquished(node: Node) -> Node
  arm(
    node.with(
      role: Role.Follower(none),
      progress: {},
      ack: none,
      incoming: none,
      round: 0,
      queued: [],
      reads: [],
      outpaced: false,
    ),
  )
end

def progress_of(node: Node, peer: String) -> Progress
  node.progress.get(peer, Progress(next_index: 1, match_index: 0))
end
