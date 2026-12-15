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
# The judge is `Model.judge`, written from the rules of Raft. A state in which some node could win must get a leader.
# One in which none can must be explained by a change that the longest live log holds and no commit of the state
# covers, which raised the majority that the log needs (the limit of single-server changes); any other fails too.
#
# The gate runs a part: two shapes of the issues, a sample of their states, and the states that the first versions of
# the fix of #523 left without a leader. A test file has a step budget, and a run of a state costs about 0.15 million
# of it. RAFT_MODEL=full is the whole model, for the nightly workflow with no step limit: 4 nodes with two changes in A
# and one in B, and 5 nodes sampled.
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

# A state gets a leader in the rounds of a tick of each live node that the first attempt has, or in a later attempt,
# with a seed of its own: a member that a change took out and that campaigns while the change is not committed makes
# the others slow (each of its terms is one that they must pass, as there is no pre-vote yet), so a state in which no
# attempt of any seed gets a leader is the one that is stuck.
# The counts that a run must have: states, with a winner, blocked and elected late.
GATE_COUNTS = [160, 142, 18, 0]
FULL_COUNTS = [46732, 36928, 9804, 54]
SAMPLED_COUNTS = [104736, 87482, 17254, 72]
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

def full?() -> Bool = System.env("RAFT_MODEL").unwrap_or("") == "full"

def cluster_of(s: Model.Shape, holds: List[Model.Hold], seed: Int) -> Result[Cluster.Cluster]
  top = 1
  if s.b.some?
    top = 2
  end

  disks = holds.map(
    ->(hold) {
      Core.Saved(term: term_of(hold, top), voted_for: none, log: Log.append(Log.empty(), Model.entries_of(s, hold)))
    },
  )

  base = Cluster.shaped(seed, 64, disks, 1_000_000, 262_144, spare: holds.size - Model.INITIAL)
  wiped = (0...holds.size).select(->(k) { holds[k].wipes > 0 })
  lost = wiped.reduce(base.history, ->(h, k) { Invariants.wiped(h, k, Cluster.fresh()) })
  current = base.with(history: lost.with(committed: Model.committed(s), quorums: Model.quorums(s)))
  for k in wiped
    current = try Cluster.restart(current, k)
  end

  ok(current)
end

# A disk that was wiped has voted in no term.
def term_of(hold: Model.Hold, top: Int) -> Int
  if hold.wipes > 0 and hold.len == 0
    0
  else
    top
  end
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

# Whether the live nodes have a leader within `rounds`, or the rule that a step broke.
def elected(c: Cluster.Cluster, live: List[Int], rounds: Int) -> Result[Bool]
  current = try Cluster.fair_until(c, rounds, &led?, some(live))
  ok(led?(current))
end

# The attempt that has a leader, or ATTEMPTS when none does.
def attempted(s: Model.Shape, holds: List[Model.Hold], live: List[Int]) -> Result[Int]
  for attempt in 0...ATTEMPTS
    rounds = LATE_ROUNDS
    if attempt == 0
      rounds = ROUNDS
    end

    return ok(attempt) if try elected(try cluster_of(s, holds, SEED + attempt), live, rounds)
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
    Model.Verdict.Winners(_) -> raced(p, seen.with(winners: seen.winners + 1), s, holds, live)
    Model.Verdict.Blocked -> seen.with(blocked: seen.blocked + 1)
    Model.Verdict.Unexplained ->
      stuck(
        seen,
        "#{Model.describe(s, holds, live)}: no node can win, and no change that is not committed explains it",
      )
  end
end

# Every `stride`-th state in which a node could win runs: the whole model has all of them, the gate a few.
def raced(p: Params, tally: Tally, s: Model.Shape, holds: List[Model.Hold], live: List[Int]) -> Tally
  if tally.winners % p.stride == 0
    reached(tally, Model.describe(s, holds, live), attempted(s, holds, live))
  else
    tally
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

def winners?(verdict: Model.Verdict) -> Bool
  case verdict
    Model.Verdict.Winners(_) -> true
    _ -> false
  end
end

def test_a_leader_comes_in_the_states_that_523_and_the_first_version_of_its_fix_left_without_one() -> Result[Void]
  for line in PINNED
    state = Model.parsed(line, 2, 0).unwrap!
    try Test.assert(winners?(Model.judge(state.shape, state.holds, state.live)), "a node could win: #{line}")
    try Test.assert(try attempted(state.shape, state.holds, state.live) < ATTEMPTS, "no leader: #{line}")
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
  Test.eq(try elected(try cluster_of(state.shape, state.holds, SEED), state.live, LATE_ROUNDS), false)
end

# Nobody can win here either, but no change explains it: a group with no change and one live node of three.
def test_a_state_with_no_node_able_to_win_and_no_change_to_explain_it_is_refused() -> Result[Void]
  state = Model.parsed("A[] fork=0 B[-] holds=a1,a1,a1,a0 live=0", 0, 0).unwrap!
  Test.eq(Model.judge(state.shape, state.holds, state.live), Model.Verdict.Unexplained)
end

def test_the_line_that_describes_a_state_is_parsed_back_into_it() -> Result[Void]
  shapes = Model.shapes(4, 2, 0).select(->(s) { Model.label(s) == "A[Kind.Remove:0,Kind.Readd:0] fork=0 B[-]" })
  wiped = 0
  for holds in Model.vectors(shapes[0], 4, 40, 1)
    state = Model.State(shape: shapes[0], holds: holds, live: [0, 2])
    try Test.eq(Model.parsed(Model.describe(state.shape, holds, state.live), 2, 0), some(state))
    wiped = wiped + holds.select(->(h) { h.wipes > 0 }).size
  end

  Test.assert(wiped > 0, "no state of the sample has a node that was wiped")
end

def test_a_part_of_the_model_has_a_leader_wherever_a_node_could_win_and_the_rest_are_blocked() -> Result[Void]
  tally = try clean(
    Params(only: NAMED, size: 4, depth_a: 2, depth_b: 0, sample: 40, seed: 1, stride: 8, counts: GATE_COUNTS),
  )

  try Test.assert(tally.elected > 0 and tally.blocked > 0, "the part has no state of one of the two kinds")
  ok()
end

def test_the_whole_model_with_4_nodes() -> Result[Void]
  return Test.skip("RAFT_MODEL=full runs the whole model") if not full?()

  _ = try clean(Params(only: [], size: 4, depth_a: 2, depth_b: 1, sample: 0, seed: 1, stride: 1, counts: FULL_COUNTS))
  ok()
end

def test_the_model_with_5_nodes_sampled() -> Result[Void]
  return Test.skip("RAFT_MODEL=full runs the whole model") if not full?()

  _ = try clean(
    Params(only: [], size: 5, depth_a: 2, depth_b: 1, sample: 150, seed: 7, stride: 1, counts: SAMPLED_COUNTS),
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
