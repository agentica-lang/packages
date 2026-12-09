## The rules that a run must keep, checked after every step by the small cluster of `cluster.agc` and by the simulator
## of `sim.agc`: the five of Figure 3 of the Raft paper (Election Safety, Leader Append-Only, Log Matching, Leader
## Completeness, State Machine Safety) and those that the disk and the shell add. Each check says what broke, with the
## names of the nodes, as an `error`, so that `prop` can shrink the run.
##
## What a rule needs from the past of the run is in a `History`, which the caller keeps next to its nodes. The checks
## are pure: they read the nodes and the disks that they are given and never change them.

import Core from "../src/core/core"
import Log from "../src/core/log"
import Rpc from "../src/core/rpc"
import Types from "../src/types"

## The history of a run, not of a node. `leaders` maps a term to its leader, `votes` maps "node/term" to the member
## voted for and `vote_logs` to the log of the voter when it voted. `reads` are the reads that nodes were asked for and
## have not answered or failed, by "node/id". `committed` is the one sequence of entries that the
## run has committed: a node that commits another entry at an index of it breaks State Machine Safety. `accepted` has
## the commands that a leader took, by "index/term", and `applied` the entries that each node has handed to its state
## machine since it last started. `heard` is the highest index that an AppendEntries that the node took in the term
## vouched for, by "node/term/leader".
struct History
  leaders: Map[Int, String]
  votes: Map[String, String]
  vote_logs: Map[String, Log.Log]
  committed: List[Types.Entry]
  accepted: Map[String, Types.Entry]
  applied: List[List[Types.Entry]]
  heard: Map[String, Int]
  reads: Map[String, Mark]
end

## What a read of a node needs from the moment it was asked: the term of the node, and how many entries the run had
## committed, which the read must show.
struct Mark
  term: Int
  floor: Int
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
  )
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
      Log.to_list(after.log).take(Log.last_index(before.log)) == Log.to_list(before.log),
      "#{after.config.me} changed its log as the leader of term #{after.term}",
    )
  else
    ok()
  end
end

## Log Matching: two logs that have the same term at an index have the same entries up to it. The highest such index
## says it for every lower one. Checked for the node `i` against each of the others, when its log has changed.
def log_matching(nodes: List[Core.Node], i: Int) -> Result[Void]
  mine = nodes[i].log
  for j in 0...nodes.size
    theirs = nodes[j].log
    same = (1..min(Log.last_index(mine), Log.last_index(theirs))).select(
      ->(k) { Log.term_at(mine, k) == Log.term_at(theirs, k) },
    )

    if not same.empty?
      top = same[same.size - 1]
      try must(
        Log.to_list(mine).take(top) == Log.to_list(theirs).take(top),
        "#{nodes[i].config.me} and #{nodes[j].config.me} have the same term at #{top} and different entries before",
      )
    end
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
    _ -> h
  end
end

## A message that leaves a node after a step: a reply that vouches for entries is not sent before they are on the disk,
## nor for entries that the leader did not send it in this term, a granted vote is a vote that the node holds in its
## term, and an AppendEntries is not over the batch.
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
        Log.to_list(disk.log).take(reply.match_index) == Log.to_list(node.log).take(reply.match_index) and
        Log.last_index(disk.log) >= reply.match_index,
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

    Rpc.Message.Append(append) -> must(append.entries.size <= batch, "a message with #{append.entries.size} entries")
    _ -> ok()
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
  applied = stepped.effects.select(
    ->(effect) {
      case effect
        Core.Effect.Apply(_) -> true
        _ -> false
      end
    },
  )

  try must(
    applied == expected_applies(node.log, before.commit_index, node.commit_index),
    "#{name} applied #{applied} for the commit from #{before.commit_index} to #{node.commit_index}",
  )

  if before.role == Core.Role.Leader and node.role == Core.Role.Leader and node.commit_index > before.commit_index
    try must(
      Log.term_at(node.log, node.commit_index) == some(node.term),
      "#{name} committed #{node.commit_index} of term #{Log.term_at(node.log, node.commit_index)} in #{node.term}",
    )
  end

  # What a node has committed is cut only with its log, and a commit index that moves is a new check below.
  return ok(h) if node.commit_index == before.commit_index and node.log == before.log

  prefix = Log.to_list(node.log).take(node.commit_index)
  try must(
    prefix.size == node.commit_index,
    "#{name} committed #{node.commit_index} and does not have so many entries",
  )

  shared = min(prefix.size, h.committed.size)
  try must(
    prefix.take(shared) == h.committed.take(shared),
    "#{name} has committed #{prefix.take(shared)} and the run had committed #{h.committed.take(shared)}",
  )

  for k in (before.commit_index + 1)..node.commit_index
    held = disks.select(->(disk) { Log.entry_at(disk.log, k) == some(prefix[k - 1]) }).size
    try must(held * 2 > names.size, "#{name} committed #{k} with it on the disk of #{held} of #{names.size}")
    try given(h, prefix[k - 1])
  end

  if prefix.size > h.committed.size
    ok(h.with(committed: prefix))
  else
    ok(h)
  end
end

