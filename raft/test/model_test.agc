import Cluster from "cluster"
import Core from "../src/core/core"
import Invariants from "invariants"
import Log from "../src/core/log"
import Model from "model"

# An exhaustive model of the elections after membership changes (packages#525): the logs that single-server changes
# can leave on a few nodes (model.agc) and each set of live nodes in which a majority of the committed voters lives,
# with the real `Core.step` run on each. The random properties of the simulator never reached the leaderless states of
# #521, #522 and #523; this finds them by listing, and a line of its output that `RAFT_MODEL_REPLAY` takes shows one.
#
# The judge is `Model.judge`, written from the rules of Raft. A state in which some node could win must get a leader,
# and the first node that the core elects is one of those. One in which none can must be explained by a change that the
# longest live log holds and no commit of the state covers, which raised the majority that the log needs (the limit of
# single-server changes: with the list as it was before the change somebody would win), and the core runs those states
# too and elects nobody; any other fails.
#
# The gate runs a part: two shapes of the issues, a sample of their states, and the states that the first versions of
# the fix of #523 left without a leader. Each test of a file has the steps of `--max-steps` and the file the
# same again,
# pooled for all its tests; a run of a state costs about 0.15 million of them, and the gate takes about 4 million, from
# its own and from the pool that the short tests leave. RAFT_MODEL=full is the whole model, for the nightly
# workflow and
# the pull requests that change the core, with no step limit: 4 nodes with two changes in A and one in B, and 5 nodes
# sampled.
#
# The counts of states, of states with a winner, blocked and elected late are asserted: a rule of the model or a change
# of the core that moves them (a pre-vote, for one, moves the late ones and the steps of the gate) is seen. To update
# them run with RAFT_MODEL_COUNTS=1, which fails on purpose and prints the counts, check what moved, and copy them.
private

# The shapes of #523 and of the first version of its fix: a leader adds the node that is not in the group and then
# promotes it or removes a member, and a node that never had the second entry is elected in the next term. PINNED are
# states of them that these left without a leader.
NAMED = ["A[Kind.Add:3,Kind.Promote:3] fork=2 B[]", "A[Kind.Add:3,Kind.Remove:0] fork=2 B[]"]
PINNED = [
  "A[Kind.Add:3,Kind.Promote:3] fork=2 B[] holds=a0,a2,a3,b3 live=0,2,3",
  "A[Kind.Add:3,Kind.Remove:0] fork=2 B[] holds=a0,a3,b3,b3 live=0,1,3",
]

# The counts that a run must have: states, with a winner, blocked and elected late.
GATE_COUNTS = [160, 142, 18, 0]
FULL_COUNTS = [46732, 36928, 9804, 47]
SAMPLED_COUNTS = [104736, 87482, 17254, 78]
# A state gets a leader in the rounds of a tick of each live node that the first attempt has, or in a later attempt,
# with a seed of its own: a member that a change took out and that campaigns while the change is not committed makes
# the others slow (each of its terms is one that they must pass, as there is no pre-vote yet), so a state in which no
# attempt of any seed gets a leader is the one that is stuck.
ROUNDS = 100
LATE_ROUNDS = 300
ATTEMPTS = 8
SEED = 3

# What a run draws on: the shapes (all when `only` is empty), the nodes and the changes of the branches, how many hold
# vectors of a shape are sampled (0: all) with the seed of the sample, and the stride of the states that run the core.
struct Params
  only: List[String]
  size: Int
  depth_a: Int
  depth_b: Int
  sample: Int
  seed: Int
  stride: Int
  quiet: Int
  counts: List[Int]
end

struct Tally
  states: Int
  winners: Int
  elected: Int
  late: Int
  blocked: Int
  failed: List[String]
end

# The cluster at the end of the first tick after which a node has been elected in a term after those of the shapes
# (in a
# drain it may have led and stepped down already: the history keeps the leader of each term), and that node; none when
# no node is in `rounds`. A step that breaks a rule is the error.
struct Moment
  cluster: Cluster.Cluster
  first: Optional[Int]
end

def full?() -> Bool = System.env("RAFT_MODEL").unwrap_or("") == "full"

def disk_of(s: Model.Shape, hold: Model.Hold, vote: Optional[Model.Vote]) -> Core.Saved
  log = Log.append(Log.empty(), Model.entries_of(s, hold))
  case vote
    some(v) -> Core.Saved(term: v.term, voted_for: some(Model.NAMES[v.leader]), log: log)
    none -> Core.Saved(term: hold.term, voted_for: none, log: log)
  end
