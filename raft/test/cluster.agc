## A small simulated cluster for the tests of the core: nodes, a network that keeps the messages in flight, and the
## safety rules checked after every step. The full simulator comes in P1.4 and replaces this one.

import Core from "../src/core"
import Log from "../src/log"
import Rpc from "../src/rpc"
import Types from "../src/types"

## A step of a run: tick a node by some ticks, deliver, drop or duplicate the message at an index of the network
## (modulo its size), or restart a node from what it saved.
enum Op
  Tick(Int, Int)
  Deliver(Int)
  Drop(Int)
  Duplicate(Int)
  Restart(Int)
end

## A message in flight, from and to the index of a node.
struct Flight
  to: Int
  from: Int
  message: Rpc.Message
end

## `saved` is what the effects `SaveVote` wrote, and what a restart keeps. `leaders` maps a term to its leader, `votes`
## maps "node/term" to the member voted for, and `vote_logs` to the log of the voter when it voted: the history of the
## run, not of the nodes. `starts` counts the restarts, which give the entropy of the seed of the new node.
struct Cluster
  names: List[String]
  seed: Int
  starts: Int
  nodes: List[Core.Node]
  saved: List[Core.Saved]
  wire: List[Flight]
  leaders: Map[Int, String]
  votes: Map[String, String]
  vote_logs: Map[String, Log.Log]
end

def config(names: List[String], me: String, seed: Int) -> Core.Config
  Core.Config(me: me, members: names, election_min: 5, election_max: 10, heartbeat: 2, seed: seed)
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

## `size` nodes named n0, n1, ..., each with the log of the terms in `logs` (sorted), all at tick 0, and a silent
## network.
def cluster(size: Int, seed: Int, logs: List[List[Int]]) -> Cluster
  names = (0...size).map(->(k) { "n#{k}" })
  saved = (0...size).map(->(k) { saved_of(logs[k].sort) })
  nodes = (0...size).map(->(k) { Core.recover(config(names, names[k], seed), 0, saved[k]).unwrap! })
  Cluster(
    names: names,
    seed: seed,
    starts: 0,
    nodes: nodes,
    saved: saved,
    wire: [],
    leaders: {},
    votes: {},
    vote_logs: {},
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
  end
end

## A fair network: every message that is in flight is delivered, in order, with those that it causes.
def drain(start: Cluster) -> Result[Cluster]
  current = start
  for _ in 0...500
    return ok(current) if current.wire.empty?

    current = try apply(current, Op.Deliver(0))
  end

  error("the network never went quiet")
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

private

struct Taken
  cluster: Cluster
  flight: Optional[Flight]
end

def must(condition: Bool, text: String) -> Result[Void]
  return ok() if condition

  error(text)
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

def deliver(c: Cluster, k: Int) -> Result[Cluster]
  t = taken(c, k)
  case t.flight
    none -> ok(c)
    some(f) -> drive(t.cluster, f.to, Core.Input.Received(c.names[f.from], f.message))
  end
end

# The node comes back with new entropy for its seed, as the member does.
def restart(c: Cluster, i: Int) -> Result[Cluster]
  before = c.nodes[i]
  entropy = c.seed + 7919 * (c.starts + 1)
  node = try Core.recover(config(c.names, c.names[i], entropy), before.now, c.saved[i])
  try must(node.term >= before.term, "#{c.names[i]} came back in term #{node.term} from term #{before.term}")
  note_vote(c.with(nodes: c.nodes.set(i, node), starts: c.starts + 1), i)
end

# One step of node `i`, and every rule that the step must keep.
def drive(c: Cluster, i: Int, input: Core.Input) -> Result[Cluster]
  before = c.nodes[i]
  stepped = Core.step(before, input)
  try must(stepped.node.term >= before.term, "#{c.names[i]} went from term #{before.term} to #{stepped.node.term}")
  saved = try replay(c.saved[i], stepped)
  sent = try flights(c, i, stepped)
  moved = c.with(nodes: c.nodes.set(i, stepped.node), saved: c.saved.set(i, saved), wire: c.wire + sent)
  note_leader(try note_vote(moved, i), i)
end

# The shell writes a `SaveVote` before the effects after it: when a message leaves, the term and vote of the node, as
# they are after the step, must be what was written.
def replay(saved: Core.Saved, stepped: Core.Stepped) -> Result[Core.Saved]
  now = saved
  for effect in stepped.effects
    case effect
      Core.Effect.SaveVote(term, voted_for) -> now = now.with(term: term, voted_for: voted_for)
      Core.Effect.Send(_, _) ->
        try must(
          now.term == stepped.node.term and now.voted_for == stepped.node.voted_for,
          "a message left before the term and the vote were saved",
        )
    end
  end

  ok(now)
end

def flights(c: Cluster, i: Int, stepped: Core.Stepped) -> Result[List[Flight]]
  sent: List[Flight] = []
  for effect in stepped.effects
    case effect
      Core.Effect.SaveVote(_, _) -> next
      Core.Effect.Send(to, message) ->
        target = try c.names.index(to).to_result("unknown member #{to}")
        try granted_is_voted(stepped.node, to, message)
        sent = sent.push(Flight(to: target, from: i, message: message))
    end
  end

  ok(sent)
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
        ok(c.with(leaders: c.leaders.put(node.term, node.config.me)))
      end

    Core.Role.Follower(_) -> ok(c)
    Core.Role.Candidate(_) -> ok(c)
  end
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
