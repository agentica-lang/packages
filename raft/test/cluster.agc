## A small simulated cluster for the tests of the core: nodes, a network that keeps the messages in flight, a disk for
## each node that takes its time, and the safety rules checked after every step. The full simulator comes in P1.4 and
## replaces this one.

import Core from "../src/core"
import Log from "../src/log"
import Rpc from "../src/rpc"
import Types from "../src/types"

## A step of a run: tick a node by some ticks, deliver, drop or duplicate the message at an index of the network
## (modulo its size), restart a node from what its disk has, let the disk of a node finish its first write, give a node
## a command, or `Settle` for some rounds of a fair network.
enum Op
  Tick(Int, Int)
  Deliver(Int)
  Drop(Int)
  Duplicate(Int)
  Restart(Int)
  Flush(Int)
  Propose(Int)
  Settle(Int)
end

## A message in flight, from and to the index of a node.
struct Flight
  to: Int
  from: Int
  message: Rpc.Message
end

## `saved` is the disk of each node: what the effects `SaveVote` wrote, and what a restart keeps. A `Persist` effect
## waits in `writes` until the disk gets to it (`Flush`), and a restart loses what waits. `leaders` maps a term to its
## leader, `votes` maps "node/term" to the member voted for, `vote_logs` to the log of the voter when it voted, and
## `committed` an index to the entry that a node has committed there: the history of the run, not of the nodes.
## `starts` counts the restarts, which give the entropy of the seed of the new node, `proposals` the commands given, and
## `batch` is the most entries of a message.
struct Cluster
  names: List[String]
  seed: Int
  batch: Int
  starts: Int
  proposals: Int
  nodes: List[Core.Node]
  saved: List[Core.Saved]
  writes: List[List[Core.Effect]]
  wire: List[Flight]
  leaders: Map[Int, String]
  votes: Map[String, String]
  vote_logs: Map[String, Log.Log]
  committed: List[Types.Entry]
end

def config(names: List[String], me: String, seed: Int, batch: Int = 64) -> Core.Config
  Core.Config(me: me, members: names, election_min: 5, election_max: 10, heartbeat: 2, seed: seed, max_entries: batch)
end

def log_of(terms: List[Int]) -> Log.Log
  entries = (0...terms.size).map(
    ->(k) {
      Types.Entry(index: k + 1, term: terms[k], kind: Types.EntryKind.Command, data: Bytes.from_list([k]).unwrap!)
    },
  )

  Log.Log(entries: entries)
end

## Persisted terms are at least the term of the last entry, as in a real node.
def saved_of(terms: List[Int]) -> Core.Saved
  log = log_of(terms)
  Core.Saved(term: Log.last_term(log), voted_for: none, log: log)
end

## `size` nodes named n0, n1, ..., each with the log of the terms in `logs` (sorted), at tick 0, and a silent network.
## Every node has seen the highest term of any log, so that no election is in a term that has entries of its own.
def cluster(size: Int, seed: Int, logs: List[List[Int]]) -> Cluster = batched(size, seed, logs, 64)

## The same, with at most `batch` entries in a message.
def batched(size: Int, seed: Int, logs: List[List[Int]], batch: Int) -> Cluster
  saved = (0...size).map(->(k) { saved_of(logs[k].sort) })
  top = saved.map(->(each) { each.term }).max.unwrap_or(0)
  build(seed, batch, saved.map(->(each) { each.with(term: top) }))
end

## Five logs of terms that a cluster could hold: each is a prefix of one of three branches, a leader of term 1, 2 or 3
## that started from a prefix of the branch before it, so that the same term at an index means the same entries. The
## `shape` is the five numbers that make the branches (the entries of the first, where the second leaves it and its
## own entries, where the third leaves the second and its own), a `hold` is a branch and the length that a node keeps.
def branch_logs(shape: List[Int], holds: List[List[Int]]) -> List[List[Int]]
  one = List.repeat(1, shape[0])
  two = one.take(shape[1]) + List.repeat(2, shape[2])
  three = two.take(shape[3]) + List.repeat(3, shape[4])
  branches = [one, two, three]
  held = holds.map(->(hold) { branches[hold[0]].take(hold[1]) })
  held + List.repeat([], 5 - held.size)
