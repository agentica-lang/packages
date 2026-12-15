import Cluster from "cluster"
import Core from "../src/core/core"
import Invariants from "invariants"
import Log from "../src/core/log"
import Members from "../src/core/members"
import Shell from "shell"
import Sim from "sim"
import Types from "../src/types"

# The named runs of the simulator: a leader cut off while the majority elects another, a minority leader whose entries
# are overwritten, a leader that hears no answer, a crash while a command is on its way, and a run of every fault with
# a plan that is written out. Each starts with a quiet network and no script, and does by hand what the property tests
# leave to chance, so that what they say is what happened. The rules of invariants.agc are checked after every step,
# as in the properties.
private

# Three or five nodes, no faults and no script: the faults never stop, and the test moves the run.
def quiet(size: Int, seed: Int, every: Int = 1_000_000, spare: Int = 0) -> Sim.Plan
  Sim.Plan(
    size: size,
    sim_seed: seed,
    batch: 64,
    snapshot_every: every,
    rates: Sim.Rates(drop: 0, duplicate: 0, jitter: 0, disk: 0),
    moves: [],
    tail: 100_000,
    spare: spare,
  )
end

def stable(size: Int, seed: Int, spare: Int = 0) -> Result[Sim.Sim]
  Sim.until(Sim.start(quiet(size, seed, 1_000_000, spare)), 300, ->(s) { Sim.stable?(s) }, "no stable leader")
end

# The group has one leader and every node has its log, all committed.
def whole?(s: Sim.Sim) -> Bool
  leaders = Sim.leaders(s)
  s.blocked.empty? and leaders.size == 1 and Sim.converged?(s, s.cluster.nodes[leaders[0]].term)
end

def leader_of(s: Sim.Sim) -> Int = Sim.leaders(s)[0]

def has(node: Core.Node, command: Int) -> Bool
  Log.to_list(node.log).any?(
    ->(entry) { entry.kind == Types.EntryKind.Command and entry.data == Cluster.command(command) },
  )
end

def test_a_leader_cut_off_from_the_majority_is_replaced_and_steps_down_when_the_cut_heals() -> Result[Void]
  s = try stable(3, 11)
  old = leader_of(s)
  term = s.cluster.nodes[old].term
  cut = try Sim.act(s, Sim.Act.Isolate(0, 60))
  # The old leader does not hear that the others have a leader, and the others elect one without it.
  replaced = try Sim.until(cut, cut.clock + 100, ->(x) { Sim.leaders(x).size == 2 }, "no new leader")
  new = Sim.leaders(replaced).find(->(i) { i != old }).unwrap!
  try Test.eq(replaced.cluster.nodes[old].term, term)
  try Test.assert(replaced.cluster.nodes[new].term > term, "the new leader is not in a later term")
  # The new leader commits with the one other node that it can reach.
  counted = replaced.cluster.proposals
  taken = try Sim.act(replaced, Sim.Act.Propose(Sim.leaders(replaced).find_index(->(i) { i == new }).unwrap!))
  committed = try Sim.until(
    taken,
    taken.clock + 40,
    ->(x) { x.cluster.nodes[new].commit_index == Log.last_index(x.cluster.nodes[new].log) },
    "the command was not committed",
  )

  try Test.assert(has(committed.cluster.nodes[new], counted), "the new leader lost the command")
  try Test.assert(committed.cluster.nodes[old].commit_index < committed.cluster.nodes[new].commit_index, "cut off")
  # The cut heals: the old leader steps down in the later term and takes the log of the new one.
  healed = try Sim.until(committed, committed.clock + 200, ->(x) { whole?(x) }, "the group did not heal")
  try Test.eq(healed.cluster.nodes[old].role, Core.Role.Follower(some(healed.cluster.names[leader_of(healed)])))
  try Test.eq(healed.cluster.nodes[old].log, healed.cluster.nodes[leader_of(healed)].log)
  try Test.assert(has(healed.cluster.nodes[old], counted), "the old leader does not have the command")
  ok()
end

def test_the_entries_of_a_leader_that_a_majority_never_had_are_overwritten() -> Result[Void]
  s = try stable(5, 23)
  old = leader_of(s)
  friend = (old + 1) % 5
  lost = s.cluster.proposals
  # The old leader and one friend are cut off from the other three; the old leader is given two commands that only they
  # have.
  cut = try Sim.act(s, Sim.Act.Cut(1.shift_left(old) + 1.shift_left(friend), 90))
  one = try Sim.act(cut, Sim.Act.Propose(0))
  two = try Sim.act(one, Sim.Act.Propose(0))
  held = try Sim.until(
    two,
    two.clock + 20,
    ->(x) { has(x.cluster.nodes[friend], lost + 1) },
    "the friend did not get the commands",
  )

  try Test.assert(
    has(held.cluster.nodes[old], lost) and has(held.cluster.nodes[old], lost + 1),
    "not on the old leader",
  )

  try Test.assert(held.cluster.nodes[old].commit_index < Log.last_index(held.cluster.nodes[old].log), "committed")
  # The three elect a leader and commit a command of their own at the same indexes.
  elected = try Sim.until(held, held.clock + 100, ->(x) { Sim.leaders(x).size == 2 }, "no new leader")
  new = Sim.leaders(elected).find(->(i) { i != old }).unwrap!
  given = elected.cluster.proposals
  taken = try Sim.act(elected, Sim.Act.Propose(Sim.leaders(elected).find_index(->(i) { i == new }).unwrap!))
  healed = try Sim.until(taken, taken.clock + 300, ->(x) { whole?(x) }, "the group did not heal")
  for node in healed.cluster.nodes
    try Test.assert(
      not has(node, lost) and not has(node, lost + 1),
      "#{node.config.me} kept an entry that was cut off",
    )

    try Test.assert(has(node, given), "#{node.config.me} does not have the command of the majority")
  end

  try Test.assert(
    healed.cluster.history.committed.all?(->(entry) { entry.data != Cluster.command(lost) }),
    "the entry of the minority leader was committed",
  )

  ok()
end

