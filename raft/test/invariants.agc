## The rules that a run must keep, checked after every step by the small cluster of `cluster.agc` and by the simulator
## of `sim.agc`: the five of Figure 3 of the Raft paper (Election Safety, Leader Append-Only, Log Matching, Leader
## Completeness, State Machine Safety) and those that the disk and the shell add. Each check says what broke, with the
## names of the nodes, as an `error`, so that `prop` can shrink the run.
##
## What a rule needs from the past of the run is in a `History`, which the caller keeps next to its nodes. The checks
## are pure: they read the nodes and the disks that they are given and never change them.

import Core from "../src/core/core"
import Log from "../src/core/log"
import Members from "../src/core/members"
import Rpc from "../src/core/rpc"
import Types from "../src/types"
import Versions from "../src/core/versions"

LEFT_UNKNOWN = "-"

## The history of a run, not of a node. `leaders` maps a term to its leader, `votes` maps "node/term" to the member
## voted for and `vote_logs` to the log of the voter when it voted. `reads` are the reads that nodes were asked for and
## have not answered or failed, by "node/id". `committed` is the one sequence of entries that the
## run has committed: a node that commits another entry at an index of it breaks State Machine Safety. `accepted` has
## the commands that a leader took, by "index/term", and `applied` the entries that each node has handed to its state
## machine since it last started. `heard` is the highest index that an AppendEntries that the node took in the term
## vouched for, by "node/term/leader". `quorums` has the voters that a leader had when it committed an entry, as the
## indexes of the nodes, by the index of the entry: a majority of them holds it for ever, whatever the group became.
## `initial` are the names of the members that the run starts with. `wipes` counts, for each node, the times that its
## disk was lost and it came back as a member of other data: a vote is kept for each of them, as the node has not voted
## in any term that its data did not see. `counted` has, by "voter/term", the candidate that counted the vote of the
## voter in that term. `outpaced` is, for each node, whether it has refused a voter of its members for a log behind its
## own since the last leader it heard and not used: the leave of a member that does not vote to start one election.
struct History
  leaders: Map[Int, String]
  votes: Map[String, String]
  vote_logs: Map[String, Log.Log]
  committed: List[Types.Entry]
  accepted: Map[String, Types.Entry]
  applied: List[List[Types.Entry]]
  heard: Map[String, Int]
  reads: Map[String, Mark]
  quorums: Map[Int, List[Int]]
  wipes: List[Int]
  counted: Map[String, String]
  lost: List[List[Core.Saved]] = []
  outpaced: List[Bool] = []
  initial: List[String] = []
end

## What a read of a node needs from the moment it was asked: the term of the node, and how many entries the run had
## committed, which the read must show.
struct Mark
  term: Int
  floor: Int
end

## What the snapshot of a state machine holds: the entries that it was handed.
struct State
  entries: List[Types.Entry]
end

## What a `Config` entry holds, shaped as the package writes it and decoded here, so that what the checks below expect
## of the members does not come from the code that they check (`Members`).
struct Listed
  members: List[Types.Member]
end

def empty(size: Int) -> History
  History(
    leaders: {},
    votes: {},
    vote_logs: {},
    committed: [],
    accepted: {},
    applied: List.repeat([], size),
    heard: {},
    reads: {},
    quorums: {},
    wipes: List.repeat(0, size),
    counted: {},
    lost: List.repeat([], size),
    outpaced: List.repeat(false, size),
  )
end

# The entries that a machine of `supported` is handed, from the version `version` of the group: none under a version
# above what it supports, and no `Version` entry that goes down.
def versioned(name: String, supported: Int, version: Int, entries: List[Types.Entry]) -> Result[Void]
  current = version
  for entry in entries
    if entry.kind == Types.EntryKind.Version
      raised = try Versions.read(entry)
      try must(raised >= current, "#{name} was handed Version(#{raised}) after version #{current}")
      current = raised
    end

    try must(
      current <= supported,
      "#{name} applied entry #{entry.index} under version #{current}, supports #{supported}",
    )
  end

  ok()
end

def must(condition: Bool, text: String) -> Result[Void]
  return ok() if condition

  error(text)
end

def min(a: Int, b: Int) -> Int
  if a < b
    a
  else
    b
  end
end

## Leader Append-Only: a leader never deletes or changes an entry of its log, in its term.
def append_only(before: Core.Node, after: Core.Node) -> Result[Void]
  if before.role == Core.Role.Leader and after.term == before.term
    must(
      Log.last_index(after.log) >= Log.last_index(before.log) and
      same_entries(after.log, before.log, Log.last_index(before.log)),
      "#{after.config.me} changed its log as the leader of term #{after.term}",
    )
  else
    ok()
  end
end

## Log Matching: two logs that have the same term at an index have the same entries up to it. The highest such index
## says it for every lower one. Checked for the node `i` against each of the others, when its log has changed, on the
## entries that both still hold (a snapshot has replaced the others, and they were committed).
def log_matching(nodes: List[Core.Node], i: Int) -> Result[Void]
  mine = nodes[i].log
  for j in 0...nodes.size
    theirs = nodes[j].log
    # Below the higher base one log has only a snapshot, so there is nothing to compare there.
    low = max(Log.base_index(mine), Log.base_index(theirs)) + 1
    same = (low..min(Log.last_index(mine), Log.last_index(theirs))).select(
      ->(k) { Log.term_at(mine, k) == Log.term_at(theirs, k) },
    )

    if not same.empty?
      top = same[same.size - 1]
      try must(
        same_entries(mine, theirs, top),
        "#{nodes[i].config.me} and #{nodes[j].config.me} have the same term at #{top} and different entries before",
      )
    end

    # What a snapshot replaced was committed: it ends in the term of the entry that the other log has there, once that
    # one is committed too (a node that has not learned it yet may hold an entry of an old term, which it will lose).
    under = Log.term_at(mine, low - 1)
    other = Log.term_at(theirs, low - 1)
    try must(
      under.none? or
      other.none? or
      under == other or
      (same.empty? and (nodes[i].commit_index < low - 1 or nodes[j].commit_index < low - 1)),
      "#{nodes[i].config.me} and #{nodes[j].config.me} have different terms at #{low - 1}",
    )
  end

  ok()
end

## What a message of the input says about the log of its sender: an AppendEntries that the node took, in its term (a
## refusal is a failure reply, and a leader takes none), vouches for the entries up to its last.
def hearing(h: History, stepped: Core.Stepped, input: Core.Input) -> History
  case input
    Core.Input.Received(from, Rpc.Message.Append(append)) if taken?(stepped, from, append) ->
      at = hearing_key(stepped.node.config.me, stepped.node.term, from)
      h.with(heard: h.heard.put(at, max(h.heard.get(at, 0), append.prev_index + append.entries.size)))

    # A chunk of a snapshot of the leader vouches for the entries that the snapshot holds.
    Core.Input.Received(from, Rpc.Message.Install(install)) if install.term == stepped.node.term ->
      at = hearing_key(stepped.node.config.me, stepped.node.term, from)
      h.with(heard: h.heard.put(at, max(h.heard.get(at, 0), install.last_index)))

    _ -> h
  end
end

