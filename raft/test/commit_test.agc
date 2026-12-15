import Cluster from "cluster"
import Core from "../src/core/core"
import Log from "../src/core/log"
import Members from "../src/core/members"
import Rpc from "../src/core/rpc"
import Sites from "sites"
import Types from "../src/types"

# The commit index that a storage keeps: what the first step of a node that comes back does with it, and the flag that
# says that the group removed the node, which a snapshot would cut with the entry that says it. The runs of the
# simulator check that what is kept is never past the log or what the run committed.
private

def config_entry(index: Int, members: List[String]) -> Types.Entry = listed_entry(index, Types.voters(members))

def listed_entry(index: Int, members: List[Types.Member]) -> Types.Entry
  Types.Entry(index: index, term: 1, kind: Types.EntryKind.Config, data: Members.data(members).unwrap!)
end

def command_entry(index: Int) -> Types.Entry
  Types.Entry(index: index, term: 1, kind: Types.EntryKind.Command, data: Cluster.command(index))
end

def recovered(me: String, saved: Core.Saved, joining: Bool = false) -> Result[Core.Node]
  Core.recover(Cluster.config(["a", "b", "c"], me, 3, joining: joining), 0, saved)
end

def with_data(me: String, saved: Core.Saved, joining: Bool, uid: String) -> Result[Core.Node]
  Core.recover(Cluster.config(["a", "b", "c"], me, 3, joining: joining, uid: uid), 0, saved)
end

def heard_commit(node: Core.Node, upto: Int) -> Core.Stepped
  append = Rpc.AppendEntries(
    term: 1,
    leader: "a",
    prev_index: Log.last_index(node.log),
    prev_term: 1,
    entries: [],
    leader_commit: upto,
  )

  Core.step(node, Core.Input.Received("a", Rpc.Message.Append(append)))
end

def saves(effects: List[Core.Effect]) -> List[Core.Effect]
  effects.select(
    ->(effect) {
      case effect
        Core.Effect.SaveCommit(_, _) -> true
        _ -> false
      end
    },
  )
end

def shape(effects: List[Core.Effect]) -> List[String]
  effects.map(
    ->(effect) {
      case effect
        Core.Effect.SaveVote(_, _) -> "vote"
        Core.Effect.Send(_, _) -> "send"
        Core.Effect.Apply(entries) -> "apply#{entries.map(->(entry) { entry.index })}"
        Core.Effect.Restore(_) -> "restore"
        Core.Effect.SaveSnapshot(_, _) -> "save_snapshot"
        _ -> "other"
      end
    },
  )
end

def applies(effects: List[Core.Effect]) -> List[List[Int]]
  (
    effects.map(
      ->(effect) {
        case effect
          Core.Effect.Apply(entries) -> entries.map(->(entry) { entry.index })
          _ -> []
        end
      },
    )
      .select(->(indexes) { not indexes.empty? })
  )
end

def test_a_node_that_comes_back_with_a_commit_index_applies_the_entries_up_to_it_with_its_first_step_and_only_then() -> Result[Void]
  log = Log.append(Log.empty(), [command_entry(1), command_entry(2), command_entry(3)])
  node = try recovered("b", Core.Saved(term: 1, voted_for: none, log: log, commit: 2))
  try Test.eq(node.commit_index, 2)
  first = Core.step(node, Core.Input.Tick(1))
  try Test.eq(applies(first.effects), [[1, 2]])
  try Test.eq(applies(Core.step(first.node, Core.Input.Tick(2)).effects), [])
  # A commit that the leader announces goes on from there.
  try Test.eq(applies(heard_commit(first.node, 3).effects), [[3]])
  # A node that kept no commit index applies everything when it hears the leader, as before.
  plain = try recovered("b", Core.Saved(term: 1, voted_for: none, log: log))
  try Test.eq(applies(Core.step(plain, Core.Input.Tick(1)).effects), [])
  try Test.eq(applies(heard_commit(plain, 3).effects), [[1, 2, 3]])
  # A commit past the log means that durable entries are gone.
  past = recovered("b", Core.Saved(term: 1, voted_for: none, log: log, commit: 4))
  Test.eq(Sites.kind_of(past), Types.CORRUPT)
