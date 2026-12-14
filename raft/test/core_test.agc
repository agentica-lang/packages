import Prop from "pkg/prop/prop"
import Cluster from "cluster"
import Core from "../src/core/core"
import Log from "../src/core/log"
import Rpc from "../src/core/rpc"
import Types from "../src/types"

# The election rules of the core. First the properties, over a small simulated cluster (the full simulator comes in
# P1.4): the safety rules under a random schedule of ticks, deliveries, drops, duplicates and restarts, and a leader
# under a fair network. Then the rules one by one, as scripts. A test file runs with a budget of a million steps for
# each test it has, so the runs of a property are sized for this file.
private

struct Case
  size: Int
  seed: Int
  logs: List[List[Int]]
  ops: List[Cluster.Op]
end

struct Ask
  log: List[Int]
  last_term: Int
  last_index: Int
  later: Bool
end

def show_case(c: Case) -> String = "#{c.size} nodes, seed #{c.seed}, logs #{c.logs}: #{Cluster.ops_text(c.ops)}"

def logs() -> Prop.Gen[List[List[Int]]]
  shape = Prop.list(Prop.int(0, 3), 5)
  holds = Prop.list(Prop.pair(Prop.int(0, 2), Prop.int(0, 6)), 5)
  Prop.map(
    Prop.pair(shape, holds),
    ->(p) {
      Cluster.branch_logs(p.first + List.repeat(0, 5 - p.first.size), p.second.map(->(h) { [h.first, h.second] }))
    },
  )
end

def cases() -> Prop.Gen[Case]
  step = Prop.pair(Prop.int(0, 15), Prop.pair(Prop.int(0, 4), Prop.int(0, 19)))
  head = Prop.pair(Prop.one_of([3, 5]), Prop.int(0, 1000))
  Prop.map_shown(Prop.pair(head, Prop.pair(logs(), Prop.list(step, 120))), &show_case) do |p|
    size = p.first.first
    Case(
      size: size,
      seed: p.first.second,
      logs: p.second.first,
      ops: p.second.second.map(->(s) { Cluster.op_of(s.first, s.second.first, s.second.second, size) }),
    )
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

def after(term: Int, later: Bool) -> Int
  if later
    term + 1
  else
    term
  end
end

def five() -> Core.Node
  config = Cluster.config(["a", "b", "c", "d", "e"], "a", 3)
  Core.recover(config, 0, Cluster.fresh()).unwrap!
end

# The node at its deadline: a candidate in the next term.
def stands(node: Core.Node) -> Core.Node = Core.step(node, Core.Input.Tick(node.deadline)).node

def hears(node: Core.Node, from: String, message: Rpc.Message) -> Core.Node
  Core.step(node, Core.Input.Received(from, message)).node
end

def vote(term: Int) -> Rpc.Message = Rpc.Message.Voted(Rpc.VoteReply(term: term, granted: true))

def append(term: Int, leader: String) -> Rpc.Message
  Rpc.Message.Append(
    Rpc.AppendEntries(term: term, leader: leader, prev_index: 0, prev_term: 0, entries: [], leader_commit: 0),
  )
end

def corrupt?(result: Result[Core.Node]) -> Result[Void]
  case result
    ok(_) -> error("recovered")
    error(e) -> Test.eq(e.kind, Types.CORRUPT)
  end
end

def test_election_safety_and_the_rules_of_a_vote_hold_under_any_schedule() -> Result[Void]
  Prop.check(cases(), Prop.Config(runs: 50)) do |c|
    try Cluster.run(Cluster.cluster(c.size, c.seed, c.logs), c.ops)
    ok()
  end
end

def test_a_fair_network_elects_one_leader_who_keeps_it() -> Result[Void]
  gen = Prop.pair(Prop.pair(Prop.int(1, 5), Prop.int(0, 1000)), logs())
  Prop.check(gen, Prop.Config(runs: 40)) do |p|
    start = Cluster.cluster(p.first.first, p.first.second, p.second)
    found = try Cluster.elected(start, 60)
    try Cluster.must(Cluster.leaders_now(found).size == 1, "leaders #{Cluster.leaders_now(found)}")
    settled = try Cluster.fair(found, 20)
    try Cluster.must(Cluster.leaders_now(settled) == Cluster.leaders_now(found), "the leader changed")
    Cluster.must(settled.nodes.map(->(n) { n.term }) == found.nodes.map(->(n) { n.term }), "an election began again")
  end