def test_a_leader_that_crashes_with_a_command_on_its_way_loses_the_write_and_the_group_goes_on() -> Result[Void]
  s = try stable(3, 5)
  old = leader_of(s)
  sent = s.cluster.proposals
  taken = try Sim.act(s, Sim.Act.Propose(0))
  crashed = try Sim.act(taken, Sim.Act.CrashLeader(0, 40))
  # The write of the leader was not done and is lost, whatever its followers do with the command.
  try Test.assert(not crashed.up[old], "the leader runs")
  try Test.assert(
    Log.last_index(crashed.cluster.saved[old].log) < Log.last_index(crashed.cluster.nodes[old].log),
    "the disk had the entry",
  )

  back = try Sim.until(crashed, crashed.clock + 400, ->(x) { x.up[old] and whole?(x) }, "the group did not recover")
  try Test.eq(back.cluster.starts, 1)
  # The command is on every node or on none, and the group takes the next one.
  here = back.cluster.nodes.select(->(node) { has(node, sent) }).size
  try Test.assert(here == 0 or here == 3, "the command is on #{here} nodes")
  next_one = back.cluster.proposals
  more = try Sim.act(back, Sim.Act.Propose(0))
  done = try Sim.until(
    more,
    more.clock + 60,
    ->(x) { whole?(x) and x.cluster.nodes.all?(->(node) { has(node, next_one) }) },
    "the next command did not commit",
  )

  Test.eq(done.cluster.history.committed.size, Log.last_index(done.cluster.nodes[0].log))
end

# The outcomes of the calls that clients made, sorted: "done", "serve" or the kind of the failure.
def outcomes(s: Sim.Sim) -> List[String] = s.cluster.ledger.outcomes.values.sort

def answered(s: Sim.Sim, limit: Int) -> Result[Sim.Sim]
  Sim.until(s, s.clock + limit, ->(x) { Shell.pending(x.cluster.ledger).empty? }, "calls were not answered")
end

def test_a_command_and_a_read_given_to_any_node_are_answered_through_the_leader() -> Result[Void]
  s = try stable(3, 7)
  asked = s
  for node in 0...3
    asked = try Sim.act(asked, Sim.Act.Call(node, 0))
    asked = try Sim.act(asked, Sim.Act.Call(node, 1))
  end

  try Test.eq(Shell.pending(asked.cluster.ledger).size, 6)
  done = try answered(asked, 60)
  try Test.eq(outcomes(done), ["done", "done", "done", "serve", "serve", "serve"])
  # The three commands are in the log of every node, once each.
  try Test.assert(done.cluster.nodes.all?(->(node) { Log.last_index(node.log) >= 4 }), "a command is not in the log")
  Test.eq(done.cluster.history.committed.size, Log.last_index(done.cluster.nodes[leader_of(done)].log))
end

# An edit of the members is a call: asked of a follower it goes to the leader, and its ok is checked by the ledger
# against the lists that the run committed. The same removal again changes nothing and is answered after a round.
def waited(s: Sim.Sim, ticks: Int) -> Result[Sim.Sim]
  Sim.until(s, s.clock + ticks + 5, ->(x) { x.clock >= s.clock + ticks }, "the clock did not move")
end

def test_an_edit_given_to_a_follower_is_answered_once_and_one_that_changes_nothing_after_a_round() -> Result[Void]
  s = try stable(3, 7)
  follower = (leader_of(s) + 1) % 3
  # The bits 4 and 5 of the second number make it an edit, `kind / 64` says which node, and the parity add or remove.
  gone = 112
  asked = try Sim.act(s, Sim.Act.Call(follower, gone))
  asked = try answered(asked, 80)
  asked = try Sim.act(asked, Sim.Act.Call(follower, gone))
  asked = try answered(asked, 80)
  Test.eq(outcomes(asked), ["done", "done"])
end

# The leader that is cut off and does not know that it was replaced is asked to remove a node that the new leader
# added: its own list does not have it, and an answer from that list would be ok to what is no longer so. The ledger
# fails the run if it says ok, and the call is never answered ok, as it cannot confirm that it leads.
def test_an_edit_that_changes_nothing_asked_of_a_replaced_leader_is_not_answered_ok() -> Result[Void]
  s = try stable(4, 11, 1)
  old = leader_of(s)
  cut = try Sim.act(s, Sim.Act.Isolate(old, 400))
  replaced = try Sim.until(cut, cut.clock + 150, ->(x) { Sim.leaders(x).size == 2 }, "no new leader")
  new = Sim.leaders(replaced).select(->(node) { node != old })[0]
  # The spare is the node 3: `kind / 64` and the node asked say which node, the parity says to add it.
  adds = 48 + 64 * ((3 - new + 4) % 4) + 1
  asked = try waited(replaced, 40)
  for _ in 1..8
    if not outcomes(asked).include?("done")
      asked = try Sim.act(asked, Sim.Act.Call(new, adds))
      asked = try answered(asked, 100)
      asked = try waited(asked, 10)
    end
  end

  try Test.assert(outcomes(asked).include?("done"), "the new leader did not add the node: #{outcomes(asked)}")
  try Test.eq(Sim.leaders(asked).size, 2)
  try Test.assert(Sim.leaders(asked).include?(old), "the cut off node does not think that it leads")
  removes = 48 + 64 * ((3 - old + 4) % 4)
  stale = try Sim.act(asked, Sim.Act.Call(old, removes))
  done = try answered(stale, 300)
  try Test.eq(outcomes(done).select(->(outcome) { outcome == "done" }).size, 1)
  Test.eq(outcomes(done).size, outcomes(asked).size + 1)
end

def test_calls_given_to_followers_of_a_leader_that_is_cut_off_are_each_answered_once_or_given_up() -> Result[Void]
  s = try stable(3, 9)
  cut = try Sim.act(s, Sim.Act.Isolate(0, 200))
  asked = cut
  for node in 0...3
    asked = try Sim.act(asked, Sim.Act.Call(node, 0))
    asked = try Sim.act(asked, Sim.Act.Call(node, 1))
  end

  done = try answered(asked, 300)
  try Test.eq(outcomes(done).size, 6)
  # The leader that is cut off holds its calls until it is deposed, or time runs out; no call is lost.
  try Test.assert(
    outcomes(done).all?(
      ->(outcome) { ["done", "serve", Types.UNKNOWN, Types.NOT_LEADER, Types.TIMEOUT].include?(outcome) },
    ),
    "a call ended another way: #{outcomes(done)}",
  )

  try Test.assert(
    done.cluster.ledger.outcomes.values.any?(->(outcome) { outcome != "done" and outcome != "serve" }),
    "a cut did nothing",
  )

  ok()
end

# A read through a follower that was cut off while the group committed: the leader gives it the index of the read, and
# the follower holds the read until it has applied up to it.
def lagging(seed: Int) -> Sim.Plan
  Sim.Plan(
    size: 3,
    sim_seed: seed,
    batch: 1,
    snapshot_every: 1_000_000,
    rates: Sim.Rates(drop: 0, duplicate: 0, jitter: 0, disk: 6),
    moves: [],
    tail: 100_000,
  )
end

