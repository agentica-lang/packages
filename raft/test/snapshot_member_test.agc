import Group from "group"
import Log from "../src/core/log"
import Memstore from "../src/adapters/memstore"
import Raft from "../src/raft"

# The snapshots on real actors: a group on a memory network and a manual clock, whose members ask the machine for a
# snapshot every few commands, so that a log stays short, a member that comes back starts from its snapshot, and a
# member that was cut off for long gets the snapshot of the leader, in chunks, instead of the entries.
private

EVERY = 5

def leaves_no_tasks(before: Int, group: Group.Group) -> Result[Void]
  try Group.finish(group)
  Test.eq(Task.pending_count(), before)
end

def numbers_of(count: Int) -> List[Int] = (1..count).map(->(n) { n * 1_000_003 })

# The commands of `numbers`, one after the other, to the leader.
def given(group: Group.Group, leader: String, numbers: List[Int]) -> Result[Void]
  for number in numbers
    try Group.add(group, leader, number)
  end

  ok()
end

# How many entries the storage of `name` holds, and whether it has a snapshot.
def held(group: Group.Group, name: String) -> Int
  log = Memstore.saved(group.stores[name]).log
  Log.last_index(log) - Log.base_index(log)
end

def snapshotted?(group: Group.Group, name: String) -> Bool = Memstore.saved(group.stores[name]).snapshot.some?

def test_a_group_that_commits_many_entries_keeps_a_short_log_and_the_same_state_on_every_member() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3, every: EVERY)
  leader = try Group.elect(group)
  try given(group, leader, numbers_of(40))
  try Group.converge(group, 40)
  for name in group.names
    try Test.assert(snapshotted?(group, name), "#{name} has no snapshot")
    try Test.assert(held(group, name) < 2 * EVERY, "#{name} holds #{held(group, name)} entries")
    try Test.eq(try Group.numbers(group, name), numbers_of(40))
  end

  leaves_no_tasks(before, group)
end

def test_members_that_start_again_restore_their_snapshot_and_apply_the_entries_after_it() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3, every: EVERY)
  leader = try Group.elect(group)
  try given(group, leader, numbers_of(23))
  try Group.converge(group, 23)
  try Group.finish(group)
  try Test.eq(Task.pending_count(), before)
  again = try Group.start_over(group)
  # Before any message, the state is that of the snapshot: the entries after it are applied once the leader says that
  # they are committed.
  for name in again.names
    state = try Group.numbers(again, name)
    try Test.assert(state.size >= 15 and state.size <= 23, "#{name} restored #{state.size} commands")
    try Test.eq(state, numbers_of(23).take(state.size))
    # The first entry of the log is the no-op of the leader, which the machine does not see.
    try Test.eq((try Raft.status(again.members[name])).applied, state.size + 1)
  end

  next = try Group.elect(again)
  try Group.add(again, next, 7)
  try Group.converge(again, 24)
  for name in again.names
    try Test.eq(try Group.numbers(again, name), numbers_of(23) + [7])
  end

  leaves_no_tasks(before, again)
end

def test_a_member_that_was_cut_off_for_long_gets_the_snapshot_in_chunks_and_ends_with_the_same_state() -> Result[Void]
  before = Task.pending_count()
  # A frame that holds a few hundred bytes, so that the snapshot of the state, which grows with each command, needs
  # more than one chunk.
  group = try Group.start(3, 350, every: EVERY)
  leader = try Group.elect(group)
  follower = group.names.find(->(name) { name != leader }).unwrap!
  try given(group, leader, numbers_of(3))
  try Group.converge(group, 3)
  Group.mute(group, follower)
  Group.deafen(group, follower)
  try given(group, leader, numbers_of(60).drop(3))
  try Test.assert(held(group, leader) < 2 * EVERY, "the leader still holds #{held(group, leader)} entries")
  Group.heal(group, follower)
  try Group.converge(group, 60)
  try Test.eq(try Group.numbers(group, follower), numbers_of(60))
  try Test.assert(Group.sent_count(group, "later_chunk:#{leader}") > 0, "the snapshot went in one chunk")
  try Test.assert(snapshotted?(group, follower), "the follower has no snapshot of its own")
  leaves_no_tasks(before, group)
end