end

def test_a_vote_goes_to_a_candidate_whose_log_is_at_least_as_up_to_date() -> Result[Void]
  Prop.check(asks(), Prop.Config(runs: 100)) do |ask|
    saved = Cluster.saved_of(ask.log)
    term = saved.term
    # The candidate is in the voter's term, or in the one after it: the log decides in both.
    candidate_term = after(term, ask.later)
    asked = Core.Input.Received("a", Cluster.request(candidate_term, "a", ask.last_index, ask.last_term))
    stepped = Core.step(Cluster.voter(saved), asked)
    mine = Log.last_term(saved.log) * 100 + Log.last_index(saved.log)
    try Test.eq(Cluster.granted?(stepped), ask.last_term * 100 + ask.last_index >= mine)
    first = stepped.effects[0]
    try Cluster.must(
      first == Core.Effect.SaveVote(candidate_term, stepped.node.voted_for) or not ask.later,
      "the vote was not saved first",
    )

    Cluster.must(stepped.node.term == candidate_term, "the term did not follow the message")
  end
end

def test_the_timeouts_are_drawn_from_the_seed_within_the_range() -> Result[Void]
  Prop.check(Prop.pair(Prop.int(0, 2_000_000_000), Prop.int(0, 1000)), Prop.Config(runs: 50)) do |p|
    names = ["a", "b", "c"]
    node = Core.start(Cluster.config(names, "b", p.first), p.second).unwrap!
    try Cluster.must(
      node.deadline - p.second >= 5 and node.deadline - p.second <= 10,
      "first timeout #{node.deadline - p.second}",
    )

    twin = Core.start(Cluster.config(names, "b", p.first), p.second).unwrap!
    try Test.eq(twin.deadline, node.deadline)
    stepped = Core.step(node, Core.Input.Tick(node.deadline))
    wait = stepped.node.deadline - node.deadline
    try Cluster.must(wait >= 5 and wait <= 10, "second timeout #{wait}")
    Test.eq(Core.step(twin, Core.Input.Tick(node.deadline)), stepped)
  end
end

def test_a_single_node_elects_itself() -> Result[Void]
  node = Core.start(Cluster.config(["a"], "a", 1), 0).unwrap!
  try Test.eq(Core.step(node, Core.Input.Tick(node.deadline - 1)).effects, [])
  stepped = Core.step(node, Core.Input.Tick(node.deadline))
  try Test.eq(stepped.node.role, Core.Role.Leader)
  try Test.eq(stepped.node.term, 1)
  Test.eq(stepped.effects[0], Core.Effect.SaveVote(1, some("a")))
end

def test_a_split_vote_ends_in_a_new_election_in_a_later_term() -> Result[Void]
  # n0 and n1 both stand in term 1 and n2 hears neither: each votes for itself and refuses the other.
  split = try Cluster.run(
    Cluster.cluster(3, 1, [[], [], []]),
    [
      Cluster.Op.Tick(0, 10),
      Cluster.Op.Tick(1, 10),
      Cluster.Op.Drop(1),
      Cluster.Op.Drop(2),
      Cluster.Op.Deliver(0),
      Cluster.Op.Deliver(0),
      Cluster.Op.Deliver(0),
      Cluster.Op.Deliver(0),
    ],
  )

  try Test.eq(Cluster.leaders_now(split), [])
  try Test.eq(split.nodes[0].term, 1)
  try Test.eq(split.nodes[1].term, 1)
  try Test.eq(split.wire.size, 0)
  # n0 times out again, in term 2, and n1 and n2 vote for it.
  later = try Cluster.drain(try Cluster.apply(split, Cluster.Op.Tick(0, 20)))
  try Test.eq(Cluster.leaders_now(later), ["n0"])
  try Test.eq(later.nodes[0].term, 2)
  try Test.eq(later.nodes[1].voted_for, some("n0"))
  Test.eq(later.nodes[1].role, Core.Role.Follower(some("n0")))
