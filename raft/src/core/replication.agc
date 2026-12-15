## The replication of the log (5.3) and the commit rule (5.4.2): what a leader sends and counts, and what a follower
## accepts. The disk is the shell's and it is slow: `Persist` tells the shell to write entries, and the shell tells the
## core with `Persisted(index, term)` when they are durable, in the order it wrote them. A follower sends its reply to
## an AppendEntries only once the entries it vouches for are durable; a leader sends at once (its disk and the network
## work in parallel, thesis 10.2.1) but counts itself in a majority only up to what is durable.

import Types from "../types"
import Log from "log"
import Members from "members"
import Reads from "reads"
import Rpc from "rpc"
import Snapshots from "snapshots"
import Versions from "versions"
import {
  Ack, Effect, Node, Role, Stepped, arm, idle, peers, progress_of, quorum, relinquished, voter_peers, voting?,
} from "node"

## The leader's own entry goes in its log, to its disk and to every peer that has nothing in flight, without waiting for
## the disk.
def own_entry(node: Node, entry: Types.Entry) -> Stepped
  leader = node.with(log: Log.append(node.log, [entry]), heartbeat_at: node.now + node.config.heartbeat)

  sent = broadcast(leader, false)
  Stepped(node: sent.node, effects: [Effect.Persist(none, [entry])] + sent.effects)
end

## A leader that has heard a newer version from every member than its log holds appends the `Version` entry for it.
def raising(node: Node) -> Stepped
  case Versions.raised(node)
    some(version) ->
      entry = next_entry(node, Types.EntryKind.Version, Versions.data(version))
      own_entry(node.with(logged_version: version), entry)

    none -> idle(node)
  end
end

def next_entry(node: Node, kind: Types.EntryKind, data: Bytes) -> Types.Entry
  Types.Entry(index: Log.last_index(node.log) + 1, term: node.term, kind: kind, data: data)
end

## The heartbeat is the retry: it goes to every peer, whether it answered the last message or not.
def heartbeat(node: Node) -> Stepped
  beat = Members.farewelled(node.with(heartbeat_at: node.now + node.config.heartbeat))
  broadcast(beat, true)
end

## What the leader sends a peer: the entries from its next index, after the one before it, and the commit index; when
## the peer needs entries that a snapshot replaced, a chunk of the snapshot. The peer has a message in flight until it
## replies.
def send_to(node: Node, peer: String) -> Stepped
  before = progress_of(node, peer)
  case node.snapshot
    some(snapshot) if before.next_index <= Log.base_index(node.log) -> snapshot_to(node, peer, snapshot)
    _ -> send_entries(node, peer)
  end
end

def propose(node: Node, data: Bytes) -> Stepped
  case node.role
    Role.Leader ->
      entry = next_entry(node, Types.EntryKind.Command, data)
      case Rpc.entry_size(entry)
        ok(size) if size <= node.config.max_bytes ->
          own = own_entry(node, entry)
          Stepped(node: own.node, effects: [Effect.Accepted(entry.index, node.term)] + own.effects)

        _ ->
          Stepped(
            node: node,
            effects: [Effect.Rejected(Types.TOO_LARGE, "raft: the command is too large for a frame")],
          )
      end

    Role.Follower(leader) -> Stepped(node: node, effects: [Effect.NotLeader(leader)])
    Role.Candidate(_) -> Stepped(node: node, effects: [Effect.NotLeader(none)])
  end
end

## A change of the members that a caller asks for (see `Core.Input`): the leader appends the `Config` entry, which is
## in force for it from then on, and sends it to the members of the new list.
def change(node: Node, members: List[Types.Member]) -> Stepped
  case node.role
    Role.Leader -> changed(node, members)
    Role.Follower(leader) -> Stepped(node: node, effects: [Effect.NotLeader(leader)])
    Role.Candidate(_) -> Stepped(node: node, effects: [Effect.NotLeader(none)])
  end
end

## An edit of the members that a caller asks for (see `Core.Input`): the leader plans the change from its own list.
def edit(node: Node, edit: Types.Edit) -> Stepped
  case node.role
    Role.Leader ->
      case Members.plan(node, edit)
        ok(Members.Planned.Change(members)) -> changed(node, members)
        ok(Members.Planned.Settled(index)) -> Stepped(node: node, effects: [Effect.Settled(index)])
        error(e) -> Stepped(node: node, effects: [Effect.Rejected(e.kind, e.message)])
      end

    Role.Follower(leader) -> Stepped(node: node, effects: [Effect.NotLeader(leader)])
    Role.Candidate(_) -> Stepped(node: node, effects: [Effect.NotLeader(none)])
  end
