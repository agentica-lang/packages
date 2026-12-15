import Prop from "pkg/prop/prop"
import Cluster from "cluster"
import Core from "../src/core/core"
import Invariants from "invariants"
import Log from "../src/core/log"
import Members from "../src/core/members"
import Rpc from "../src/core/rpc"
import Sim from "sim"
import Types from "../src/types"
import Versions from "../src/core/versions"

# The properties of the simulator: under a random plan, every rule of invariants.agc holds after every step of every
# node, and `Sim.play` ends with the proof that, once the faults stop, a leader is elected and the commands that it is
# given are on every node. A failed property prints the plan that it shrank to, as the `Sim.Plan(...)` that replays it
# (its `sim_seed` makes the run), and the seed of `prop`, which makes the plan (`Prop.Config(seed: some(N))`, or
# `agentica --seed N test` for the whole file).
#
# The step budget of a test file is a million for each test and one more, and the runs (0.3 million each, 0.8 at the
# most) and the shrinking spend it, so a property has 4 runs. The unit tests of the rules cost nothing and add to the
# budget. RAFT_SIM_RUNS sets the runs of a property, which the nightly workflow raises (with no step limit).
private

# The numbers of the acts: a command, a crash of a node, of the leader, a cut of nodes, a cut of the leader, a cut in
# one direction, a leader that hears nothing, a read, a call that a client makes to any node, a change of the members,
# a node that goes down for good, a node that comes back on a wiped disk.
PROPOSE = 0
CRASH = 1
CRASH_LEADER = 2
CUT = 3
ISOLATE = 4
MUTE = 5
DEAFEN = 6
READ = 7
CALL = 8
CHANGE = 9
GONE = 10
WIPE = 11

# The newest version of the machine that a plan draws for a node.
NEWEST = 3

# A `snapshot_every` that a run never reaches.
NEVER = 1_000_000

# What a family of plans may do: the acts that it picks from (the first is the simplest, and what a plan shrinks to),
# the most moves of a plan, the most of each fault, and the most nodes that are not members at the start.
struct Profile
  acts: List[Int]
  moves: Int
  drop: Int
  duplicate: Int
  jitter: Int
  disk: Int
  spare: Int = 0
end

# The runs of a property.
def runs() -> Int = System.env("RAFT_SIM_RUNS").unwrap_or("4").to_i.unwrap_or(4)

# A move: the kind of act and three numbers that it reads as it needs (a node, a few ticks, a set of nodes).
def act_of(kind: Int, node: Int, arg: Int, extra: Int) -> Sim.Act
  mask = arg + 32 * (extra % 4)
  if kind == PROPOSE
    Sim.Act.Propose(node + arg)
  elsif kind == CRASH
    Sim.Act.Crash(node, 2 * arg)
  elsif kind == CRASH_LEADER
    Sim.Act.CrashLeader(node, 2 * arg)
  elsif kind == CUT
    Sim.Act.Cut(mask, 8 + 4 * node)
  elsif kind == ISOLATE
    Sim.Act.Isolate(node, 8 + 2 * arg)
  elsif kind == MUTE
    Sim.Act.Mute(mask, extra, 8 + 4 * node)
  elsif kind == READ
    Sim.Act.Read(node + arg)
  elsif kind == CALL
    Sim.Act.Call(node + arg, extra)
  elsif kind == CHANGE
    Sim.Act.Change(node + arg)
  elsif kind == GONE
    Sim.Act.Gone(node + arg)
  elsif kind == WIPE
    Sim.Act.Wipe(node + arg, 2 * arg)
  else
    Sim.Act.Deafen(node, 8 + 2 * arg)
  end
end

# A profile with spare nodes has a group that grows: at least two nodes, and one of them is a spare, as many as the
# draw says up to the profile's, never all of them.
def grown_size(size: Int, growing: Bool) -> Int
  if growing and size < 2
    2
  else
    size
  end
end

def spare_of(draw: Int, size: Int, most: Int) -> Int
  if most < 1
    0
  else
    1 + draw % [most, size - 1].min.unwrap!
  end
end

# The spare nodes of a group that grows support the newest version that a plan draws: the first change of its opening
# adds one, and a program that supports less than the group must not be added.
def supported(versions: List[Int], size: Int, members: Int, growing: Bool) -> List[Int]
  if growing
    (0...size).map(->(k) { newest_of(versions.drop(k).take(1), k >= members) })
  else
    versions
  end
end

def newest_of(version: List[Int], spare: Bool) -> Int
  if spare
    NEWEST
  else
    version.sum
  end
end

def plans(profile: Profile) -> Prop.Gen[Sim.Plan]
  head = Prop.pair(Prop.pair(Prop.one_of([1, 2, 3, 4, 5, 7]), Prop.one_of([64, 1, 2])), Prop.int(0, 100_000))
  rates = Prop.pair(
    Prop.pair(Prop.int(0, profile.drop), Prop.int(0, profile.duplicate)),
    Prop.pair(Prop.int(0, profile.jitter), Prop.int(0, profile.disk)),
  )

  numbers = Prop.pair(Prop.int(0, 6), Prop.pair(Prop.int(0, 31), Prop.int(0, 127)))
  move = Prop.pair(Prop.int(0, 6), Prop.pair(Prop.one_of(profile.acts), numbers))
  script = Prop.pair(Prop.list(move, profile.moves), Prop.int(0, 12))
  # No snapshot in the runs that a plan shrinks to, then one every few entries, so that most runs have them.
  every = Prop.one_of([NEVER, 3, 6])
  # The newest version that each node supports to begin with, and how far a restart upgrades it, as a rolling upgrade
  # does; the plans that it shrinks to have all nodes on version 0.
  upgrades = Prop.pair(Prop.pair(Prop.list(Prop.int(0, NEWEST), 7), Prop.int(0, NEWEST)), Prop.int(0, profile.spare))

  Prop.map_shown(
    Prop.pair(Prop.pair(Prop.pair(Prop.pair(head, rates), script), every), upgrades),
    &Sim.show,
  ) do |whole|
    all = whole.first
    p = all.first
    growing = profile.spare > 0
    size = grown_size(p.first.first.first.first, growing)
    spare = spare_of(whole.second.second, size, profile.spare)
    Sim.Plan(
      size: size,
      sim_seed: p.first.first.second,
      batch: p.first.first.first.second,
      snapshot_every: all.second,
      rates: Sim.Rates(
        drop: p.first.second.first.first,
        duplicate: p.first.second.first.second,
        jitter: p.first.second.second.first,
        disk: p.first.second.second.second,
      ),
      moves: p.second.first.map(->(m) { Sim.Move(gap: m.first, act: move_of(m.second.first, m.second.second)) }),
      tail: p.second.second,
      versions: supported(whole.second.first.first, size, size - spare, growing),
      newest: whole.second.first.second,
      spare: spare,
      grow: growing,
    )
  end