def applied_most(s: Sim.Sim) -> Int = s.cluster.shells.map(->(shell) { shell.applied }).max.unwrap_or(0)

# The index that the leader gave to the read, what the follower had applied when it came, and what it had applied when
# the read was answered (with `serve`: the ledger checks that no read is served before its index).
def lagged_read(seed: Int) -> Result[List[Int]]
  s = try Sim.until(Sim.start(lagging(seed)), 300, ->(x) { Sim.stable?(x) }, "no stable leader")
  old = leader_of(s)
  f = (old + 1) % 3
  cut = try Sim.act(s, Sim.Act.Cut(1.shift_left(f), 30))
  commands = cut
  for _ in 0...6
    commands = try Sim.act(commands, Sim.Act.Propose(0))
  end

  healed = try Sim.until(commands, commands.clock + 100, ->(x) { x.blocked.empty? }, "the cut did not heal")
  behind = try Sim.until(
    healed,
    healed.clock + 100,
    ->(x) { Core.forward_to(x.cluster.nodes[f]).some? and x.cluster.shells[f].applied < applied_most(x) },
    "the follower never knew a leader while it was behind",
  )

  made = try Sim.act(behind, Sim.Act.Call(f, 1))
  token = made.cluster.ledger.asked.keys[0]
  told = try Sim.until(
    made,
    made.clock + 100,
    ->(x) { x.cluster.ledger.asked[token].index > 0 or not Shell.pending(x.cluster.ledger).include?(token) },
    "the leader never gave an index",
  )

  done = try answered(told, 100)
  try Test.eq(done.cluster.ledger.outcomes[token], "serve")
  ok([told.cluster.ledger.asked[token].index, told.cluster.shells[f].applied, done.cluster.shells[f].applied])
end

def test_a_read_through_a_follower_that_lags_is_served_after_it_applied_the_index_of_the_leader() -> Result[Void]
  seen = try lagged_read(1)
  index = seen[0]
  try Test.assert(seen[1] < index, "the follower had applied #{seen[1]} of #{index} when the index came")
  Test.assert(seen[2] >= index, "the follower served the read at #{seen[2]}, before #{index}")
end

def test_a_plan_is_replayed_by_its_seed_and_its_faults_are_felt() -> Result[Void]
  moves = [
    Sim.Move(gap: 6, act: Sim.Act.Propose(0)),
    Sim.Move(gap: 3, act: Sim.Act.Isolate(0, 25)),
    Sim.Move(gap: 4, act: Sim.Act.Propose(1)),
    Sim.Move(gap: 4, act: Sim.Act.CrashLeader(0, 15)),
    Sim.Move(gap: 8, act: Sim.Act.Cut(3, 20)),
    Sim.Move(gap: 2, act: Sim.Act.Crash(2, 10)),
    Sim.Move(gap: 6, act: Sim.Act.Propose(0)),
  ]

  plan = Sim.Plan(
    size: 5,
    sim_seed: 17,
    batch: 2,
    snapshot_every: 4,
    rates: Sim.Rates(drop: 20, duplicate: 15, jitter: 6, disk: 4),
    moves: moves,
    tail: 10,
  )

  first = try Sim.play(plan)
  again = try Sim.play(plan)
  try Test.eq(first.sim.events, again.sim.events)
  try Test.eq(first.sim.cluster.nodes.map(->(node) { node.log }), again.sim.cluster.nodes.map(->(node) { node.log }))
  try Test.eq(first.elected, again.elected)
  # The faults did what they are for: nodes restarted, terms moved on, and leaders came and went.
  try Test.assert(first.sim.cluster.starts >= 1, "no node restarted")
  Test.assert(first.sim.cluster.history.leaders.size >= 2, "one leader led the whole run")
end

def test_a_leader_that_hears_no_answer_keeps_its_followers_and_commits_nothing_until_the_cut_heals() -> Result[Void]
  s = try stable(3, 3)
  old = leader_of(s)
  term = s.cluster.nodes[old].term
  committed = s.cluster.nodes[old].commit_index
  deaf = try Sim.act(s, Sim.Act.Deafen(0, 40))
  # The followers hear it and answer, and the answers are lost: it has the command and cannot count it.
  given = deaf.cluster.proposals
  taken = try Sim.act(deaf, Sim.Act.Propose(0))
  waited = try Sim.until(taken, taken.clock + 30, ->(x) { x.clock >= taken.clock + 30 }, "the clock stopped")
  try Test.eq(Sim.leaders(waited), [old])
  try Test.eq(waited.cluster.nodes[old].term, term)
  try Test.eq(waited.cluster.nodes[old].commit_index, committed)
  try Test.assert(waited.cluster.nodes.all?(->(node) { has(node, given) }), "a follower does not have the command")
  healed = try Sim.until(waited, waited.clock + 100, ->(x) { whole?(x) }, "the group did not heal")
  try Test.assert(healed.cluster.nodes.all?(->(node) { has(node, given) }), "the command was lost")
  Test.eq(healed.cluster.nodes[old].term, term)
end

def test_a_failed_plan_is_shown_as_the_plan_that_replays_it() -> Result[Void]
  plan = Sim.Plan(
    size: 3,
    sim_seed: 9,
    batch: 2,
    snapshot_every: 4,
    rates: Sim.Rates(drop: 10, duplicate: 0, jitter: 3, disk: 1),
    moves: [Sim.Move(gap: 0, act: Sim.Act.Propose(1)), Sim.Move(gap: 4, act: Sim.Act.Mute(3, 4, 12))],
    tail: 5,
    versions: [1, 2],
    newest: 2,
  )

  Test.eq(
    Sim.show(plan),
    "Sim.Plan(size: 3, sim_seed: 9, batch: 2, snapshot_every: 4, rates: Sim.Rates(drop: 10, duplicate: 0, jitter: 3, disk: 1), " +
    "moves: [Sim.Move(gap: 0, act: Sim.Act.Propose(1)), Sim.Move(gap: 4, act: Sim.Act.Mute(3, 4, 12))], tail: 5, " +
    "versions: [1, 2], newest: 2, spare: 0, grow: false)",
  )
end

