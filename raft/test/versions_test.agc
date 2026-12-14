import Cluster from "cluster"
import Core from "../src/core/core"
import Log from "../src/core/log"
import Types from "../src/types"
import Versions from "../src/core/versions"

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
  held = Types.Snapshot(index: 5, term: 1, members: ["n0"], bytes: "".bytes, machine_version: 4)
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
  Test.eq(Versions.supports(1, 2).message.include?("supports version 1 and the group is at 2"), true)
end