end

def move_of(kind: Int, numbers: Prop.Pair[Int, Prop.Pair[Int, Int]]) -> Sim.Act
  act_of(kind, numbers.first, numbers.second.first, numbers.second.second)
end

# A profile with spare nodes opens each plan with a change that commits, so the rules are proved over a group that
# changed and the run says it: a plan that commits none is a failure.
def holds(profile: Profile, count: Int) -> Result[Void]
  Prop.check(plans(profile), Prop.Config(runs: count)) do |plan|
    played = try Sim.play(plan)
    try Test.assert(profile.spare == 0 or played.changes >= 1, "the plan committed no change of the members")
    ok()
  end
end

def test_a_network_that_loses_repeats_and_reorders_keeps_the_rules() -> Result[Void]
  holds(Profile(acts: [PROPOSE, READ, CALL], moves: 10, drop: 40, duplicate: 30, jitter: 12, disk: 3), runs())
end

def test_partitions_and_one_way_cuts_keep_the_rules() -> Result[Void]
  acts = [PROPOSE, READ, CUT, ISOLATE, MUTE, DEAFEN, READ, CALL]
  holds(Profile(acts: acts, moves: 10, drop: 5, duplicate: 5, jitter: 3, disk: 20), runs())
end

def test_crashes_and_slow_disks_keep_the_rules() -> Result[Void]
  acts = [PROPOSE, READ, CRASH, CRASH_LEADER, CALL]
  holds(Profile(acts: acts, moves: 10, drop: 5, duplicate: 5, jitter: 3, disk: 30), runs())
end

# A leader that is crashed again and again, over a long plan: terms and logs that move on while the nodes are down.
def test_a_leader_that_crashes_again_and_again_keeps_the_rules() -> Result[Void]
  acts = [PROPOSE, CRASH_LEADER, CRASH_LEADER, CRASH, CALL]
  holds(Profile(acts: acts, moves: 30, drop: 5, duplicate: 5, jitter: 3, disk: 10), (runs() + 2) / 3)
end

# Calls given to any node, followers too, while the leader is cut off or crashed and the disks are slow, so that a
# follower holds a read that waits for its state, and a command that was handed over is deposed or times out.
def test_calls_through_followers_keep_the_rules() -> Result[Void]
  acts = [PROPOSE, CALL, CALL, CALL, ISOLATE, CRASH_LEADER]
  holds(Profile(acts: acts, moves: 8, drop: 5, duplicate: 5, jitter: 3, disk: 20), (runs() + 1) / 2)
end

# Single-server changes while the network, the disks and the nodes fail: the rules of Figure 3 hold across the groups
# that the changes make, a leader has at most one change that is not committed, a node that was added catches up and is
# made a voter, a leader that is removed leads until the change commits and steps down, nodes go for good, and nodes
# that were added come back on a wiped disk with another uid, which no vote or ack of theirs counts for the record that
# the group holds of them (`Invariants.stranger`, `counting`).
def test_changes_of_the_members_keep_the_rules() -> Result[Void]
  acts = [PROPOSE, CHANGE, CHANGE, CHANGE, READ, CRASH, CRASH_LEADER, ISOLATE, CALL, GONE, WIPE, WIPE]
  holds(Profile(acts: acts, moves: 16, drop: 10, duplicate: 10, jitter: 4, disk: 10, spare: 2), (runs() + 3) / 4)
end

def test_every_fault_at_once_keeps_the_rules() -> Result[Void]
  acts = [PROPOSE, READ, CRASH, CRASH_LEADER, CUT, ISOLATE, MUTE, DEAFEN, READ, CALL]
  holds(Profile(acts: acts, moves: 10, drop: 25, duplicate: 20, jitter: 8, disk: 20), (runs() + 1) / 2)
end

# The rules of invariants.agc, each shown to refuse a state that breaks it, so that the properties above cannot pass
# for lack of a check.
def entry(index: Int, term: Int, data: Int) -> Types.Entry
  Types.Entry(index: index, term: term, kind: Types.EntryKind.Command, data: Cluster.command(data))
end

def disk_with(entries: List[Types.Entry]) -> Core.Saved
  Core.Saved(term: 3, voted_for: none, log: Log.append(Log.empty(), entries))
end

def names() -> List[String] = ["n0", "n1", "n2"]

def node_with(entries: List[Types.Entry]) -> Core.Node
  Core.recover(Cluster.config(names(), "n0", 1), 0, disk_with(entries)).unwrap!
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
  names = ["n0", "n1", "n2"]
  history = Invariants.empty(3).with(committed: [seven], votes: {"0/0/3": "n0", "1/0/3": "n0"})
  try refused(Invariants.leading(history.with(leaders: {3: "n1"}), names, leader_with([seven])), "lead term 3")
  try refused(Invariants.leading(history, names, leader_with([])), "without all that was committed")
  Test.eq(Invariants.leading(history, names, leader_with([seven])).unwrap!.leaders.get(3, ""), "n0")
end

def config_entry(index: Int, members: List[Types.Member], term: Int = 1) -> Types.Entry
  Types.Entry(index: index, term: term, kind: Types.EntryKind.Config, data: Members.data(members).unwrap!)
end