## A message that leaves a node after a step: a reply that vouches for entries is not sent before they are on the disk,
## nor for entries that the leader did not send it in this term, a granted vote is a vote that the node holds in its
## term, and an AppendEntries is not over the batch and goes from a leader of its term, to a node that left only up to
## its removal (`outsider`).
def message(
  h: History,
  disk: Core.Saved,
  node: Core.Node,
  to: String,
  message: Rpc.Message,
  batch: Int,
) -> Result[Void]
  case message
    Rpc.Message.Appended(reply) if reply.success ->
      try must(
        Log.last_index(disk.log) >= reply.match_index and same_entries(disk.log, node.log, reply.match_index),
        "#{node.config.me} acked up to #{reply.match_index} before its disk had it",
      )

      must(
        h.heard.get(hearing_key(node.config.me, node.term, to), 0) >= reply.match_index,
        "#{node.config.me} acked #{to} up to #{reply.match_index}, which #{to} has not sent it in term #{node.term}",
      )

    Rpc.Message.Voted(reply) if reply.granted ->
      must(
        reply.term == node.term and node.voted_for == some(to),
        "#{node.config.me} granted #{to} a vote that it does not hold",
      )

    Rpc.Message.Append(append) ->
      try must(append.entries.size <= batch, "a message with #{append.entries.size} entries")
      try sent_by_leader(node, append.term)
      outsider(h, node, to, message)

    Rpc.Message.Install(install) ->
      try sent_by_leader(node, install.term)
      outsider(h, node, to, message)

    _ -> ok()
  end
end

## The log goes out only from a node that leads in the term of the message.
def sent_by_leader(node: Core.Node, term: Int) -> Result[Void]
  return ok() if node.role == Core.Role.Leader and node.term == term

  error("#{node.config.me} sent the log of term #{term} as #{node.role} of term #{node.term}")
end

# What a leader knows of the commits of the run: all of them when the run last committed in its term, else its own.
def known_commits(h: History, leader: Core.Node) -> Int
  if h.committed.empty? or h.committed[h.committed.size - 1].term != leader.term
    leader.commit_index
  else
    h.committed.size
  end
end

## What the step of node `i` committed: the commit index of a node only grows, and `Apply` says exactly the entries it
## added. The entries committed in a run are one history (State Machine Safety): no node commits another entry at an
## index, and a node that has committed an entry still has it. A new commit is on the disks of a majority, a leader
## commits only an entry of its own term (5.4.2), and a command that a leader accepted is committed as it was given.
def commits(
  h: History,
  names: List[String],
  i: Int,
  before: Core.Node,
  stepped: Core.Stepped,
  disks: List[Core.Saved],
) -> Result[History]
  node = stepped.node
  name = names[i]
  try must(node.commit_index >= before.commit_index, "#{name} went back from commit #{before.commit_index}")
  try applied_as_committed(name, before, stepped)
  if before.role == Core.Role.Leader and node.term == before.term and node.commit_index > before.commit_index
    try must(
      Log.term_at(node.log, node.commit_index) == some(node.term),
      "#{name} committed #{node.commit_index} of term #{Log.term_at(node.log, node.commit_index)} in #{node.term}",
    )
  end

  # What a node has committed is cut only with its log, and a commit index that moves is a new check below.
  return ok(h) if node.commit_index == before.commit_index and node.log == before.log

  base = Log.base_index(node.log)
  try must(
    base <= h.committed.size,
    "#{name} has a snapshot at #{base}, and the run had committed #{h.committed.size}",
  )

  try must(
    base == 0 or Log.base_term(node.log) == h.committed[base - 1].term,
    "#{name} has a snapshot at #{base} of the term #{Log.base_term(node.log)}, not the one that was committed there",
  )

  prefix = Log.from(node.log, base + 1).take(node.commit_index - base)
  try must(
    prefix.size == node.commit_index - base,
    "#{name} committed #{node.commit_index} and does not have so many entries",
  )

  seen = h.committed.drop(base)
  shared = min(prefix.size, seen.size)
  try must(
    prefix.take(shared) == seen.take(shared),
    "#{name} has committed #{prefix.take(shared)} and the run had committed #{seen.take(shared)}",
  )

  # A leader counts a majority of its own voters when it commits, so the quorum of an entry is the voters of the leader
  # of the step that committed it first, and no other node can be the first.
  kept = h.quorums
  for k in (h.committed.size + 1)..(base + prefix.size)
    # A leader that its own removal stops commits the change in the step that it steps down in.
    try must(
      node.role == Core.Role.Leader or retired_in_term(before, node),
      "#{name} committed #{k} before any leader of the run did",
    )

    kept = kept.put(k, voters_of(names, committer(before, node)))
  end

  for k in (max(before.commit_index, base) + 1)..node.commit_index
    try must(kept.has_key?(k), "the run has no members for the commit of #{k}")
    quorum = kept[k]
    held = quorum.select(
      ->(j) { holds?(disks[j], prefix[k - base - 1]) or acked_lost?(h, j, prefix[k - base - 1]) },
    ).size

    try must(held * 2 > quorum.size, "#{name} committed #{k} with it on the disk of #{held} of #{quorum.size}")
    try given(h, prefix[k - base - 1])
  end

  if base + prefix.size > h.committed.size
    ok(h.with(committed: h.committed.take(base) + prefix, quorums: kept))
  else
    ok(h)
  end
end

## The commit of a majority holds on the disks for ever: when a disk has cut its log, every committed entry is still on
## the disks of a majority of the members that the leader that committed it had, in its log or in the snapshot that
## replaced it.
def durable(h: History, disks: List[Core.Saved]) -> Result[Void]
  for entry in h.committed
    try must(h.quorums.has_key?(entry.index), "the run has no members for the commit of #{entry.index}")
    quorum = h.quorums[entry.index]
    held = quorum.select(->(j) { holds?(disks[j], entry) or acked_lost?(h, j, entry) }).size
    try must(
      held * 2 > quorum.size,
      "the committed entry #{entry.index} of term #{entry.term} is on the disk of #{held} of #{quorum.size}",
    )
  end

  ok()
end