end

def test_a_candidate_with_a_shorter_log_loses_and_the_longer_log_wins() -> Result[Void]
  # n0 has [1], and n1 and n2 have [1, 2]: n0 stands in term 2 and is refused by both.
  stood = try Cluster.apply(Cluster.cluster(3, 3, [[1], [1, 2], [1, 2]]), Cluster.Op.Tick(0, 10))
  lost = try Cluster.drain(stood)
  try Test.eq(Cluster.leaders_now(lost), [])
  try Test.eq(lost.nodes[0].role, Core.Role.Candidate(["n0"]))
  try Test.eq(lost.nodes[1].voted_for, none)
  won = try Cluster.drain(try Cluster.apply(lost, Cluster.Op.Tick(1, 20)))
  try Test.eq(Cluster.leaders_now(won), ["n1"])
  Test.eq(won.nodes[0].voted_for, some("n1"))
end

def test_a_stale_term_is_refused_and_a_later_term_makes_a_follower() -> Result[Void]
  ahead = Cluster.voter(Core.Saved(term: 3, voted_for: none, log: Log.empty()))
  stale = Core.step(ahead, Core.Input.Received("a", Cluster.request(1, "a", 0, 0)))
  try Test.eq(stale.effects, [Core.Effect.Send("a", Rpc.Message.Voted(Rpc.VoteReply(term: 3, granted: false)))])
  refused = Rpc.AppendReply(term: 3, success: false, match_index: 0)
  try Test.eq(
    Core.step(ahead, Core.Input.Received("a", append(2, "a"))).effects,
    [Core.Effect.Send("a", Rpc.Message.Appended(refused))],
  )

  # A candidate in term 1 that hears of term 3 steps down, with no vote in it.
  candidate = Core.step(Cluster.voter(Cluster.fresh()), Core.Input.Tick(10)).node
  try Test.eq(candidate.role, Core.Role.Candidate(["v"]))
  heard = Core.step(candidate, Core.Input.Received("a", Rpc.Message.Voted(Rpc.VoteReply(term: 3, granted: false))))
  try Test.eq(heard.effects, [Core.Effect.SaveVote(3, none)])
  try Test.eq(heard.node.role, Core.Role.Follower(none))
  Test.eq(heard.node.term, 3)
end

def test_a_leader_that_hears_a_later_term_saves_its_vote_before_it_replies() -> Result[Void]
  settled = try Cluster.fair(Cluster.cluster(3, 5, [[], [], []]), 12)
  try Test.eq(Cluster.leaders_now(settled).size, 1)
  index = (0...3).find_index(->(k) { settled.nodes[k].role == Core.Role.Leader }).unwrap!
  leader = settled.nodes[index]
  other = settled.names[(index + 1) % 3]
  up_to_date = Cluster.request(leader.term + 9, other, Log.last_index(leader.log), Log.last_term(leader.log))
  stepped = Core.step(leader, Core.Input.Received(other, up_to_date))
  try Test.eq(stepped.node.role, Core.Role.Follower(none))
  try Test.eq(stepped.effects[0], Core.Effect.SaveVote(leader.term + 9, some(other)))
  try Test.eq(stepped.effects.size, 3)
  Test.eq(stepped.effects[1], Core.Effect.Deposed)
end

# The entries of the node that replaces a leader are applied after `Deposed`: the command that the leader took at an
# index is not answered with the reply of the entry of its successor at that index.
def test_a_leader_that_is_replaced_says_deposed_before_it_applies_what_its_successor_committed() -> Result[Void]
  settled = try Cluster.fair(Cluster.cluster(3, 5, [[], [], []]), 12)
  index = (0...3).find_index(->(k) { settled.nodes[k].role == Core.Role.Leader }).unwrap!
  leader = settled.nodes[index]
  other = settled.names[(index + 1) % 3]
  took = Core.step(leader, Core.Input.Propose(Cluster.command(1))).node
  at = Log.last_index(took.log)
  successor = Types.Entry(index: at, term: leader.term + 1, kind: Types.EntryKind.Command, data: Cluster.command(9))
  append = Rpc.AppendEntries(
    term: leader.term + 1,
    leader: other,
    prev_index: at - 1,
    prev_term: Log.term_at(took.log, at - 1).unwrap!,
    entries: [successor],
    leader_commit: at,
  )

  stepped = Core.step(took, Core.Input.Received(other, Rpc.Message.Append(append)))
  try Test.eq(stepped.node.role, Core.Role.Follower(some(other)))
  names = stepped.effects.map(
    ->(effect) {
      case effect
        Core.Effect.Deposed -> "deposed"
        Core.Effect.Apply(_) -> "apply"
        _ -> "other"
      end
    },
  )

  try Test.assert(names.include?("apply"), "the successor's entry was not applied: #{names}")
  Test.assert(names.index("deposed").unwrap! < names.index("apply").unwrap!, "#{names}")