end

## AppendEntries receiver (Figure 2). A message of an older term is refused, and the reply carries ours so that the
## sender steps down.
def heard(node: Node, leader: String, append: Rpc.AppendEntries) -> Stepped
  if append.term < node.term
    reply = Rpc.AppendReply(
      term: node.term,
      success: false,
      match_index: 0,
      version: node.config.version,
      uid: node.config.uid,
    )

    Stepped(node: node, effects: [Effect.Send(leader, Rpc.Message.Appended(reply))])
  else
    case node.role
      # Two leaders in one term cannot be: the votes of a term go to one candidate.
      Role.Leader -> idle(node)
      _ -> replicate(arm(node.with(role: Role.Follower(some(leader)), outpaced: false)), leader, append)
    end
  end
end

## The disk has the log up to `index` (or the snapshot at it), unless the entry there was replaced since it was
## written. A follower sends the
## reply that waited for it; a leader may have a majority now.
def written(node: Node, index: Int, term: Int) -> Stepped
  # An entry that a snapshot replaced was committed, so the report of its write needs no check of its term.
  if index <= node.persisted or (index > Log.base_index(node.log) and Log.term_at(node.log, index) != some(term))
    idle(node)
  else
    durable = node.with(persisted: index)
    case durable.ack
      some(ack) if ack.match_index <= index ->
        Stepped(node: durable.with(ack: none), effects: [success(durable, ack.leader, ack.match_index, ack.round)])
      _ -> committing(durable)
    end
  end
end

## The reply of a follower to our AppendEntries, in our term (a later term has made us a follower, and an older one is
## late).
def acked(node: Node, from: String, reply: Rpc.AppendReply) -> Stepped
  if node.role != Role.Leader or reply.term != node.term
    idle(node)
  else
    noted_then(node, from, reply.round, reply.version, ->(held: Node) { appended(held, from, reply) })
  end
end

## InstallSnapshot receiver (Figure 13). A message of an older term is refused, and the reply carries ours so that the
## sender steps down.
def installing(node: Node, leader: String, install: Rpc.InstallSnapshot) -> Stepped
  if install.term < node.term
    reply = Rpc.SnapshotReply(
      term: node.term,
      last_index: install.last_index,
      received: 0,
      round: install.round,
      version: node.config.version,
      uid: node.config.uid,
    )

    Stepped(node: node, effects: [Effect.Send(leader, Rpc.Message.Installed(reply))])
  else
    case node.role
      Role.Leader -> idle(node)
      _ -> receive_chunk(arm(node.with(role: Role.Follower(some(leader)), outpaced: false)), leader, install)
    end
  end
end

## The reply of a follower to a chunk, in our term: the leader sends the next chunk from where the follower is.
def chunk_acked(node: Node, from: String, reply: Rpc.SnapshotReply) -> Stepped
  if node.role != Role.Leader or reply.term != node.term
    idle(node)
  else
    noted_then(node, from, reply.round, reply.version, ->(held: Node) { chunk_answered(held, from, reply) })
  end
end

## The members that have the log up to their target and are not made voters, and why: the machine of one is older than
## the group's version, or the change that makes it a voter does not fit.
def blocked(node: Node) -> List[Types.Blocked]
  old = Members.outdated(node).map(->(name) { Types.Blocked(name: name, why: Types.Blocker.OlderMachine) })
  big = Members.ready(node).select(->(name) { too_large?(node, Members.promoted(node, name)) })
  old + big.map(->(name) { Types.Blocked(name: name, why: Types.Blocker.TooLarge) })
end

### What the reads of a leader do after a step, put in the order of the contract: the heartbeats of a round that they
## start, the effects of the step (which end with `Apply`), and then `ReadReady`.
def serve(stepped: Stepped) -> Stepped
  served = Reads.serving(stepped)
  if served.start_round
    sent = broadcast(served.node, true)
    Stepped(node: sent.node, effects: sent.effects + served.effects + served.ready)
  else
    Stepped(node: served.node, effects: served.effects + served.ready)
  end
end

private