def test_a_log_changes_its_members_by_one_name_and_only_so() -> Result[Void]
  h = Invariants.empty(3)
  start = node_with([])
  four = Types.voters(["n0", "n1", "n2", "n3"])
  try Invariants.changing(h, start, node_with([config_entry(1, four)]))
  # Two at once, from the members of the options.
  five = four + [Types.Member(name: "n4")]
  try refused(Invariants.changing(h, start, node_with([config_entry(1, five)])), "not one member")
  # A member that changes its record is one change: a promotion.
  learning = Types.voters(["n0", "n1", "n2"]) + [Types.Member(name: "n3", membership: Types.Membership.Promotable)]
  promoted = four
  try Invariants.changing(h, start, node_with([config_entry(1, learning), config_entry(2, promoted)]))
  try refused(
    Invariants.changing(h, start, node_with([config_entry(1, four), config_entry(2, four)])),
    "not one member",
  )

  broken = Types.Entry(index: 1, term: 1, kind: Types.EntryKind.Config, data: "x".bytes)
  noisy = start.with(log: Log.append(Log.empty(), [broken]))
  try refused(Invariants.changing(h, start, noisy), "does not hold members")
  # A leader changes nothing in the step that makes it leader, and a snapshot holds what the run committed.
  try refused(Invariants.changing(h, start, leader_with([config_entry(1, four)])), "step that made it leader")
  held = Types.Snapshot(index: 1, term: 1, members: four, bytes: "".bytes)
  committed = Invariants.empty(3).with(committed: [entry(1, 1, 7)])
  try refused(Invariants.changing(committed, start, start.with(snapshot: some(held))), "with the members")
  try refused(Invariants.changing(h, start, start.with(snapshot: some(held))), "the run had committed 0")
  Test.eq(
    Invariants.changing(committed, start, start.with(snapshot: some(held.with(members: Types.voters(names()))))).ok?,
    true,
  )
end

def test_a_leader_is_a_voter_of_its_group_with_one_change_open_and_none_before_its_term_commits() -> Result[Void]
  h = Invariants.empty(3)
  four = Types.voters(["n0", "n1", "n2", "n3"])
  five = four + [Types.Member(name: "n4")]
  leader = leader_with([])
  try refused(Invariants.changing(h, leader, leader.with(members: Types.voters(["n1", "n2"]))), "not a voter of")
  learner = [Types.Member(name: "n0", membership: Types.Membership.NonVoter), Types.Member(name: "n1")]
  committed = leader_with([entry(1, 3, 7)]).with(commit_index: 1)
  try refused(Invariants.changing(h, committed, committed.with(members: learner)), "not a voter of")
  # Two changes that the run has not committed, and one of them committed.
  two = leader_with([config_entry(1, four), config_entry(2, five)])
  try refused(Invariants.changing(h, two, two), "leads with 2 changes")
  try Invariants.changing(h.with(committed: [config_entry(1, four)]), two, two)
  # The leader of term 3 has committed an entry of term 1 only when it appends a change.
  old = entry(1, 1, 7)
  early = leader_with([old]).with(commit_index: 1)
  started = leader_with([old, config_entry(2, four, 3)]).with(commit_index: 1)
  try refused(Invariants.changing(h.with(committed: [old]), early, started), "before it committed an entry")
  own = entry(1, 3, 7)
  Invariants.changing(
    h.with(committed: [own]),
    leader_with([own]).with(commit_index: 1),
    leader_with([own, config_entry(2, four, 3)]).with(commit_index: 1),
  )
end

def test_a_leader_that_is_removed_leads_only_until_the_change_that_removes_it_is_committed() -> Result[Void]
  h = Invariants.empty(3)
  rest = Types.voters(["n1", "n2"])
  removing = config_entry(1, rest, 3)
  leader = leader_with([removing])
  try Invariants.changing(h, leader, leader)
  # The leader knows that the change is committed, and it has not stepped down.
  try refused(Invariants.changing(h, leader, leader.with(commit_index: 1)), "not a voter of")
  # A follower that is out of the list is nothing to check.
  Invariants.changing(h, leader, leader.with(commit_index: 1, role: Core.Role.Follower(none)))
end

def test_a_leader_that_retires_commits_only_an_entry_of_its_term_and_only_when_it_was_no_voter() -> Result[Void]
  rest = Types.voters(["n1", "n2"])
  disks = [disk_with([]), disk_with([entry(1, 3, 7)]), disk_with([entry(1, 3, 7)])]
  older = entry(1, 1, 7)
  before = leader_with([older]).with(members: rest)
  after = before.with(role: Core.Role.Follower(none), commit_index: 1)
  stepped = Core.Stepped(node: after, effects: [Core.Effect.Apply([older])])
  try refused(Invariants.commits(Invariants.empty(3), names(), 0, before, stepped, disks), "of term some(1) in 3")
  own = entry(1, 3, 7)
  own_before = leader_with([own]).with(members: rest)
  own_after = own_before.with(role: Core.Role.Follower(none), commit_index: 1)
  retired = Core.Stepped(node: own_after, effects: [Core.Effect.Apply([own])])
  try Invariants.commits(Invariants.empty(3), names(), 0, own_before, retired, disks)
  # A leader that is a voter does not stop leading by a commit: it is no exception.
  voter = leader_with([own])
  stopped = Core.Stepped(
    node: voter.with(role: Core.Role.Follower(none), commit_index: 1),
    effects: [Core.Effect.Apply([own])],
  )

  refused(
    Invariants.commits(Invariants.empty(3), names(), 0, voter, stopped, disks),
    "before any leader of the run did",
  )
end

def test_a_leader_that_is_no_voter_and_no_leader_that_was_taken_out_has_committed_no_entry_of_its_term() -> Result[Void]
  h = Invariants.empty(3)
  learner = [Types.Member(name: "n0", membership: Types.Membership.NonVoter)] + Types.voters(["n1", "n2"])
  own = entry(2, 3, 7)
  leading = leader_with([config_entry(1, learner), own]).with(commit_index: 1)
  try Invariants.changing(h, leading, leading)
  try refused(Invariants.changing(h, leading, leading.with(commit_index: 2)), "committed an entry of its term")
  try refused(Invariants.changing(h, leading, leading.with(members: Types.voters(["n1", "n2"]))), "not a voter of")
  # A leader whose record names other data is not that member: it was elected by no rule.
  strange = (
    [Types.Member(name: "n0", membership: Types.Membership.NonVoter, uid: "other")] +
    Types.voters(["n1", "n2"])
  )

  alien = leader_with([config_entry(1, strange), own]).with(commit_index: 1)
  try refused(Invariants.changing(h, alien, alien), "not a voter of")
  try Invariants.changing(h, leading, leading.with(commit_index: 2, role: Core.Role.Follower(none)))
  # It does not retire before an entry of its term is committed, though the entry of its list is.
  refused(
    Invariants.changing(h, leading, leading.with(role: Core.Role.Follower(none))),
    "no entry of the term committed",
  )
end