# A follower that is cut off while the group commits many entries comes back to a leader whose log starts after
# a snapshot,
# so it can only catch up with the snapshot, which is sent in chunks (see `Sim.CHUNK`), and then with the entries.
def test_a_follower_that_was_cut_off_for_long_catches_up_with_a_snapshot_in_chunks() -> Result[Void]
  s = try Sim.until(Sim.start(quiet(3, 21, 3)), 300, ->(x) { Sim.stable?(x) }, "no stable leader")
  f = (leader_of(s) + 1) % 3
  current = try Sim.act(s, Sim.Act.Cut(1.shift_left(f), 70))
  for _ in 0...12
    current = try Sim.act(current, Sim.Act.Propose(0))
    at = current.clock + 3
    current = try Sim.until(current, at + 10, ->(x) { x.clock >= at }, "the clock did not move")
  end

  leader = current.cluster.nodes[leader_of(current)]
  try Test.assert(
    Log.base_index(leader.log) > current.cluster.nodes[f].commit_index,
    "the leader still has the entries that the follower lacks",
  )

  try Test.assert(leader.snapshot.unwrap!.bytes.size > Sim.CHUNK * 2, "the snapshot fits in two chunks")
  try Test.eq(current.cluster.installs, 0)
  healed = try Sim.until(current, current.clock + 1_000, ->(x) { whole?(x) }, "the group did not heal")
  node = healed.cluster.nodes[f]
  try Test.assert(healed.cluster.installs > 0, "the follower did not install a snapshot")
  try Test.eq(node.commit_index, Log.last_index(healed.cluster.nodes[leader_of(healed)].log))
  Test.assert(Log.base_index(node.log) > 0, "the follower has no snapshot")
end

# A follower that kept a commit index above its base and whose leader has a snapshot past it: the first message that it
# handles is the whole snapshot (a spare node makes the chunks big enough for one), so its first step restores it and
# applies nothing of the replay, which `Invariants.applied_as_committed` checks. The seed is one where the file that
# the restart takes has a commit index.
def test_a_node_that_comes_back_with_a_commit_index_and_is_sent_a_snapshot_applies_no_replay() -> Result[Void]
  s = try Sim.until(Sim.start(quiet(4, 3, 3, 1)), 300, ->(x) { Sim.stable?(x) }, "no stable leader")
  f = (leader_of(s) + 1) % 3
  current = try Sim.act(s, Sim.Act.Propose(0))
  current = try Sim.until(current, current.clock + 300, ->(x) { whole?(x) }, "the group did not commit")
  current = try Sim.act(current, Sim.Act.Crash(f, 150))
  for _ in 0...4
    current = try Sim.act(current, Sim.Act.Propose(0))
    at = current.clock + 20
    current = try Sim.until(current, at + 30, ->(x) { x.clock >= at }, "the clock did not move")
  end

  try Test.assert(Log.base_index(current.cluster.nodes[leader_of(current)].log) > 2, "the leader has no snapshot")
  healed = try Sim.until(current, current.clock + 1_000, ->(x) { whole?(x) }, "the group did not heal")
  Test.eq(healed.cluster.installs, 1)
end

def configs(node: Core.Node) -> Int
  Log.to_list(node.log).select(->(entry) { entry.kind == Types.EntryKind.Config }).size
end

def names_of(s: Sim.Sim, indexes: List[Int]) -> List[String] = indexes.map(->(i) { s.cluster.names[i] })

# Three nodes and a spare one: the leader adds it, and takes no second change while the first is not committed. Once it
# is committed the group is of four and the new node has the log. Then a member is removed, the group of three commits
# without it, and the node that was removed keeps what it had.
def test_a_node_is_added_and_a_member_removed_one_change_at_a_time_and_the_group_commits_in_each_list() -> Result[Void]
  s = try stable(4, 31, 1)
  old = leader_of(s)
  try Test.eq(s.cluster.nodes[3].members, [])
  added = try Sim.act(s, Sim.Act.Change(3))
  # The leader holds the list of four from the moment it appends the entry, committed or not.
  try Test.eq(Types.names(added.cluster.nodes[old].members), ["n0", "n1", "n2", "n3"])
  leader = added.cluster.nodes[old]
  try Test.assert(
    added.cluster.history.accepted.values.any?(->(taken) { taken.kind == Types.EntryKind.Config }),
    "the run did not note the change that the leader took",
  )

  try Test.assert(
    leader.commit_index < Log.last_index(leader.log),
    "the change is committed in the step that appends it",
  )

  # A second change, of a member that is not the leader, is refused while the first is not committed: the leader is in
  # the list that it would make, and the reason is the entry that is pending.
  other = (old + 1) % 3
  without = leader.members.select(->(member) { member.name != added.cluster.names[other] })
  try Test.eq(Members.permitted(leader, without).message.include?("not committed yet"), true)
  second = try Sim.act(added, Sim.Act.Change(other))
  try Test.eq(configs(second.cluster.nodes[old]), 1)
  four = try Sim.until(second, second.clock + 200, ->(x) { whole?(x) }, "the group of four did not settle")
  try Test.eq(four.cluster.nodes.map(->(node) { Types.names(node.members) }), List.repeat(["n0", "n1", "n2", "n3"], 4))

  try Test.eq(Invariants.members_of(four.cluster.names, four.cluster.nodes[leader_of(four)]), [0, 1, 2, 3])
  gone = try Sim.act(four, Sim.Act.Change(other))
  three = try Sim.until(
    gone,
    gone.clock + 200,
    ->(x) { whole?(x) and Invariants.members_of(x.cluster.names, leader_of_node(x)).size == 3 },
    "no group of three",
  )

  try Test.eq(Types.names(leader_of_node(three).members), four_names().select(->(name) { name != "n#{other}" }))
  # The group of three commits a command that the node that was removed never hears of.
  given = three.cluster.proposals
  more = try Sim.act(three, Sim.Act.Propose(0))
  done = try Sim.until(more, more.clock + 100, ->(x) { whole?(x) and has(leader_of_node(x), given) }, "no commit")
  try Test.assert(not has(done.cluster.nodes[other], given), "the node that was removed has the command")
  Test.eq(done.cluster.history.committed.size, Log.last_index(leader_of_node(done).log))
end