end

def test_a_node_that_a_committed_change_removed_keeps_it_with_its_commit_and_a_node_that_was_never_listed_does_not() -> Result[Void]
  log = Log.append(Log.empty(), [config_entry(1, ["a", "b", "c"]), config_entry(2, ["a", "b"])])
  saved = Core.Saved(term: 1, voted_for: none, log: log, commit: 1)
  removed = try recovered("c", saved)
  try Test.eq(removed.removed, false)
  # The change is not committed here yet: nothing is kept but the commit index (the entry is on the disk).
  try Test.eq(saves(heard_commit(removed, 1).effects), [])
  told = heard_commit(removed, 2)
  try Test.eq(told.node.removed, true)
  try Test.eq(saves(told.effects), [Core.Effect.SaveCommit(2, true)])
  try Test.eq(Core.saved(told.node).removed, true)
  try Test.eq(Core.saved(told.node).commit, 2)
  # A member that stays is not marked, and a node that joins, which no committed list has yet, is not either.
  try Test.eq(heard_commit(try recovered("b", saved), 2).node.removed, false)
  joining = try recovered(
    "d",
    Core.Saved(term: 1, voted_for: none, log: Log.append(Log.empty(), [config_entry(1, ["a"])])),
    true,
  )

  try Test.eq(heard_commit(joining, 1).node.removed, false)
  # What it knew comes back with the node, and a snapshot that cut the entry does not take it away.
  cut = Types.Snapshot(index: 2, term: 1, members: Types.voters(["a", "b"]), bytes: "state".bytes)
  held = try recovered(
    "c",
    Core.Saved(term: 1, voted_for: none, log: Log.based(2, 1), snapshot: some(cut), commit: 2, removed: true),
  )

  try Test.eq(held.removed, true)
  try Test.eq(Core.saved(held).removed, true)
  # A committed change that lists it again clears the flag, and the new pair is kept.
  back = Log.append(log, [config_entry(3, ["a", "b", "c"])])
  again = try recovered("c", Core.Saved(term: 1, voted_for: none, log: back, commit: 2, removed: true))
  Test.eq(saves(heard_commit(again, 3).effects), [Core.Effect.SaveCommit(3, false)])
end

def test_the_replay_of_a_node_that_came_back_follows_the_sends_of_its_first_step_and_a_snapshot_replaces_it() -> Result[Void]
  log = Log.append(Log.empty(), [command_entry(1), command_entry(2), command_entry(3)])
  node = try recovered("b", Core.Saved(term: 1, voted_for: none, log: log, commit: 2))
  ask = Rpc.RequestVote(term: 2, candidate: "a", last_log_index: 3, last_log_term: 1)
  voted = Core.step(node, Core.Input.Received("a", Rpc.Message.Request(ask)))
  try Test.eq(shape(voted.effects), ["vote", "send", "apply[1, 2]"])
  # The entries that the step applies itself come after the replay, in order.
  try Test.eq(shape(heard_commit(node, 3).effects), ["send", "apply[1, 2]", "apply[3]", "other"])
  install = Rpc.InstallSnapshot(
    term: 1,
    leader: "a",
    last_index: 5,
    last_term: 1,
    members: Types.voters(["a", "b", "c"]),
    offset: 0,
    data: "state".bytes,
    done: true,
    machine_version: 0,
  )

  installed = Core.step(node, Core.Input.Received("a", Rpc.Message.Install(install)))
  try Test.eq(applies(installed.effects), [])
  try Test.eq(shape(installed.effects).include?("restore"), true)
  Test.eq(applies(Core.step(installed.node, Core.Input.Tick(2)).effects), [])
end