def test_a_member_that_does_not_vote_asks_for_votes_only_after_it_refused_a_voter_behind_its_log() -> Result[Void]
  h = Invariants.empty(3)
  learner = [Types.Member(name: "n0", membership: Types.Membership.NonVoter)] + Types.voters(["n1", "n2"])
  node = node_with([config_entry(1, learner)]).with(commit_index: 1)
  asking = Core.Stepped(node: node.with(term: 4, voted_for: some("n0"), role: Core.Role.Candidate([])), effects: [])

  try refused(Invariants.leave(h, 0, node, asking, Core.Input.Tick(9)), "refused no voter")
  # A node whose record names other data than its own asks for nothing, whatever it refused.
  strange = (
    [Types.Member(name: "n0", membership: Types.Membership.NonVoter, uid: "other")] +
    Types.voters(["n1", "n2"])
  )

  alien = node_with([config_entry(1, strange)]).with(commit_index: 1)
  alien_asking = Core.Stepped(
    node: alien.with(term: 4, voted_for: some("n0"), role: Core.Role.Candidate([])),
    effects: [],
  )

  try refused(
    Invariants.leave(h.with(outpaced: [true, false, false]), 0, alien, alien_asking, Core.Input.Tick(9)),
    "other data",
  )

  # It counts no vote of its own, and none of a node that is no voter.
  try Invariants.ballots(asking)
  counting = Core.Stepped(node: asking.node.with(role: Core.Role.Candidate(["n1"])), effects: [])
  try Invariants.ballots(counting)
  try refused(
    Invariants.ballots(Core.Stepped(node: asking.node.with(role: Core.Role.Candidate(["n0"])), effects: [])),
    "n0, which is no voter",
  )

  # A member that an entry that is not committed takes out is needed, whatever it refused.
  taken = node_with([config_entry(1, learner)])
  try Invariants.leave(h, 0, taken, asking, Core.Input.Tick(9))
  # The refusal is of a voter, in its term, with a request whose last entry is behind the log of the node.
  no = Rpc.Message.Voted(Rpc.VoteReply(term: 3, granted: false))
  refusing = Core.Stepped(node: node, effects: [Core.Effect.Send("n1", no)])
  behind = Cluster.request(3, "n1", 0, 0)
  noted = try Invariants.leave(h, 0, node, refusing, Core.Input.Received("n1", behind))
  try Test.eq(noted.outpaced, [true, false, false])
  used = try Invariants.leave(noted, 0, node, asking, Core.Input.Tick(9))
  try Test.eq(used.outpaced[0], false)
  try refused(Invariants.leave(used, 0, node, asking, Core.Input.Tick(9)), "refused no voter")
  level = Cluster.request(3, "n1", 1, 1)
  try Test.eq(Invariants.leave(h, 0, node, refusing, Core.Input.Received("n1", level)).unwrap!.outpaced[0], false)
  try Test.eq(Invariants.leave(h, 0, node, refusing, Core.Input.Received("n2", behind)).unwrap!.outpaced[0], false)
  # The leader that the node follows clears it.
  heard = Rpc.AppendEntries(term: 3, leader: "n1", prev_index: 0, prev_term: 0, entries: [], leader_commit: 0)
  append = Rpc.Message.Append(heard)
  following = Core.Stepped(node: node.with(role: Core.Role.Follower(some("n1"))), effects: [])
  cleared = try Invariants.leave(noted, 0, node, following, Core.Input.Received("n1", append))
  try Test.eq(cleared.outpaced[0], false)
  refused(Invariants.leave(cleared, 0, node, asking, Core.Input.Tick(9)), "refused no voter")
end

def test_a_member_is_made_a_voter_only_when_its_disk_holds_the_entry_of_its_target() -> Result[Void]
  catching = (
    Types.voters(["n0", "n1"]) +
    [Types.Member(name: "n2", membership: Types.Membership.Promotable, target: some(1))]
  )

  promoted = Types.voters(["n0", "n1", "n2"]).take(2) + [Types.Member(name: "n2", target: some(1))]
  seven = entry(1, 3, 7)
  before = leader_with([seven]).with(members: catching)
  after = leader_with([seven, config_entry(2, promoted, 3)]).with(members: promoted)
  h = Invariants.empty(3).with(committed: [seven])
  try refused(
    Invariants.promoted(h, names(), before, after, [disk_with([seven]), disk_with([seven]), disk_with([])]),
    "before its disk held",
  )

  try Invariants.promoted(h, names(), before, after, [disk_with([seven]), disk_with([seven]), disk_with([seven])])
  # A member that has no target, or another one, was not made a voter by a leader that knew how far it should go.
  other = promoted.take(2) + [Types.Member(name: "n2", target: some(0))]
  moved = leader_with([seven, config_entry(2, other, 3)]).with(members: other)
  held = [disk_with([seven]), disk_with([seven]), disk_with([seven])]
  refused(Invariants.promoted(h, names(), before, moved, held), "another target")
end

def test_a_commit_that_the_step_of_a_promotion_makes_counts_the_voters_that_the_leader_had_before() -> Result[Void]
  seven = entry(1, 3, 7)
  one = [Types.Member(name: "n0")]
  two = one + [Types.Member(name: "n1")]
  before = leader_with([]).with(members: one)
  after = leader_with([seven]).with(members: two, commit_index: 1)
  stepped = Core.Stepped(node: after, effects: [Core.Effect.Apply([seven])])
  disks = [disk_with([seven]), disk_with([]), disk_with([])]
  # The entry committed under the list of one voter, the leader's, whose disk holds it.
  Test.eq(Invariants.commits(Invariants.empty(3), names(), 0, before, stepped, disks).unwrap!.quorums, {1: [0]})
end

# A leader that never was a voter is not excused by a change of another member that is not committed.
def test_a_leader_that_is_no_voter_was_one_before_the_change_that_is_not_committed() -> Result[Void]
  learning = Types.voters(["n1", "n2"]) + [Types.Member(name: "n0", membership: Types.Membership.NonVoter)]
  first = config_entry(1, learning, 3)
  leader = leader_with([first, config_entry(2, learning + [Types.Member(name: "n3")], 3)]).with(commit_index: 1)
  try refused(Invariants.changing(Invariants.empty(3).with(committed: [first]), leader, leader), "not a voter of")
  # The same log on a leader that the second entry takes out.
  out = leader_with([entry(1, 3, 7), config_entry(2, Types.voters(["n1", "n2"]), 3)]).with(commit_index: 1)
  Invariants.changing(Invariants.empty(3).with(committed: [entry(1, 3, 7)]), out, out)
end

def append_of(entries: List[Types.Entry]) -> Rpc.Message
  Rpc.Message.Append(
    Rpc.AppendEntries(term: 3, leader: "n0", prev_index: 0, prev_term: 0, entries: entries, leader_commit: 0),
  )