end

def test_a_vote_is_given_once_in_a_term_and_survives_a_restart() -> Result[Void]
  first = Core.step(Cluster.voter(Cluster.fresh()), Core.Input.Received("a", Cluster.request(1, "a", 0, 0)))
  try Test.eq(first.effects[0], Core.Effect.SaveVote(1, some("a")))
  try Test.eq(Cluster.granted?(Core.step(first.node, Core.Input.Received("b", Cluster.request(1, "b", 0, 0)))), false)
  try Test.eq(Cluster.granted?(Core.step(first.node, Core.Input.Received("a", Cluster.request(1, "a", 0, 0)))), true)
  back = Cluster.voter(Core.Saved(term: 1, voted_for: some("a"), log: Log.empty()))
  try Test.eq(Cluster.granted?(Core.step(back, Core.Input.Received("b", Cluster.request(1, "b", 0, 0)))), false)
  Test.eq(Cluster.granted?(Core.step(back, Core.Input.Received("b", Cluster.request(2, "b", 0, 0)))), true)
end

def test_a_repeated_vote_counts_once() -> Result[Void]
  once = hears(stands(five()), "b", vote(1))
  twice = hears(once, "b", vote(1))
  try Test.eq(twice.role, Core.Role.Candidate(["a", "b"]))
  Test.eq(hears(twice, "c", vote(1)).role, Core.Role.Leader)
end

def test_a_vote_of_an_older_term_is_not_counted() -> Result[Void]
  second = stands(stands(five()))
  try Test.eq(second.term, 2)
  late = hears(hears(second, "b", vote(1)), "c", vote(1))
  Test.eq(late.role, Core.Role.Candidate(["a"]))
end

def test_a_refused_vote_does_not_move_the_timer_and_a_grant_does() -> Result[Void]
  # In the term of the request already, so that only the grant can move the timer.
  node = Cluster.voter(Core.Saved(term: 1, voted_for: none, log: Log.empty()))
  mid = Core.step(node, Core.Input.Tick(node.deadline - 1)).node
  granted = Core.step(mid, Core.Input.Received("a", Cluster.request(1, "a", 0, 0)))
  try Test.eq(Cluster.granted?(granted), true)
  try Test.assert(granted.node.deadline > node.deadline, "the grant did not move the deadline")
  try Test.assert(granted.node.deadline >= mid.now + 5 and granted.node.deadline <= mid.now + 10, "out of range")
  refused = Core.step(granted.node, Core.Input.Received("b", Cluster.request(1, "b", 0, 0)))
  try Test.eq(Cluster.granted?(refused), false)
  try Test.eq(refused.node.deadline, granted.node.deadline)
  Test.eq(refused.node, granted.node)
end

def test_a_candidate_that_hears_the_leader_of_its_term_follows_it() -> Result[Void]
  candidate = Core.step(Cluster.voter(Cluster.fresh()), Core.Input.Tick(10)).node
  late = Core.step(candidate, Core.Input.Tick(candidate.deadline - 1)).node
  try Test.eq(late.role, Core.Role.Candidate(["v"]))
  heard = Core.step(late, Core.Input.Received("a", append(1, "a")))
  try Test.eq(
    heard.effects,
    [Core.Effect.Send("a", Rpc.Message.Appended(Rpc.AppendReply(term: 1, success: true, match_index: 0)))],
  )

  try Test.eq(heard.node.role, Core.Role.Follower(some("a")))
  try Test.eq(heard.node.voted_for, some("v"))
  Test.assert(heard.node.deadline > candidate.deadline, "the leader did not move the timer")