end

## The nodes n0, n1, ... with what each has on its disk, at tick 0, and a silent network.
def build(seed: Int, batch: Int, saved: List[Core.Saved]) -> Cluster
  names = (0...saved.size).map(->(k) { "n#{k}" })
  nodes = (0...saved.size).map(->(k) { Core.recover(config(names, names[k], seed, batch), 0, saved[k]).unwrap! })
  Cluster(
    names: names,
    seed: seed,
    batch: batch,
    starts: 0,
    proposals: 0,
    nodes: nodes,
    saved: saved,
    writes: saved.map(->(_) { [] }),
    wire: [],
    leaders: {},
    votes: {},
    vote_logs: {},
    committed: [],
  )
end

## The ops in order, or the first rule that one of them breaks.
def run(start: Cluster, ops: List[Op]) -> Result[Cluster]
  current = start
  for op in ops
    current = try apply(current, op)
  end

  ok(current)
end

def apply(c: Cluster, op: Op) -> Result[Cluster]
  case op
    Op.Tick(i, dt) -> drive(c, i, Core.Input.Tick(c.nodes[i].now + dt))
    Op.Deliver(k) -> deliver(c, k)
    Op.Drop(k) -> ok(taken(c, k).cluster)
    Op.Duplicate(k) -> ok(duplicated(c, k))
    Op.Restart(i) -> restart(c, i)
    Op.Flush(i) -> flush(c, i)
    Op.Propose(i) -> drive(c.with(proposals: c.proposals + 1), i, Core.Input.Propose(command(c.proposals)))
    Op.Settle(rounds) -> fair(c, rounds)
  end
end

## A fair network and fair disks: every message that is in flight is delivered, in order, with those that it causes,
## and when none is left, the disk of a node does its first write, and so on until nothing is left.
def drain(start: Cluster) -> Result[Cluster]
  current = start
  for _ in 0...2000
    return ok(current) if current.wire.empty? and current.writes.all?(->(waiting) { waiting.empty? })

    if current.wire.empty?
      current = try flush(current, current.writes.find_index(->(waiting) { not waiting.empty? }).unwrap!)
    else
      current = try deliver(current, 0)
    end
  end

  error("the network never went quiet")
end

## The command of the n-th proposal.
def command(n: Int) -> Bytes = Bytes.from_list([n % 256]).unwrap!

## The disk of a node does its first write, and the node is told.
def flush(c: Cluster, i: Int) -> Result[Cluster]
  return ok(c) if c.writes[i].empty?

  case c.writes[i][0]
    Core.Effect.Persist(cut, entries) ->
      disk = c.saved[i]
      kept = Log.Log(entries: disk.log.entries.take(cut.unwrap_or(Log.last_index(disk.log))))
      try must(entries[0].index == Log.last_index(kept) + 1, "#{c.names[i]} wrote entries that do not follow its disk")
      written = c.saved[i].with(log: Log.Log(entries: kept.entries + entries))
      last = entries[entries.size - 1]
      moved = c.with(saved: c.saved.set(i, written), writes: c.writes.set(i, c.writes[i].drop(1)))
      drive(moved, i, Core.Input.Persisted(last.index, last.term))
    _ -> error("a write that is not a Persist")
  end
end

def deliver(c: Cluster, k: Int) -> Result[Cluster]
  t = taken(c, k)
  case t.flight
    none -> ok(c)
    some(f) -> drive(t.cluster, f.to, Core.Input.Received(c.names[f.from], f.message))
  end
end

## `rounds` ticks of every node, each followed by the delivery of what it sent.
def fair(start: Cluster, rounds: Int) -> Result[Cluster]
  current = start
  for _ in 0...rounds
    for i in 0...current.nodes.size
      current = try drain(try apply(current, Op.Tick(i, 1)))
    end
  end

  ok(current)
end

def leaders_now(c: Cluster) -> List[String]
  c.nodes.select(->(node) { node.role == Core.Role.Leader }).map(->(node) { node.config.me })
end