# The leader removes itself from a group of three: it leads until the change commits and then steps down, the two
# that stay elect a leader and commit a command, and the node that was removed holds the entry and starts no election.
def test_a_leader_that_removes_itself_steps_down_and_the_node_that_was_removed_starts_no_election() -> Result[Void]
  s = try stable(3, 31)
  old = leader_of(s)
  term = s.cluster.nodes[old].term
  asked = try Sim.act(s, Sim.Act.Change(old))
  try Test.eq(asked.cluster.nodes[old].role, Core.Role.Leader)
  replaced = try Sim.until(
    asked,
    asked.clock + 300,
    ->(x) { Sim.leaders(x).size == 1 and leader_of(x) != old and x.cluster.nodes[leader_of(x)].commit_index > 0 },
    "the two that stay elected no leader",
  )

  try Test.eq(replaced.cluster.nodes[old].role, Core.Role.Follower(none))
  try Test.eq(Types.names(replaced.cluster.nodes[old].members).include?("n#{old}"), false)
  later = try Sim.until(replaced, replaced.clock + 200, ->(x) { x.clock >= replaced.clock + 150 }, "no time")
  # It asks for no vote: the term of the group has not moved on, and it is a follower of a term that is not above it.
  try Test.eq(later.cluster.nodes[leader_of(later)].term, replaced.cluster.nodes[leader_of(later)].term)
  try Test.eq(Core.role(later.cluster.nodes[old]), Types.Role.Follower)
  try Test.assert(later.cluster.nodes[old].term <= later.cluster.nodes[leader_of(later)].term, "it has a later term")
  try Test.assert(later.cluster.nodes[old].term >= term, "the term went back")
  given = later.cluster.proposals
  more = try Sim.act(later, Sim.Act.Propose(0))
  done = try Sim.until(
    more,
    more.clock + 100,
    ->(x) {
      (
        Sim.leaders(x).size == 1 and
        has(x.cluster.nodes[leader_of(x)], given) and
        x.cluster.nodes[leader_of(x)].commit_index == Log.last_index(x.cluster.nodes[leader_of(x)].log)
      )
    },
    "the two that stay did not commit",
  )

  Test.eq(Invariants.members_of(done.cluster.names, done.cluster.nodes[leader_of(done)]).size, 2)
end

def removed?(s: Sim.Sim) -> Bool = s.cluster.history.committed.any?(->(entry) { entry.kind == Types.EntryKind.Config })

# The leader removes a node and stays: the node is told and is quiet. One that is cut off when it is removed does not
# hear of it and asks for votes, which the rule of the end of a run sees.
def test_a_node_that_the_leader_removed_is_told_and_one_that_is_not_told_is_seen_asking_for_votes() -> Result[Void]
  s = try stable(3, 31)
  other = (leader_of(s) + 1) % 3
  asked = try Sim.act(s, Sim.Act.Change(other))
  told = try Sim.until(asked, asked.clock + 100, ->(x) { removed?(x) and Sim.parted?(x) }, "the node was not told")
  try Test.eq(Types.names(told.cluster.nodes[other].members).include?("n#{other}"), false)
  # The leader hears its answer to the commit and sends it nothing more.
  _ = try Sim.until(
    told,
    told.clock + 20,
    ->(x) { not x.cluster.nodes[leader_of(x)].progress.has_key?("n#{other}") },
    "the leader still sends to the node that left",
  )

  cut = try Sim.act(s, Sim.Act.Cut(1.shift_left(other), 200))
  alone = try Sim.act(cut, Sim.Act.Change(other))
  left = try Sim.until(alone, alone.clock + 100, ->(x) { removed?(x) and x.clock >= alone.clock + 40 }, "no change")
  try Test.eq(Sim.leaders(left), [leader_of(s)])
  Test.eq(Sim.parted?(left), false)
end

def four_names() -> List[String] = ["n0", "n1", "n2", "n3"]

def leader_of_node(s: Sim.Sim) -> Core.Node = s.cluster.nodes[leader_of(s)]

# What the property of the changes is for: a plan with no faults, in which the group commits a change and a command
# after it, so that the run proves the rules on a group that grew, and its `Outcome` says how many changes committed.
def test_a_plan_with_a_change_commits_it_and_the_run_counts_it() -> Result[Void]
  moves = [Sim.Move(gap: 30, act: Sim.Act.Change(3)), Sim.Move(gap: 60, act: Sim.Act.Propose(0))]
  plan = Sim.Plan(
    size: 4,
    sim_seed: 5,
    batch: 4,
    snapshot_every: 1_000_000,
    rates: Sim.Rates(drop: 0, duplicate: 0, jitter: 0, disk: 0),
    moves: moves,
    tail: 5,
    spare: 1,
  )

  played = try Sim.play(plan)
  # The member that was added, and its promotion once it had caught up.
  Test.eq(played.changes, 2)
end

# A node that joins and is removed again before it hears of either: the one step that commits both entries has it
# listed and then not, and it is flagged as removed, as `Cluster.strict` checks after every step.
def test_a_node_that_gets_its_add_and_its_remove_in_one_commit_is_flagged_removed() -> Result[Void]
  plan = Sim.Plan(
    size: 2,
    sim_seed: 0,
    batch: 64,
    snapshot_every: 1_000_000,
    rates: Sim.Rates(drop: 0, duplicate: 0, jitter: 0, disk: 0),
    moves: [Sim.Move(gap: 0, act: Sim.Act.Isolate(0, 8)), Sim.Move(gap: 0, act: Sim.Act.Change(1))],
    tail: 0,
    versions: [0, 3],
    newest: 0,
    spare: 1,
    grow: true,
  )

  _ = try Sim.play(plan)
  ok()
end

# A change that is taken while the leader is cut off, and that the next leader cuts from a log: the node goes back to
# the members before it, which `Invariants.changing` checks at the step that cuts. The plan is the one that a core that
# kept the members of a cut log shrank to.
def test_a_change_that_the_next_leader_cuts_leaves_the_node_with_the_members_before_it() -> Result[Void]
  moves = [Sim.Move(gap: 1, act: Sim.Act.Isolate(0, 8)), Sim.Move(gap: 1, act: Sim.Act.Change(8))]
  plan = Sim.Plan(
    size: 3,
    sim_seed: 1,
    batch: 64,
    snapshot_every: 1_000_000,
    rates: Sim.Rates(drop: 0, duplicate: 0, jitter: 0, disk: 0),
    moves: moves,
    tail: 0,
    versions: [0, 0, 3],
    spare: 1,
    grow: true,
  )

  played = try Sim.play(plan)
  Test.eq(played.changes, 2)
end

def removal_entry(index: Int, term: Int, names: List[String]) -> Types.Entry
  Types.Entry(index: index, term: term, kind: Types.EntryKind.Config, data: Members.data(Types.voters(names)).unwrap!)
end

def first_command() -> Types.Entry
  Types.Entry(index: 1, term: 1, kind: Types.EntryKind.Command, data: Cluster.command(1))
end

# Ticks the nodes of `ticking`, each with its network quiet but for the node `dead` (none: -1), until nothing is
# left on
# its way.
def settle(c: Cluster.Cluster, ticking: List[Int], dead: Int) -> Result[Cluster.Cluster]
  current = c
  for _ in 0...40
    for i in ticking
      current = try drained(try Cluster.apply(current, Cluster.Op.Tick(i, 1)), dead)
    end
  end

  ok(current)