## Single-server changes (thesis 4.1): a leader is a voter of its members, unless the `Config` entry that took it out
## of the voters, and no other, is not committed (thesis 4.2.2: it leads on until it is, and steps down in the step
## that commits it), has at most
## one `Config` entry that is not committed, and starts a change only after it has committed an entry of its own term
## (without it, two leaders could be elected in one term by different majorities; the step that commits it may start
## the promotion of a member), and never in the step that elects it; in any log, each `Config` entry differs by one
## member from the one before it; a snapshot holds the members that the run had committed at its index; and the members
## of a node are those of its own log, else of its snapshot, else of its options. It reads what the run has committed,
## so it goes after `commits` in the step of a node (`Cluster.drive`).
def changing(h: History, before: Core.Node, after: Core.Node) -> Result[Void]
  name = after.config.me
  if retired_in_term(before, after) and after.role != Core.Role.Leader
    try must(
      Log.term_at(after.log, after.commit_index) == some(after.term),
      "#{name} stopped leading in term #{after.term} with no entry of the term committed",
    )
  end

  if after.role == Core.Role.Leader
    try must(
      leads_as_voter?(after) or led_out?(h, after) or elected_outside?(after),
      "#{name} leads a group of #{after.members}, which it is not a voter of, and the change that left it out is " +
      "committed, or it has committed an entry of its term",
    )

    # A leader that came back does not know yet what was committed, so the run is asked.
    open = Log.from(after.log, h.committed.size + 1).select(->(entry) { entry.kind == Types.EntryKind.Config })
    try must(open.size <= 1, "#{name} leads with #{open.size} changes of the members that are not committed")
    appended = Log.from(after.log, Log.last_index(before.log) + 1)
    started = appended.any?(->(entry) { entry.kind == Types.EntryKind.Config })
    if before.role != Core.Role.Leader
      try must(not started, "#{name} appended a change of the members in the step that made it leader")
    elsif before.term == after.term
      try must(
        not started or Log.term_at(after.log, after.commit_index) == some(after.term),
        "#{name} started a change in term #{after.term} before it committed an entry of the term",
      )
    end
  end

  # What is read below is a log, a snapshot or a list of members that a step changes.
  return ok() if after.log == before.log and after.snapshot == before.snapshot and after.members == before.members

  try steps(name, after)
  try snapshot_held(h, name, after)
  # Every rule that counts voters reads the members of the node, so they must be what its own log says: a log that
  # is cut goes back to the list before.
  own = folded(started_from(after), Log.of_kind(after.log, Types.EntryKind.Config))
  must(after.members == own, "#{name} has the members #{after.members}, and its log and snapshot say #{own}")
end

## Promotion (thesis 4.2.1): a leader makes a `Promotable` member a voter, with its own `target`, only once the disk of
## that member holds the entry at the target as the run has it (what a reply of the member vouched for, which it sends
## after its disk), so that a voter never counts before it has caught up.
def promoted(
  h: History,
  names: List[String],
  before: Core.Node,
  after: Core.Node,
  disks: List[Core.Saved],
) -> Result[Void]
  return ok() if before.role != Core.Role.Leader or after.term != before.term

  current = before.members
  for entry in Log.from(after.log, Log.last_index(before.log) + 1)
    if entry.kind == Types.EntryKind.Config
      next_members = try decoded(entry)
      for member in next_members
        try promotion(h, names, after, disks, record_of(current, member.name), member)
      end

      current = next_members
    end
  end

  ok()
end

## A member that left (thesis 4.2.2): what a leader sends to a name that is not in its members ends at the entry that
## removed that name, in the entries that the run committed below its log and then in its own. What comes after is
## for the members: a `Version` entry that the machine of the one that left may not support.
def outsider(h: History, node: Core.Node, to: String, message: Rpc.Message) -> Result[Void]
  case message
    Rpc.Message.Append(append) if not append.entries.empty? and not listed?(node.members, to) ->
      capped(h, node, to, append.prev_index + append.entries.size)

    Rpc.Message.Install(install) if not listed?(node.members, to) -> capped(h, node, to, install.last_index)
    _ -> ok()
  end
end

## A leader that goes on leading stops sending to a member that left only when the disk of that member holds the
## entry that removed it, as the run committed it: else the member never learns that it left, and asks for votes for
## ever.
def farewell(
  h: History,
  names: List[String],
  before: Core.Node,
  after: Core.Node,
  disks: List[Core.Saved],
) -> Result[Void]
  return ok() if after.role != Core.Role.Leader or after.term != before.term

  for name in before.progress.keys
    if not after.progress.has_key?(name) and not listed?(after.members, name)
      entry = try removal(Types.voters(h.initial), h.committed, name).to_result(
        "#{after.config.me} stopped sending to #{name}, which no committed entry removed",
      )

      at = try names.index(name).to_result("unknown member #{name}")
      try must(
        holds?(disks[at], entry) or acked_lost?(h, at, entry),
        "#{after.config.me} stopped sending to #{name} before its disk held the entry #{entry.index} that removed it",
      )
    end
  end

  ok()
end

## The last `Config` entry of `entries` that takes `name` out of the members, which start as `from`: none when no
## entry does, or when a later one has the name again.
def removal(from: List[Types.Member], entries: List[Types.Entry], name: String) -> Optional[Types.Entry]
  current = from
  found: Optional[Types.Entry] = none
  for entry in entries
    if entry.kind == Types.EntryKind.Config
      following = decoded(entry).unwrap_or(current)
      found = leaving(found, entry, listed?(current, name), listed?(following, name))
      current = following
    end
  end

  found
end

## The members that a run has committed after `index` entries, from the `initial` ones: the last `Config` entry at or
## below `index` wins, as a fold over the entries and with its own decoding. An entry that does not decode is nobody's.
def members_after(committed: List[Types.Entry], index: Int, initial: List[String]) -> List[Types.Member]
  folded(Types.voters(initial), committed.take(index))
end

## What a node asks its storage to keep as its commit index (`SaveCommit`) is a prefix of what the run committed and of
## the log that its disk holds, so that a restart never has an index that the run did not reach nor one past the entries
## that it has, and the flag that it was removed says what the committed entries did: the node was listed, and a
## committed `Config` entry left it out. The flag may lag a later change that lists it again.
def keeping(h: History, name: String, disk: Core.Saved, index: Int, removed: Bool) -> Result[Void]
  if index > h.committed.size
    return error("#{name} keeps the commit index #{index}, the run committed #{h.committed.size}")
  elsif index > Log.last_index(disk.log)
    return error(
      "#{name} keeps the commit index #{index}, ahead of the log on its disk, which ends at #{Log.last_index(disk.log)}",
    )
  elsif removed and not departed?(h, name)
    return error("#{name} keeps that it was removed, and no committed entry removed it")
  end

  ok()
end

## Whether a prefix of the committed entries lists the member and a later one does not.
def departed?(h: History, name: String) -> Bool
  seen = h.initial.include?(name)
  gone = false
  for entry in h.committed
    next if entry.kind != Types.EntryKind.Config

    listed = case decoded(entry)
      ok(members) -> listed?(members, name)
      error(_) -> true
    end

    if listed
      seen = true
    elsif seen
      gone = true
    end
  end

  gone
end

## The members that a `Config` entry holds, read with `Term` and not with `Members`: none when it is not a list with a
## voter and each name once.
def decoded(entry: Types.Entry) -> Result[List[Types.Member]]
  case Term.decode(entry.data, Listed)
    ok(listed) if listed.members.any?(&Types.voter?) and Types.names(listed.members).uniq.size == listed.members.size ->
      ok(listed.members)
    _ -> error("the config entry at #{entry.index} does not hold members")
  end
end

## The nodes of `names` that are members of `node`, by their index.
def members_of(names: List[String], node: Core.Node) -> List[Int]
  held = Types.names(node.members)
  (0...names.size).select(->(j) { held.include?(names[j]) })
end

## The nodes of `names` that are voters of `node`, by their index: who counts in its elections and its commits.
def voters_of(names: List[String], node: Core.Node) -> List[Int]
  (0...names.size).select(->(j) { voter_named?(node.members, names[j]) })
end

## Whether `name` is a voter of `members`, read from the record and not with the helper of the core that is checked.
def voter_named?(members: List[Types.Member], name: String) -> Bool
  members.any?(->(member) { member.name == name and member.membership == Types.Membership.Voter })
