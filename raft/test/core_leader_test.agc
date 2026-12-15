import Prop from "pkg/prop/prop"
import Cluster from "cluster"
import Core from "../src/core/core"
import Log from "../src/core/log"
import Rpc from "../src/core/rpc"
import Types from "../src/types"

# The election rules of the core, the leaders: a leader under a fair network (a property over a small simulated
# cluster), and then what a leader, a follower and a node that starts do, one by one, as scripts. The votes are in
# core_test.agc. A test file runs with a budget of a million steps for each test it has, pooled, so the runs of the
# property are sized for the tests of this file.
private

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

def test_a_fair_network_elects_one_leader_who_keeps_it() -> Result[Void]
  gen = Prop.pair(Prop.pair(Prop.int(1, 5), Prop.int(0, 1000)), logs())
  Prop.check(gen, Prop.Config(runs: 32)) do |p|
    start = Cluster.cluster(p.first.first, p.first.second, p.second)
    found = try Cluster.elected(start, 60)
    try Cluster.must(Cluster.leaders_now(found).size == 1, "leaders #{Cluster.leaders_now(found)}")
    settled = try Cluster.fair(found, 20)
    try Cluster.must(Cluster.leaders_now(settled) == Cluster.leaders_now(found), "the leader changed")
    Cluster.must(settled.nodes.map(->(n) { n.term }) == found.nodes.map(->(n) { n.term }), "an election began again")
  end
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