## The shorthands of the tests of single rules: a RequestVote message, a follower `v` of the group v, a, b at tick 0
## with what it saved, a log that has nothing, and whether the effects of a step grant a vote.
def request(term: Int, candidate: String, last_index: Int, last_term: Int) -> Rpc.Message
  Rpc.Message.Request(
    Rpc.RequestVote(term: term, candidate: candidate, last_log_index: last_index, last_log_term: last_term),
  )
end

def voter(saved: Core.Saved) -> Core.Node = Core.recover(config(["v", "a", "b"], "v", 7), 0, saved).unwrap!

def fresh() -> Core.Saved = saved_of([])

def granted?(stepped: Core.Stepped) -> Bool
  stepped.effects.any?(
    ->(effect) {
      case effect
        Core.Effect.Send(_, Rpc.Message.Voted(reply)) -> reply.granted
        _ -> false
      end
    },
  )
end

def must(condition: Bool, text: String) -> Result[Void]
  return ok() if condition

  error(text)
end

## The step of a generated schedule: a kind from 0 to 15, a node and a number. Most kinds are ticks, and the rest are
## drops, duplicates, restarts, disk writes, commands, rounds of the fair network and deliveries.
def op_of(kind: Int, node: Int, arg: Int, size: Int) -> Op
  at = node % size
  case kind
    0 -> Op.Tick(at, arg % 7 + 1)
    1 -> Op.Tick(at, arg % 7 + 1)
    2 -> Op.Tick(at, arg % 7 + 1)
    3 -> Op.Drop(arg)
    4 -> Op.Duplicate(arg)
    5 -> Op.Restart(at)
    6 -> Op.Flush(at)
    7 -> Op.Flush(at)
    8 -> Op.Propose(at)
    9 -> Op.Propose(at)
    10 -> Op.Settle(arg % 3 + 1)
    _ -> Op.Deliver(arg)
  end
end

def ops_text(ops: List[Op]) -> String = ops.map(->(op) { "#{op}" }).join(" ")

## Rounds of the fair network, one tick of every node each, until some node leads.
def elected(start: Cluster, rounds: Int) -> Result[Cluster]
  current = start
  for _ in 0...rounds
    return ok(current) if not leaders_now(current).empty?

    current = try fair(current, 1)
  end

  error("no leader after #{rounds} rounds")
end

private

struct Replayed
  saved: Core.Saved
  writes: List[Core.Effect]
end

struct Taken
  cluster: Cluster
  flight: Optional[Flight]
end

def taken(c: Cluster, k: Int) -> Taken
  return Taken(cluster: c, flight: none) if c.wire.empty?

  at = k % c.wire.size
  Taken(cluster: c.with(wire: c.wire.take(at) + c.wire.drop(at + 1)), flight: some(c.wire[at]))
end

def duplicated(c: Cluster, k: Int) -> Cluster
  if c.wire.empty?
    c
  else
    c.with(wire: c.wire.push(c.wire[k % c.wire.size]))
  end
end

# The node comes back with new entropy for its seed, as the member does, with what its disk has: the writes that
# were waiting are lost.
def restart(c: Cluster, i: Int) -> Result[Cluster]
  before = c.nodes[i]
  entropy = c.seed + 7919 * (c.starts + 1)
  node = try Core.recover(config(c.names, c.names[i], entropy, c.batch), before.now, c.saved[i])
  try must(node.term >= before.term, "#{c.names[i]} came back in term #{node.term} from term #{before.term}")
  back = c.with(nodes: c.nodes.set(i, node), writes: c.writes.set(i, []), starts: c.starts + 1)
  note_vote(back, i)
end

# One step of node `i`, and every rule that the step must keep.
def drive(c: Cluster, i: Int, input: Core.Input) -> Result[Cluster]
  before = c.nodes[i]
  stepped = Core.step(before, input)
  try must(stepped.node.term >= before.term, "#{c.names[i]} went from term #{before.term} to #{stepped.node.term}")
  replayed = try replay(c, i, stepped)
  sent = try flights(c, i, stepped)
  disks = c.saved.set(i, replayed.saved)
  committed = try commits(c, i, before, stepped, disks)
  try append_only(before, stepped.node)
  moved = c.with(
    nodes: c.nodes.set(i, stepped.node),
    saved: disks,
    writes: c.writes.set(i, replayed.writes),
    wire: c.wire + sent,
    committed: committed,
  )

  if stepped.node.log != before.log
    try log_matching(moved, i)
  end

  note_leader(try note_vote(moved, i), i)