end

## Whether the node is a voter of its own members.
def leads_as_voter?(node: Core.Node) -> Bool = voter_named?(node.members, node.config.me)

## The command that a leader took at `index` of `term` is what was committed there.
def accepting(h: History, data: Bytes, stepped: Core.Stepped) -> History
  taking(h, Types.EntryKind.Command, data, stepped)
end

## The change that a leader took at `index` of `term` is the `Config` entry that was committed there, with the members
## that it was asked for, which the run encodes itself.
def accepting_change(h: History, members: List[Types.Member], stepped: Core.Stepped) -> History
  case Term.encode(Listed(members: members))
    ok(data) -> taking(h, Types.EntryKind.Config, data, stepped)
    # A list that does not encode is not accepted by the core either, and `commits` has nothing to compare.
    error(_) -> h
  end
end

## What the state machine of node `i` has been handed: the entries of `Apply` are those of the log of the node of the
## same step, in order from where the machine was, and the sequences of two nodes are always one a prefix of the other.
## The version of the group at an entry is that of the last `Version` entry up to it, so two nodes that are handed the
## same entries apply each under the same version; a node whose machine supports versions up to `supported` is never
## handed an entry under a higher one, and the version never goes down.
def applying(h: History, names: List[String], i: Int, stepped: Core.Stepped, supported: Int) -> Result[History]
  mine = h.applied[i]
  for effect in stepped.effects
    case effect
      Core.Effect.Apply(entries) ->
        try must(
          Log.from(stepped.node.log, mine.size + 1).take(entries.size) == entries,
          "#{names[i]} was handed #{entries.map(->(entry) { entry.index })} after #{mine.size} entries",
        )

        try versioned(names[i], supported, version_after(mine), entries)
        mine = mine + entries

      Core.Effect.Restore(snapshot) ->
        held = try restored(snapshot)
        try must(
          held.size == snapshot.index and (held.empty? or held[held.size - 1].term == snapshot.term),
          "#{names[i]} restored a snapshot at #{snapshot.index} that holds #{held.size} entries",
        )

        try must(
          snapshot.machine_version == version_after(held) and snapshot.machine_version <= supported,
          "#{names[i]} restored a snapshot of version #{snapshot.machine_version} that holds version " +
          "#{version_after(held)}, and supports #{supported}",
        )

        mine = held

      _ -> next
    end
  end

  return ok(h) if mine == h.applied[i]

  for j in 0...names.size
    shared = min(mine.size, h.applied[j].size)
    try must(
      mine.take(shared) == h.applied[j].take(shared),
      "#{names[i]} and #{names[j]} applied different commands in the first #{shared}",
    )
  end

  ok(h.with(applied: h.applied.set(i, mine)))
end

## A node that starts again has the state machine of its snapshot, if it has one, and is handed the entries after it;
## it has lost the reads it held.
def restarted(h: History, i: Int, saved: Core.Saved) -> History
  nothing: List[Types.Entry] = []
  state = case saved.snapshot
    some(snapshot) -> restored(snapshot).unwrap_or(nothing)
    none -> nothing
  end

  h.with(applied: h.applied.set(i, state), reads: dropped(h.reads, i), outpaced: h.outpaced.set(i, false))
end

## The uid of the data of node `i` after `wipes` wipes of its disk.
def uid_of(i: Int, wipes: Int) -> String = "u#{i}.#{wipes}"

## The record names data that the node no longer has.
def lost?(h: History, i: Int, member: Types.Member) -> Bool
  not member.uid.empty? and member.uid != uid_of(i, h.wipes[i])
end

## A node that came back on an empty disk with a uid of its own: it has voted in no term. `disk` is what it lost.
def wiped(h: History, i: Int, disk: Core.Saved) -> History
  h.with(wipes: h.wipes.set(i, h.wipes[i] + 1), lost: h.lost.set(i, h.lost[i] + [disk]))
end

## A message that says it is from other data than the record of its sender names (a node that lost its disk and came
## back under the name), when the record has a uid, is not heard: the node is as it was and sends nothing, so that the
## vote or the ack of a wiped node counts for nobody and its term moves nobody's. The record is the member's, or for a
## member that left the one that the list before the entry that removed it held, which the run reads from the entries
## and not from what the leader keeps (`recorded` checks that). A request whose log is ahead of the node's, which a node
## that does not lead hears of any candidate, is the one exception.
def stranger(h: History, before: Core.Node, stepped: Core.Stepped, input: Core.Input) -> Result[Void]
  case input
    Core.Input.Received(from, message) ->
      held = held_uid(h, before, from)
      said = claimed(message).unwrap_or(held)
      must(
        held.empty? or
        said == held or
        heard_ahead?(before, message) or
        (counted_only?(before, stepped) and replay_only?(before, stepped)),
        "#{before.config.me} heard #{from} of the data #{said}, and its record of #{from} names #{held}",
      )

    _ -> ok()
  end
end

# The node is as it was, and counted the message that it dropped.
def counted_only?(before: Core.Node, stepped: Core.Stepped) -> Bool
  (
    stepped.node.refused == before.refused + 1 and
    stepped.node.with(refused: before.refused) == before.with(resume: none)
  )
end

# The step has no effect, but for the one `Apply` of the replay that the first step of a node that came back puts in:
# the entries after the base that its state machine is at, up to its commit index.
def replay_only?(before: Core.Node, stepped: Core.Stepped) -> Bool
  stepped.effects.empty? or replayed_by?(before, stepped.effects)
end

def replayed_by?(before: Core.Node, effects: List[Core.Effect]) -> Bool
  case before.resume
    some(at) -> effects == [Core.Effect.Apply(Log.from(before.log, at + 1).take(before.commit_index - at))]
    none -> false
  end
end

## The uid of the record that a node holds under a name, empty when it holds none or the record has none. A member that
## left is the one of the list before its removal, and trusted by nobody when no list held it: `LEFT_UNKNOWN`.
def held_uid(h: History, node: Core.Node, name: String) -> String
  case record_of(node.members, name)
    some(member) -> member.uid
    none ->
      if node.progress.has_key?(name)
        left_record(h, node, name).map(->(member) { member.uid }).unwrap_or(LEFT_UNKNOWN)
      else
        ""
      end
  end
end

## The record that the list before the last entry that removed `name` held, from the log of the node and what the run
## committed below it (a snapshot cut it): none when no entry removed it or a later one added it again. The log of a
## leader that does not know of a later term may differ from what the run committed above its own commit.
def left_record(h: History, node: Core.Node, name: String) -> Optional[Types.Member]
  current = Types.voters(h.initial)
  found: Optional[Types.Member] = none
  for entry in h.committed.take(Log.base_index(node.log)) + Log.to_list(node.log)
    if entry.kind == Types.EntryKind.Config
      following = decoded(entry).unwrap_or(current)
      if listed?(following, name)
        found = none
      elsif listed?(current, name)
        found = record_of(current, name)
      end

      current = following
    end
  end

  found
end

