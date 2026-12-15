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
import {Config, Node, Progress, Role, foreign?, own?, peers, progress_of, starting} from "node"

## What a `Config` entry holds.
struct Change
  members: List[Types.Member]
end

## A member that a `Config` entry at `index` removes, as the list before it held it.
struct Leaver
  index: Int
  record: Types.Member
end

## What a leader makes of an edit: a change to the list it has, or the `Config` entry that already says it.
enum Planned
  Change(List[Types.Member])
  Settled(Int)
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

## Whether the node is held (`holds?`) by each committed list that the commit of `after` went through after that of
## `before`, in order: the list of a snapshot that `after` took, and the list at each `Config` entry that it committed.
## None when no list was committed. It reads only the entries that the step committed.
def committed_verdicts(before: Node, after: Node) -> List[Bool]
  taken = snapshot_at(after)
  first = case before.commit_index > taken
    true -> before.commit_index
    _ -> taken
  end

  moved = Log.from(after.log, first + 1).take(after.commit_index - first)
  configs = moved.select(->(entry) { entry.kind == Types.EntryKind.Config })
  listed = configs.map(->(entry) { listed_at(after, entry.index) })
  case snapshot_at(before) == taken
    true -> listed
    _ -> [listed_at(after, taken)] + listed
  end
end

## Whether the members that the node knows to be committed, those of its last `Config` entry up to the commit index, else
## of its snapshot, else the options, hold this node (`holds?`).
def committed_has?(node: Node) -> Bool = listed_at(node, node.commit_index)

def listed_at(node: Node, index: Int) -> Bool
  holds?(node.config, at(node.log, index, node.snapshot, starting(node.config)))
end

## Whether `members` hold the node of `config`: one of them is its own record (`Node.own?`).
def holds?(config: Config, members: List[Types.Member]) -> Bool = members.any?(->(member) { own?(config, member) })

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

## The leader with the members of a change it makes: a member that is new has nothing known of it, whatever was known
## of a member of that name that left before (another disk may be under the name now). One that leaves keeps what was
## known until the change commits (`settled`), as the leader goes on sending it the log so that it gets the entry that
## removes it (thesis 4.2.2: else it never learns, and campaigns for ever).
def resized(node: Node, members: List[Types.Member]) -> Node
  held = node.with(members: members)
  return held if node.role != Role.Leader

  at = Log.last_index(node.log) + 1
  before = peers(node)
  progress = node.progress
  for peer in before
    known = progress_of(node, peer)
    progress = progress.put(peer, known.with(leaves_at: at, record: record_of(node.members, peer)))
  end

  for peer in peers(held)
    progress = progress.put(peer, staying(node, peer, before.include?(peer)))
  end

  held.with(progress: progress)
end

## The leader after a commit, from the node `before` it. When the commit is of the change that removed members, a new
## round of heartbeats starts, so that each member that left says whether it heard the commit (`farewelled`).
def settled(before: Node, node: Node) -> Node
  if left(node).empty? or pending?(node) or not pending?(before)
    node
  else
    bumped = node.round + 1
    told = left(node).reduce(
      node.progress,
      ->(held, name) { held.put(name, progress_of(node, name).with(farewell: bumped)) },
    )

    node.with(round: bumped, progress: told)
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

## The index up to which a peer of which the leader knows `known` gets the log: all of it for a member, and for one
## that left the `Config` entry that removed it, as what comes after it is for the members, and a member that applied a
## `Version` entry that its machine does not support would end.
def reach(node: Node, known: Progress) -> Int
  if known.leaves_at == 0
    Log.last_index(node.log)
  else
    known.leaves_at
  end
end

## The members that left and that the leader still keeps a progress of.
def left(node: Node) -> List[String]
  kept = peers(node)
  node.progress.keys.select(->(name) { not kept.include?(name) })
end

