## The members of a group and how they change, one server at a time (thesis 4.1 of Ongaro), as ra does it. A `Config`
## entry holds the whole list of members, each a `Types.Member`, and takes effect on a node as soon as it is in its log,
## not when it commits: the rule of a node is the last `Config` entry of its log, else the snapshot, else its options,
## so a log that is cut goes back to the list before it. Two lists that differ by one member have majorities that
## overlap, which is why only one change may be in progress, and a leader starts none before an entry of its own term is
## committed (the bug that Ongaro found in 2015: a leader that has not committed in its term may not know what the last
## change did). Pure.

import Types from "../types"
import Log from "log"
import Rpc from "rpc"
import {Node, Progress, Role, peers, progress_of, starting} from "node"

## What a `Config` entry holds.
struct Change
  members: List[Types.Member]
end

## The data of a `Config` entry, an error when the list does not encode (over 64 MiB).
def data(members: List[Types.Member]) -> Result[Bytes] = Term.encode(Change(members: members))

## The members that a `Config` entry holds. A `raft.corrupt` error when it is not a list that decodes, with no voter or
## a name twice.
def read(entry: Types.Entry) -> Result[List[Types.Member]]
  case Term.decode(entry.data, Change)
    ok(change) if valid?(change.members) -> ok(change.members)
    _ -> error("raft: the config entry at #{entry.index} does not hold members", kind: Types.CORRUPT)
  end
end

## The members after the entries of the log up to `index`: the last `Config` entry there, else those of the `snapshot`
## (if it has some), else the `initial` names, all voters. An entry that does not decode counts for nothing here: the
## messages and the saved logs that hold one are refused before (`sound?`).
def at(log: Log.Log, index: Int, snapshot: Optional[Types.Snapshot], initial: List[String]) -> List[Types.Member]
  held = snapshot.map(->(taken) { taken.members }).unwrap_or([])
  base = case held.empty?
    true -> Types.voters(initial)
    _ -> held
  end

  entries = Log.of_kind(log, Types.EntryKind.Config).select(->(entry) { entry.index <= index })
  entries.reduce(base, ->(members, entry) { read(entry).unwrap_or(members) })
end

## Whether every `Config` entry of `entries` holds members.
def sound?(entries: List[Types.Entry]) -> Bool
  entries.all?(->(entry) { entry.kind != Types.EntryKind.Config or read(entry).ok? })
end

## Whether the log holds a `Config` entry that does not hold members.
def corrupt?(log: Log.Log) -> Bool = not sound?(Log.of_kind(log, Types.EntryKind.Config))

## Whether `members` may be those of a snapshot: a list that a group can have, or none (a snapshot of 0.2.0 does not
## say, and the options do).
def listed?(members: List[Types.Member]) -> Bool = members.empty? or valid?(members)

## Whether `members` are a list that a group can have: each name once, and a voter at least.
def valid?(members: List[Types.Member]) -> Bool
  names = Types.names(members)
  names.uniq.size == names.size and members.any?(&Types.voter?)
end

## The node with the members that its log says, for a follower whose log was cut or grew or that took a snapshot.
def refreshed(node: Node) -> Node
  node.with(members: at(node.log, Log.last_index(node.log), node.snapshot, starting(node.config)))
end

## The leader with the members of a change it makes: a member that is new has nothing known of it. One that left keeps
## what was known until the change commits (`settled`), as the leader goes on sending it the log so that it gets the
## entry that removes it (thesis 4.2.2: else it never learns, and campaigns for ever).
def resized(node: Node, members: List[Types.Member]) -> Node
  held = node.with(members: members)
  return held if node.role != Role.Leader

  at = Log.last_index(node.log) + 1
  progress = node.progress
  for peer in peers(node)
    progress = progress.put(peer, progress_of(node, peer).with(leaves_at: at))
  end

  for peer in peers(held)
    progress = progress.put(peer, progress_of(node, peer).with(leaves_at: 0))
  end

  held.with(progress: progress)
end