def test_what_the_committed_lists_of_a_step_say_of_the_node_is_flagged_by_the_last_one_and_by_any_before() -> Result[Void]
  all = ["a", "b", "c"]
  less = ["a", "b"]
  # A listed node that was only a non-voter counts as listed, and the entry that drops it removes it.
  quiet = Types.Member(name: "c", membership: Types.Membership.NonVoter)
  learner = Log.append(Log.empty(), [listed_entry(1, Types.voters(less) + [quiet]), config_entry(2, less)])
  try Test.eq(
    heard_commit(try recovered("c", Core.Saved(term: 1, voted_for: none, log: learner)), 2).node.removed,
    true,
  )

  # One commit that passes a removal and the add again leaves the node in the group.
  again = Log.append(Log.empty(), [config_entry(1, all), config_entry(2, less), config_entry(3, all)])
  back = heard_commit(try recovered("c", Core.Saved(term: 1, voted_for: none, log: again)), 3)
  try Test.eq(back.node.removed, false)
  try Test.eq(saves(back.effects), [Core.Effect.SaveCommit(3, false)])
  # A node that was added and removed inside one commit was in the group.
  grown = Log.append(Log.empty(), [config_entry(1, all), config_entry(2, all + ["d"]), config_entry(3, all)])
  joined = try recovered("d", Core.Saved(term: 1, voted_for: none, log: grown), true)
  try Test.eq(heard_commit(joined, 3).node.removed, true)
  # A snapshot of the leader that lacks a node that its commit listed removes it, and one that lacks a node that was
  # never listed does not.
  install = Rpc.InstallSnapshot(
    term: 1,
    leader: "a",
    last_index: 5,
    last_term: 1,
    members: Types.voters(less),
    offset: 0,
    data: "state".bytes,
    done: true,
    machine_version: 0,
  )

  taken = Core.step(
    try recovered("c", Core.Saved(term: 1, voted_for: none, log: Log.empty())),
    Core.Input.Received("a", Rpc.Message.Install(install)),
  )

  try Test.eq(taken.node.removed, true)
  stranger = try recovered("d", Core.Saved(term: 1, voted_for: none, log: Log.empty()), true)
  Test.eq(Core.step(stranger, Core.Input.Received("a", Rpc.Message.Install(install))).node.removed, false)
end

# A commit file older than the snapshot gives no flag: the list of the snapshot is what says whether a member that was
# in the group from the start is out of it, and a node that is joining may not be listed yet.
def test_a_snapshot_that_is_newer_than_the_commit_file_removes_the_node_that_it_lacks_unless_it_is_joining() -> Result[Void]
  cut = Types.Snapshot(index: 2, term: 1, members: Types.voters(["a", "b"]), bytes: "state".bytes)
  saved = Core.Saved(term: 1, voted_for: none, log: Log.based(2, 1), snapshot: some(cut))
  try Test.eq((try recovered("c", saved)).removed, true)
  try Test.eq((try recovered("c", saved, true)).removed, false)
  try Test.eq((try recovered("c", saved.with(removed: true), true)).removed, true)
  Test.eq((try recovered("b", saved.with(removed: true))).removed, false)
end

# Pins what was so before this change (the `given` of #532): a commit file below the base of the snapshot says nothing
# past it. The node has given its base already, so it gives no pair until something changes, and the one that it gives
# when only the flag changes is the base and not the lower index of its file.
def test_a_node_that_recovers_with_a_commit_below_its_snapshot_has_given_its_base_and_gives_it_with_a_new_flag() -> Result[Void]
  cut = Types.Snapshot(index: 3, term: 1, members: Types.voters(["a", "b", "c"]), bytes: "state".bytes)
  saved = Core.Saved(term: 1, voted_for: none, log: Log.based(3, 1), snapshot: some(cut), commit: 1)
  node = try recovered("c", saved)
  try Test.eq(node.commit_index, 3)
  grown = Rpc.AppendEntries(
    term: 1,
    leader: "a",
    prev_index: 3,
    prev_term: 1,
    entries: [command_entry(4)],
    leader_commit: 3,
  )

  held = Core.step(node, Core.Input.Received("a", Rpc.Message.Append(grown))).node
  try Test.eq(saves(Core.step(held, Core.Input.Persisted(4, 1)).effects), [])
  install = Rpc.InstallSnapshot(
    term: 1,
    leader: "a",
    last_index: 5,
    last_term: 1,
    members: Types.voters(["a", "b"]),
    offset: 0,
    data: "state".bytes,
    done: true,
    machine_version: 0,
  )

  taken = Core.step(node, Core.Input.Received("a", Rpc.Message.Install(install)))
  try Test.eq(taken.node.removed, true)
  Test.eq(saves(taken.effects), [Core.Effect.SaveCommit(3, true)])