end

def drained(c: Cluster.Cluster, dead: Int) -> Result[Cluster.Cluster]
  current = c
  for _ in 0...2000
    current = current.with(wire: current.wire.select(->(f) { f.to != dead and f.from != dead }))
    if current.wire.empty?
      idx = current.writes.find_index(->(w) { not w.empty? })
      return ok(current) if idx.none?

      current = try Cluster.flush(current, idx.unwrap!)
    else
      current = try Cluster.deliver(current, 0)
    end
  end

  ok(current)
end

def logs_with_removal_on(last: Int, size: Int, names: List[String]) -> List[Core.Saved]
  base = Log.append(Log.empty(), [first_command()])
  held = Log.append(base, [removal_entry(2, 1, names)])
  (0...size).map(->(i) { Core.Saved(term: 1, voted_for: none, log: log_of(i == last, held, base)) })
end

def log_of(removed: Bool, held: Log.Log, base: Log.Log) -> Log.Log
  if removed
    held
  else
    base
  end
end

# The leader n0 is down for good, and the entry that removes n3 reached n3 only: the group needs n3 to lead until the
# entry commits (thesis 4.2.2), and then n1 and n2 elect one of them.
def test_a_removed_member_that_holds_the_only_copy_of_its_removal_leads_it_to_a_commit_and_steps_down() -> Result[Void]
  saved = logs_with_removal_on(3, 4, ["n0", "n1", "n2"])
  c = try settle(Cluster.build(5, 64, saved), [1, 2, 3], 0)
  leaders = Cluster.leaders_now(c)
  try Test.eq(leaders.size, 1)
  try Test.eq(leaders.include?("n3"), false)
  Test.eq(c.nodes[3].commit_index >= 2, true)
end

# Three voters lose n2 and the entry is on n2 only: the two that stay are all the new list has, and one of them is
# down, so no one can lead until it is back, and then someone does.
def test_a_group_whose_new_list_has_lost_a_voter_waits_for_it_and_then_elects() -> Result[Void]
  saved = logs_with_removal_on(2, 3, ["n0", "n1"])
  c = try settle(Cluster.build(5, 64, saved), [1, 2], 0)
  try Test.eq(Cluster.leaders_now(c), [])
  back = try settle(c, [0, 1, 2], -1)
  Test.eq(Cluster.leaders_now(back).size, 1)
end

def record_uid(node: Core.Node, name: String) -> String
  node.members.select(->(member) { member.name == name }).map(->(member) { member.uid }).join("")
end

# A node of the group of four comes back on a wiped disk under its name. The three that kept their data go on without
# it: no leader changes, the commands commit, and it never gets the log back, as what it says is of other data than
# the record of the leader. Removed and added again it has a record of its own and catches up.
def test_a_member_that_comes_back_wiped_counts_for_nothing_until_it_is_removed_and_added_again() -> Result[Void]
  s = try stable(4, 31, 1)
  added = try Sim.act(s, Sim.Act.Change(3))
  four = try Sim.until(
    added,
    added.clock + 400,
    ->(x) { whole?(x) and Invariants.members_of(x.cluster.names, leader_of_node(x)).size == 4 },
    "the group of four did not settle",
  )

  try Test.eq(record_uid(leader_of_node(four), "n3"), "u3.0")
  wiped = try Sim.act(four, Sim.Act.Wipe(3, 5))
  back = try Sim.until(wiped, wiped.clock + 100, ->(x) { x.up[3] }, "the node did not come back")
  try Test.eq(Log.last_index(back.cluster.nodes[3].log), 0)
  # The leader goes down, and the one that is elected asks the node that was wiped for a vote, which is not counted:
  # it needs the three that kept their data, as the group of four needs three.
  crashed = try Sim.act(back, Sim.Act.CrashLeader(0, 40))
  led = try Sim.until(crashed, crashed.clock + 600, ->(x) { whole?(x) }, "the three did not elect a leader")
  given = led.cluster.proposals
  more = try Sim.act(led, Sim.Act.Propose(0))
  elected = try Sim.until(
    more,
    more.clock + 200,
    ->(x) { whole?(x) and has(leader_of_node(x), given) },
    "the three did not commit without it",
  )

  leader = leader_of(elected)
  try Test.assert(leader != 3, "the node that was wiped leads")
  try Test.eq(Log.last_index(elected.cluster.nodes[3].log), 0)
  try Test.eq(Invariants.members_of(elected.cluster.names, elected.cluster.nodes[leader]).size, 4)
  removed = try Sim.act(elected, Sim.Act.Change(3))
  out = try Sim.until(removed, removed.clock + 200, ->(x) { whole?(x) and Sim.leaders(x) == [leader] }, "not removed")
  try Test.eq(Types.names(out.cluster.nodes[leader].members), ["n0", "n1", "n2"])
  again = try Sim.act(out, Sim.Act.Change(3))
  replaced = try Sim.until(
    again,
    again.clock + 400,
    ->(x) {
      (
        whole?(x) and
        record_uid(x.cluster.nodes[leader], "n3") == "u3.1" and
        Invariants.members_of(x.cluster.names, x.cluster.nodes[leader]).size == 4
      )
    },
    "the node was not taken back with its own data",
  )

  Test.eq(Log.last_index(replaced.cluster.nodes[3].log), Log.last_index(replaced.cluster.nodes[leader].log))
end

# The name of a node that the group removed is used by a node with another disk: it replays the log of the group, which
# lists and removes the old one before it has the Add of its own, and the leader sends two entries in a message, so
# that it commits the removal of the old one and not yet its own Add. It is flagged by its own data only, which
# `Cluster.strict` checks after every step by the disk that it gave the node.
def test_a_node_that_takes_the_name_of_one_that_was_removed_is_not_flagged_by_the_removal_of_the_old_one() -> Result[Void]
  s = try Sim.until(
    Sim.start(quiet(4, 31, 1_000_000, 1).with(batch: 2)),
    300,
    ->(x) { Sim.stable?(x) },
    "no stable leader",
  )

  added = try Sim.act(s, Sim.Act.Change(3))
  four = try Sim.until(
    added,
    added.clock + 400,
    ->(x) { whole?(x) and Invariants.members_of(x.cluster.names, leader_of_node(x)).size == 4 },
    "the group of four did not settle",
  )

  removed = try Sim.act(four, Sim.Act.Change(3))
  three = try Sim.until(removed, removed.clock + 300, ->(x) { whole?(x) and Sim.leaders(x).size == 1 }, "not removed")
  wiped = try Sim.act(three, Sim.Act.Wipe(3, 5))
  back = try Sim.until(wiped, wiped.clock + 100, ->(x) { x.up[3] }, "the node did not come back")
  again = try Sim.act(back, Sim.Act.Change(3))
  replaced = try Sim.until(
    again,
    again.clock + 600,
    ->(x) {
      (
        whole?(x) and
        record_uid(leader_of_node(x), "n3") == "u3.1" and
        Log.last_index(x.cluster.nodes[3].log) == Log.last_index(leader_of_node(x).log)
      )
    },
    "the node was not taken back with its own data",
  )

  try Test.eq(Core.removed?(replaced.cluster.nodes[3]), false)
  Test.eq(replaced.cluster.nodes[3].commit_index, replaced.cluster.nodes[leader_of(replaced)].commit_index)