end

def cluster_of(s: Model.Shape, holds: List[Model.Hold], seed: Int) -> Result[Cluster.Cluster]
  votes = Model.votes(s, holds)
  disks = (0...holds.size).map(->(k) { disk_of(s, holds[k], votes[k]) })

  base = Cluster.shaped(seed, 64, disks, 1_000_000, 262_144, spare: holds.size - Model.INITIAL)
  wiped = (0...holds.size).select(->(k) { holds[k].wipes > 0 })
  lost = wiped.reduce(base.history, ->(h, k) { Invariants.wiped(h, k, Cluster.fresh()) })
  current = base.with(
    history: lost.with(committed: Model.committed(s), quorums: Model.quorums(s), leaders: Model.leaders(votes)),
  )

  for k in wiped
    current = try Cluster.restart(current, k)
  end

  ok(current)
end

# A leader that is a voter of its own list and has committed an entry of its term: a non-voter that was elected steps
# down when it has, and a voter then leads.
def led?(c: Cluster.Cluster) -> Bool
  c.nodes.any?(
    ->(node) {
      (
        node.role == Core.Role.Leader and
        Invariants.leads_as_voter?(node) and
        Log.term_at(node.log, node.commit_index) == some(node.term)
      )
    },
  )
end

def first_leader(c: Cluster.Cluster, live: List[Int], rounds: Int) -> Result[Moment]
  current = c
  past = c.history.leaders.keys.max.unwrap_or(0)
  for _ in 0...rounds
    for i in live
      current = try Cluster.drain(try Cluster.apply(current, Cluster.Op.Tick(i, 1)), some(live))
      terms = current.history.leaders.keys.select(->(t) { t > past })
      if not terms.empty?
        first = current.names.find_index(->(name) { name == current.history.leaders[terms.min.unwrap!] })
        return ok(Moment(cluster: current, first: first))
      end
    end
  end

  ok(Moment(cluster: current, first: none))
end

# Whether the live nodes get a leader that has committed an entry of its term, within `rounds` after the first node is
# elected; that first node is one that the judge says could win.
def elected(c: Cluster.Cluster, live: List[Int], winners: List[Int], rounds: Int) -> Result[Bool]
  moment = try first_leader(c, live, rounds)
  return ok(false) if moment.first.none?

  try Invariants.must(
    winners.include?(moment.first.unwrap!),
    "n#{moment.first.unwrap!} led first, and the judge says that only #{winners} could win",
  )

  ok(led?(try Cluster.fair_until(moment.cluster, rounds, &led?, some(live))))
end

# No node is elected in `rounds`: the judge says that none can win.
def silent(s: Model.Shape, holds: List[Model.Hold], live: List[Int], rounds: Int) -> Result[Void]
  moment = try first_leader(try cluster_of(s, holds, SEED), live, rounds)
  Invariants.must(moment.first.none?, "n#{moment.first.unwrap_or(0)} led where the judge says that no node can win")
end

# The attempt that has a leader, or ATTEMPTS when none does.
def attempted(s: Model.Shape, holds: List[Model.Hold], live: List[Int], winners: List[Int]) -> Result[Int]
  for attempt in 0...ATTEMPTS
    rounds = LATE_ROUNDS
    if attempt == 0
      rounds = ROUNDS
    end

    return ok(attempt) if try elected(try cluster_of(s, holds, SEED + attempt), live, winners, rounds)
  end

  ok(ATTEMPTS)
end

def show(c: Cluster.Cluster) -> String
  (
    c.nodes
      .map(
        ->(n) {
          (
            "#{n.config.me}:t#{n.term}:#{Core.role(n)}:commit#{n.commit_index}:last#{Log.last_index(n.log)}/#{Log.last_term(n.log)}"
          )
        },
      )
      .join(" ")
  )
end

def visit(p: Params, tally: Tally, s: Model.Shape, holds: List[Model.Hold], live: List[Int]) -> Tally
  seen = tally.with(states: tally.states + 1)
  case Model.judge(s, holds, live)
    Model.Verdict.Winners(winners) -> raced(p, seen.with(winners: seen.winners + 1), s, holds, live, winners)
    Model.Verdict.Blocked -> hushed(p, seen.with(blocked: seen.blocked + 1), s, holds, live)
    Model.Verdict.Unexplained ->
      stuck(
        seen,
        "#{Model.describe(s, holds, live)}: no node can win, and no change that is not committed explains it",
      )
  end