end

def test_a_node_that_left_is_sent_the_log_up_to_the_entry_that_removed_it_and_no_more() -> Result[Void]
  log = [entry(1, 3, 7), config_entry(2, Types.voters(["n0", "n1"]), 3), entry(3, 3, 8)]
  leader = leader_with(log)
  h = Invariants.empty(3).with(initial: names())
  try Invariants.outsider(h, leader, "n2", append_of(log.take(2)))
  try refused(Invariants.outsider(h, leader, "n2", append_of(log)), "which the entry 2 removed")
  try Invariants.outsider(h, leader, "n1", append_of(log))
  try refused(Invariants.outsider(h, leader, "n9", append_of(log.take(1))), "which no entry removed")
  later = Rpc.InstallSnapshot(
    term: 3,
    leader: "n0",
    last_index: 3,
    last_term: 3,
    members: Types.voters(["n0", "n1"]),
    offset: 0,
    data: "".bytes,
    done: true,
  )

  try refused(Invariants.outsider(h, leader, "n2", Rpc.Message.Install(later)), "which the entry 2 removed")

  try Invariants.outsider(h, leader, "n2", Rpc.Message.Install(later.with(last_index: 2)))
  # An entry that a snapshot replaced in the log of the leader is read from what the run committed.
  compacted = leader.with(log: Log.compact(leader.log, 2, 3))
  refused(
    Invariants.outsider(h.with(committed: log.take(2)), compacted, "n2", append_of(log)),
    "which the entry 2 removed",
  )
end

def test_a_leader_stops_sending_to_a_node_that_left_only_when_its_disk_holds_its_removal() -> Result[Void]
  removing = config_entry(2, Types.voters(["n0", "n1"]), 3)
  log = [entry(1, 3, 7), removing]
  known = Core.Progress(next_index: 3, match_index: 2)
  before = leader_with(log).with(commit_index: 2, progress: {"n1": known, "n2": known.with(leaves_at: 2)})
  after = before.with(progress: {"n1": known})
  h = Invariants.empty(3).with(committed: log, initial: names())
  behind = [disk_with(log), disk_with(log), disk_with(log.take(1))]
  try refused(Invariants.farewell(h, names(), before, after, behind), "before its disk held the entry 2")
  try Invariants.farewell(h, names(), before, after, [disk_with(log), disk_with(log), disk_with(log)])
  # What a wiped node acked covers the entries that its disk held when it was wiped, and no later one.
  try refused(
    Invariants.farewell(Invariants.wiped(h, 2, disk_with(log.take(1))), names(), before, after, behind),
    "before its disk held",
  )

  try Invariants.farewell(Invariants.wiped(h, 2, disk_with(log)), names(), before, after, behind)
  # An entry of the same index that the lost disk did not hold, a divergent one, is not excused.
  divergent = disk_with([entry(1, 3, 7), entry(2, 2, 9)])
  try refused(
    Invariants.farewell(Invariants.wiped(h, 2, divergent), names(), before, after, behind),
    "before its disk held",
  )

  # A leader that stops leading drops what it knew of every node.
  try Invariants.farewell(h, names(), before, after.with(role: Core.Role.Follower(none)), behind)
  refused(
    Invariants.farewell(h.with(committed: log.take(1)), names(), before, after, behind),
    "which no committed entry removed",
  )
end

def test_the_members_of_a_node_are_the_ones_that_its_own_log_and_snapshot_say() -> Result[Void]
  h = Invariants.empty(3)
  four = Types.voters(["n0", "n1", "n2", "n3"])
  grown = node_with([config_entry(1, four)])
  # The entry is cut from the log and the node keeps its member, and a node that never had it gets one.
  try refused(Invariants.changing(h, grown, grown.with(log: Log.empty())), "its log and snapshot say")
  try refused(Invariants.changing(h, node_with([]), node_with([]).with(members: four)), "its log and snapshot say")
  # The same names with another record are other members.
  learner = Types.voters(names()) + [Types.Member(name: "n3", membership: Types.Membership.NonVoter)]
  try refused(Invariants.changing(h, node_with([]), grown.with(members: learner)), "its log and snapshot say")
  held = Types.Snapshot(index: 1, term: 1, members: four, bytes: "".bytes)
  based = node_with([]).with(snapshot: some(held), log: Log.based(1, 1))
  committed = h.with(committed: [config_entry(1, four)])
  try refused(Invariants.changing(committed, node_with([]), based), "its log and snapshot say")
  try Invariants.changing(committed, node_with([]), based.with(members: four))
  Invariants.changing(h, grown, node_with([]))
end

def test_a_change_that_a_leader_took_is_committed_with_the_members_that_it_was_asked_for() -> Result[Void]
  four = Types.voters(["n0", "n1", "n2", "n3"])
  took = Core.Stepped(node: leader_with([]), effects: [Core.Effect.Accepted(1, 3)])
  asked = Invariants.accepting_change(Invariants.empty(3), four, took)
  other = config_entry(1, Types.voters(["n0", "n1"]), 3)
  wrong = committing([other], [Core.Effect.Apply([other])])
  disks = [disk_with([other]), disk_with([other]), disk_with([])]
  try refused(Invariants.commits(asked, names(), 0, node_with([]), wrong, disks), "was committed as another")
  right = config_entry(1, four, 3)
  held = [disk_with([right]), disk_with([right]), disk_with([])]
  done = try Invariants.commits(
    asked,
    names(),
    0,
    node_with([]),
    committing([right], [Core.Effect.Apply([right])]),
    held,
  )

  Test.eq(done.committed, [right])
end

def test_a_commit_counts_the_disks_of_the_voters_of_its_leader_and_not_of_all_the_nodes() -> Result[Void]
  seven = entry(1, 1, 7)
  five = ["n0", "n1", "n2", "n3", "n4"]
  # On three disks of five, and on one of the three voters that the leader has.
  disks = [disk_with([seven]), disk_with([]), disk_with([]), disk_with([seven]), disk_with([seven])]
  stepped = committing([seven], [Core.Effect.Apply([seven])])
  try refused(Invariants.commits(Invariants.empty(5), five, 0, node_with([]), stepped, disks), "disk of 1 of 3")
  history = Invariants.empty(5).with(committed: [seven], quorums: {1: [0, 1, 2]})
  try refused(Invariants.durable(history, disks), "disk of 1 of 3")
  Invariants.durable(history.with(quorums: {1: [0, 3, 4]}), disks)
