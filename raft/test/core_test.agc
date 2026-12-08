import Prop from "pkg/prop/prop"
import Core from "../src/core"
import Log from "../src/log"
import Rpc from "../src/rpc"
import Types from "../src/types"

# The election rules of the core, in the order of the weight of the proof. First the properties of a small simulated
# cluster (the full simulator comes later): a seeded list of ticks, deliveries, drops, duplicates and restarts of 3
# or 5
# nodes, with the safety rules checked after every step. Then single rules, and scripts of the same cluster.
enum Op
  Tick(Int, Int)
  Deliver(Int)
  Drop(Int)
  Duplicate(Int)
  Restart(Int)
end

struct Case
  size: Int
  seed: Int
  logs: List[List[Int]]
  ops: List[Op]
end

private

struct Flight
  to: Int
  from: Int
  message: Rpc.Message
end

# `saved` is what the effects `SaveVote` wrote, and what a restart keeps. `leaders` maps a term to its leader, and
# `votes` maps "node/term" to the member voted for: the history of the run, not of the nodes.
struct Cluster
  names: List[String]
  seed: Int
  nodes: List[Core.Node]
  saved: List[Core.Saved]
  wire: List[Flight]
  leaders: Map[Int, String]
  votes: Map[String, String]
end

struct Ask
  log: List[Int]
  last_term: Int
  last_index: Int
  later: Bool
end

struct Taken
  cluster: Cluster
  flight: Optional[Flight]
end

def must(condition: Bool, text: String) -> Result[Void]
  return ok() if condition

  error(text)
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

# Persisted terms are at least the term of the last entry, as in a real node.
def saved_of(terms: List[Int]) -> Core.Saved
  log = log_of(terms)
  Core.Saved(term: Log.last_term(log), voted_for: none, log: log)
end

def cluster(size: Int, seed: Int, logs: List[List[Int]]) -> Cluster
  names = (0...size).map(->(k) { "n#{k}" })
  saved = (0...size).map(->(k) { saved_of(logs[k].sort) })
  nodes = (0...size).map(->(k) { Core.recover(config(names, names[k], seed), 0, saved[k]).unwrap! })
  Cluster(names: names, seed: seed, nodes: nodes, saved: saved, wire: [], leaders: {}, votes: {})
end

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

def restart(c: Cluster, i: Int) -> Result[Cluster]
  before = c.nodes[i]
  node = try Core.recover(config(c.names, c.names[i], c.seed + before.term), before.now, c.saved[i])
  try must(node.term >= before.term, "#{c.names[i]} came back in term #{node.term} from term #{before.term}")
  note_vote(c.with(nodes: c.nodes.set(i, node)), i)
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

      ok(c.with(votes: c.votes.put(key, candidate)))
  end
end

# Election Safety, and the election restriction: a leader's log is at least as up to date as the log of each member
# that voted for it.
def note_leader(c: Cluster, i: Int) -> Result[Cluster]
  node = c.nodes[i]
  case node.role
    Core.Role.Leader ->
      try must(
        c.leaders.get(node.term, node.config.me) == node.config.me,
        "#{c.leaders.get(node.term, "")} and #{node.config.me} lead term #{node.term}",
      )

      for j in 0...c.nodes.size
        voted = c.votes.get("#{j}/#{node.term}", "") == node.config.me
        try must(
          not voted or not newer?(c.nodes[j].log, node.log),
          "#{node.config.me} won over a newer log of #{c.names[j]}",
        )
      end

      ok(c.with(leaders: c.leaders.put(node.term, node.config.me)))
    Core.Role.Follower(_) -> ok(c)
    Core.Role.Candidate(_) -> ok(c)
  end
end

# The log `a` is more up to date than `b`: a later last term, or the same one and more entries.
def newer?(a: Log.Log, b: Log.Log) -> Bool
  (
    Log.last_term(a) > Log.last_term(b) or
    (Log.last_term(a) == Log.last_term(b) and Log.last_index(a) > Log.last_index(b))
  )
end

def leaders_now(c: Cluster) -> List[String]
  c.nodes.select(->(node) { node.role == Core.Role.Leader }).map(->(node) { node.config.me })