end

# A member of the options that the group removed comes back on a wiped disk under its name and is added again. Its
# record in the lists that it replays has no uid, and it is not that data: it neither campaigns nor takes the leader's
# term from it, and it ends with the log of the group and a record of its own.
def test_a_member_of_the_options_that_is_removed_and_comes_back_wiped_is_taken_back_without_an_election() -> Result[Void]
  s = try Sim.until(
    Sim.start(quiet(4, 31, 1_000_000, 1).with(batch: 2)),
    300,
    ->(x) { Sim.stable?(x) },
    "no stable leader",
  )

  added = try Sim.act(s, Sim.Act.Change(3))
  four = try Sim.until(
    added,
    added.clock + 400,
    ->(x) { whole?(x) and Invariants.members_of(x.cluster.names, leader_of_node(x)).size == 4 },
    "the group of four did not settle",
  )

  leader = leader_of(four)
  out = (leader + 1) % 3
  removed = try Sim.act(four, Sim.Act.Change(out))
  three = try Sim.until(removed, removed.clock + 300, ->(x) { whole?(x) and Sim.leaders(x).size == 1 }, "not removed")
  wiped = try Sim.act(three, Sim.Act.Wipe(out, 5))
  back = try Sim.until(wiped, wiped.clock + 100, ->(x) { x.up[out] }, "the node did not come back")
  try Test.eq(Log.last_index(back.cluster.nodes[out].log), 0)
  term = back.cluster.nodes[leader].term
  again = try Sim.act(back, Sim.Act.Change(out))
  # The leader is cut off from it once it has the lists with the old record and before its own, for longer than its
  # election timeout.
  holding = try Sim.until(
    again,
    again.clock + 100,
    ->(x) { Log.last_index(x.cluster.nodes[out].log) >= 3 },
    "the node did not get the first lists",
  )

  muted = try Sim.act(holding, Sim.Act.Mute(1.shift_left(leader), 1.shift_left(out), 40))
  replaced = try Sim.until(
    muted,
    muted.clock + 600,
    ->(x) {
      (
        whole?(x) and
        record_uid(leader_of_node(x), "n#{out}") == "u#{out}.1" and
        Log.last_index(x.cluster.nodes[out].log) == Log.last_index(leader_of_node(x).log)
      )
    },
    "the node was not taken back with its own data",
  )

  try Test.eq(leader_of(replaced), leader)
  try Test.eq(replaced.cluster.nodes[leader].term, term)
  Test.eq(Core.removed?(replaced.cluster.nodes[out]), false)
end

# The plan that the simulator shrank to: a node that a snapshot of its leader takes out of the group in the step that
# replaces its log has `persisted` at 0 until the snapshot is on the disk, and what it asks its storage to keep must
# not go back from the 5 that it asked before.
def test_a_node_that_a_snapshot_removes_keeps_the_commit_index_that_it_had() -> Result[Void]
  plan = Sim.Plan(
    size: 2,
    sim_seed: 315,
    batch: 64,
    snapshot_every: 3,
    rates: Sim.Rates(drop: 0, duplicate: 0, jitter: 2, disk: 0),
    moves: [
      Sim.Move(gap: 6, act: Sim.Act.Propose(0)),
      Sim.Move(gap: 0, act: Sim.Act.Read(0)),
      Sim.Move(gap: 4, act: Sim.Act.Read(0)),
      Sim.Move(gap: 0, act: Sim.Act.Change(1)),
      Sim.Move(gap: 2, act: Sim.Act.Read(31)),
      Sim.Move(gap: 3, act: Sim.Act.Read(7)),
      Sim.Move(gap: 5, act: Sim.Act.Change(19)),
    ],
    tail: 9,
    versions: [3, 3],
    newest: 0,
    spare: 1,
    grow: true,
  )

  _ = try Sim.play(plan)
  ok()
end

# The plan that the simulator shrank to for the commit index that a node gave and its disk then dipped below: a node
# that gave 3 has no reason to give it again when its log is durable up to 3 once more.
def test_a_node_whose_durable_log_dips_below_the_commit_index_that_it_gave_gives_none_when_it_is_back() -> Result[Void]
  plan = Sim.Plan(
    size: 3,
    sim_seed: 0,
    batch: 64,
    snapshot_every: 3,
    rates: Sim.Rates(drop: 0, duplicate: 1, jitter: 0, disk: 17),
    moves: [
      Sim.Move(gap: 5, act: Sim.Act.Propose(0)),
      Sim.Move(gap: 3, act: Sim.Act.Propose(0)),
      Sim.Move(gap: 0, act: Sim.Act.Propose(0)),
      Sim.Move(gap: 0, act: Sim.Act.Crash(2, 8)),
      Sim.Move(gap: 5, act: Sim.Act.Crash(0, 16)),
      Sim.Move(gap: 6, act: Sim.Act.CrashLeader(5, 34)),
      Sim.Move(gap: 3, act: Sim.Act.CrashLeader(3, 44)),
      Sim.Move(gap: 3, act: Sim.Act.Read(26)),
    ],
    tail: 0,
    versions: [0, 1, 2],
    newest: 0,
    spare: 0,
    grow: false,
  )

  _ = try Sim.play(plan)
  ok()
end

# The plan that the simulator shrank to for a message of a wiped node that is the first one that a node hears after it
# comes back: the node drops it as a stranger, and the step has the replay of its commit index and its first step
# clears `resume`, which is no hearing of the stranger.
def test_the_first_message_that_a_node_hears_after_it_comes_back_may_be_a_stranger_and_the_replay_is_no_hearing() -> Result[Void]
  plan = Sim.Plan(
    size: 4,
    sim_seed: 0,
    batch: 64,
    snapshot_every: 6,
    rates: Sim.Rates(drop: 0, duplicate: 0, jitter: 2, disk: 0),
    moves: [
      Sim.Move(gap: 0, act: Sim.Act.Wipe(6, 2)),
      Sim.Move(gap: 3, act: Sim.Act.Propose(0)),
      Sim.Move(gap: 5, act: Sim.Act.Crash(0, 4)),
      Sim.Move(gap: 2, act: Sim.Act.Propose(0)),
    ],
    tail: 0,
    versions: [0, 0, 3, 3],
    newest: 3,
    spare: 2,
    grow: true,
  )

  _ = try Sim.play(plan)
  ok()