## The members that the uncommitted `Config` entries of the log remove, each with the index of the entry that removes
## it: a new leader sends each the log up to there, as the leader that made the entry does. A leader that has not
## learned a commit yet (or that restarted: `recover` knows none) holds more than one such entry, and a name that a
## later one adds back is not leaving.
def leaving(node: Node) -> Map[String, Leaver]
  open = open_configs(node)
  return {} if open.empty?

  listed = at(node.log, open[0].index - 1, node.snapshot, starting(node.config))
  current = Types.names(listed)
  gone: Map[String, Leaver] = {}
  for entry in open
    before = listed
    listed = read(entry).unwrap_or(listed)
    kept = Types.names(listed)
    removed = current.select(->(name) { not kept.include?(name) })
    for name in removed
      for member in named(before, name)
        gone = gone.put(name, Leaver(index: entry.index, record: member))
      end
    end

    gone = kept.reduce(gone, ->(held, name) { held.delete(name) })
    current = kept
  end

  gone.delete(node.config.me)
end

## The members of a change that has a `Promotable` with no `target`, one added or one altered to be it: the leader gives
## it the index of the entry of the change, which the member reaches by catching up whatever else the group does (ra:
## `ensure_promotion_target`).
def filled(node: Node, members: List[Types.Member]) -> List[Types.Member]
  next = Log.last_index(node.log) + 1
  members.map(->(member) { targeted(member, next) })
end

## The members with the one of that name a voter.
def promoted(node: Node, name: String) -> List[Types.Member]
  node.members.map(->(member) { voting_if(member, member.name == name) })
end

## The members that have the log up to their `target` and say that their machine supports the version of the group.
def ready(node: Node) -> List[String]
  node.members.select(->(member) { caught_up?(node, member) }).map(->(member) { member.name })
end

## The plan of a leader for an edit, from its list now (committed or not). An addition of a name that the list has
## with the same uid, and a removal of a name that it has not, change nothing, so that a caller that asks again after
## a timeout is told the same: they are `Settled` at the last `Config` entry of the log, that the caller waits to be
## applied (0 when the log has none, as the list is the snapshot's or the options'). An addition of a name that the list
## has under another uid is `raft.already_member`, the removal of the last voter `raft.argument`, and a name or a uid
## that `Types.check_edit` refuses `raft.argument`. A new member is a `Promotable`, made a voter once it has the log.
## The rules of `permitted` hold when the change is made.
def plan(node: Node, edit: Types.Edit) -> Result[Planned]
  try Types.check_edit(edit)
  case edit
    Types.Edit.Add(name, uid) ->
      case record_of(node.members, name)
        some(held) if held.uid == uid -> ok(Planned.Settled(last_config(node)))
        some(_) -> error("raft: #{name} is in the group with the data of another uid", kind: Types.ALREADY_MEMBER)
        none ->
          ok(
            Planned.Change(
              node.members + [Types.Member(name: name, membership: Types.Membership.Promotable, uid: uid)],
            ),
          )
      end

    Types.Edit.Remove(name) ->
      kept = node.members.select(->(member) { member.name != name })
      if kept.size == node.members.size
        ok(Planned.Settled(last_config(node)))
      elsif not kept.any?(&Types.voter?)
        error("raft: #{name} is the last voter of the group, which needs one", kind: Types.ARGUMENT)
      else
        ok(Planned.Change(kept))
      end
  end
end