## What a leader keeps of each member that left (`Progress.record`) is the record that `left_record` reads from the entries.
def recorded(h: History, node: Core.Node) -> Result[Void]
  for name in node.progress.keys
    if not listed?(node.members, name)
      try must(
        node.progress[name].record == left_record(h, node, name),
        "#{node.config.me} keeps #{node.progress[name].record} for #{name}, which left from #{left_record(h, node, name)}",
      )
    end
  end

  ok()
end

## A request whose last entry is later than the last one of the log of the node, or of the same term and further on.
def heard_ahead?(node: Core.Node, message: Rpc.Message) -> Bool
  case message
    Rpc.Message.Request(request) ->
      later = request.last_log_term > Log.last_term(node.log)
      longer = request.last_log_term == Log.last_term(node.log) and request.last_log_index > Log.last_index(node.log)
      node.role != Core.Role.Leader and (later or longer)

    _ -> false
  end
end

## A vote, an ack or a request that a node sends says the uid of its own data, as the others take it for the proof that
## it is who the name says.
def signed(uid: String, stepped: Core.Stepped) -> Result[Void]
  for effect in stepped.effects
    try says(uid, stepped.node.config.me, effect)
  end

  ok()
end

def says(uid: String, me: String, effect: Core.Effect) -> Result[Void]
  case effect
    Core.Effect.Send(to, message) ->
      said = claimed(message).unwrap_or(uid)
      must(said == uid, "#{me} sent #{to} a message of the data #{said}, and its own is #{uid}")

    _ -> ok()
  end
end

## A node asks for votes only by a record that names its own data: the data of its disk in a list of its log or of its
## snapshot, or the options when the disk is the one that the run started with (their records have no uid). A node that
## took the name of another disk, and replays the lists that held that one, is not that member, whatever the lists say.
def campaigning(uid: String, started: Bool, stepped: Core.Stepped) -> Result[Void]
  asking = stepped.effects.any?(
    ->(effect) {
      case effect
        Core.Effect.Send(_, Rpc.Message.Request(_)) -> true
        _ -> false
      end
    },
  )

  node = stepped.node
  lists: List[List[Types.Member]] = Log.of_kind(node.log, Types.EntryKind.Config).map(
    ->(entry) { Members.read(entry).unwrap_or([]) },
  )

  snapshot = node.snapshot.map(->(snapshot) { snapshot.members }).unwrap_or([])
  named = ([snapshot] + lists).any?(
    ->(members) { members.any?(->(member) { member.name == node.config.me and member.uid == uid }) },
  )

  must(not asking or started or named, "#{node.config.me} asks for votes, and no list names its data #{uid}")
end

## One vote is counted by one candidate in a term: the voter of data that a candidate counted for a term is counted by no
## other candidate in it, which is what a node that votes twice in a term (after it lost its disk) would make happen. The
## data is in the key because a name that is removed and added again is other data, and a legal run counts the old one
## for a candidate and the new one for another in a term: the first of them would lack the committed removal, and the
## new data is counted only by a record that a committed addition made, so the one leader of a term (`leading`) still
## covers it.
def counting(h: History, before: Core.Node, stepped: Core.Stepped, input: Core.Input) -> Result[History]
  case input
    Core.Input.Received(from, Rpc.Message.Voted(reply)) ->
      case before.role
        Core.Role.Candidate(votes) if not votes.include?(from) and won_vote?(stepped.node, from, before.term) ->
          at = "#{from}/#{reply.uid}/#{before.term}"
          me = before.config.me
          try must(
            h.counted.get(at, me) == me,
            "#{h.counted.get(at, "")} and #{me} both counted the vote of #{from} in term #{before.term}",
          )

          ok(h.with(counted: h.counted.put(at, me)))

        _ -> ok(h)
      end

    _ -> ok(h)
  end
end

## A member that does not vote, and that no uncommitted change took out of the voters, starts an election only after it
## refused a voter for a log behind its own, since the last leader that it heard (thesis 4.2.2: it is the one that the
## group may need, as its log may be the only one that can win). The run reads the refusal from what the node sent, and
## the leader it heard from the message that made it a follower, so that the rule is not the one of the core.
def leave(h: History, i: Int, before: Core.Node, stepped: Core.Stepped, input: Core.Input) -> Result[History]
  node = stepped.node
  me = node.config.me
  case input
    Core.Input.Tick(_) ->
      campaign = node.term == before.term + 1 and node.voted_for == some(me) and node.role != Core.Role.Follower(none)
      if campaign
        try must(not other_data?(before), "#{me} asked for votes, and its record names other data than its own")
      end

      if campaign and not needed?(before)
        try must(h.outpaced[i], "#{me} asked for votes as a member that does not vote, and refused no voter before")
      end

      # The leave is for one election: the next needs another request of a voter that it refuses.
      ok(h.with(outpaced: h.outpaced.set(i, h.outpaced[i] and not campaign)))

    Core.Input.Received(from, message) ->
      cleared = node.term > before.term or hears_leader?(node, from, message)
      refused = before.role != Core.Role.Leader and snubbed?(before, stepped, from, message)
      ok(h.with(outpaced: h.outpaced.set(i, refused or (h.outpaced[i] and not cleared))))

    _ -> ok(h)
  end
end

## A candidate counts only the votes of the voters of its own members: a member that does not vote asks for votes and
## counts none of its own, and a vote of a node that is no voter of its list counts for nothing. `majority` checks the
## votes that the voters gave, and this one what the candidate counted.
def ballots(stepped: Core.Stepped) -> Result[Void]
  node = stepped.node
  case node.role
    Core.Role.Candidate(votes) ->
      for name in votes
        try must(
          voter_named?(node.members, name),
          "#{node.config.me} counts the vote of #{name}, which is no voter of #{Types.names(node.members)}",
        )
      end

      ok()

    _ -> ok()
  end
end

## The state machine of the simulator is the entries that it was handed, and its snapshot their `Term` bytes.
def snapshot_of(entries: List[Types.Entry], term: Int, members: List[Types.Member]) -> Types.Snapshot
  Types.Snapshot(
    index: entries.size,
    term: term,
    members: members,
    bytes: Term.encode(State(entries: entries)).unwrap!,
    machine_version: version_after(entries),
  )
end

## The version of the group after `entries`, which are the first ones of a log.
def version_after(entries: List[Types.Entry]) -> Int = Versions.logged(Log.append(Log.empty(), entries), none)

def restored(snapshot: Types.Snapshot) -> Result[List[Types.Entry]]
  state = try Term.decode(snapshot.bytes, State)
  ok(state.entries)
end

## Whether `disk` has the entry in its log, or has a snapshot that replaced it: the snapshot covers only committed
## entries, so counting the base as holding them is what durability means once the log is cut.
def holds?(disk: Core.Saved, entry: Types.Entry) -> Bool
  Log.entry_at(disk.log, entry.index) == some(entry) or Log.base_index(disk.log) >= entry.index
end