# What a reply in our term does: it is noted, the version that it says may be raised, and then the reply is
# answered; the
# `Version` entry goes out ahead of the answer, so it is never after an `Apply`.
def noted_then(node: Node, peer: String, round: Int, version: Int, answer: Fn[Node, Stepped]) -> Stepped
  raised = raising(noting(node, peer, round, version))
  answered = answer.call(raised.node)
  Stepped(node: answered.node, effects: raised.effects + answered.effects)
end

# Any reply in our term, a refusal too, shows that the peer took us for the leader when it got the round, and says
# the version that it supports.
def noting(node: Node, peer: String, round: Int, version: Int) -> Node
  known = progress_of(node, peer)
  noted = known.with(acked_round: max(known.acked_round, round), version: Versions.noted(known.version, version))
  node.with(progress: node.progress.put(peer, noted))
end

def appended(node: Node, from: String, reply: Rpc.AppendReply) -> Stepped
  if reply.success
    matched(node, from, reply.match_index)
  else
    serve(backed_off(node, from, reply.match_index))
  end
end

def chunk_answered(node: Node, from: String, reply: Rpc.SnapshotReply) -> Stepped
  known = progress_of(node, from)
  case node.snapshot
    some(snapshot) if snapshot.index == reply.last_index and known.next_index <= Log.base_index(node.log) ->
      # A reply that does not move the offset is one more for a chunk that was answered (a duplicate, or the answer
      # to a heartbeat's repeat): sending then would start a second chain of chunks, so the heartbeat stays
      # the retry.
      offset = min(reply.received, snapshot.bytes.size)
      if offset == known.offset
        serve(idle(node))
      else
        held = node.progress.put(from, known.with(offset: offset))
        serve(send_chunk(node.with(progress: held), from, snapshot))
      end

    _ -> serve(idle(node))
  end
end

def changed(node: Node, members: List[Types.Member]) -> Stepped
  case appending(node, Members.filled(node, members))
    ok(done) ->
      Stepped(node: done.node, effects: [Effect.Accepted(Log.last_index(node.log) + 1, node.term)] + done.effects)

    error(e) -> Stepped(node: node, effects: [Effect.Rejected(e.kind, e.message)])
  end
end

# The `Config` entry of a change that the rules allow, in force for the leader from now on and on its way to the
# members.
def appending(node: Node, members: List[Types.Member]) -> Result[Stepped]
  try Members.permitted(node, members)
  case Members.data(members)
    ok(data) -> sized(node, members, next_entry(node, Types.EntryKind.Config, data))
    error(_) -> error("raft: the members do not encode", kind: Types.TOO_LARGE)
  end
end

def too_large?(node: Node, members: List[Types.Member]) -> Bool
  case Members.data(members)
    ok(data) -> not Members.room?(node, members) or not fits?(node, next_entry(node, Types.EntryKind.Config, data))
    error(_) -> true
  end
end

def fits?(node: Node, entry: Types.Entry) -> Bool
  case Rpc.entry_size(entry)
    ok(size) -> size <= node.config.max_bytes
    error(_) -> false
  end
end

def sized(node: Node, members: List[Types.Member], entry: Types.Entry) -> Result[Stepped]
  if fits?(node, entry)
    own = own_entry(Members.resized(node, members), entry)
    # A member that left no longer holds the version back (ra does the same after a change).
    raised = raising(own.node)
    ok(Stepped(node: raised.node, effects: own.effects + raised.effects))
  else
    error("raft: the change of members is over #{node.config.max_bytes} bytes", kind: Types.TOO_LARGE)
  end
end

# A member that has caught up is made a voter, as one more change (thesis 4.2.1). One that cannot be now, because a
# change is not committed yet, waits for the next commit, which tries again. One whose change is over the limits is
# never made one, and `blocked` says so.
def promoting(node: Node) -> Stepped
  for name in Members.ready(node)
    case appending(node, Members.promoted(node, name))
      ok(done) -> return done
      error(_) -> next
    end
  end

  idle(node)
end

def snapshot_to(node: Node, peer: String, snapshot: Types.Snapshot) -> Stepped
  if snapshot.index <= Members.reach(node, progress_of(node, peer))
    send_chunk(node, peer, snapshot)
  else
    idle(node)
  end
end