end

# A fair network: every message that is in flight is delivered, in order, with those that it causes.
def drain(start: Cluster) -> Result[Cluster]
  current = start
  for _ in 0...500
    return ok(current) if current.wire.empty?

    current = try apply(current, Op.Deliver(0))
  end

  error("the network never went quiet")
end

# `rounds` ticks of every node, each followed by the delivery of what it sent.
def fair(start: Cluster, rounds: Int) -> Result[Cluster]
  current = start
  for _ in 0...rounds
    for i in 0...current.nodes.size
      current = try drain(try apply(current, Op.Tick(i, 1)))
    end
  end

  ok(current)
end

def ops_text(ops: List[Op]) -> String = ops.map(->(op) { "#{op}" }).join(" ")

def show_case(c: Case) -> String = "#{c.size} nodes, seed #{c.seed}, logs #{c.logs}: #{ops_text(c.ops)}"

def op_of(p: Prop.Pair[Int, Prop.Pair[Int, Int]], size: Int) -> Op
  node = p.second.first % size
  case p.first
    0 -> Op.Tick(node, p.second.second % 7 + 1)
    1 -> Op.Tick(node, p.second.second % 7 + 1)
    2 -> Op.Tick(node, p.second.second % 7 + 1)
    3 -> Op.Tick(node, p.second.second % 7 + 1)
    4 -> Op.Drop(p.second.second)
    5 -> Op.Duplicate(p.second.second)
    6 -> Op.Restart(node)
    _ -> Op.Deliver(p.second.second)
  end
end

def cases() -> Prop.Gen[Case]
  step = Prop.pair(Prop.int(0, 13), Prop.pair(Prop.int(0, 4), Prop.int(0, 19)))
  head = Prop.pair(Prop.one_of([3, 5]), Prop.int(0, 1000))
  logs = Prop.map(Prop.list(Prop.list(Prop.int(1, 3), 3), 5), ->(list) { list + List.repeat([], 5 - list.size) })
  Prop.map_shown(Prop.pair(head, Prop.pair(logs, Prop.list(step, 120))), &show_case) do |p|
    size = p.first.first
    Case(size: size, seed: p.first.second, logs: p.second.first, ops: p.second.second.map(->(s) { op_of(s, size) }))
  end
end

def asks() -> Prop.Gen[Ask]
  Prop.map(
    Prop.pair(Prop.list(Prop.int(1, 3), 4), Prop.pair(Prop.int(0, 3), Prop.pair(Prop.int(0, 5), Prop.bool()))),
    ->(p) {
      Ask(
        log: p.first.sort,
        last_term: p.second.first,
        last_index: p.second.second.first,
        later: p.second.second.second,
      )
    },
  )
end

def request(term: Int, candidate: String, last_index: Int, last_term: Int) -> Rpc.Message
  Rpc.Message.Request(
    Rpc.RequestVote(term: term, candidate: candidate, last_log_index: last_index, last_log_term: last_term),
  )
end

def voter(saved: Core.Saved) -> Core.Node = Core.recover(config(["v", "a", "b"], "v", 7), 0, saved).unwrap!

def fresh() -> Core.Saved = saved_of([])

def after(term: Int, later: Bool) -> Int
  if later
    term + 1
  else
    term
  end
end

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

def test_election_safety_and_the_rules_of_a_vote_hold_under_any_schedule() -> Result[Void]
  Prop.check(cases(), Prop.Config(runs: 80)) do |c|
    try run(cluster(c.size, c.seed, c.logs), c.ops)
    ok()
  end
end

def test_a_vote_goes_to_a_candidate_whose_log_is_at_least_as_up_to_date() -> Result[Void]
  Prop.check(asks(), Prop.Config(runs: 100)) do |ask|
    saved = saved_of(ask.log)
    term = saved.term
    # The candidate is in the voter's term, or in the one after it: the log decides in both.
    candidate_term = after(term, ask.later)
    stepped = Core.step(
      voter(saved),
      Core.Input.Received("a", request(candidate_term, "a", ask.last_index, ask.last_term)),
    )

    mine = Log.last_term(saved.log) * 100 + Log.last_index(saved.log)
    try Test.eq(granted?(stepped), ask.last_term * 100 + ask.last_index >= mine)
    first = stepped.effects[0]
    try must(
      first == Core.Effect.SaveVote(candidate_term, stepped.node.voted_for) or not ask.later,
      "the vote was not saved first",
    )

    must(stepped.node.term == candidate_term, "the term did not follow the message")
  end
