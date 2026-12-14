## The members of a group and how they change, one server at a time (thesis 4.1 of Ongaro), as ra does it. A `Config`
## entry holds the whole list of members, each a `Types.Member`, and takes effect on a node as soon as it is in its log, not when it commits: the rule of a
## node is the last `Config` entry of its log, else the snapshot, else its options, so a log that is cut goes back to the
## list before it. Two lists that differ by one member have majorities that overlap, which is why only one change may be
## in progress, and a leader starts none before an entry of its own term is committed (the bug that Ongaro found in
## 2015: a leader that has not committed in its term may not know what the last change did). Pure.

import Types from "../types"
import Log from "log"
import {Node, Progress, Role, peers} from "node"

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
## (if it has some), else the `initial` names, all voters. An entry that does not decode counts for nothing here: `Core.recover` refuses a saved log that holds
## one, and a member that is handed one ends when it applies it.
def at(log: Log.Log, index: Int, snapshot: Optional[Types.Snapshot], initial: List[String]) -> List[Types.Member]
  held = snapshot.map(->(taken) { taken.members }).unwrap_or([])
  base = if_none(held, Types.voters(initial))
  entries = Log.to_list(log).select(->(entry) { entry.kind == Types.EntryKind.Config and entry.index <= index })
  entries.reduce(base, ->(members, entry) { read(entry).unwrap_or(members) })
end

## The names of the members.
def names(members: List[Types.Member]) -> List[String] = members.map(->(member) { member.name })

## Whether the log holds a `Config` entry that does not hold members.
def corrupt?(log: Log.Log) -> Bool
  Log.to_list(log).any?(->(entry) { entry.kind == Types.EntryKind.Config and not read(entry).ok? })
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

## Whether a leader may append a `Config` entry for `members` now: a `raft.argument` error when they are not the members
## it has with one added or one removed (the others as they are), or leave the leader out (a leader that leads a group it
## is not in, and that crashes with the entry only on its disk, leaves the others unable to elect a leader that has the
## entry and unable to count its vote; it steps down with the change of P3.2), and `raft.change_not_permitted` while an
## entry of a change is not committed or while none of its term is.
def permitted(node: Node, members: List[Types.Member]) -> Result[Void]
  added = members.select(->(member) { not node.members.include?(member) })
  removed = node.members.select(->(member) { not members.include?(member) })
  if not valid?(members) or added.size + removed.size != 1 or not leads_on?(node, members)
    error(
      "raft: a change adds or removes one member but the leader, not #{names(node.members)} to #{names(members)}",
      kind: Types.ARGUMENT,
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

def valid?(members: List[Types.Member]) -> Bool
  names = names(members)
  names.uniq.size == names.size and members.any?(->(member) { member.membership == Types.Membership.Voter })
end

# The leader stays as it is among the members.
def leads_on?(node: Node, members: List[Types.Member]) -> Bool
  members.any?(->(member) { member.name == node.config.me and member.membership == Types.Membership.Voter })
end

def if_none(held: List[Types.Member], fallback: List[Types.Member]) -> List[Types.Member]
  if held.empty?
    fallback
  else
    held
  end
end