def send_entries(node: Node, peer: String) -> Stepped
  before = progress_of(node, peer)
  prev = before.next_index - 1
  append = Rpc.AppendEntries(
    term: node.term,
    leader: node.config.me,
    prev_index: prev,
    prev_term: Log.term_at(node.log, prev).unwrap_or(0),
    entries: batch(node, before.next_index, Members.reach(node, before)),
    leader_commit: node.commit_index,
    round: node.round,
  )

  Stepped(
    node: node.with(progress: node.progress.put(peer, before.with(inflight: true))),
    effects: [Effect.Send(peer, Rpc.Message.Append(append))],
  )
end

def send_chunk(node: Node, peer: String, snapshot: Types.Snapshot) -> Stepped
  before = progress_of(node, peer)
  chunk = Snapshots.chunk(snapshot, before.offset, chunk_room(node, snapshot))
  install = Rpc.InstallSnapshot(
    term: node.term,
    leader: node.config.me,
    last_index: snapshot.index,
    last_term: snapshot.term,
    members: snapshot.members,
    offset: chunk.offset,
    data: chunk.data,
    done: chunk.done,
    round: node.round,
    machine_version: snapshot.machine_version,
  )

  Stepped(
    node: node.with(progress: node.progress.put(peer, before.with(inflight: true))),
    effects: [Effect.Send(peer, Rpc.Message.Install(install))],
  )
end

# What a chunk may hold: the frame less the rest of the message, whose members are those of the snapshot and grow.
def chunk_room(node: Node, snapshot: Types.Snapshot) -> Int
  config = node.config
  if config.frame_bytes == 0
    config.max_bytes
  else
    case Rpc.install_overhead(config.group, config.me, snapshot.members)
      ok(overhead) -> max(config.frame_bytes - overhead, 1)
      error(_) -> config.max_bytes
    end
  end
end

# A chunk of a snapshot that the leader sends: one that the follower has in its log already is confirmed, the others
# are put together, and the whole snapshot replaces what it covers.
def receive_chunk(node: Node, leader: String, install: Rpc.InstallSnapshot) -> Stepped
  if install.last_index <= node.commit_index
    # What is being put together is of a newer snapshot than this late chunk, and stays.
    held = node.with(ack: waiting(node, leader, install.last_index, node.persisted, install.round))
    Stepped(node: held, effects: replies(held, leader, install.last_index, install.round))
  else
    taken = Snapshots.take(node.incoming, node.term, install)
    case taken.snapshot
      some(snapshot) -> replace(node.with(incoming: none), leader, snapshot, install.round)
      none ->
        reply = Rpc.SnapshotReply(
          term: node.term,
          last_index: install.last_index,
          received: taken.received,
          round: install.round,
          version: node.config.version,
          uid: node.config.uid,
        )

        Stepped(
          node: node.with(incoming: taken.incoming),
          effects: [Effect.Send(leader, Rpc.Message.Installed(reply))],
        )
    end
  end
end

# The snapshot is newer than what the follower has committed. The entries after it stay when the log has the entry that
# it ends with (section 7 of the paper), else the whole log goes. The reply waits for the disk, which has the
# snapshot when it reports `Persisted` at its index.
def replace(node: Node, leader: String, snapshot: Types.Snapshot, round: Int) -> Stepped
  keeps = Log.term_at(node.log, snapshot.index) == some(snapshot.term)
  log = replaced_log(node.log, snapshot, keeps)
  durable = replaced_persisted(node, keeps)
  tail = tail_of(keeps)
  follower = Members.refreshed(
    node.with(
      log: log,
      snapshot: some(snapshot),
      commit_index: snapshot.index,
      persisted: durable,
      ack: waiting(node, leader, snapshot.index, durable, round),
    ),
  )

  Stepped(
    node: follower,
    effects: (
      [Effect.SaveSnapshot(snapshot, tail)] +
      replies(follower, leader, snapshot.index, round) +
      [Effect.Restore(snapshot)]
    ),
  )
end

# The members, and the ones that an uncommitted change removes: they get the log until it commits, so that they
# learn it.
def recipients(node: Node) -> List[String]
  kept = peers(node)
  if node.progress.size == kept.size
    kept
  else
    kept + Members.left(node).sort
  end
end

def broadcast(node: Node, all: Bool) -> Stepped
  current = node
  effects: List[Effect] = []
  for peer in recipients(node)
    if all or not progress_of(current, peer).inflight
      sent = send_to(current, peer)
      current = sent.node
      effects = effects + sent.effects
    end
  end

  Stepped(node: current, effects: effects)
end