end

# What a node saves has the commit index that it gave, which does not dip while a snapshot of the leader replaces the
# log and the disk has reported nothing of it.
def test_what_a_node_saves_has_the_commit_index_that_it_gave_while_a_snapshot_replaces_its_log() -> Result[Void]
  log = Log.append(Log.empty(), [command_entry(1), command_entry(2), command_entry(3)])
  node = try recovered("b", Core.Saved(term: 1, voted_for: none, log: log, commit: 3))
  install = Rpc.InstallSnapshot(
    term: 2,
    leader: "a",
    last_index: 8,
    last_term: 2,
    members: Types.voters(["a", "b", "c"]),
    offset: 0,
    data: "state".bytes,
    done: true,
    machine_version: 0,
  )

  taken = Core.step(node, Core.Input.Received("a", Rpc.Message.Install(install)))
  try Test.eq(taken.node.persisted, 0)
  Test.eq(Core.saved(taken.node).commit, 3)
end

def own_record(membership: Types.Membership) -> Types.Member
  Types.Member(name: "n0", membership: membership, uid: "U")
end

def lists(own: Types.Membership) -> List[Types.Member]
  [Types.Member(name: "a"), Types.Member(name: "b"), own_record(own)]
end

def noop(index: Int, term: Int) -> Types.Entry
  Types.Entry(index: index, term: term, kind: Types.EntryKind.Noop, data: "".bytes)
end

# A member that joins, on every start of its storage as `Raft.start` makes it: `join` for good.
def joiner(entries: List[Types.Entry], commit: Int, removed: Bool = false) -> Result[Core.Node]
  log = Log.append(Log.empty(), entries)
  with_data("n0", Core.Saved(term: 1, voted_for: none, log: log, commit: commit, removed: removed), true, "U")
end

def asks?(stepped: Core.Stepped) -> Bool
  stepped.effects.any?(
    ->(effect) {
      case effect
        Core.Effect.Send(_, Rpc.Message.Request(_)) -> true
        _ -> false
      end
    },
  )
end

# It asks nobody for a vote at its next timeout.
def quiet?(node: Core.Node) -> Bool = not asks?(Core.step(node, Core.Input.Tick(node.deadline)))

def joined?(node: Core.Node) -> Bool = Core.status(node, 0, 0).joined

def added(commit: Int) -> Result[Core.Node]
  joiner([noop(1, 1), listed_entry(2, lists(Types.Membership.Promotable))], commit)
end

# The restarts of a joiner, by what its storage holds: its Add not committed, committed, then the voter entry, the
# removal; and a snapshot newer than the log, with the node or without it. It campaigns only as a voter, and it is
# joined when the last committed list holds it.
def test_a_member_that_joins_waits_or_campaigns_by_the_lists_that_its_storage_holds_on_every_restart() -> Result[Void]
  open = try added(0)
  try Test.eq(open.members.size, 3)
  try Test.eq(joined?(open), false)
  try Test.eq(quiet?(open), true)
  committed = try added(2)
  try Test.eq(joined?(committed), true)
  try Test.eq(quiet?(committed), true)
  voter_log = [
    noop(1, 1),
    listed_entry(2, lists(Types.Membership.Promotable)),
    listed_entry(3, lists(Types.Membership.Voter)),
  ]

  promoted = try joiner(voter_log, 3)
  try Test.eq(joined?(promoted), true)
  try Test.eq(quiet?(promoted), false)
  gone_log = [
    noop(1, 1),
    listed_entry(2, lists(Types.Membership.Promotable)),
    listed_entry(3, [Types.Member(name: "a")]),
  ]

  gone = try joiner(gone_log, 3, true)
  try Test.eq(Core.removed?(gone), true)
  try Test.eq(joined?(gone), false)
  taken = Types.Snapshot(index: 5, term: 1, members: lists(Types.Membership.Voter), bytes: "state".bytes)
  with_it = Core.Saved(term: 1, voted_for: none, log: Log.based(5, 1), snapshot: some(taken), commit: 5)
  held = try with_data("n0", with_it, true, "U")
  try Test.eq(joined?(held), true)
  try Test.eq(quiet?(held), false)
  # A snapshot without it: a joiner whose commit pair was lost looks like one that was never added, and waits.
  without = taken.with(members: [Types.Member(name: "a")])
  lacking = Core.Saved(term: 1, voted_for: none, log: Log.based(5, 1), snapshot: some(without), commit: 0)
  waiting = try with_data("n0", lacking, true, "U")
  try Test.eq(Core.removed?(waiting), false)
  try Test.eq(joined?(waiting), false)
  try Test.eq(quiet?(waiting), true)
  told = try with_data("n0", lacking.with(removed: true), true, "U")
  Test.eq(Core.removed?(told), true)