## Whether a leader may append a `Config` entry for `members` now. A `raft.argument` error when they are not a list
## that a group can have, when they are not the members it has with one added, removed or altered (the others as they
## are), when a `target` is below 1, and when a member that stays has another `uid`: the data of a name is replaced by
## a removal and an addition, not by one change. The leader may be the one that leaves; it leads until the change
## commits (thesis 4.2.2). A `raft.too_large` error when a frame of the transport would leave a chunk of a snapshot
## with them less than an eighth of `max_bytes`. A `raft.change_not_permitted` error while an entry of a change is not
## committed or while none of its term is.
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
  elsif swaps?(node.members, members)
    error(
      "raft: a change keeps the uid of a member that stays: remove the member and add it again to replace its data",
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

## Whether a `Config` entry that is not committed took the node out of the voters of its list, by removing it or by
## making it a member that does not vote: it still campaigns, as the group may need it until that entry commits (thesis
## 4.2.2). A node that never was a voter does not (a member that was catching up when it was removed), nor one whose
## removal it has seen committed; after a restart the entries up to the commit index that the storage kept are
## committed (`recover`), and a node whose storage kept none, or less than the removal, campaigns again.
def removal_pending?(node: Node) -> Bool
  open = open_configs(node)
  return false if open.empty? or voter_in?(node.config, node.members) or foreign?(node)

  before = at(node.log, open[0].index - 1, node.snapshot, starting(node.config))
  lists = [before] + open.map(->(entry) { read(entry).unwrap_or([]) })
  lists.any?(->(members) { voter_in?(node.config, members) })
end

## Whether a message that says it is from the data `uid` of `name` is from the member that the node holds under that
## name: its record has that `uid` or none. For a member that left, which the leader sends the log to until the change
## commits, it is the record that the leader kept of it (`Progress.record`). A name that is not in any of them has
## nothing to check. It is a loop and not `record_of` because it runs for every message, and the step budget of the
## properties of `core_test` is tight.
def trusts?(node: Node, name: String, uid: String) -> Bool
  for member in node.members
    return Types.same_data?(member, uid) if member.name == name
  end

  not node.progress.has_key?(name) or kept_data?(node, name, uid)
end

## The members that have the log up to their `target` and are not made voters because their machine supports less than
## the version of the group: an operator replaces their program and adds them again.
def outdated(node: Node) -> List[String]
  waiting = node.members.select(->(member) { member.membership == Types.Membership.Promotable })
  waiting.select(->(member) { reached?(node, member) and not supports?(node, member) }).map(->(member) { member.name })
end

## A chunk of a snapshot of `members` has room in a frame, at least an eighth of `max_bytes`: a smaller one would take
## eight times the round trips of a normal one, and one of a byte would never end. With no frame known (a core with no
## transport) it has.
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

private

def last_config(node: Node) -> Int
  configs = Log.of_kind(node.log, Types.EntryKind.Config)
  if configs.empty?
    0
  else
    configs.last.index
  end
end

def snapshot_at(node: Node) -> Int = node.snapshot.map(->(snapshot) { snapshot.index }).unwrap_or(0)

def open_configs(node: Node) -> List[Types.Entry]
  Log.from(node.log, node.commit_index + 1).select(->(entry) { entry.kind == Types.EntryKind.Config })
end

def voter_in?(config: Config, members: List[Types.Member]) -> Bool
  members.any?(->(member) { own?(config, member) and Types.voter?(member) })
end

def staying(node: Node, peer: String, known: Bool) -> Progress
  if known
    progress_of(node, peer).with(leaves_at: 0)
  else
    Progress(next_index: 1, match_index: 0)
  end
end

def kept_data?(node: Node, name: String, uid: String) -> Bool
  case progress_of(node, name).record
    some(member) -> Types.same_data?(member, uid)
    none -> false
  end
end

def heard?(node: Node, name: String) -> Bool
  known = progress_of(node, name)
  known.farewell > 0 and known.acked_round >= known.farewell and known.match_index >= reach(node, known)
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

# A member that stays under another uid is one voter swapped for another in one change: the majorities of the two lists
# need not overlap, so a replacement of data goes through a removal and an addition, two changes that each do.
def swaps?(before: List[Types.Member], after: List[Types.Member]) -> Bool
  after.any?(->(member) { named(before, member.name).any?(->(old) { old.uid != member.uid }) })
end

def record_of(members: List[Types.Member], name: String) -> Optional[Types.Member]
  for member in members
    return some(member) if member.name == name
  end

  none
end

def named(members: List[Types.Member], name: String) -> List[Types.Member]
  members.select(->(member) { member.name == name })
end