end

# Every `stride`-th state in which a node could win runs on the core: the whole model has all of them, the gate a few.
def raced(
  p: Params,
  tally: Tally,
  s: Model.Shape,
  holds: List[Model.Hold],
  live: List[Int],
  winners: List[Int],
) -> Tally
  if tally.winners % p.stride == 0
    reached(tally, Model.describe(s, holds, live), attempted(s, holds, live, winners))
  else
    tally
  end
end

# The same for the states in which none can: no node leads, and the rules hold.
def hushed(p: Params, tally: Tally, s: Model.Shape, holds: List[Model.Hold], live: List[Int]) -> Tally
  return tally if tally.blocked % p.stride != 0

  run = silent(s, holds, live, p.quiet)
  if run.ok?
    tally
  else
    stuck(tally, "#{Model.describe(s, holds, live)}: #{run.message}")
  end
end

def reached(tally: Tally, state: String, run: Result[Int]) -> Tally
  if not run.ok?
    stuck(tally, "#{state}: #{run.message}")
  elsif run.unwrap! == ATTEMPTS
    stuck(tally, "#{state}: no leader in #{ATTEMPTS} attempts")
  elsif run.unwrap! == 0
    tally.with(elected: tally.elected + 1)
  else
    tally.with(late: tally.late + 1)
  end
end

def stuck(tally: Tally, line: String) -> Tally = tally.with(failed: tally.failed.push(line))

def explore(p: Params) -> Result[Tally]
  tally = Tally(states: 0, winners: 0, elected: 0, late: 0, blocked: 0, failed: [])
  for s in Model.shapes(p.size, p.depth_a, p.depth_b).select(
    ->(s) { p.only.empty? or p.only.include?(Model.label(s)) },
  )
    for holds in Model.vectors(s, p.size, p.sample, p.seed)
      for live in Model.lives(s, holds, p.size)
        tally = visit(p, tally, s, holds, live)
      end
    end
  end

  ok(tally)
end

# The test passes or fails and prints nothing else, so RAFT_MODEL_COUNTS=1 fails it on purpose with the counts.
def clean(p: Params) -> Result[Tally]
  before = System.Profile.steps()
  tally = try explore(p)
  steps = System.Profile.steps() - before
  counts = (
    "#{p.size} nodes, #{p.depth_a}+#{p.depth_b} changes: #{tally.states} states, #{tally.winners} with a winner, " +
    "#{tally.elected} elected, #{tally.late} elected late, #{tally.blocked} blocked, #{tally.failed.size} stuck, " +
    "#{steps} steps"
  )

  for line in tally.failed.take(20)
    puts("STUCK #{line}")
  end

  try Test.assert(System.env("RAFT_MODEL_COUNTS").unwrap_or("").empty?, counts)
  try Test.assert(tally.failed.empty?, "#{counts}; RAFT_MODEL_REPLAY takes a STUCK line")
  try Test.assert(
    [tally.states, tally.winners, tally.blocked, tally.late] == p.counts,
    "#{counts}, and the counts of the test are #{p.counts}",
  )

  ok(tally)
end

def winners_of(verdict: Model.Verdict) -> List[Int]
  case verdict
    Model.Verdict.Winners(winners) -> winners
    _ -> []
  end
end

def test_a_leader_comes_in_the_states_that_523_and_the_first_version_of_its_fix_left_without_one() -> Result[Void]
  for line in PINNED
    state = Model.parsed(line, 2, 0).unwrap!
    winners = winners_of(Model.judge(state.shape, state.holds, state.live))
    try Test.assert(not winners.empty?, "a node could win: #{line}")
    try Test.eq(try attempted(state.shape, state.holds, state.live, winners), 0)
  end

  ok()
end

# n0 adds n3 and promotes it (4 voters, so 3 are a majority), and only n0 and n1 get the promotion before n0 goes down:
# the committed voters n0, n1 and n2 have a majority alive, and n1 has the longest log and needs 3 votes of 4 where 2
# live, while n2 would need n1 to vote for it. It is a limit of single-server changes, which Raft has, and no node
# can win.
def test_an_uncommitted_change_can_leave_no_node_able_to_win_though_the_committed_voters_live() -> Result[Void]
  state = Model.parsed("A[Kind.Add:3,Kind.Promote:3] fork=0 B[-] holds=a3,a3,a2,a2 live=1,2", 2, 0).unwrap!
  try Test.eq(Model.judge(state.shape, state.holds, state.live), Model.Verdict.Blocked)
  try Test.assert(Model.lives(state.shape, state.holds, 4).include?(state.live), "the committed voters do not live")
  silent(state.shape, state.holds, state.live, LATE_ROUNDS)