end

# The shell writes a `SaveVote` before the effects after it: when a message leaves, the term and vote of the node, as
# they are after the step, must be what was written. A `Persist` waits for the disk, and a reply that vouches for
# entries never leaves before they are on it.
def replay(c: Cluster, i: Int, stepped: Core.Stepped) -> Result[Replayed]
  now = c.saved[i]
  writes = c.writes[i]
  for effect in stepped.effects
    case effect
      Core.Effect.SaveVote(term, voted_for) -> now = now.with(term: term, voted_for: voted_for)
      Core.Effect.Persist(_, _) -> writes = writes.push(effect)
      Core.Effect.Send(_, message) ->
        try must(
          now.term == stepped.node.term and now.voted_for == stepped.node.voted_for,
          "a message left before the term and the vote were saved",
        )

        try durable_ack(now, stepped.node, message)
      _ -> next
    end
  end

  ok(Replayed(saved: now, writes: writes))
end

def durable_ack(disk: Core.Saved, node: Core.Node, message: Rpc.Message) -> Result[Void]
  case message
    Rpc.Message.Appended(reply) if reply.success ->
      must(
        disk.log.entries.take(reply.match_index) == node.log.entries.take(reply.match_index) and
        Log.last_index(disk.log) >= reply.match_index,
        "#{node.config.me} acked up to #{reply.match_index} before its disk had it",
      )

    _ -> ok()
  end
end

def flights(c: Cluster, i: Int, stepped: Core.Stepped) -> Result[List[Flight]]
  sent: List[Flight] = []
  for effect in stepped.effects
    case effect
      Core.Effect.Send(to, message) ->
        target = try c.names.index(to).to_result("unknown member #{to}")
        try granted_is_voted(stepped.node, to, message)
        try within_batch(c.batch, message)
        sent = sent.push(Flight(to: target, from: i, message: message))
      _ -> next
    end
  end

  ok(sent)
end

def within_batch(batch: Int, message: Rpc.Message) -> Result[Void]
  case message
    Rpc.Message.Append(append) -> must(append.entries.size <= batch, "a message with #{append.entries.size} entries")
    _ -> ok()
  end
end

def granted_is_voted(node: Core.Node, to: String, message: Rpc.Message) -> Result[Void]
  case message
    Rpc.Message.Voted(reply) if reply.granted ->
      must(
        reply.term == node.term and node.voted_for == some(to),
        "#{node.config.me} granted #{to} a vote that it does not hold",
      )
    _ -> ok()
  end
end

# Leader Append-Only: a leader never deletes or changes an entry of its log, in its term.
def append_only(before: Core.Node, after: Core.Node) -> Result[Void]
  if before.role == Core.Role.Leader and after.term == before.term
    must(
      after.log.entries.take(Log.last_index(before.log)) == before.log.entries,
      "#{after.config.me} changed its log as the leader of term #{after.term}",
    )
  else
    ok()
  end
end

# Log Matching: two logs that have the same term at an index have the same entries up to it. The highest such index
# says it for every lower one.
def log_matching(c: Cluster, i: Int) -> Result[Void]
  mine = c.nodes[i].log
  for j in 0...c.nodes.size
    theirs = c.nodes[j].log
    same = (1..min(Log.last_index(mine), Log.last_index(theirs))).select(
      ->(k) { Log.term_at(mine, k) == Log.term_at(theirs, k) },
    )

    if not same.empty?
      top = same[same.size - 1]
      try must(
        mine.entries.take(top) == theirs.entries.take(top),
        "#{c.names[i]} and #{c.names[j]} have the same term at #{top} and different entries before",
      )
    end
  end

  ok()
end

def expected_applies(before: Int, after: Int) -> List[Core.Effect]
  if after > before
    [Core.Effect.Apply(before + 1, after)]
  else
    []
  end
end

def min(a: Int, b: Int) -> Int
  if a < b
    a
  else
    b
  end
end

