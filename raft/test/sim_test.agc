import Prop from "pkg/prop/prop"
import Cluster from "cluster"
import Core from "../src/core"
import Invariants from "invariants"
import Log from "../src/log"
import Rpc from "../src/rpc"
import Sim from "sim"
import Types from "../src/types"

# The properties of the simulator: under a random plan, every rule of invariants.agc holds after every step of
# every node,
# and `Sim.play` ends with the proof that, once the faults stop, a leader is elected and the commands that it is given
# are on every node. A plan is a value that its seed replays, and a failed property prints the plan that it shrank to,
# with the seed of the check. The step budget of a test file is a million for each test and one more, and it is spent
# by the runs (0.3 million each, 0.8 at the most) and by the shrinking, so the runs of a test are sized for the file,
# with its unit tests of the rules, which cost nothing and add to the budget. Each property has the faults of one kind.
private

# The numbers of the acts: a command, a crash of a node, of the leader, a cut of nodes, a cut of the leader.
PROPOSE = 0
CRASH = 1
CRASH_LEADER = 2
CUT = 3
ISOLATE = 4

# What a family of plans may do: the acts that it picks from (the first is the simplest, and what a plan shrinks to),
# and the most of each fault.
struct Profile
  acts: List[Int]
  drop: Int
  duplicate: Int
  jitter: Int
  disk: Int
end

def act_of(kind: Int, node: Int, arg: Int) -> Sim.Act
  if kind == PROPOSE
    Sim.Act.Propose(node + arg)
  elsif kind == CRASH
    Sim.Act.Crash(node, 2 * arg)
  elsif kind == CRASH_LEADER
    Sim.Act.CrashLeader(node, 2 * arg)
  elsif kind == CUT
    Sim.Act.Cut(arg, 8 + 5 * node)
  else
    Sim.Act.Isolate(node, 8 + 2 * arg)
  end
end

def plans(profile: Profile) -> Prop.Gen[Sim.Plan]
  head = Prop.pair(Prop.pair(Prop.one_of([3, 5]), Prop.one_of([64, 1, 2])), Prop.int(0, 100_000))
  rates = Prop.pair(
    Prop.pair(Prop.int(0, profile.drop), Prop.int(0, profile.duplicate)),
    Prop.pair(Prop.int(0, profile.jitter), Prop.int(0, profile.disk)),
  )

  move = Prop.pair(Prop.int(0, 6), Prop.pair(Prop.one_of(profile.acts), Prop.pair(Prop.int(0, 4), Prop.int(0, 31))))

  Prop.map_shown(Prop.pair(Prop.pair(head, rates), Prop.pair(Prop.list(move, 10), Prop.int(0, 12))), &Sim.show) do |p|
    Sim.Plan(
      size: p.first.first.first.first,
      seed: p.first.first.second,
      batch: p.first.first.first.second,
      rates: Sim.Rates(
        drop: p.first.second.first.first,
        duplicate: p.first.second.first.second,
        jitter: p.first.second.second.first,
        disk: p.first.second.second.second,
      ),
      moves: p.second.first.map(
        ->(m) { Sim.Move(gap: m.first, act: act_of(m.second.first, m.second.second.first, m.second.second.second)) },
      ),
      tail: p.second.second,
    )
  end
end

def holds(profile: Profile, runs: Int) -> Result[Void]
  Prop.check(plans(profile), Prop.Config(runs: runs)) do |plan|
    try Sim.play(plan)
    ok()
  end
end

def test_a_network_that_loses_repeats_and_reorders_keeps_the_rules() -> Result[Void]
  holds(Profile(acts: [PROPOSE], drop: 40, duplicate: 30, jitter: 12, disk: 3), 5)
end

def test_partitions_and_isolated_leaders_keep_the_rules() -> Result[Void]
  holds(Profile(acts: [PROPOSE, CUT, ISOLATE], drop: 5, duplicate: 5, jitter: 3, disk: 20), 5)
end

def test_crashes_and_slow_disks_keep_the_rules() -> Result[Void]
  holds(Profile(acts: [PROPOSE, CRASH, CRASH_LEADER], drop: 5, duplicate: 5, jitter: 3, disk: 30), 5)
end

def test_every_fault_at_once_keeps_the_rules() -> Result[Void]
  holds(Profile(acts: [PROPOSE, CRASH, CRASH_LEADER, CUT, ISOLATE], drop: 25, duplicate: 20, jitter: 8, disk: 20), 5)
end

# The rules of invariants.agc, each shown to refuse a state that breaks it, so that the properties above cannot
# pass for
# lack of a check.
def entry(index: Int, term: Int, data: Int) -> Types.Entry
  Types.Entry(index: index, term: term, kind: Types.EntryKind.Command, data: Cluster.command(data))
end

def disk_with(entries: List[Types.Entry]) -> Core.Saved
  Core.Saved(term: 3, voted_for: none, log: Log.Log(entries: entries))
end

def node_with(entries: List[Types.Entry]) -> Core.Node
  Core.recover(Cluster.config(["n0", "n1", "n2"], "n0", 1), 0, disk_with(entries)).unwrap!
end

def leader_with(entries: List[Types.Entry]) -> Core.Node = node_with(entries).with(role: Core.Role.Leader)

def refused[T](result: Result[T], part: String) -> Result[Void]
  Test.assert(
    not result.ok? and result.message.include?(part),
    "expected an error with \"#{part}\", got #{result.message}",
  )
end

