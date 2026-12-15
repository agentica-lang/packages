import Group from "group"
import Disk from "../src/adapters/disk"
import Memnet from "../src/adapters/memnet"
import Memstore from "../src/adapters/memstore"
import Places from "places"
import Raft from "../src/raft"
import Sites from "sites"
import Types from "../src/types"

# What a member does with the commit index and the removed flag that its storage kept, on real actors.
private

def leaves_no_tasks(before: Int, group: Group.Group) -> Result[Void]
  try Group.finish(group)
  Test.eq(Task.pending_count(), before)
end

# The storage kept the commit index of a follower, so alone on its storage, with no leader to tell it, its first step
# gives its state machine what the group had committed.
def test_a_member_that_starts_again_applies_what_its_storage_kept_as_committed_without_hearing_a_leader() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  try Group.add(group, leader, 1)
  try Group.add(group, leader, 2)
  try Group.converge(group, 2)
  follower = group.names.find(->(name) { name != leader }).unwrap!
  alone = group
  for name in group.names.select(->(name) { name != follower })
    alone = try Group.kill(alone, name)
  end

  up = try Group.restart(alone, follower, 0)
  try Test.eq(try Group.numbers(up, follower), [])
  try up.clock.advance.call(1)
  status = try Raft.status(up.members[follower])
  try Test.eq(status.commit, status.applied)
  try Test.eq(try Group.numbers(up, follower), [1, 2])
  try Test.eq(try Raft.leader(up.members[follower]), none)
  leaves_no_tasks(before, up)
end

# A member whose storage says that the group removed it does not start, and nothing is written on its way out.
def test_a_member_that_the_group_removed_does_not_start_on_its_storage_and_leaves_its_files_as_they_are() -> Result[Void]
  before = Task.pending_count()
  dir = Places.fresh_dir()
  net = Memnet.new()
  disk = try Disk.storage(dir)
  try disk.save_vote.call(3, none)
  try disk.write.call(none, [entry(1, 3)], -> { nil })
  disk.save_commit.call(1, true)
  disk.close.call()
  again = try Disk.storage(dir)
  held = try listing(dir)
  started = Raft.start(
    Raft.Config(members: ["a"]),
    Group.machine(),
    Memnet.transport(net, "a"),
    again,
    Raft.manual().ticks,
  )

  try Test.eq(Sites.kind_of(started), Raft.REMOVED)
  again.close.call()
  try Test.eq(try listing(dir), held)
  # The address is free and a member with another storage starts there.
  fresh = Raft.start(
    Raft.Config(members: ["a"]),
    Group.machine(),
    Memnet.transport(net, "a"),
    Memstore.storage(Memstore.new()),
    Raft.manual().ticks,
  )

  try Raft.stop(try fresh)
  _ = Path.remove(dir)
  Test.eq(Task.pending_count(), before)
end

def entry(index: Int, term: Int) -> Raft.Entry
  Raft.Entry(index: index, term: term, kind: Raft.EntryKind.Noop, data: "".bytes)
end

def listing(dir: String) -> Result[List[String]]
  found: List[String] = []
  for name in (try Dir.list(dir)).sort
    found = found.push(
      "#{name} #{(try File.stat("#{dir}/#{name}")).size_bytes} #{(try File.stat("#{dir}/#{name}")).modified_seconds}",
    )
  end

  ok(found)
end

# A commit index past the log is `raft.corrupt`: the entries that it was kept for are gone, and the member must not
# vote with a shorter log than the one that it acknowledged.
def test_a_member_whose_storage_kept_a_commit_past_its_log_is_corrupt() -> Result[Void]
  store = Memstore.new()
  disk = Memstore.storage(store)
  try disk.write.call(none, [entry(1, 1)], -> { nil })
  disk.save_commit.call(2, false)
  started = Raft.start(
    Raft.Config(members: ["a"]),
    Group.machine(),
    Memnet.transport(Memnet.new(), "a"),
    disk,
    Raft.manual().ticks,
  )

  Test.eq(Sites.kind_of(started), Raft.CORRUPT)
end

# What the commit file holds is older than the snapshot that the storage has: the snapshot decides, as the entry that
# said it was cut. `a` is a member of the options: a snapshot without it removed it, and one with it clears the flag.
def started_on_a_snapshot(flag: Bool, members: List[String]) -> Result[Bool]
  disk = Memstore.storage(Memstore.new())
  try disk.save_vote.call(1, none)
  try disk.write.call(none, [entry(1, 1), entry(2, 1)], -> { nil })
  disk.save_commit.call(2, flag)
  state = Group.machine().snapshot.call([1, 2], 0)
  cut = Raft.Snapshot(index: 4, term: 1, members: Types.voters(members), bytes: state)
  try disk.save_snapshot.call(cut, Raft.Tail.Drop, -> { nil })
  started = Raft.start(
    Raft.Config(members: ["a", "b"]),
    Group.machine(),
    Memnet.transport(Memnet.new(), "a"),
    disk,
    Raft.manual().ticks,
  )

  case started
    ok(member) ->
      try Raft.stop(member)
      ok(true)

    error(e) ->
      try Test.eq(e.kind, Raft.REMOVED)
      ok(false)
  end
end

def test_a_member_whose_commit_file_is_older_than_its_snapshot_is_removed_or_not_by_the_list_of_the_snapshot() -> Result[Void]
  try Test.eq(try started_on_a_snapshot(false, ["b"]), false)
  try Test.eq(try started_on_a_snapshot(true, ["b"]), false)
  try Test.eq(try started_on_a_snapshot(false, ["a", "b"]), true)
  Test.eq(try started_on_a_snapshot(true, ["a", "b"]), true)
end