## The reads of node `i`. A read is asked of a node with `Read(id)`: it is in flight until a step of the node says
## `ReadReady`, `ReadFailed` or `Deposed`, or until the shell gives it up with `Abandon`. A read that is ready is of a
## node that leads in the term that it was asked in, and shows at least what the run had committed when it was asked
## (linearizability: every command that was answered before is in the state that the read is made on), and no more than
## the node has committed. A node that stops leading says `Deposed` once, and holds no read after it, so a leader
## that was deposed answers nothing.
def reading(
  h: History,
  names: List[String],
  i: Int,
  before: Core.Node,
  input: Core.Input,
  stepped: Core.Stepped,
) -> Result[History]
  node = stepped.node
  current = h
  case input
    Core.Input.Read(id) ->
      current = h.with(reads: h.reads.put(read_key(i, id), Mark(term: before.term, floor: h.committed.size)))

    Core.Input.Abandon(ids) ->
      current = h.with(reads: ids.reduce(h.reads, ->(kept, id) { kept.delete(read_key(i, id)) }))

    _ -> nil
  end

  for effect in stepped.effects
    case effect
      Core.Effect.ReadReady(id, index) ->
        mark = try current.reads
          .get(read_key(i, id))
          .to_result("#{names[i]} answered read #{id}, which it does not hold")

        try must(
          node.role == Core.Role.Leader and node.term == mark.term,
          "#{names[i]} answered read #{id}, asked in term #{mark.term}, as #{node.role} of term #{node.term}",
        )

        try must(
          index >= mark.floor,
          "#{names[i]} answered read #{id} at #{index}, when the run had committed #{mark.floor} before it was asked",
        )

        try must(index <= node.commit_index, "#{names[i]} answered read #{id} at #{index}, past its commit index")
        current = current.with(reads: current.reads.delete(read_key(i, id)))

      Core.Effect.ReadFailed(id, _) ->
        try must(current.reads.has_key?(read_key(i, id)), "#{names[i]} failed read #{id}, which it does not hold")
        current = current.with(reads: current.reads.delete(read_key(i, id)))

      Core.Effect.Deposed -> current = current.with(reads: dropped(current.reads, i))
      _ -> next
    end
  end

  stopped = before.role == Core.Role.Leader and node.role != Core.Role.Leader
  said = stepped.effects.select(->(effect) { effect == Core.Effect.Deposed }).size
  try must(said == deposals(stopped), "#{names[i]} said Deposed #{said} times, and stopped leading: #{stopped}")
  ok(current)
end

## The two logs have the same entries up to `upto`, those that both still hold: a snapshot replaced the others, and
## they were committed.
def same_entries(a: Log.Log, b: Log.Log, upto: Int) -> Bool
  low = max(Log.base_index(a), Log.base_index(b)) + 1
  (low..upto).all?(->(k) { Log.entry_at(a, k) == Log.entry_at(b, k) })
end

## A vote is kept with the log of the voter at that moment, which is what the election restriction compares.
def voting(h: History, i: Int, node: Core.Node) -> Result[History]
  case node.voted_for
    none -> ok(h)
    some(candidate) ->
      at = vote_key(i, h.wipes[i], node.term)
      try must(
        h.votes.get(at, candidate) == candidate,
        "#{node.config.me} voted for #{h.votes.get(at, candidate)} and for #{candidate} in term #{node.term}",
      )

      ok(h.with(votes: h.votes.put(at, candidate), vote_logs: h.vote_logs.put(at, h.vote_logs.get(at, node.log))))
  end
end

## Election Safety, and at the moment of the win the election restriction: the log of the leader is at least as up to
## date as the log that each member that voted for it had when it voted, and it has the votes of a majority of the
## voters of its own members. A new leader also has Leader Completeness.
## A command that a client was told of is an entry that was accepted and committed: `commits` makes the committed one
## the command that was given, so that completeness covers the acknowledged commands too.
def leading(h: History, names: List[String], node: Core.Node) -> Result[History]
  case node.role
    Core.Role.Leader ->
      try must(
        h.leaders.get(node.term, node.config.me) == node.config.me,
        "#{h.leaders.get(node.term, "")} and #{node.config.me} lead term #{node.term}",
      )

      if h.leaders.key?(node.term)
        ok(h)
      else
        try voters_older(h, names, node)
        try complete(h, node)
        try majority(h, names, node)
        ok(h.with(leaders: h.leaders.put(node.term, node.config.me)))
      end

    Core.Role.Follower(_) -> ok(h)
    Core.Role.Candidate(_) -> ok(h)
  end
end

private

# A member that does not vote, of its own data, and that leads: it was elected with the votes of the voters of its list
# (`majority`), and
# steps down in the step that commits an entry of its term (`commits`), so it is never seen leading after it.
def elected_outside?(leader: Core.Node) -> Bool
  (
    listed?(leader.members, leader.config.me) and
    not other_data?(leader) and
    Log.term_at(leader.log, leader.commit_index) != some(leader.term)
  )
end

# The record of the node's own name has a uid and it is not the node's: the node is not that member.
def other_data?(node: Core.Node) -> Bool
  case record_of(node.members, node.config.me)
    some(member) -> not member.uid.empty? and member.uid != node.config.uid
    none -> false
  end
end

# A node that is a voter of the list that its log has committed, or of one that a change that is not committed holds
# (a member that is taken out by it may be needed until it commits).
def needed?(node: Core.Node) -> Bool
  entries = Log.of_kind(node.log, Types.EntryKind.Config)
  lists = [folded(started_from(node), entries.select(->(entry) { entry.index <= node.commit_index }))]
  for entry in entries.select(->(entry) { entry.index > node.commit_index })
    lists = lists.push(decoded(entry).unwrap_or([]))
  end

  lists.any?(->(members) { voter_named?(members, node.config.me) })
end

# The step that a message made a follower of its sender, in the term of both.
def hears_leader?(node: Core.Node, from: String, message: Rpc.Message) -> Bool
  case message
    Rpc.Message.Append(append) -> append.term == node.term and node.role == Core.Role.Follower(some(from))
    Rpc.Message.Install(install) -> install.term == node.term and node.role == Core.Role.Follower(some(from))
    _ -> false
  end
end

# A member that does not vote answered a voter of its members, in the voter's term, with a refusal, and its own log is
# later than the last entry that the request says.
def snubbed?(before: Core.Node, stepped: Core.Stepped, from: String, message: Rpc.Message) -> Bool
  case message
    Rpc.Message.Request(request) ->
      refused = stepped.effects.any?(
        ->(effect) {
          case effect
            Core.Effect.Send(to, Rpc.Message.Voted(reply)) ->
              to == from and not reply.granted and reply.term == request.term
            _ -> false
          end
        },
      )

      later = Log.last_term(before.log) > request.last_log_term
      longer = (
        Log.last_term(before.log) == request.last_log_term and
        Log.last_index(before.log) > request.last_log_index
      )

      (
        refused and
        (later or longer) and
        voter_named?(before.members, from) and
        listed?(before.members, before.config.me) and
        not voter_named?(before.members, before.config.me)
      )

    _ -> false
  end
end

# The entry of its log that took the leader out of the voters is above what it has learned of the commits. A leader
# that was cut off may lead on after the run has committed its removal, as it has not learned it: the one that the run
# has committed with in its term has, and is held to what the run committed. One that no entry took out (it never was
# a voter, or its snapshot has it out) has no such entry.
def led_out?(h: History, leader: Core.Node) -> Bool
  me = leader.config.me
  current = started_from(leader)
  out = 0
  for entry in Log.of_kind(leader.log, Types.EntryKind.Config)
    following = decoded(entry).unwrap_or(current)
    out = taken_out(out, entry.index, voter_named?(current, me), voter_named?(following, me))
    current = following
  end

  out > known_commits(h, leader)