end

def test_a_leader_needs_the_votes_of_a_majority_of_the_voters_of_its_own_members() -> Result[Void]
  names = ["n0", "n1", "n2"]
  alone = Invariants.empty(3).with(votes: {"0/0/3": "n0"})
  try refused(Invariants.leading(alone, names, leader_with([])), "with the votes of 1 of the 3 voters")
  # The vote of a node that is not one of its voters counts for nothing, and of a group of one its own is enough.
  strangers = Invariants.empty(4).with(votes: {"0/0/3": "n0", "3/0/3": "n0"})
  try refused(Invariants.leading(strangers, names + ["n3"], leader_with([])), "with the votes of 1 of the 3 voters")
  try Test.eq(Invariants.leading(alone, names, leader_with([]).with(members: [Types.Member(name: "n0")])).ok?, true)
  # The votes that count are those of the data that the record of the leader names: n1 was wiped once.
  renewed = leader_with([]).with(
    members: [Types.Member(name: "n0"), Types.Member(name: "n1", uid: "u1.1")] + Types.voters(["n2"]),
  )

  old = Invariants.empty(3).with(wipes: [0, 1, 0], votes: {"0/0/3": "n0", "1/0/3": "n0"})
  try refused(Invariants.leading(old, names, renewed), "with the votes of 1 of the 3 voters")
  Test.eq(Invariants.leading(old.with(votes: old.votes.put("1/1/3", "n0")), names, renewed).ok?, true)
end

def test_an_accepted_command_is_committed_as_given_and_a_leader_has_what_earlier_terms_committed() -> Result[Void]
  seven = entry(1, 1, 7)
  nine = entry(1, 1, 9)
  names = ["n0", "n1", "n2"]
  held = [disk_with([nine]), disk_with([nine]), disk_with([])]
  accepted = Invariants.empty(3).with(accepted: {"1/1": seven})
  try refused(
    Invariants.commits(accepted, names, 0, node_with([]), committing([nine], [Core.Effect.Apply([nine])]), held),
    "as another",
  )

  # What a later term committed is not owed to a leader that is elected after it: its votes were on their way.
  votes = {"0/0/3": "n0", "1/0/3": "n0"}
  later = Invariants.empty(3).with(committed: [seven, entry(2, 5, 8)], votes: votes)
  try Invariants.leading(later, names, leader_with([seven]))
  refused(Invariants.leading(later, names, leader_with([]).with(term: 7)), "without all that was committed")
end

def committing(entries: List[Types.Entry], effects: List[Core.Effect]) -> Core.Stepped
  Core.Stepped(node: leader_with(entries).with(commit_index: entries.size), effects: effects)
end

def test_a_node_may_commit_only_what_the_run_committed_on_a_majority_of_disks() -> Result[Void]
  seven = entry(1, 1, 7)
  nine = entry(1, 1, 9)
  history = Invariants.empty(3).with(committed: [seven], quorums: {1: [0, 1, 2]})
  names = ["n0", "n1", "n2"]
  held = [disk_with([seven]), disk_with([seven]), disk_with([])]
  apply = [Core.Effect.Apply([seven])]
  before = node_with([])
  try refused(
    Invariants.commits(history, names, 0, before, committing([nine], [Core.Effect.Apply([nine])]), held),
    "has committed",
  )

  try refused(
    Invariants.commits(history, names, 0, before, committing([seven], apply), [held[0], held[2], held[2]]),
    "disk of 1 of 3",
  )

  try refused(Invariants.commits(history, names, 0, before, committing([seven], []), held), "applied")
  try refused(Invariants.durable(history, [held[0], held[2], held[2]]), "disk of 1 of 3")
  try Invariants.durable(history, held)
  # The first node to commit an entry is the leader, and the run knows the members of every commit.
  follower = Core.Stepped(node: node_with([seven]).with(commit_index: 1), effects: apply)
  try refused(Invariants.commits(Invariants.empty(3), names, 0, before, follower, held), "before any leader")
  try refused(Invariants.durable(Invariants.empty(3).with(committed: [seven]), held), "no members")
  Test.eq(
    Invariants.commits(Invariants.empty(3), names, 0, before, committing([seven], apply), held).unwrap!.committed,
    [seven],
  )
end

def test_the_state_machines_are_handed_the_same_commands_in_order() -> Result[Void]
  names = ["n0", "n1", "n2"]
  seven = entry(1, 1, 7)
  stepped = committing([seven], [Core.Effect.Apply([seven])])
  skipped = committing([seven], [Core.Effect.Apply([entry(2, 1, 8)])])
  try refused(Invariants.applying(Invariants.empty(3), names, 0, skipped, 0), "was handed")
  other = Invariants.empty(3).with(applied: [[], [entry(1, 1, 9)], []])
  try refused(Invariants.applying(other, names, 0, stepped, 0), "applied different commands")
  handed = Invariants.applying(Invariants.empty(3), names, 0, stepped, 0).unwrap!
  try Test.eq(handed.applied[0], [seven])
  # A node that starts again is handed them from the first.
  Test.eq(Invariants.restarted(handed, 0, disk_with([])).applied[0], [])
end

def version_entry(index: Int, version: Int) -> Types.Entry
  Types.Entry(index: index, term: 1, kind: Types.EntryKind.Version, data: Versions.data(version))
end

def test_a_state_machine_is_not_handed_a_version_that_it_does_not_support_and_the_version_never_goes_down() -> Result[Void]
  names = ["n0", "n1", "n2"]
  two = version_entry(1, 2)
  stepped = committing([two], [Core.Effect.Apply([two])])
  try refused(Invariants.applying(Invariants.empty(3), names, 0, stepped, 1), "under version 2, supports 1")
  held = Invariants.applying(Invariants.empty(3), names, 0, stepped, 2).unwrap!
  one = version_entry(2, 1)
  down = Core.Stepped(node: node_with([two, one]).with(commit_index: 2), effects: [Core.Effect.Apply([one])])

  try refused(Invariants.applying(held, names, 0, down, 2), "Version(1) after version 2")
  # A snapshot says the version that the state machine had, and a node that cannot support it must not restore it.
  snapshot = Invariants.snapshot_of([two], 1, Types.voters(names))
  try Test.eq(snapshot.machine_version, 2)
  restoring = Core.Stepped(
    node: snapshot_node([two], 1).with(commit_index: 1),
    effects: [Core.Effect.Restore(snapshot)],
  )

  try refused(Invariants.applying(Invariants.empty(3), names, 0, restoring, 1), "supports 1")
  try Invariants.applying(Invariants.empty(3), names, 0, restoring, 2)
  ok()