end

# It restarted with its Add in the log and not committed, and the new leader cuts that entry: with its options for its
# members it would be a voter that leads a group of its own, and with none it stays a follower that is not joined.
def test_a_member_that_joins_stays_quiet_when_a_new_leader_cuts_its_add_after_a_restart() -> Result[Void]
  node = try added(0)
  append = Rpc.AppendEntries(
    term: 2,
    leader: "a",
    prev_index: 1,
    prev_term: 1,
    entries: [noop(2, 2)],
    leader_commit: 0,
  )

  cut = Core.step(node, Core.Input.Received("a", Rpc.Message.Append(append))).node
  try Test.eq(cut.members, [])
  try Test.eq(joined?(cut), false)
  try Test.eq(quiet?(cut), true)
  Test.eq(asks?(Core.step(cut, Core.Input.Tick(cut.deadline + 1000))), false)
end

def steps_of_commit(size: Int) -> Result[Int]
  log = Log.append(Log.empty(), (1..size).map(->(index) { command_entry(index) }))
  node = try recovered("b", Core.Saved(term: 1, voted_for: none, log: log, commit: size - 10))
  first = Core.step(node, Core.Input.Tick(1)).node
  before = System.Profile.steps()
  _ = heard_commit(first, size - 9)
  ok(System.Profile.steps() - before)
end

# The commit of a step reads the entries that it committed, not the log: a log of 4096 entries costs the steps of one
# of 256 (867 here; the whole log cost 21314 and 2114).
def test_the_steps_that_a_commit_costs_do_not_grow_with_the_log() -> Result[Void]
  try Test.eq(try steps_of_commit(4_096), try steps_of_commit(256))
  Test.assert(try steps_of_commit(256) < 1_500, "a commit of one entry costs the steps of the entries it commits")
end

def record(name: String, uid: String) -> Types.Member = Types.Member(name: name, uid: uid)

def history(first: String, later: String) -> List[Types.Entry]
  stay = [record("a", ""), record("b", "")]
  [
    listed_entry(1, stay + [record("c", first)]),
    listed_entry(2, stay),
    listed_entry(3, stay + [record("c", later)]),
    listed_entry(4, stay),
  ]
end

def start_at(entries: List[Types.Entry], upto: Int, uid: String, joining: Bool, removed: Bool) -> Result[Core.Node]
  saved = Core.Saved(term: 1, voted_for: none, log: Log.append(Log.empty(), entries), commit: upto, removed: removed)
  with_data("c", saved, joining, uid)
end