end

def taken_out(out: Int, index: Int, was: Bool, stays: Bool) -> Int
  if stays
    0
  elsif was
    index
  else
    out
  end
end

def capped(h: History, node: Core.Node, to: String, last: Int) -> Result[Void]
  name = node.config.me
  entries = h.committed.take(Log.base_index(node.log)) + Log.to_list(node.log)
  case removal(Types.voters(h.initial), entries, to)
    some(entry) ->
      must(last <= entry.index, "#{name} sent #{to}, which the entry #{entry.index} removed, the log up to #{last}")

    none -> error("#{name} sent the log up to #{last} to #{to}, which is no member and which no entry removed")
  end
end

def listed?(members: List[Types.Member], name: String) -> Bool = members.any?(->(member) { member.name == name })

def leaving(found: Optional[Types.Entry], entry: Types.Entry, was: Bool, stays: Bool) -> Optional[Types.Entry]
  if stays
    none
  elsif was
    some(entry)
  else
    found
  end
end

# The leader that this step stepped down from, in its own term, and that was no voter of its members: its removal.
def retired_in_term(before: Core.Node, after: Core.Node) -> Bool
  before.role == Core.Role.Leader and after.term == before.term and not leads_as_voter?(before)
end

# A leader counts the voters that it had when the step began: a step that commits may append the promotion of a member,
# which counts from the next one.
def committer(before: Core.Node, after: Core.Node) -> Core.Node
  if before.role == Core.Role.Leader
    before
  else
    after
  end
end

# The entry that the target of a promotion names is on the disk of the member, as the run has it. A member whose data
# was wiped after it said it had the entry is made a voter by what its old data said: the leader cannot hear the new,
# and the group does not count on it (a wipe leaves a majority of its voters, `Sim.Act.Wipe`), so its disk is
# not looked
# at.
def promotion(
  h: History,
  names: List[String],
  leader: Core.Node,
  disks: List[Core.Saved],
  was: Optional[Types.Member],
  now: Types.Member,
) -> Result[Void]
  case was
    some(old) if old.membership == Types.Membership.Promotable and now.membership == Types.Membership.Voter ->
      target = try old.target.to_result("#{now.name} was made a voter and was never given a target")
      try must(now.target == old.target, "#{now.name} was made a voter with another target")
      entry = try as_run_has_it(h, leader, target).to_result(
        "#{leader.config.me} promoted #{now.name} to a target #{target} that no entry has",
      )

      at = try names.index(now.name).to_result("unknown member #{now.name}")
      must(
        lost?(h, at, now) or holds?(disks[at], entry),
        "#{leader.config.me} made #{now.name} a voter before its disk held the entry at its target #{target}",
      )

    _ -> ok()
  end
end

def as_run_has_it(h: History, leader: Core.Node, index: Int) -> Optional[Types.Entry]
  if index <= h.committed.size
    some(h.committed[index - 1])
  else
    Log.entry_at(leader.log, index)
  end
end

# A node that lost its disk may have acked an entry that its leader counted after: the data that acked it is gone, and
# the node is not counted any more (`stranger`). Such an entry is held by fewer disks than its quorum has
# members, which is what a wipe costs; `Sim.wipeable?` keeps it to nodes that the committed entries before it did not
# need. Only the entry that a lost disk held is excused, the entry itself and not its index: a divergent tail was never
# the entry that the quorum counted.
def acked_lost?(h: History, j: Int, entry: Types.Entry) -> Bool
  not h.lost[j].empty? and h.lost[j].any?(->(disk) { holds?(disk, entry) })
end

def vote_key(i: Int, wipes: Int, term: Int) -> String = "#{i}/#{wipes}/#{term}"

# The votes of node `j` in a term that its data can have given to the leader: the disk that the record of the leader
# names, or any that it has had when the record has no uid.
def vote_keys(h: History, names: List[String], leader: Core.Node, j: Int) -> List[String]
  held = record_of(leader.members, names[j]).map(->(member) { member.uid }).unwrap_or("")
  data = (0..h.wipes[j]).select(->(wipes) { held.empty? or held == uid_of(j, wipes) })
  data.map(->(wipes) { vote_key(j, wipes, leader.term) })
end

def claimed(message: Rpc.Message) -> Optional[String]
  case message
    Rpc.Message.Request(request) -> some(request.uid)
    Rpc.Message.Voted(reply) -> some(reply.uid)
    Rpc.Message.Appended(reply) -> some(reply.uid)
    Rpc.Message.Installed(reply) -> some(reply.uid)
    Rpc.Message.Append(_) -> none
    Rpc.Message.Install(_) -> none
    Rpc.Message.Forward(_) -> none
    Rpc.Message.Forwarded(_) -> none
  end
end

# The step took the vote of `from` in the term: the candidate holds it, or leads on it.
def won_vote?(after: Core.Node, from: String, term: Int) -> Bool
  case after.role
    Core.Role.Candidate(votes) -> after.term == term and votes.include?(from)
    Core.Role.Leader -> after.term == term
    Core.Role.Follower(_) -> false
  end
end

def record_of(members: List[Types.Member], name: String) -> Optional[Types.Member]
  case members.find(->(member) { member.name == name })
    ok(member) -> some(member)
    error(_) -> none
  end
end

# The `Config` entries of a log hold lists of members that follow one another by one change: the first one from the
# members that the log starts from (the snapshot's, else the options'; none when the log keeps entries from before its
# snapshot), the others from the one before. A `Config` entry that does not hold members fails with its own message.
def steps(name: String, node: Core.Node) -> Result[Void]
  entries = Log.of_kind(node.log, Types.EntryKind.Config)
  lists: List[List[Types.Member]] = []
  for entry in entries
    case decoded(entry)
      ok(members) -> lists = lists.push(members)
      error(e) -> return error("#{name} has a config entry at #{entry.index} that does not hold members: #{e.message}")
    end
  end

  covered = node.snapshot.map(->(snapshot) { snapshot.index }).unwrap_or(0)
  # A node that is joining knows no members until its first `Config` entry, which may list any group.
  start = started_from(node)
  chain = with_base(start, lists, not start.empty? and (entries.empty? or entries[0].index > covered))
  for k in 1...chain.size
    try must(
      differing(chain[k - 1], chain[k]) == 1,
      "#{name} has a change of the members from #{chain[k - 1]} to #{chain[k]}, which is not one member",
    )
  end

  ok()
end

# A snapshot holds the members that the run had committed at its index.
def snapshot_held(h: History, name: String, after: Core.Node) -> Result[Void]
  case after.snapshot
    some(snapshot) ->
      try must(
        snapshot.index <= h.committed.size,
        "#{name} holds a snapshot at #{snapshot.index}, and the run had committed #{h.committed.size}",
      )

      expected = members_after(h.committed, snapshot.index, after.config.members)
      must(
        snapshot.members == expected,
        "#{name} holds a snapshot at #{snapshot.index} with the members #{snapshot.members}, not #{expected}",
      )

    none -> ok()
  end