end

def test_a_reply_is_not_sent_before_the_disk_or_for_entries_not_sent_nor_a_vote_not_held() -> Result[Void]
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

  try refused(Invariants.message(sent, empty, node, "n1", Rpc.Message.Append(one), 1), "a message with 2 entries")
  beat = Rpc.AppendEntries(term: 3, leader: "n0", prev_index: 0, prev_term: 0, entries: [], leader_commit: 0)
  refused(Invariants.message(sent, empty, node, "n1", Rpc.Message.Append(beat), 64), "sent the log of term 3")
end

def test_logs_that_agree_on_a_term_agree_on_what_comes_before_it_and_a_leader_keeps_its_log() -> Result[Void]
  a = node_with([entry(1, 1, 7), entry(2, 2, 8)])
  b = node_with([entry(1, 1, 9), entry(2, 2, 8)])
  try refused(Invariants.log_matching([a, b], 0), "same term at 2")
  try Invariants.log_matching([a, a], 0)
  leader = leader_with([entry(1, 1, 7)])
  try refused(
    Invariants.append_only(leader, leader.with(log: Log.append(Log.empty(), [entry(1, 1, 9)]))),
    "changed its log",
  )

  Invariants.append_only(leader, leader.with(log: Log.append(Log.empty(), [entry(1, 1, 7), entry(2, 1, 8)])))
end

def snapshot_node(entries: List[Types.Entry], term: Int) -> Core.Node
  held = Invariants.snapshot_of(entries, term, Types.voters(["n0", "n1", "n2"]))
  saved = Core.Saved(term: 3, voted_for: none, log: Log.based(held.index, term), snapshot: some(held))
  Core.recover(Cluster.config(["n0", "n1", "n2"], "n0", 1), 0, saved).unwrap!
end

def test_a_snapshot_must_hold_what_the_run_committed_and_what_the_other_state_machines_were_handed() -> Result[Void]
  seven = entry(1, 1, 7)
  names = ["n0", "n1", "n2"]
  history = Invariants.empty(3).with(committed: [entry(1, 2, 7)])
  before = node_with([])
  held = [disk_with([]), disk_with([]), disk_with([])]
  restoring = Core.Stepped(
    node: snapshot_node([seven], 1).with(commit_index: 1),
    effects: [Core.Effect.Restore(Invariants.snapshot_of([seven], 1, Types.voters(names)))],
  )

  # A snapshot whose last entry has the term of another entry than the one that the run committed at its index.
  try refused(Invariants.commits(history, names, 0, before, restoring, held), "not the one that was committed")
  other = Invariants.empty(3).with(applied: [[], [entry(1, 1, 9)], []])
  try refused(Invariants.applying(other, names, 0, restoring, 0), "applied different commands")
  restored = Invariants.applying(Invariants.empty(3), names, 0, restoring, 0).unwrap!
  try Test.eq(restored.applied[0], [seven])
  # A restart has the state of its snapshot, and its log is checked against what the others hold from there.
  Test.eq(Invariants.restarted(restored, 0, Core.saved(restoring.node)).applied[0], [seven])
end

def test_a_message_of_other_data_than_its_record_must_change_nothing_and_say_nothing() -> Result[Void]
  members = [Types.Member(name: "n0"), Types.Member(name: "n1", uid: "u1.0"), Types.Member(name: "n2")]
  node = node_with([]).with(members: members)
  voted = ->(uid: String) {
    Core.Input.Received("n1", Rpc.Message.Voted(Rpc.VoteReply(term: 5, granted: true, uid: uid)))
  }

  h = Invariants.empty(4)
  moved = Core.Stepped(node: node.with(term: 5), effects: [])
  spoke = Core.Stepped(node: node, effects: [Core.Effect.Deposed])
  try refused(Invariants.stranger(h, node, moved, voted.call("u1.1")), "of the data u1.1")
  try refused(Invariants.stranger(h, node, spoke, voted.call("u1.1")), "of the data u1.1")
  try Invariants.stranger(h, node, Core.Stepped(node: node.with(refused: 1), effects: []), voted.call("u1.1"))

  try refused(Invariants.stranger(h, node, Core.Stepped(node: node, effects: []), voted.call("u1.1")), "of the data")
  # The data that the record names may change it, and so may a message from a name that has no uid in its record.
  try Invariants.stranger(h, node, moved, voted.call("u1.0"))
  other = Core.Input.Received("n2", Rpc.Message.Voted(Rpc.VoteReply(term: 5, granted: true, uid: "u2.1")))
  try Invariants.stranger(h, node, moved, other)
  # A request that is ahead of the log of a node that does not lead is heard whoever sends it, one that is not is not.
  asking = ->(last_term: Int, last_index: Int) {
    Core.Input.Received(
      "n1",
      Rpc.Message.Request(
        Rpc.RequestVote(term: 5, candidate: "n1", last_log_index: last_index, last_log_term: last_term, uid: "u1.1"),
      ),
    )
  }

  try Invariants.stranger(h, node, moved, asking.call(9, 9))
  try refused(Invariants.stranger(h, node, moved, asking.call(0, 0)), "of the data u1.1")
  held = node_with([entry(1, 2, 7)]).with(members: members)
  try Invariants.stranger(h, held, moved, asking.call(2, 2))
  try Invariants.stranger(h, held, moved, asking.call(3, 1))
  try refused(Invariants.stranger(h, held, moved, asking.call(2, 1)), "of the data u1.1")
  try refused(Invariants.stranger(h, held, moved, asking.call(1, 9)), "of the data u1.1")
  leading = node.with(role: Core.Role.Leader)
  try refused(Invariants.stranger(h, leading, moved, asking.call(9, 9)), "of the data u1.1")
  # A member that left is only in the progress of the leader, and its record is the one that its list held before the
  # entry that removed it.
  listed = members + [Types.Member(name: "n3", uid: "u3.0")]
  entries = [config_entry(1, listed), config_entry(2, members)]
  left = Types.Member(name: "n3", uid: "u3.0")
  keeping = ->(record: Optional[Types.Member]) {
    node.with(role: Core.Role.Leader, progress: {"n3": Core.Progress(next_index: 1, match_index: 0, record: record)})
  }

  ack = ->(uid: String) {
    Core.Input.Received(
      "n3",
      Rpc.Message.Appended(Rpc.AppendReply(term: 5, success: true, match_index: 0, round: 0, uid: uid)),
    )
  }

  leaver = keeping.call(some(left)).with(log: Log.append(Log.empty(), entries))
  heard = Core.Stepped(node: leaver.with(term: 5), effects: [])
  try refused(Invariants.stranger(h, leaver, heard, ack.call("u3.1")), "of the data u3.1")
  try Invariants.stranger(h, leaver, heard, ack.call("u3.0"))
  # The log of the leader is cut by a snapshot: what the run committed has the entries below it.
  cut = leaver.with(log: Log.compact(leaver.log, 2, 1))
  try refused(Invariants.stranger(h, cut, heard, ack.call("u3.1")), "of the data u3.1")
  try Invariants.stranger(h.with(committed: entries), cut, heard, ack.call("u3.0"))
  # A member that is not in any list of the node is trusted by nobody.
  bare = keeping.call(some(left))
  try refused(
    Invariants.stranger(h, bare, Core.Stepped(node: bare.with(term: 5), effects: []), ack.call("u3.0")),
    "of the data u3.0",
  )

  Invariants.stranger(h, bare, Core.Stepped(node: bare.with(refused: 1), effects: []), ack.call("u3.0"))