end

# The state of packages#523. n2 led term 2 and is gone for good. n0 has an entry of term 1 that makes n3 a voter, which
# n2 never had, so n3 is a voter to n0 and needs 3 of 4 votes; n1 has the entries up to the addition of n3, and n3 has
# the no-op of n2, which is ahead of both. n3 is no voter in its own list, and no one else can win.
def test_a_member_that_does_not_vote_with_the_longest_log_leads_until_it_commits_and_the_voters_take_over() -> Result[Void]
  adding = (
    Types.voters(["n0", "n1", "n2"]) +
    [Types.Member(name: "n3", membership: Types.Membership.Promotable, uid: Invariants.uid_of(3, 0))]
  )

  promoting = Types.voters(["n0", "n1", "n2"]) + [Types.Member(name: "n3", uid: Invariants.uid_of(3, 0))]
  base = [
    Cluster.noop(1, 1),
    Types.Entry(index: 2, term: 1, kind: Types.EntryKind.Config, data: Members.data(adding).unwrap!),
  ]

  held = base + [Types.Entry(index: 3, term: 1, kind: Types.EntryKind.Config, data: Members.data(promoting).unwrap!)]
  ahead = Log.append(Log.empty(), base + [Cluster.noop(3, 2)])
  disks = [
    Core.Saved(term: 1, voted_for: none, log: Log.append(Log.empty(), held)),
    Core.Saved(term: 1, voted_for: none, log: Log.append(Log.empty(), base)),
    Core.Saved(term: 2, voted_for: none, log: ahead),
    Core.Saved(term: 2, voted_for: none, log: ahead),
  ]

  c = try settle(Cluster.shaped(3, 64, disks, 1_000_000, 262_144, spare: 1), [0, 1, 3], 2)
  try Test.eq(c.history.leaders.values.include?("n3"), true)
  leaders = Cluster.leaders_now(c)
  try Test.eq(leaders.size, 1)
  try Test.eq(leaders.include?("n3"), false)
  Test.eq(c.nodes[3].commit_index >= 3, true)
end

# The state that asks for no vote of the member with the longest log. n1 is gone for good. n2 committed the addition of
# n3 and then appended its own removal, which no one else has; n0 has nothing; n3 has the no-op of term 2 that
# n1 wrote.
# None of n0 and n2 can win without n3 (its log is the longest), and n3 is no voter of its list: it must be asked, to
# refuse n2 and to start its own election, and the voters of its list elect it.
def test_a_member_that_does_not_vote_is_asked_for_a_vote_and_refuses_the_candidate_that_its_log_is_ahead_of() -> Result[Void]
  adding = (
    Types.voters(["n0", "n1", "n2"]) +
    [Types.Member(name: "n3", membership: Types.Membership.Promotable, target: some(2), uid: Invariants.uid_of(3, 0))]
  )

  removing = adding.select(->(member) { member.name != "n2" })
  base = [
    Cluster.noop(1, 1),
    Types.Entry(index: 2, term: 1, kind: Types.EntryKind.Config, data: Members.data(adding).unwrap!),
  ]

  leaving = base + [Types.Entry(index: 3, term: 1, kind: Types.EntryKind.Config, data: Members.data(removing).unwrap!)]
  disks = [
    Core.Saved(term: 2, voted_for: some("n1"), log: Log.empty()),
    Core.Saved(term: 2, voted_for: none, log: Log.empty()),
    Core.Saved(term: 1, voted_for: none, log: Log.append(Log.empty(), leaving)),
    Core.Saved(term: 2, voted_for: none, log: Log.append(Log.empty(), base + [Cluster.noop(3, 2)])),
  ]

  c = try settle(Cluster.shaped(3, 64, disks, 1_000_000, 262_144, spare: 1), [0, 2, 3], 1)
  try Test.eq(c.history.leaders.values.include?("n3"), true)
  leaders = Cluster.leaders_now(c)
  try Test.eq(leaders.size, 1)
  Test.eq(leaders.include?("n3"), false)
end

def first_plan() -> Sim.Plan
  Sim.Plan(
    size: 4,
    sim_seed: 0,
    batch: 64,
    snapshot_every: 1_000_000,
    rates: Sim.Rates(drop: 0, duplicate: 0, jitter: 2, disk: 0),
    moves: [
      Sim.Move(gap: 0, act: Sim.Act.Isolate(0, 8)),
      Sim.Move(gap: 1, act: Sim.Act.Change(0)),
      Sim.Move(gap: 0, act: Sim.Act.Propose(0)),
      Sim.Move(gap: 0, act: Sim.Act.Crash(0, 6)),
      Sim.Move(gap: 0, act: Sim.Act.Propose(0)),
      Sim.Move(gap: 5, act: Sim.Act.Isolate(0, 8)),
      Sim.Move(gap: 0, act: Sim.Act.Gone(14)),
    ],
    tail: 0,
    versions: [0, 0, 0, 3],
    spare: 1,
    grow: true,
  )
end

def second_plan() -> Sim.Plan
  Sim.Plan(
    size: 4,
    sim_seed: 19_544,
    batch: 1,
    snapshot_every: 3,
    rates: Sim.Rates(drop: 1, duplicate: 1, jitter: 3, disk: 9),
    moves: [
      Sim.Move(gap: 4, act: Sim.Act.Gone(23)),
      Sim.Move(gap: 6, act: Sim.Act.Isolate(0, 12)),
      Sim.Move(gap: 4, act: Sim.Act.Call(19, 74)),
      Sim.Move(gap: 6, act: Sim.Act.Gone(13)),
    ],
    tail: 11,
    versions: [0, 3, 0, 3],
    newest: 1,
    spare: 1,
    grow: true,
  )
end

# The two plans that the simulator found for packages#523 (the second, with snapshots and faults, ends in the same
# state): once the faults stop the voters of the group are alive and a member that does not vote has the longest log.
def test_the_plans_that_left_no_leader_for_the_longest_log_of_a_member_that_does_not_vote_elect_one() -> Result[Void]
  try Sim.play(first_plan())
  try Sim.play(second_plan())
  ok()
end