end

# Nobody can win here either, but no change explains it: a group with no change and one live node of three.
def test_a_state_with_no_node_able_to_win_and_no_change_to_explain_it_is_refused() -> Result[Void]
  state = Model.parsed("A[] fork=0 B[-] holds=a1,a1,a1,a0 live=0", 0, 0).unwrap!
  Test.eq(Model.judge(state.shape, state.holds, state.live), Model.Verdict.Unexplained)
end

# An open change that is not what blocks: with the list as it was before it, the one live node still cannot win.
def test_a_state_with_an_open_change_that_does_not_explain_it_is_refused() -> Result[Void]
  state = Model.parsed("A[Kind.Add:3,Kind.Promote:3] fork=0 B[-] holds=a3,a3,a2,a2 live=1", 2, 0).unwrap!
  Test.eq(Model.judge(state.shape, state.holds, state.live), Model.Verdict.Unexplained)
end

def test_the_line_that_describes_a_state_is_parsed_back_into_it() -> Result[Void]
  wiped = 0
  for label in ["A[Kind.Remove:0,Kind.Readd:0] fork=0 B[-]", "A[Kind.Remove:0,Kind.Readd:0] fork=3 B[]"]
    shapes = Model.shapes(4, 2, 0).select(->(s) { Model.label(s) == label })
    for holds in Model.vectors(shapes[0], 4, 40, 1)
      state = Model.State(shape: shapes[0], holds: holds, live: [0, 2])
      try Test.eq(Model.parsed(Model.describe(state.shape, holds, state.live), 2, 0), some(state))
      wiped = wiped + holds.select(->(h) { h.wipes > 0 }).size
    end
  end

  Test.assert(wiped > 0, "no state of the sample has a node that was wiped")
end

def test_a_part_of_the_model_has_a_leader_wherever_a_node_could_win_and_the_rest_are_blocked() -> Result[Void]
  tally = try clean(
    Params(
      only: NAMED,
      size: 4,
      depth_a: 2,
      depth_b: 0,
      sample: 40,
      seed: 1,
      stride: 8,
      quiet: LATE_ROUNDS,
      counts: GATE_COUNTS,
    ),
  )

  try Test.assert(tally.elected > 0 and tally.blocked > 0, "the part has no state of one of the two kinds")
  ok()
end

def test_the_whole_model_with_4_nodes() -> Result[Void]
  return Test.skip("RAFT_MODEL=full runs the whole model") if not full?()

  _ = try clean(
    Params(
      only: [],
      size: 4,
      depth_a: 2,
      depth_b: 1,
      sample: 0,
      seed: 1,
      stride: 1,
      quiet: LATE_ROUNDS,
      counts: FULL_COUNTS,
    ),
  )

  ok()
end

def test_the_model_with_5_nodes_sampled() -> Result[Void]
  return Test.skip("RAFT_MODEL=full runs the whole model") if not full?()

  _ = try clean(
    Params(
      only: [],
      size: 5,
      depth_a: 2,
      depth_b: 1,
      sample: 150,
      seed: 7,
      stride: 1,
      quiet: ROUNDS,
      counts: SAMPLED_COUNTS,
    ),
  )

  ok()
end

# It fails on purpose, as only the message of a failed test is printed: the nodes after each round.
def test_a_state_of_a_stuck_line_replays_with_its_nodes_traced() -> Result[Void]
  text = System.env("RAFT_MODEL_REPLAY").unwrap_or("")
  return Test.skip("RAFT_MODEL_REPLAY takes a STUCK line of the model") if text.empty?

  state = Model.parsed(text.replace("STUCK ", "").split(": ")[0], 2, 1)
  return Test.assert(false, "no state like #{text}") if state.none?

  live = state.unwrap!.live
  current = try cluster_of(state.unwrap!.shape, state.unwrap!.holds, SEED)
  lines: List[String] = []
  for round in 0...ROUNDS
    current = try Cluster.fair(current, 1, some(live))
    lines = lines.push("round #{round + 1}: #{show(current)}")
  end

  Test.assert(false, lines.join("\n"))
end