## The leader after a commit, from the node `before` it. When the commit is of the change that removed members, a new
## round of heartbeats starts, so that each member that left says whether it heard the commit (`farewelled`).
def settled(before: Node, node: Node) -> Node
  if left(node).empty? or pending?(node) or not pending?(before)
    node
  else
    node.with(round: node.round + 1)
  end
end

## The leader without the members that a committed change removed and that have answered since it committed with the
## entry that removes them: they know, and campaign no more (thesis 4.2.2). One that never answers is sent the
## heartbeat until this node stops leading.
def farewelled(node: Node) -> Node
  told = left(node).select(->(name) { heard?(node, name) })
  if told.empty? or pending?(node)
    node
  else
    node.with(progress: told.reduce(node.progress, ->(held, name) { held.delete(name) }))
  end
end

## The index up to which a member that left gets the log: the `Config` entry that removed it, as what comes after it is
## for the members, and a member that applied a `Version` entry that its machine does not support would end.
def reach(node: Node, peer: String) -> Int
  if peers(node).include?(peer)
    Log.last_index(node.log)
  else
    progress_of(node, peer).leaves_at
  end
end

## The members that left and that the leader still keeps a progress of.
def left(node: Node) -> List[String]
  kept = peers(node)
  node.progress.keys.select(->(name) { not kept.include?(name) })
end

## The index of the first `Config` entry of the log that is not committed, 0 when there is none.
def open_change(node: Node) -> Int = open_configs(node).map(->(entry) { entry.index }).min.unwrap_or(0)

## The members that the uncommitted `Config` entry of the log removes: a new leader sends them the log until it
## commits, as the leader that made the entry does.
def leaving(node: Node) -> List[String]
  open = open_configs(node)
  if open.empty?
    []
  else
    before = at(node.log, open[0].index - 1, node.snapshot, starting(node.config))
    kept = Types.names(node.members)
    Types.names(before).select(->(name) { name != node.config.me and not kept.include?(name) })
  end
end

## The members of a change that has a `Promotable` with no `target`, one added or one altered to be it: the leader gives
## it the index of the entry of the change, which the member reaches by catching up whatever else the group does (ra:
## `ensure_promotion_target`).
def filled(node: Node, members: List[Types.Member]) -> List[Types.Member]
  next = Log.last_index(node.log) + 1
  members.map(->(member) { targeted(member, next) })
end

## The members after the promotion of the first `Promotable` that has caught up, none when no one has (thesis 4.2.1;
## ra: `maybe_promote_peer`). It has caught up when it holds the log up to its `target` and says that its machine
## supports the version of the group: a member that does not would end on the first `Version` entry that it meets, and
## must not count in a majority.
def promotion(node: Node) -> Optional[List[Types.Member]]
  case node.members.find(->(member) { caught_up?(node, member) })
    ok(ready) -> some(promoted(node, ready.name))
    error(_) -> none
  end
end

## The members with the one of that name a voter.
def promoted(node: Node, name: String) -> List[Types.Member]
  node.members.map(->(member) { voting_if(member, member.name == name) })
end

## The members that have the log up to their `target` and say that their machine supports the version of the group.
def ready(node: Node) -> List[String]
  node.members.select(->(member) { caught_up?(node, member) }).map(->(member) { member.name })
end