# What the step committed: the commit index of a node only grows, and `Apply` says exactly the entries it added. The
# entries committed in a run are one history (State Machine Safety): no node commits another entry at an index, and a
# node that has committed an entry still has it. A new commit is on the disks of a majority, and a leader commits only
# an entry of its own term (5.4.2).
def commits(
  c: Cluster,
  i: Int,
  before: Core.Node,
  stepped: Core.Stepped,
  disks: List[Core.Saved],
) -> Result[List[Types.Entry]]
  node = stepped.node
  name = c.names[i]
  try must(node.commit_index >= before.commit_index, "#{name} went back from commit #{before.commit_index}")
  applied = stepped.effects.select(
    ->(effect) {
      case effect
        Core.Effect.Apply(_, _) -> true
        _ -> false
      end
    },
  )

  try must(
    applied == expected_applies(before.commit_index, node.commit_index),
    "#{name} applied #{applied} for the commit from #{before.commit_index} to #{node.commit_index}",
  )

  if before.role == Core.Role.Leader and node.role == Core.Role.Leader and node.commit_index > before.commit_index
    try must(
      Log.term_at(node.log, node.commit_index) == some(node.term),
      "#{name} committed #{node.commit_index} of term #{Log.term_at(node.log, node.commit_index)} in term #{node.term}",
    )
  end

  prefix = node.log.entries.take(node.commit_index)
  try must(
    prefix.size == node.commit_index,
    "#{name} committed #{node.commit_index} and does not have so many entries",
  )

  shared = min(prefix.size, c.committed.size)
  try must(
    prefix.take(shared) == c.committed.take(shared),
    "#{name} has committed #{prefix.take(shared)} and the run had committed #{c.committed.take(shared)}",
  )

  for k in (before.commit_index + 1)..node.commit_index
    held = disks.select(->(disk) { Log.entry_at(disk.log, k) == some(prefix[k - 1]) }).size
    try must(held * 2 > c.nodes.size, "#{name} committed #{k} with it on the disk of #{held} of #{c.nodes.size}")
  end

  if prefix.size > c.committed.size
    ok(prefix)
  else
    ok(c.committed)
  end
end

# A vote is kept with the log of the voter at that moment, which is what the election restriction compares.
def note_vote(c: Cluster, i: Int) -> Result[Cluster]
  node = c.nodes[i]
  case node.voted_for
    none -> ok(c)
    some(candidate) ->
      key = "#{i}/#{node.term}"
      try must(
        c.votes.get(key, candidate) == candidate,
        "#{node.config.me} voted for #{c.votes.get(key, candidate)} and for #{candidate} in term #{node.term}",
      )

      ok(c.with(votes: c.votes.put(key, candidate), vote_logs: c.vote_logs.put(key, c.vote_logs.get(key, node.log))))
  end
end

# Election Safety, and at the moment of the win the election restriction: the log of the leader is at least as up to
# date as the log that each member that voted for it had when it voted.
def note_leader(c: Cluster, i: Int) -> Result[Cluster]
  node = c.nodes[i]
  case node.role
    Core.Role.Leader ->
      try must(
        c.leaders.get(node.term, node.config.me) == node.config.me,
        "#{c.leaders.get(node.term, "")} and #{node.config.me} lead term #{node.term}",
      )

      if c.leaders.key?(node.term)
        ok(c)
      else
        try voters_older(c, node)
        try complete(c, node)
        ok(c.with(leaders: c.leaders.put(node.term, node.config.me)))
      end

    Core.Role.Follower(_) -> ok(c)
    Core.Role.Candidate(_) -> ok(c)
  end
end

# Leader Completeness: the leader of a term has every entry that was committed before it.
def complete(c: Cluster, leader: Core.Node) -> Result[Void]
  must(
    leader.log.entries.take(c.committed.size) == c.committed,
    "#{leader.config.me} leads term #{leader.term} without all that was committed",
  )
end

def voters_older(c: Cluster, leader: Core.Node) -> Result[Void]
  for j in 0...c.nodes.size
    key = "#{j}/#{leader.term}"
    voted = c.votes.get(key, "") == leader.config.me
    try must(
      not voted or not newer?(c.vote_logs.get(key, leader.log), leader.log),
      "#{leader.config.me} won over a newer log of #{c.names[j]}",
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