end

def test_the_timeouts_are_drawn_from_the_seed_within_the_range() -> Result[Void]
  Prop.check(Prop.pair(Prop.int(0, 2_000_000_000), Prop.int(0, 1000)), Prop.Config(runs: 50)) do |p|
    names = ["a", "b", "c"]
    node = Core.start(config(names, "b", p.first), p.second).unwrap!
    try must(
      node.deadline - p.second >= 5 and node.deadline - p.second <= 10,
      "first timeout #{node.deadline - p.second}",
    )

    twin = Core.start(config(names, "b", p.first), p.second).unwrap!
    try Test.eq(twin.deadline, node.deadline)
    stepped = Core.step(node, Core.Input.Tick(node.deadline))
    wait = stepped.node.deadline - node.deadline
    try must(wait >= 5 and wait <= 10, "second timeout #{wait}")
    Test.eq(Core.step(twin, Core.Input.Tick(node.deadline)), stepped)
  end
end

def test_a_single_node_elects_itself() -> Result[Void]
  node = Core.start(config(["a"], "a", 1), 0).unwrap!
  try Test.eq(Core.step(node, Core.Input.Tick(node.deadline - 1)).effects, [])
  stepped = Core.step(node, Core.Input.Tick(node.deadline))
  try Test.eq(stepped.node.role, Core.Role.Leader)
  try Test.eq(stepped.node.term, 1)
  Test.eq(stepped.effects, [Core.Effect.SaveVote(1, some("a"))])
end

def test_a_split_vote_ends_in_a_new_election_in_a_later_term() -> Result[Void]
  # n0 and n1 both stand in term 1 and n2 hears neither: each votes for itself and refuses the other.
  split = try run(
    cluster(3, 1, [[], [], []]),
    [
      Op.Tick(0, 10),
      Op.Tick(1, 10),
      Op.Drop(1),
      Op.Drop(2),
      Op.Deliver(0),
      Op.Deliver(0),
      Op.Deliver(0),
      Op.Deliver(0),
    ],
  )

  try Test.eq(leaders_now(split), [])
  try Test.eq(split.nodes[0].term, 1)
  try Test.eq(split.nodes[1].term, 1)
  try Test.eq(split.wire.size, 0)
  # n0 times out again, in term 2, and n1 and n2 vote for it.
  later = try drain(try apply(split, Op.Tick(0, 20)))
  try Test.eq(leaders_now(later), ["n0"])
  try Test.eq(later.nodes[0].term, 2)
  try Test.eq(later.nodes[1].voted_for, some("n0"))
  Test.eq(later.nodes[1].role, Core.Role.Follower(some("n0")))
end

def test_a_candidate_with_a_shorter_log_loses_and_the_longer_log_wins() -> Result[Void]
  # n0 has [1], and n1 and n2 have [1, 2]: n0 stands in term 2 and is refused by both.
  lost = try drain(try apply(cluster(3, 3, [[1], [1, 2], [1, 2]]), Op.Tick(0, 10)))
  try Test.eq(leaders_now(lost), [])
  try Test.eq(lost.nodes[0].role, Core.Role.Candidate(["n0"]))
  try Test.eq(lost.nodes[1].voted_for, none)
  won = try drain(try apply(lost, Op.Tick(1, 20)))
  try Test.eq(leaders_now(won), ["n1"])
  Test.eq(won.nodes[0].voted_for, some("n1"))
end