## Whether a leader may append a `Config` entry for `members` now. A `raft.argument` error when they are not a list
## that a group can have, when they are not the members it has with one added, removed or altered (the others as they
## are, and a `target` is 1 or more). The leader may be the one that leaves; it leads until the change commits (thesis
## 4.2.2). A `raft.too_large` error when a frame of the transport would leave a chunk of a snapshot with them less than an eighth of `max_bytes`. A
## `raft.change_not_permitted` error while an entry of a change is not committed or while none of its term is.
def permitted(node: Node, members: List[Types.Member]) -> Result[Void]
  if not valid?(members)
    error("raft: the members need a voter and each name once, not #{Types.names(members)}", kind: Types.ARGUMENT)
  elsif members.any?(->(member) { member.target.map(->(target) { target < 1 }).unwrap_or(false) })
    error("raft: the target of a member is an index, 1 or more", kind: Types.ARGUMENT)
  elsif differing(node.members, members) != 1
    error(
      "raft: a change adds, removes or alters one member, not #{Types.names(node.members)} to #{Types.names(members)}",
      kind: Types.ARGUMENT,
    )
  elsif not room?(node, members)
    error(
      "raft: a frame of #{node.config.frame_bytes} bytes could not hold a snapshot of these members",
      kind: Types.TOO_LARGE,
    )
  elsif pending?(node)
    error("raft: the last change is not committed yet", kind: Types.CHANGE_NOT_PERMITTED)
  elsif Log.term_at(node.log, node.commit_index) != some(node.term)
    error("raft: no entry of the term #{node.term} is committed yet", kind: Types.CHANGE_NOT_PERMITTED)
  else
    ok()
  end
end

## Whether the log holds a `Config` entry that is not committed.
def pending?(node: Node) -> Bool = not open_configs(node).empty?

## Whether the node is out of its own list by a `Config` entry that is not committed: it still campaigns, as the group
## may need it until that entry commits (thesis 4.2.2). A node out of the list by a committed entry never does, and
## neither does one that holds no list yet.
def removal_pending?(node: Node) -> Bool
  not node.members.empty? and not Types.names(node.members).include?(node.config.me) and pending?(node)
end

## The members that have the log up to their `target` and are not made voters because their machine supports less than
## the version of the group: an operator replaces their program and adds them again.
def outdated(node: Node) -> List[String]
  waiting = node.members.select(->(member) { member.membership == Types.Membership.Promotable })
  waiting.select(->(member) { reached?(node, member) and not supports?(node, member) }).map(->(member) { member.name })
end

private

def open_configs(node: Node) -> List[Types.Entry]
  Log.from(node.log, node.commit_index + 1).select(->(entry) { entry.kind == Types.EntryKind.Config })
end

def heard?(node: Node, name: String) -> Bool
  known = progress_of(node, name)
  known.acked_round >= node.round and known.match_index >= reach(node, name)
end

def targeted(member: Types.Member, target: Int) -> Types.Member
  if member.membership == Types.Membership.Promotable and member.target.none?
    member.with(target: some(target))
  else
    member
  end
end

def voting_if(member: Types.Member, promoted: Bool) -> Types.Member
  if promoted
    member.with(membership: Types.Membership.Voter)
  else
    member
  end
end

def caught_up?(node: Node, member: Types.Member) -> Bool
  member.membership == Types.Membership.Promotable and reached?(node, member) and supports?(node, member)
end

def reached?(node: Node, member: Types.Member) -> Bool
  member.target.map(->(target) { progress_of(node, member.name).match_index >= target }).unwrap_or(false)
end

# A member says the newest version that it supports with its first reply, so one that has the log has said it.
def supports?(node: Node, member: Types.Member) -> Bool
  progress_of(node, member.name).version.map(->(version) { version >= node.logged_version }).unwrap_or(false)
end

# How many members differ between the lists, by name: one that is in only one of them, or in both with another record.
def differing(before: List[Types.Member], after: List[Types.Member]) -> Int
  names = (Types.names(before) + Types.names(after)).uniq
  names.select(->(name) { named(before, name) != named(after, name) }).size
end

def named(members: List[Types.Member], name: String) -> List[Types.Member]
  members.select(->(member) { member.name == name })
end

# A chunk of a snapshot of `members` has room in a frame, at least an eighth of `max_bytes`: a smaller one would take
# eight times the round trips of a normal one, and one of a byte would never end. With no frame known (a core with no
# transport) it has.
def room?(node: Node, members: List[Types.Member]) -> Bool
  if node.config.frame_bytes == 0
    true
  else
    case Rpc.install_overhead(node.config.group, node.config.me, members)
      ok(overhead) -> node.config.frame_bytes - overhead >= [node.config.max_bytes / 8, 1].max.unwrap!
      error(_) -> false
    end
  end
end