# A name that a group reuses: the new node replays what the group said of the old one, and what holds it is its own
# data. The log is the one of the group (Add of the old node, its removal, the Add of the new one, its removal); the
# node restarts after each prefix of it, as the pair that it kept said, and is refused only after its own removal. The
# first members of a group have no uid, and a node that was in a list with another uid is not the one that it names.
def test_a_node_that_joins_under_a_name_that_the_group_removed_is_held_only_by_its_own_data() -> Result[Void]
  for old in ["", "u1"]
    entries = history(old, "u2")
    for upto in [0, 1, 2, 3]
      node = try start_at(entries, upto, "u2", true, false)
      stepped = heard_commit(node, upto)
      try Test.eq(Core.removed?(node), false)
      try Test.eq(Core.removed?(stepped.node), false)
      # What it keeps for its storage is never the removed flag until its own removal.
      try Test.eq(Core.saved(stepped.node).removed, false)
    end

    gone = heard_commit(try start_at(entries, 3, "u2", true, false), 4)
    try Test.eq(Core.removed?(gone.node), true)
    try Test.eq(saves(gone.effects), [Core.Effect.SaveCommit(4, true)])
    # A step that commits the Add of the old node and its removal, and stops before its own Add, flags nothing.
    stopped = heard_commit(try start_at(entries, 0, "u2", true, false), 2)
    try Test.eq(Core.removed?(stopped.node), false)
    try Test.eq(saves(stopped.effects), [Core.Effect.SaveCommit(2, false)])
    # One step that goes through the removal of the old node and its own Add.
    through = heard_commit(try start_at(entries, 0, "u2", true, false), 3)
    try Test.eq(Core.removed?(through.node), false)
    try Test.eq(Core.removed?(heard_commit(try start_at(entries, 0, "u2", true, false), 4).node), true)
    # A flag that was kept before its own Add came is not there, and the one after its own removal is.
    try Test.eq(Core.removed?(try start_at(entries, 4, "u2", true, true)), true)
  end

  ok()
end

# The other direction: the old node, which kept its data, is removed for good and the list that has a new one under its
# name does not bring it back.
def test_a_node_that_the_group_removed_is_not_held_by_a_new_node_of_its_name() -> Result[Void]
  for old in ["", "u1"]
    entries = history(old, "u2")
    uid = case old.empty?
      true -> ""
      _ -> old
    end

    node = try start_at(entries, 0, uid, false, false)
    try Test.eq(Core.removed?(heard_commit(node, 1).node), false)
    try Test.eq(Core.removed?(heard_commit(node, 2).node), true)
    try Test.eq(Core.removed?(heard_commit(node, 3).node), true)
    kept = try start_at(entries, 3, uid, false, true)
    try Test.eq(Core.removed?(kept), true)
    try Test.eq(Core.removed?(heard_commit(kept, 3).node), true)
  end

  ok()
end

# The same through a snapshot of the leader, which is only the list at its index.
def test_a_snapshot_holds_a_node_only_by_its_own_data() -> Result[Void]
  stay = [record("a", ""), record("b", "")]
  install = ->(members: List[Types.Member], index: Int) {
    Rpc.InstallSnapshot(
      term: 1,
      leader: "a",
      last_index: index,
      last_term: 1,
      members: members,
      offset: 0,
      data: "state".bytes,
      done: true,
      machine_version: 0,
    )
  }

  hear = ->(node: Core.Node, members: List[Types.Member], index: Int) {
    Core.step(node, Core.Input.Received("a", Rpc.Message.Install(install.call(members, index)))).node
  }

  empty = Core.Saved(term: 1, voted_for: none, log: Log.empty())
  # The new node is not held by the list of the snapshot that has the old one, nor flagged by it, and is by its own.
  fresh = try with_data("c", empty, true, "u2")
  try Test.eq(Core.removed?(hear.call(fresh, stay + [record("c", "u1")], 5)), false)
  try Test.eq(Core.removed?(hear.call(fresh, stay, 5)), false)
  held = hear.call(fresh, stay + [record("c", "u2")], 5)
  try Test.eq(Core.removed?(held), false)
  # A later snapshot (the same index would be ignored) that lacks it removes it.
  try Test.eq(Core.removed?(hear.call(held, stay, 6)), true)
  # The old node, which was in the list of the options, is removed by a snapshot that has the new one, and stays so.
  old = try with_data("c", empty, false, "u1")
  try Test.eq(Core.removed?(hear.call(old, stay + [record("c", "u2")], 5)), true)
  try Test.eq(Core.removed?(hear.call(old, stay + [record("c", "u1")], 5)), false)
  # A pair older than the snapshot that it holds: the list of the snapshot says who the node is.
  cut = Types.Snapshot(index: 2, term: 1, members: stay + [record("c", "u2")], bytes: "state".bytes)
  saved = Core.Saved(term: 1, voted_for: none, log: Log.based(2, 1), snapshot: some(cut), removed: true)
  try Test.eq(Core.removed?(try with_data("c", saved, true, "u2")), false)
  Test.eq(Core.removed?(try with_data("c", saved, true, "u1")), true)
end