end

def test_what_a_leader_keeps_of_a_member_that_left_is_the_record_that_its_list_held_before_its_removal() -> Result[Void]
  base = [Types.Member(name: "n0"), Types.Member(name: "n1"), Types.Member(name: "n2")]
  old = Types.Member(name: "n3", uid: "u3.0")
  renewed = Types.Member(name: "n3", uid: "u3.1")
  entries = [
    config_entry(1, base + [old]),
    config_entry(2, base),
    config_entry(3, base + [renewed]),
    config_entry(4, base),
  ]

  h = Invariants.empty(4).with(initial: names())
  keeping = ->(record: Optional[Types.Member], held: List[Types.Entry]) {
    leader_with(held).with(
      members: base,
      progress: {"n3": Core.Progress(next_index: 1, match_index: 0, record: record)},
    )
  }

  try Invariants.recorded(h, keeping.call(some(renewed), entries))
  # The one of the data that was added and removed before, none, and a record that is the one of the member that stays.
  try refused(Invariants.recorded(h, keeping.call(some(old), entries)), "which left from")
  try refused(Invariants.recorded(h, keeping.call(none, entries)), "which left from")
  try refused(Invariants.recorded(h, keeping.call(some(base[1]), entries)), "which left from")
  # A log that a snapshot cut is read with what the run committed below it, and one with the member added again
  # and not removed has it as a member, with no record looked at.
  cut = keeping.call(some(renewed), entries).with(log: Log.compact(Log.append(Log.empty(), entries), 3, 1))
  try refused(Invariants.recorded(h, cut), "which left from")
  try Invariants.recorded(h.with(committed: entries), cut)
  Invariants.recorded(h, keeping.call(none, entries.take(3)).with(members: base + [renewed]))
end

def test_a_message_must_say_the_uid_of_the_data_of_its_sender() -> Result[Void]
  node = node_with([])
  vote = Rpc.Message.Voted(Rpc.VoteReply(term: 5, granted: true, uid: "u0.0"))
  sent = Core.Stepped(node: node, effects: [Core.Effect.Send("n1", vote)])
  try Invariants.signed("u0.0", sent)
  try refused(Invariants.signed("u0.1", sent), "of the data u0.0, and its own is u0.1")
  Invariants.signed("u0.1", Core.Stepped(node: node, effects: [Core.Effect.Send("n1", append_of([]))]))
end

def test_a_vote_is_counted_by_one_candidate_in_a_term() -> Result[Void]
  voted = Core.Input.Received("n2", Rpc.Message.Voted(Rpc.VoteReply(term: 3, granted: true)))
  first = node_with([]).with(term: 3, role: Core.Role.Candidate(["n0"]))
  won = Core.Stepped(node: first.with(role: Core.Role.Candidate(["n0", "n2"])), effects: [])
  counted = try Invariants.counting(Invariants.empty(3), first, won, voted)
  try Test.eq(counted.counted, {"n2//3": "n0"})
  # The same candidate counts nothing twice, and a vote that moved nothing is not counted.
  try Invariants.counting(counted, first, won, voted)
  try Test.eq(
    Invariants.counting(Invariants.empty(3), first, Core.Stepped(node: first, effects: []), voted).unwrap!.counted,
    {},
  )

  rival = Core.recover(Cluster.config(names(), "n1", 1), 0, disk_with([])).unwrap!.with(
    term: 3,
    role: Core.Role.Candidate(["n1"]),
  )

  lost = Core.Stepped(node: rival.with(role: Core.Role.Leader), effects: [])
  try refused(Invariants.counting(counted, rival, lost, voted), "n0 and n1 both counted the vote of n2 in term 3")
  # The other data of a name that was removed and added again is another voter.
  again = Core.Input.Received("n2", Rpc.Message.Voted(Rpc.VoteReply(term: 3, granted: true, uid: "u2.1")))
  try Test.eq(Invariants.counting(counted, rival, lost, again).unwrap!.counted.size, 2)
  Test.eq(Invariants.counting(counted, first, won, voted).ok?, true)
end

def test_a_node_that_lost_its_disk_has_voted_in_no_term_and_what_it_acked_counts_for_its_quorum() -> Result[Void]
  seven = entry(1, 1, 7)
  voter = node_with([]).with(term: 3, voted_for: some("n1"))
  history = try Invariants.voting(Invariants.empty(3), 0, voter)
  again = voter.with(voted_for: some("n2"))
  try refused(Invariants.voting(history, 0, again), "voted for n1 and for n2 in term 3")
  try Invariants.voting(Invariants.wiped(history, 0, disk_with([])), 0, again)
  held = Invariants.empty(3).with(committed: [seven], quorums: {1: [0, 1, 2]})
  disks = [disk_with([seven]), disk_with([]), disk_with([])]
  try refused(Invariants.durable(held, disks), "disk of 1 of 3")
  try refused(Invariants.durable(Invariants.wiped(held, 1, disk_with([])), disks), "disk of 1 of 3")
  try refused(Invariants.durable(Invariants.wiped(held, 1, disk_with([entry(1, 2, 8)])), disks), "disk of 1 of 3")
  Invariants.durable(Invariants.wiped(held, 1, disk_with([seven])), disks)
end