end

def test_the_accessors_tell_the_role_the_leader_and_and_who_a_call_is_forwarded_to() -> Result[Void]
  node = Cluster.voter(Cluster.fresh())
  try Test.eq(Core.role(node), Types.Role.Follower)
  try Test.eq(Core.leader(node), none)
  candidate = Core.step(node, Core.Input.Tick(10)).node
  try Test.eq(Core.role(candidate), Types.Role.Candidate)
  try Test.eq(Core.leader(candidate), none)
  follower = Core.step(node, Core.Input.Received("a", append(0, "a"))).node
  try Test.eq(Core.leader(follower), some("a"))
  try Test.eq(Core.forward_to(follower), some("a"))
  alone = Core.start(Cluster.config(["a"], "a", 1), 0).unwrap!
  leader = Core.step(alone, Core.Input.Tick(alone.deadline)).node
  try Test.eq(Core.role(leader), Types.Role.Leader)
  try Test.eq(Core.leader(leader), some("a"))
  try Test.eq(Core.forward_to(leader), none)
  Test.eq(
    Core.status(leader, 0, 0),
    Types.Status(role: Types.Role.Leader, term: 1, leader: some("a"), commit: 0, applied: 0, version: 0),
  )
end

def test_a_follower_that_hears_its_leader_moves_its_timer() -> Result[Void]
  node = Cluster.voter(Cluster.fresh())
  mid = Core.step(node, Core.Input.Tick(node.deadline - 1)).node
  heard = Core.step(mid, Core.Input.Received("a", append(0, "a")))
  try Test.eq(heard.node.role, Core.Role.Follower(some("a")))
  Test.assert(heard.node.deadline > node.deadline, "the leader did not move the timer")
end

def test_a_message_of_a_stranger_is_ignored() -> Result[Void]
  node = Cluster.voter(Cluster.fresh())
  stepped = Core.step(node, Core.Input.Received("z", Cluster.request(9, "z", 0, 0)))
  try Test.eq(stepped.effects, [])
  Test.eq(stepped.node, node)
end

def test_time_does_not_go_back() -> Result[Void]
  node = Cluster.voter(Cluster.fresh())
  later = Core.step(node, Core.Input.Tick(4)).node
  back = Core.step(later, Core.Input.Tick(2))
  try Test.eq(back.effects, [])
  Test.eq(back.node, later)
end

def test_a_node_does_not_come_back_with_a_vote_or_a_term_that_cannot_be() -> Result[Void]
  config = Cluster.config(["a", "b"], "a", 1)
  try corrupt?(Core.recover(config, 0, Core.Saved(term: 1, voted_for: some(""), log: Log.empty())))
  try Test.ok?(Core.recover(config, 0, Core.Saved(term: 1, voted_for: some("z"), log: Log.empty())))
  try corrupt?(Core.recover(config, 0, Core.Saved(term: 1, voted_for: none, log: Cluster.log_of([1, 2]))))
  try Test.ok?(Core.recover(config, 0, Core.Saved(term: 2, voted_for: some("b"), log: Cluster.log_of([1, 2]))))
  try Test.ok?(Core.recover(config, 0, Core.Saved(term: 0, voted_for: none, log: Log.empty())))
  huge = Log.add(Log.empty(), 1, Types.EntryKind.Command, ("x" * 67_108_864).bytes)
  corrupt?(Core.recover(config, 0, Core.Saved(term: 1, voted_for: none, log: huge)))
end

def test_options_that_cannot_run_are_refused_with_the_argument_kind() -> Result[Void]
  base = Cluster.config(["a", "b"], "a", 1)
  bad = [base.with(members: ["a", "a"]), base.with(heartbeat: 0), base.with(heartbeat: 5), base.with(election_min: 11)]

  for options in bad
    case Core.start(options, 0)
      ok(_) -> return error("started with #{options}")
      error(e) -> try Test.eq(e.kind, Types.ARGUMENT)
    end
  end

  Test.ok?(Core.start(base, 0))
end