# The entries from `start` that fit the options: the first always goes, so that an entry over `max_bytes` is not stuck.
# Encoding an entry of the log cannot fail unless the log is corrupt: `propose` refuses a command that would, and
# `recover` a saved log that holds one. If it happens, the entry counts as over the limit and goes alone, and
# `Rpc.append_frames` fails the send.
def batch(node: Node, start: Int, upto: Int) -> List[Types.Entry]
  taken: List[Types.Entry] = []
  used = 0
  for entry in Log.from(node.log, start).take(max(0, min(node.config.max_entries, upto - start + 1)))
    used = used + Rpc.entry_size(entry).unwrap_or(node.config.max_bytes + 1)
    break if used > node.config.max_bytes and not taken.empty?

    taken = taken.push(entry)
  end

  taken
end

def replicate(node: Node, leader: String, append: Rpc.AppendEntries) -> Stepped
  case Log.accept(node.log, append.prev_index, append.prev_term, append.entries)
    some(merge) if cuts_above_commit?(node, merge) -> accepted(node, leader, append, merge)
    # A leader that asks us to delete a committed entry is wrong: it is refused like a log that does not match, and
    # the log is kept. Raft cannot make it happen.
    _ ->
      # Where the leader should look next: nothing of ours past its prev_index can match, nor past our last entry.
      # It goes
      # back one entry for each reply when our log is longer and differs; the term of the entry at its prev_index
      # in the
      # reply (etcd's conflict term) would let it skip that term at once. Later, if a log is ever long and divergent.
      hint = max(0, min(Log.last_index(node.log), append.prev_index - 1))
      reply = Rpc.AppendReply(
        term: node.term,
        success: false,
        match_index: hint,
        round: append.round,
        version: node.config.version,
        uid: node.config.uid,
      )

      Stepped(node: node, effects: [Effect.Send(leader, Rpc.Message.Appended(reply))])
  end
end

def cuts_above_commit?(node: Node, merge: Log.Merge) -> Bool
  merge.truncated_after.unwrap_or(node.commit_index) >= node.commit_index
end

# The log takes the entries, the commit index follows the leader's (up to the last entry of this message, which is the
# last that we know is the leader's), and the entries go to the disk. The reply waits for the disk when it vouches for
# entries that are not on it yet.
def accepted(node: Node, leader: String, append: Rpc.AppendEntries, merge: Log.Merge) -> Stepped
  match = append.prev_index + append.entries.size
  committed = max(node.commit_index, min(append.leader_commit, match))
  durable = min(node.persisted, merge.truncated_after.unwrap_or(node.persisted))
  follower = refreshed(
    node.with(
      log: merge.log,
      commit_index: committed,
      persisted: durable,
      ack: waiting(node, leader, match, durable, append.round),
    ),
    merge,
  )

  Stepped(
    node: follower,
    effects: (
      writes(merge) +
      replies(follower, leader, match, append.round) +
      applies(follower.log, node.commit_index, committed)
    ),
  )
end

# The members follow the log when it is cut, or when a `Config` entry comes: the last one in it, held from the moment
# it is appended.
def refreshed(node: Node, merge: Log.Merge) -> Node
  if merge.truncated_after.some? or merge.added.any?(->(entry) { entry.kind == Types.EntryKind.Config })
    Members.refreshed(node)
  else
    node
  end
end

def applies(log: Log.Log, before: Int, after: Int) -> List[Effect]
  if after > before
    [Effect.Apply(Log.from(log, before + 1).take(after - before))]
  else
    []
  end
end

def writes(merge: Log.Merge) -> List[Effect]
  if merge.added.empty?
    []
  else
    [Effect.Persist(merge.truncated_after, merge.added)]
  end
end

def replies(node: Node, leader: String, match: Int, round: Int) -> List[Effect]
  if match <= node.persisted
    [success(node, leader, match, round)]
  else
    []
  end
end

# The reply that waits for the disk: the one for the highest index, with the latest round of the messages it covers.
def waiting(node: Node, leader: String, match: Int, durable: Int, round: Int) -> Optional[Ack]
  older = node.ack.map(->(ack) { ack.round }).unwrap_or(0)
  if match <= durable
    node.ack
  elsif node.ack.some? and node.ack.unwrap!.match_index >= match
    some(node.ack.unwrap!.with(round: max(older, round)))
  else
    some(Ack(leader: leader, match_index: match, round: max(older, round)))
  end
end