def test_two_leaders_in_a_term_and_a_leader_without_what_was_committed_are_refused() -> Result[Void]
  seven = entry(1, 1, 7)
  history = Invariants.empty(3).with(committed: [seven])
  try refused(Invariants.leading(history.with(leaders: {3: "n1"}), 3, leader_with([seven])), "lead term 3")
  try refused(Invariants.leading(history, 3, leader_with([])), "without all that was committed")
  Test.eq(Invariants.leading(history, 3, leader_with([seven])).unwrap!.leaders.get(3, ""), "n0")
end

def test_a_command_that_was_acknowledged_must_be_in_the_log_of_a_later_leader_as_it_was_given() -> Result[Void]
  seven = entry(1, 1, 7)
  history = Invariants.empty(3).with(committed: [seven], accepted: {"1/1": seven})
  try refused(Invariants.acknowledged(history, leader_with([entry(1, 1, 9)])), "acknowledged")
  try Invariants.acknowledged(history, leader_with([seven]))
  # A command that was accepted and not committed may be lost.
  Invariants.acknowledged(history.with(committed: [entry(1, 2, 7)]), leader_with([]))
end

def committing(entries: List[Types.Entry], effects: List[Core.Effect]) -> Core.Stepped
  Core.Stepped(node: node_with(entries).with(commit_index: entries.size), effects: effects)
end

def test_a_node_may_commit_only_what_the_run_committed_on_a_majority_of_disks() -> Result[Void]
  seven = entry(1, 1, 7)
  nine = entry(1, 1, 9)
  history = Invariants.empty(3).with(committed: [seven])
  names = ["n0", "n1", "n2"]
  held = [disk_with([seven]), disk_with([seven]), disk_with([])]
  apply = [Core.Effect.Apply(1, 1)]
  before = node_with([])
  try refused(Invariants.commits(history, names, 0, before, committing([nine], apply), held), "has committed")
  try refused(
    Invariants.commits(history, names, 0, before, committing([seven], apply), [held[0], held[2], held[2]]),
    "disk of 1 of 3",
  )

  try refused(Invariants.commits(history, names, 0, before, committing([seven], []), held), "applied")
  try refused(Invariants.durable(history, [held[0], held[2], held[2]]), "disk of 1 of 3")
  try Invariants.durable(history, held)
  Test.eq(
    Invariants.commits(Invariants.empty(3), names, 0, before, committing([seven], apply), held).unwrap!.committed,
    [seven],
  )
end

def test_the_state_machines_are_handed_the_same_commands_in_order() -> Result[Void]
  names = ["n0", "n1", "n2"]
  seven = entry(1, 1, 7)
  stepped = committing([seven], [Core.Effect.Apply(1, 1)])
  skipped = committing([seven], [Core.Effect.Apply(2, 2)])
  try refused(Invariants.applying(Invariants.empty(3), names, 0, skipped), "was handed")
  other = Invariants.empty(3).with(applied: [[], [entry(1, 1, 9)], []])
  try refused(Invariants.applying(other, names, 0, stepped), "applied different commands")
  handed = Invariants.applying(Invariants.empty(3), names, 0, stepped).unwrap!
  try Test.eq(handed.applied[0], [seven])
  # A node that starts again is handed them from the first.
  Test.eq(Invariants.restarted(handed, 0).applied[0], [])
end

def test_a_reply_is_not_sent_before_its_entries_are_on_the_disk_or_for_entries_not_sent_nor_a_vote_not_held() -> Result[Void]
  node = node_with([entry(1, 1, 7)])
  empty = disk_with([])
  sent = Invariants.empty(3).with(heard: {"n0/3/n1": 1})
  ack = Rpc.Message.Appended(Rpc.AppendReply(term: 3, success: true, match_index: 1))
  try refused(Invariants.message(sent, empty, node, "n1", ack, 64), "before its disk had it")
  try Invariants.message(sent, disk_with([entry(1, 1, 7)]), node, "n1", ack, 64)
  try refused(
    Invariants.message(Invariants.empty(3), disk_with([entry(1, 1, 7)]), node, "n1", ack, 64),
    "has not sent it in term 3",
  )

  vote = Rpc.Message.Voted(Rpc.VoteReply(term: 3, granted: true))
  try refused(Invariants.message(sent, empty, node, "n1", vote, 64), "a vote that it does not hold")
  one = Rpc.AppendEntries(
    term: 3,
    leader: "n0",
    prev_index: 0,
    prev_term: 0,
    entries: [entry(1, 1, 7), entry(2, 1, 8)],
    leader_commit: 0,
  )

  refused(Invariants.message(sent, empty, node, "n1", Rpc.Message.Append(one), 1), "a message with 2 entries")
end

def test_logs_that_agree_on_a_term_agree_on_what_comes_before_it_and_a_leader_keeps_its_log() -> Result[Void]
  a = node_with([entry(1, 1, 7), entry(2, 2, 8)])
  b = node_with([entry(1, 1, 9), entry(2, 2, 8)])
  try refused(Invariants.log_matching([a, b], 0), "same term at 2")
  try Invariants.log_matching([a, a], 0)
  leader = leader_with([entry(1, 1, 7)])
  try refused(Invariants.append_only(leader, leader.with(log: Log.Log(entries: [entry(1, 1, 9)]))), "changed its log")
  Invariants.append_only(leader, leader.with(log: Log.Log(entries: [entry(1, 1, 7), entry(2, 1, 8)])))
end