## The commit of a majority holds on the disks for ever: when a disk has cut its log, every committed entry is still on
## the disks of a majority.
def durable(h: History, disks: List[Core.Saved]) -> Result[Void]
  for entry in h.committed
    held = disks.select(->(disk) { Log.entry_at(disk.log, entry.index) == some(entry) }).size
    try must(
      held * 2 > disks.size,
      "the committed entry #{entry.index} of term #{entry.term} is on the disk of #{held} of #{disks.size}",
    )
  end

  ok()
end

## The command that a leader took at `index` of `term` is what was committed there.
def accepting(h: History, data: Bytes, stepped: Core.Stepped) -> History
  taken = h.accepted
  for effect in stepped.effects
    case effect
      Core.Effect.Accepted(index, term) ->
        entry = Types.Entry(index: index, term: term, kind: Types.EntryKind.Command, data: data)
        taken = taken.put(key(index, term), entry)
      _ -> next
    end
  end

  h.with(accepted: taken)
end

## What the state machine of node `i` has been handed: the entries of `Apply` are those of the log of the node of the
## same step, in order from where the machine was, and the sequences of two nodes are always one a prefix of the other.
def applying(h: History, names: List[String], i: Int, stepped: Core.Stepped) -> Result[History]
  mine = h.applied[i]
  for effect in stepped.effects
    case effect
      Core.Effect.Apply(entries) ->
        try must(
          Log.to_list(stepped.node.log).drop(mine.size).take(entries.size) == entries,
          "#{names[i]} was handed #{entries.map(->(entry) { entry.index })} after #{mine.size} entries",
        )

        mine = mine + entries
      _ -> next
    end
  end

  return ok(h) if mine.size == h.applied[i].size

  for j in 0...names.size
    shared = min(mine.size, h.applied[j].size)
    try must(
      mine.take(shared) == h.applied[j].take(shared),
      "#{names[i]} and #{names[j]} applied different commands in the first #{shared}",
    )
  end

  ok(h.with(applied: h.applied.set(i, mine)))
end

## A node that starts again hands its state machine the entries from the first, and has lost the reads it held.
def restarted(h: History, i: Int) -> History = h.with(applied: h.applied.set(i, []), reads: dropped(h.reads, i))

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

## A vote is kept with the log of the voter at that moment, which is what the election restriction compares.
def voting(h: History, i: Int, node: Core.Node) -> Result[History]
  case node.voted_for
    none -> ok(h)
    some(candidate) ->
      at = "#{i}/#{node.term}"
      try must(
        h.votes.get(at, candidate) == candidate,
        "#{node.config.me} voted for #{h.votes.get(at, candidate)} and for #{candidate} in term #{node.term}",
      )

      ok(h.with(votes: h.votes.put(at, candidate), vote_logs: h.vote_logs.put(at, h.vote_logs.get(at, node.log))))
  end
end

## Election Safety, and at the moment of the win the election restriction: the log of the leader is at least as up to
## date as the log that each member that voted for it had when it voted. A new leader also has Leader Completeness.
## A command that a client was told of is an entry that was accepted and committed: `commits` makes the committed one
## the command that was given, so that completeness covers the acknowledged commands too.
def leading(h: History, size: Int, node: Core.Node) -> Result[History]
  case node.role
    Core.Role.Leader ->
      try must(
        h.leaders.get(node.term, node.config.me) == node.config.me,
        "#{h.leaders.get(node.term, "")} and #{node.config.me} lead term #{node.term}",
      )

      if h.leaders.key?(node.term)
        ok(h)
      else
        try voters_older(h, size, node)
        try complete(h, node)
        ok(h.with(leaders: h.leaders.put(node.term, node.config.me)))
      end

    Core.Role.Follower(_) -> ok(h)
    Core.Role.Candidate(_) -> ok(h)
  end
end

private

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
    [Core.Effect.Apply(Log.to_list(log).drop(before).take(after - before))]
  else
    []
  end
end

def given(h: History, entry: Types.Entry) -> Result[Void]
  taken = h.accepted.get(key(entry.index, entry.term), entry)
  must(
    taken.data == entry.data,
    "the command accepted at #{entry.index} of term #{entry.term} was committed as another",
  )
end

# A leader has what was committed in the terms before its own, and not what a later term committed while the votes that
# elect it were on their way.
def complete(h: History, leader: Core.Node) -> Result[Void]
  before = h.committed.take_while(->(entry) { entry.term < leader.term })
  must(
    Log.to_list(leader.log).take(before.size) == before,
    "#{leader.config.me} leads term #{leader.term} without all that was committed",
  )
end

def voters_older(h: History, size: Int, leader: Core.Node) -> Result[Void]
  for j in 0...size
    at = "#{j}/#{leader.term}"
    voted = h.votes.get(at, "") == leader.config.me
    try must(
      not voted or not newer?(h.vote_logs.get(at, leader.log), leader.log),
      "#{leader.config.me} won over a newer log of node #{j}",
    )
  end

  ok()
end

# The log `a` is more up to date than `b`: a later last term, or the same one and more entries.
def newer?(a: Log.Log, b: Log.Log) -> Bool
  (
    Log.last_term(a) > Log.last_term(b) or
    (Log.last_term(a) == Log.last_term(b) and Log.last_index(a) > Log.last_index(b))
  )
end