def success(node: Node, leader: String, match: Int, round: Int) -> Effect
  reply = Rpc.AppendReply(
    term: node.term,
    success: true,
    match_index: match,
    round: round,
    version: node.config.version,
    uid: node.config.uid,
  )

  Effect.Send(leader, Rpc.Message.Appended(reply))
end

def matched(node: Node, peer: String, index: Int) -> Stepped
  before = progress_of(node, peer)
  match = max(before.match_index, min(index, Log.last_index(node.log)))
  progress = before.with(next_index: max(before.next_index, match + 1), match_index: match, inflight: false, offset: 0)
  leader = node.with(progress: node.progress.put(peer, progress))
  counted = committing(leader)
  return counted if counted.node.role != Role.Leader

  # A peer that moved and is still behind gets the next entries at once; a repeated reply is not an answer to resend.
  behind = match > before.match_index and match < Log.last_index(leader.log)
  # A round of heartbeats that the commit started has sent the entries to the peer already.
  more = behind and not progress_of(counted.node, peer).inflight
  if more
    sent = send_to(counted.node, peer)
    Stepped(node: sent.node, effects: sent.effects + counted.effects)
  else
    counted
  end
end

# The follower's log does not match at our `prev_index`: go back to where it says to look, and one at least, but never
# to or below what we know matches.
def backed_off(node: Node, peer: String, hint: Int) -> Stepped
  before = progress_of(node, peer)
  start = max(before.match_index + 1, min(before.next_index - 1, hint + 1))
  if start < before.next_index
    send_to(node.with(progress: node.progress.put(peer, before.with(next_index: start, offset: 0))), peer)
  else
    idle(node.with(progress: node.progress.put(peer, before.with(inflight: false))))
  end
end

# Figure 2, leaders: commit the highest index that a majority holds, if it is an entry of this term (5.4.2). The leader
# counts itself up to what is on its disk, when it is a voter. A leader that its own removal took out of the voters
# steps down when the entry commits (thesis 4.2.2), after the commands that this commit applies are answered, and so
# does one that was elected as a non-voter, when an entry of its term is committed.
def committing(node: Node) -> Stepped
  return idle(node) if node.role != Role.Leader

  # A leader with nothing of its own to count is no voter: it retires when the change that took it out is committed.
  own = own_matches(node)
  held = voter_peers(node).map(->(peer) { progress_of(node, peer).match_index }) + own
  moved = advanced(node, held)
  if own.empty? and not Members.pending?(moved.node) and committed_own?(moved.node)
    serve(Stepped(node: relinquished(moved.node), effects: moved.effects + [Effect.Deposed]))
  elsif held.size == node.members.size
    # Every member is a voter: none to promote.
    serve(moved)
  else
    promoted = promoting(moved.node)
    serve(Stepped(node: promoted.node, effects: promoted.effects + moved.effects))
  end
end

def advanced(node: Node, held: List[Int]) -> Stepped
  agreed = held.sort[held.size - quorum(node)]
  if agreed > node.commit_index and Log.term_at(node.log, agreed) == some(node.term)
    Stepped(
      node: Members.settled(node, node.with(commit_index: agreed)),
      effects: applies(node.log, node.commit_index, agreed),
    )
  else
    idle(node)
  end
end

# An entry of the term of the leader is committed: the node that was elected without a vote of its own has done what it
# was elected for.
def committed_own?(node: Node) -> Bool = Log.term_at(node.log, node.commit_index) == some(node.term)

# What the leader holds of its own log in a commit: its disk when it is a voter, nothing when its removal took it out.
def own_matches(node: Node) -> List[Int]
  if voting?(node)
    [node.persisted]
  else
    []
  end
end

def max(a: Int, b: Int) -> Int
  if a > b
    a
  else
    b
  end
end

def min(a: Int, b: Int) -> Int
  if a < b
    a
  else
    b
  end
end

def replaced_log(log: Log.Log, snapshot: Types.Snapshot, keeps: Bool) -> Log.Log
  if keeps
    Log.compact(log, snapshot.index, snapshot.term)
  else
    Log.based(snapshot.index, snapshot.term)
  end
end

# The entries that the disk has stay when they do, and else only the old snapshot is there.
def replaced_persisted(node: Node, keeps: Bool) -> Int
  if keeps
    node.persisted
  else
    min(node.persisted, Log.base_index(node.log))
  end
end

def tail_of(keeps: Bool) -> Types.Tail
  if keeps
    Types.Tail.Keep
  else
    Types.Tail.Drop
  end
end