def test_a_stale_term_is_refused_and_a_later_term_makes_a_follower() -> Result[Void]
  ahead = voter(Core.Saved(term: 3, voted_for: none, log: Log.empty()))
  stale = Core.step(ahead, Core.Input.Received("a", request(1, "a", 0, 0)))
  try Test.eq(stale.effects, [Core.Effect.Send("a", Rpc.Message.Voted(Rpc.VoteReply(term: 3, granted: false)))])
  late = Rpc.AppendEntries(term: 2, leader: "a", prev_index: 0, prev_term: 0, entries: [], leader_commit: 0)
  refused = Rpc.AppendReply(term: 3, success: false, match_index: 0)
  try Test.eq(
    Core.step(ahead, Core.Input.Received("a", Rpc.Message.Append(late))).effects,
    [Core.Effect.Send("a", Rpc.Message.Appended(refused))],
  )

  # A candidate in term 1 that hears of term 3 steps down, with no vote in it.
  candidate = Core.step(voter(fresh()), Core.Input.Tick(10)).node
  try Test.eq(candidate.role, Core.Role.Candidate(["v"]))
  heard = Core.step(candidate, Core.Input.Received("a", Rpc.Message.Voted(Rpc.VoteReply(term: 3, granted: false))))
  try Test.eq(heard.effects, [Core.Effect.SaveVote(3, none)])
  try Test.eq(heard.node.role, Core.Role.Follower(none))
  Test.eq(heard.node.term, 3)
end

def test_a_leader_that_hears_a_later_term_saves_its_vote_before_it_replies() -> Result[Void]
  settled = try fair(cluster(3, 5, [[], [], []]), 12)
  leader = settled.nodes[0]
  try Test.eq(leaders_now(settled).size, 1)
  index = (0...3).find_index(->(k) { settled.nodes[k].role == Core.Role.Leader }).unwrap!
  stepped = Core.step(
    settled.nodes[index],
    Core.Input.Received(
      settled.names[(index + 1) % 3],
      request(leader.term + 9, settled.names[(index + 1) % 3], 0, 0),
    ),
  )

  try Test.eq(stepped.node.role, Core.Role.Follower(none))
  try Test.eq(stepped.effects[0], Core.Effect.SaveVote(leader.term + 9, some(settled.names[(index + 1) % 3])))
  Test.eq(stepped.effects.size, 2)
end

def test_a_vote_is_given_once_in_a_term_and_survives_a_restart() -> Result[Void]
  first = Core.step(voter(fresh()), Core.Input.Received("a", request(1, "a", 0, 0)))
  try Test.eq(first.effects[0], Core.Effect.SaveVote(1, some("a")))
  try Test.eq(granted?(Core.step(first.node, Core.Input.Received("b", request(1, "b", 0, 0)))), false)
  try Test.eq(granted?(Core.step(first.node, Core.Input.Received("a", request(1, "a", 0, 0)))), true)
  back = voter(Core.Saved(term: 1, voted_for: some("a"), log: Log.empty()))
  try Test.eq(granted?(Core.step(back, Core.Input.Received("b", request(1, "b", 0, 0)))), false)
  Test.eq(granted?(Core.step(back, Core.Input.Received("b", request(2, "b", 0, 0)))), true)
end

def test_a_leader_keeps_the_followers_quiet_with_heartbeats() -> Result[Void]
  for size in [3, 5]
    settled = try fair(cluster(size, 11, (0...5).map(->(_) { [] })), 15)
    try Test.eq(leaders_now(settled).size, 1)
    later = try fair(settled, 200)
    try Test.eq(leaders_now(later), leaders_now(settled))
    try Test.eq(later.nodes.map(->(node) { node.term }), settled.nodes.map(->(node) { node.term }))
  end

  ok()
end

def test_options_that_cannot_run_are_refused_with_the_argument_kind() -> Result[Void]
  base = config(["a", "b"], "a", 1)
  bad = [
    base.with(me: "z"),
    base.with(members: ["a", "a"]),
    base.with(heartbeat: 0),
    base.with(heartbeat: 5),
    base.with(election_min: 11),
  ]

  for options in bad
    case Core.start(options, 0)
      ok(_) -> return error("started with #{options}")
      error(e) -> try must(e.kind == Types.ARGUMENT, "gave #{e.kind}")
    end
  end

  Test.ok?(Core.start(base, 0))
end
