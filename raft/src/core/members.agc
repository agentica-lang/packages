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
import {Node, Progress, Role, peers, voting?} from "node"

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
  node.with(members: at(node.log, Log.last_index(node.log), node.snapshot, node.config.members))
end

## The leader with the members of a change it makes: a member that is new has nothing known of it, and one that left
## loses what was known, so that it starts again from nothing if it comes back.
def resized(node: Node, members: List[Types.Member]) -> Node
  held = node.with(members: members)
  return held if node.role != Role.Leader

  progress: Map[String, Progress] = {}
  for peer in peers(held)
    progress = progress.put(peer, node.progress.get(peer, Progress(next_index: 1, match_index: 0)))
  end

  held.with(progress: progress)
end

## Whether a leader may append a `Config` entry for `members` now. A `raft.argument` error when they are not a list that
## a group can have, when they are not the members it has with one added, removed or altered (the others as they are),
## or when they leave the leader out of the voters (a leader that leads a group it is not in, and that crashes with the
## entry only on its disk, leaves the others unable to elect a leader that has the entry and unable to count its vote;
## it steps down with the change of P3.2). A `raft.too_large` error when a frame of the transport would leave a chunk of
## a snapshot with them less than an eighth of `max_bytes`. A `raft.change_not_permitted` error while an entry of a
## change is not committed or while none of its term is.
def permitted(node: Node, members: List[Types.Member]) -> Result[Void]
  if not valid?(members)
    error("raft: the members need a voter and each name once, not #{Types.names(members)}", kind: Types.ARGUMENT)
  elsif differing(node.members, members) != 1
    error(
      "raft: a change adds, removes or alters one member, not #{Types.names(node.members)} to #{Types.names(members)}",
      kind: Types.ARGUMENT,
    )
  elsif not voting?(node.with(members: members))
    error("raft: a change leaves the leader #{node.config.me} out of the voters", kind: Types.ARGUMENT)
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
def pending?(node: Node) -> Bool
  Log.from(node.log, node.commit_index + 1).any?(->(entry) { entry.kind == Types.EntryKind.Config })
end

private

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