end

# The last list of members of the `Config` entries, in their order, or `from` when none holds one.
def folded(from: List[Types.Member], entries: List[Types.Entry]) -> List[Types.Member]
  current = from
  for entry in entries
    if entry.kind == Types.EntryKind.Config
      current = decoded(entry).unwrap_or(current)
    end
  end

  current
end

# The members that the log of a node starts from: those of its snapshot, else the ones of its options, none for a node
# that is joining.
def started_from(node: Core.Node) -> List[Types.Member]
  held = node.snapshot.map(->(snapshot) { snapshot.members }).unwrap_or([])
  if not held.empty?
    held
  elsif node.config.joining
    []
  else
    Types.voters(node.config.members)
  end
end

def with_base(from: List[Types.Member], lists: List[List[Types.Member]], known: Bool) -> List[List[Types.Member]]
  if known
    [from] + lists
  else
    lists
  end
end

# How many changes make `before` into `after`: the names that are in one only, and those in both with another record.
# Written on purpose in another way than `Members.differing` (a sum of three sets), so that the rule of the core and
# the one that checks it do not share a mistake.
def differing(before: List[Types.Member], after: List[Types.Member]) -> Int
  was = Types.names(before)
  now = Types.names(after)
  added = now.select(->(name) { not was.include?(name) })
  removed = was.select(->(name) { not now.include?(name) })
  altered = now.select(->(name) { was.include?(name) and record(before, name) != record(after, name) })
  added.size + removed.size + altered.size
end

def record(members: List[Types.Member], name: String) -> Types.Member = members.select(->(m) { m.name == name })[0]

def read_key(i: Int, id: Int) -> String = "#{i}/#{id}"

def deposals(stopped: Bool) -> Int
  if stopped
    1
  else
    0
  end
end

def dropped(reads: Map[String, Mark], i: Int) -> Map[String, Mark]
  reads.keys.select(->(at) { not mine?(at, i) }).reduce({}, ->(kept, at) { kept.put(at, reads[at]) })
end

def mine?(at: String, i: Int) -> Bool = at.start_with?("#{i}/")

def key(index: Int, term: Int) -> String = "#{index}/#{term}"

def taken?(stepped: Core.Stepped, from: String, append: Rpc.AppendEntries) -> Bool
  refused = stepped.effects.any?(
    ->(effect) {
      case effect
        Core.Effect.Send(to, Rpc.Message.Appended(reply)) -> to == from and not reply.success
        _ -> false
      end
    },
  )

  append.term == stepped.node.term and stepped.node.role != Core.Role.Leader and not refused
end

def hearing_key(node: String, term: Int, leader: String) -> String = "#{node}/#{term}/#{leader}"

def max(a: Int, b: Int) -> Int
  if a > b
    a
  else
    b
  end
end

# It is built from the log of the node itself, so it checks the span of the commit; the real guard on the entries is
# `applying`, which compares them with the log of the node.
def expected_applies(log: Log.Log, before: Int, after: Int) -> List[Core.Effect]
  if after > before
    [Core.Effect.Apply(Log.from(log, before + 1).take(after - before))]
  else
    []
  end
end

# What a step that commits did for the state machine: the entries that it committed are `Apply`, in order, after the
# replay of a node that came back, or the commit is a snapshot that the node restored, with no entry (not even the
# replay, which the snapshot replaces).
def applied_as_committed(name: String, before: Core.Node, stepped: Core.Stepped) -> Result[Void]
  node = stepped.node
  applies = stepped.effects.select(
    ->(effect) {
      case effect
        Core.Effect.Apply(_) -> true
        _ -> false
      end
    },
  )

  restores = stepped.effects.select(
    ->(effect) {
      case effect
        Core.Effect.Restore(_) -> true
        _ -> false
      end
    },
  )

  if restores.empty?
    must(
      applies == replayed(node.log, before) + expected_applies(node.log, before.commit_index, node.commit_index),
      "#{name} applied #{applies} for the commit from #{before.commit_index} to #{node.commit_index}",
    )
  else
    must(
      applies.empty? and node.commit_index == Log.base_index(node.log) and node.commit_index > before.commit_index,
      "#{name} restored a snapshot and went from commit #{before.commit_index} to #{node.commit_index}",
    )
  end
end

# The entries between the snapshot and the commit index that a node recovered with, applied by its first step.
def replayed(log: Log.Log, before: Core.Node) -> List[Core.Effect]
  case before.resume
    some(at) -> expected_applies(log, at, before.commit_index)
    none -> []
  end
end

def given(h: History, entry: Types.Entry) -> Result[Void]
  taken = h.accepted.get(key(entry.index, entry.term), entry)
  must(
    taken.kind == entry.kind and taken.data == entry.data,
    "the #{taken.kind.name} accepted at #{entry.index} of term #{entry.term} was committed as another",
  )
end

def taking(h: History, kind: Types.EntryKind, data: Bytes, stepped: Core.Stepped) -> History
  taken = h.accepted
  for effect in stepped.effects
    case effect
      Core.Effect.Accepted(index, term) ->
        taken = taken.put(key(index, term), Types.Entry(index: index, term: term, kind: kind, data: data))

      _ -> next
    end
  end

  h.with(accepted: taken)
end

# A leader has what was committed in the terms before its own, and not what a later term committed while the votes that
# elect it were on their way.
def complete(h: History, leader: Core.Node) -> Result[Void]
  before = h.committed.take_while(->(entry) { entry.term < leader.term })
  base = Log.base_index(leader.log)
  must(
    Log.last_index(leader.log) >= before.size and
    (base == 0 or base > before.size or Log.base_term(leader.log) == before[base - 1].term) and
    ((base + 1)..before.size).all?(->(k) { Log.entry_at(leader.log, k) == some(before[k - 1]) }),
    "#{leader.config.me} leads term #{leader.term} without all that was committed",
  )
end

def voters_older(h: History, names: List[String], leader: Core.Node) -> Result[Void]
  for j in 0...names.size
    for at in vote_keys(h, names, leader, j)
      voted = h.votes.get(at, "") == leader.config.me
      try must(
        not voted or not newer?(h.vote_logs.get(at, leader.log), leader.log),
        "#{leader.config.me} won over a newer log of node #{j}",
      )
    end
  end

  ok()
end

# The leader won the votes of a majority of the voters of its own list of members, itself counted.
def majority(h: History, names: List[String], leader: Core.Node) -> Result[Void]
  voters = voters_of(names, leader)
  won = voters.select(
    ->(j) { vote_keys(h, names, leader, j).any?(->(at) { h.votes.get(at, "") == leader.config.me }) },
  )

  must(
    won.size * 2 > voters.size,
    "#{leader.config.me} leads term #{leader.term} with the votes of #{won.size} of the #{voters.size} voters",
  )
end

# The log `a` is more up to date than `b`: a later last term, or the same one and more entries.
def newer?(a: Log.Log, b: Log.Log) -> Bool
  (
    Log.last_term(a) > Log.last_term(b) or
    (Log.last_term(a) == Log.last_term(b) and Log.last_index(a) > Log.last_index(b))
  )
end
