import Cluster from "cluster"
import Sites from "sites"
import Core from "../src/core/core"
import Log from "../src/core/log"
import Rpc from "../src/core/rpc"
import Versions from "../src/core/versions"
import Types from "../src/types"

# The machine versions in the core: when a leader raises the version of the group, scripted over the small cluster of
# cluster.agc. The simulator checks the rules of the versions after every step of a random run (sim_test.agc).
private

def versions_in(node: Core.Node) -> List[Int]
  entries = Log.to_list(node.log).select(->(entry) { entry.kind == Types.EntryKind.Version })
  entries.map(->(entry) { Versions.read(entry).unwrap! })
end

# A group that starts with the newest versions that its nodes support, and one that is upgraded by restarts up to
# `newest`.
def group(versions: List[Int], newest: Int) -> Cluster.Cluster
  Cluster.shaped(7, 64, List.repeat(Cluster.fresh(), versions.size), 4_096, 262_144, versions, newest)
end

def led_by_n0(c: Cluster.Cluster) -> Result[Cluster.Cluster]
  led = try Cluster.drain(try Cluster.apply(c, Cluster.Op.Tick(0, 20)))
  try Test.eq(Cluster.leaders_now(led), ["n0"])
  ok(led)
end

def test_a_leader_raises_the_version_to_what_every_member_supports_and_not_to_what_a_majority_does() -> Result[Void]
  # n0 and n1 support 2 and n2 supports 1: a majority is on 2, and n2 would meet an entry that it cannot apply.
  led = try led_by_n0(group([2, 2, 1], 2))
  try Test.eq(versions_in(led.nodes[0]), [1])
  # n2 restarts on a program of version 2, which its heartbeat reply tells the leader.
  upgraded = try Cluster.fair(try Cluster.apply(led, Cluster.Op.Restart(2)), 4)
  try Test.eq(versions_in(upgraded.nodes[0]), [1, 2])
  try Test.eq(versions_in(upgraded.nodes[2]), [1, 2])
  Test.eq(upgraded.history.applied[2].size, upgraded.nodes[0].commit_index)
end

def test_a_group_of_one_raises_the_version_at_once_and_a_machine_without_versions_never_does() -> Result[Void]
  alone = try Cluster.elected(group([3], 3), 10)
  try Test.eq(versions_in(alone.nodes[0]), [3])
  plain = try led_by_n0(group([0, 0, 0], 0))
  Test.eq(versions_in(plain.nodes[0]), [])
end

def test_a_new_leader_keeps_the_version_that_its_log_holds_and_does_not_write_it_again() -> Result[Void]
  led = try led_by_n0(group([2, 2, 2], 2))
  try Test.eq(versions_in(led.nodes[0]), [2])
  # n0 comes back as a follower and n1 is elected: its log has the entry already.
  next = try Cluster.drain(try Cluster.apply(try Cluster.apply(led, Cluster.Op.Restart(0)), Cluster.Op.Tick(1, 30)))
  try Test.eq(Cluster.leaders_now(next), ["n1"])
  Test.eq(versions_in(next.nodes[1]), [2])
end

def test_the_version_of_a_snapshot_counts_as_the_version_of_the_log() -> Result[Void]
  held = Types.Snapshot(index: 5, term: 1, members: Types.voters(["n0"]), bytes: "".bytes, machine_version: 4)
  try Test.eq(Versions.logged(Log.based(5, 1), some(held)), 4)
  try Test.eq(Versions.logged(Log.empty(), none), 0)
  entry = Types.Entry(index: 1, term: 1, kind: Types.EntryKind.Version, data: Versions.data(6))
  Test.eq(Versions.logged(Log.append(Log.empty(), [entry]), some(held)), 6)
end

def test_a_version_entry_that_does_not_decode_is_corrupt_and_a_machine_supports_up_to_its_version() -> Result[Void]
  bad = Types.Entry(index: 1, term: 1, kind: Types.EntryKind.Version, data: "no".bytes)
  try Test.eq(Versions.read(bad).message.include?("does not hold a version"), true)
  try Test.eq(
    Versions.read(Types.Entry(index: 1, term: 1, kind: Types.EntryKind.Version, data: Versions.data(3))),
    ok(3),
  )

  try Test.eq(Versions.supports(2, 2).ok?, true)
  try Test.eq(Sites.kind_of(Versions.supports(2, -1)), Types.CORRUPT)
  Test.eq(Versions.supports(1, 2).message.include?("supports version 1 and the group is at 2"), true)
end

def test_the_version_that_a_peer_reports_is_noted_from_both_kinds_of_reply_and_below_zero_is_nothing() -> Result[Void]
  led = try led_by_n0(group([0, 0, 0], 0))
  term = led.nodes[0].term
  appended = Rpc.Message.Appended(Rpc.AppendReply(term: term, success: false, match_index: 0, version: 3))
  chunk = Rpc.Message.Installed(Rpc.SnapshotReply(term: term, last_index: 1, received: 0, version: 4))
  below = Rpc.Message.Appended(Rpc.AppendReply(term: term, success: false, match_index: 0, version: -1))
  leader = led.nodes[0]
  after_append = Core.step(leader, Core.Input.Received("n1", appended)).node
  try Test.eq(after_append.progress["n1"].version, some(3))
  after_chunk = Core.step(after_append, Core.Input.Received("n1", chunk)).node
  try Test.eq(after_chunk.progress["n1"].version, some(4))
  try Test.eq(Core.step(after_chunk, Core.Input.Received("n1", below)).node.progress["n1"].version, some(4))
  Test.eq(Versions.noted(none, -1), none)
end

def test_a_node_does_not_come_back_on_a_log_with_a_version_entry_that_holds_none_or_a_snapshot_below_zero() -> Result[Void]
  config = Cluster.config(["a"], "a", 1)
  bad = Types.Entry(index: 1, term: 1, kind: Types.EntryKind.Version, data: "no".bytes)
  saved = Core.Saved(term: 1, voted_for: none, log: Log.append(Log.empty(), [bad]))
  try Test.eq(Sites.kind_of(Core.recover(config, 0, saved)), Types.CORRUPT)
  held = Types.Snapshot(index: 1, term: 1, members: Types.voters(["a"]), bytes: "".bytes, machine_version: -1)
  negative = Core.Saved(term: 1, voted_for: none, log: Log.based(1, 1), snapshot: some(held))
  try Test.eq(Sites.kind_of(Core.recover(config, 0, negative)), Types.CORRUPT)
  Test.eq(Sites.kind_of(Core.recover(config.with(version: -1), 0, Cluster.fresh())), Types.ARGUMENT)
end
