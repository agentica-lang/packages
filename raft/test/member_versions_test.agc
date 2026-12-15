import Group from "group"
import Sites from "sites"
import Slow from "slow"
import Memnet from "../src/adapters/memnet"
import Memstore from "../src/adapters/memstore"
import Rpc from "../src/core/rpc"
import Versions from "../src/core/versions"
import Raft from "../src/raft"

# The machine versions on real actors: a group that is upgraded one member at a time, and a member whose program is
# older than its group.
private

def wait_for(member: Raft.Ref[List[Int]]) -> String = Sites.kind_of(Raft.command(member, Group.command(1)))

# The ticks that tell a leader what each member supports, and let it write the version that all of them do.
def settle_version(group: Group.Group) -> Result[Void]
  try group.clock.advance.call(10)
  Group.settle(group)
end

def test_a_group_is_upgraded_one_member_at_a_time_while_commands_go_on() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3, version: 1)
  try Group.add(group, try Group.elect(group), 1)
  upgrading = group
  for k in 0...3
    upgrading = try Group.restart(upgrading, group.names[k], 2)
    try Group.add(upgrading, try Group.elect(upgrading), 11 + k)
  end

  # Every member supports 2 now, and the leader writes it: the commands after it follow the new rules.
  try settle_version(upgrading)
  leader = try Group.elect(upgrading)
  try Group.add(upgrading, leader, 5)
  try Group.converge(upgrading, 5)
  numbers = try Group.numbers(upgrading, leader)
  # The leader may write version 2 before or after the command that follows the last restart, and not before it
  # heard of the last member.
  try Test.eq(numbers.take(3) + numbers.drop(4), [1, 11, 12, 5 + Group.UPGRADED])
  try Test.eq(numbers[3] % Group.UPGRADED, 13)
  for name in upgrading.names
    try Test.eq(try Group.numbers(upgrading, name), numbers)
  end

  try Group.finish(upgrading)
  Test.eq(Task.pending_count(), before)
end

# A storage that kept no commit index (a kill in the last second), so the version entry is applied when the leader
# commits it: it comes back on version 1 with its disk held, leads, and takes a command that waits for the disk, and
# the log that the disk lets through holds the version 2 that the program cannot apply. The caller gets the error
# too.
def test_a_member_on_an_older_program_than_its_group_ends_with_unsupported_version_and_its_callers_get_it() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(1, version: 2)
  try Group.add(group, try Group.elect(group), 4)
  try Test.eq(try Group.numbers(group, "n0"), [4 + Group.UPGRADED])
  stopped = try Group.kill(group, "n0")
  Memstore.storage(stopped.stores["n0"]).save_commit.call(0, false)
  Group.pause(stopped, "n0")
  older = try Group.boot(stopped.with(versions: stopped.versions.put("n0", 1)), "n0")
  try older.clock.advance.call(25)
  waiting = Task.spawn(&wait_for, older.members["n0"])
  for _ in 1..20_000
    break if Slow.held(older.slow["n0"]) >= 2

    try Raft.leader(older.members["n0"])
  end

  Slow.flush(older.slow["n0"])
  try Test.eq(Task.await(waiting), Raft.UNSUPPORTED_VERSION)
  try Test.eq(Sites.kind_of(Raft.leader(older.members["n0"])), Raft.CLOSED)
  try Test.eq(Sites.kind_of(Raft.stop(older.members["n0"])), Raft.UNSUPPORTED_VERSION)
  Test.eq(Task.pending_count(), before)
end

# The commit index that the storage kept makes the first step of the member apply the version entry, which its program
# does not support: it ends then, and `stop` says why.
def test_a_member_on_an_older_program_than_its_log_ends_with_unsupported_version_at_its_first_step() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(1, version: 2)
  try Group.add(group, try Group.elect(group), 4)
  try Test.eq(try Group.numbers(group, "n0"), [4 + Group.UPGRADED])
  older = try Group.restart(group, "n0", 1)
  try Test.eq(Sites.kind_of(Raft.leader(older.members["n0"])), "ok")
  try older.clock.advance.call(1)
  try Test.eq(Sites.kind_of(Raft.leader(older.members["n0"])), Raft.CLOSED)
  try Test.eq(Sites.kind_of(Raft.stop(older.members["n0"])), Raft.UNSUPPORTED_VERSION)
  Test.eq(Task.pending_count(), before)
end

def test_a_member_does_not_start_on_a_snapshot_of_a_version_that_its_program_does_not_support() -> Result[Void]
  group = try Group.start(1, version: 2, every: 3)
  leader = try Group.elect(group)
  for number in 1..6
    try Group.add(group, leader, number)
  end

  try Group.finish(group)
  older = group.with(versions: group.versions.put("n0", 1))
  Test.eq(Sites.kind_of(Group.start_over(older)), Raft.UNSUPPORTED_VERSION)
end

def test_members_that_start_again_from_a_snapshot_apply_the_entries_after_it_under_the_version_of_the_group() -> Result[Void]
  group = try Group.start(3, every: 3, version: 2)
  leader = try Group.elect(group)
  try settle_version(group)
  for n in 1..10
    try Group.add(group, leader, n)
  end

  try Group.converge(group, 10)
  want = try Group.numbers(group, leader)
  try Test.eq(want.all?(->(n) { n > Group.UPGRADED }), true)
  try Group.finish(group)
  again = try Group.start_over(group)
  next = try Group.elect(again)
  try Group.add(again, next, 7)
  try Group.converge(again, 11)
  for name in again.names
    try Test.eq(try Group.numbers(again, name), want + [7 + Group.UPGRADED])
    try Test.eq((try Raft.status(again.members[name])).version, 2)
  end

  Group.finish(again)
end

# The leader of n0 and n1, once they agree on one.
def led_by_two(group: Group.Group) -> Result[String]
  for _ in 1..200
    first = try Raft.leader(group.members["n0"])
    return ok(first.unwrap!) if first.some? and first == try Raft.leader(group.members["n1"])

    try group.clock.advance.call(1)
  end

  error("n0 and n1 have no leader")
end

# A group of three on version 2 whose member n2 hears nothing and says nothing from the start, so it misses the
# `Version` entry and a long run of commands: its reply to the leader, with the version that it supports, is the
# one that the test hands in. The leader has written version 2 and cut its log after a snapshot of that version.
def cut_off() -> Result[Group.Group]
  group = try Group.start(3, every: 3, version: 2)
  Group.mute(group, "n2")
  Group.deafen(group, "n2")
  leader = try led_by_two(group)
  try group.clock.advance.call(5)
  term = (try Raft.status(group.members[leader])).term
  reply = Rpc.Message.Appended(Rpc.AppendReply(term: term, success: true, match_index: 0, version: 2))
  try Group.inject(group, "n2", leader, reply)
  try group.clock.advance.call(5)
  try Test.eq((try Raft.status(group.members[leader])).version, 2)
  for n in 1..12
    try Group.add(group, leader, n)
  end

  try Test.eq((try Raft.status(group.members["n2"])).version, 0)
  ok(group)
end

def test_a_member_that_catches_up_with_a_snapshot_goes_on_under_the_version_of_the_group() -> Result[Void]
  group = try cut_off()
  Group.heal(group, "n2")
  leader = try Group.elect(group)
  try Group.converge(group, 12)
  try Group.add(group, leader, 5)
  try Group.converge(group, 13)
  numbers = try Group.numbers(group, leader)
  try Test.eq(numbers[12], 5 + Group.UPGRADED)
  try Test.eq(try Group.numbers(group, "n2"), numbers)
  try Test.eq((try Raft.status(group.members["n2"])).version, 2)
  Group.finish(group)
end

# Gives ticks until the member has ended (its calls are `raft.closed`), at most `ticks`. How many it takes is for the
# seeds of the members to say: n2 comes back with a term that is ahead of the leader's, which has to give way and be
# elected again (64 ticks at most in 600 seeds), so a number of ticks that fits one run is too few for another.
def ends_within(group: Group.Group, name: String, ticks: Int) -> Result[Void]
  for _ in 1..ticks
    try group.clock.advance.call(1)
    return ok() if Sites.kind_of(Raft.leader(group.members[name])) == Raft.CLOSED
  end

  error("#{name} was still running after #{ticks} ticks")
end

def test_a_member_on_an_older_program_that_is_sent_a_snapshot_of_a_newer_version_ends_with_unsupported_version() -> Result[Void]
  cut = try cut_off()
  group = try Group.restart(cut, "n2", 1)
  Group.heal(group, "n2")
  try ends_within(group, "n2", 300)
  try Test.eq(Sites.kind_of(Raft.stop(group.members["n2"])), Raft.UNSUPPORTED_VERSION)
  Group.finish(group.with(members: group.members.delete("n2")))
end

def lowering(store: Memstore.Store) -> Result[Void]
  disk = Memstore.storage(store)
  entries = [
    Raft.Entry(index: 1, term: 1, kind: Raft.EntryKind.Version, data: Versions.data(2)),
    Raft.Entry(index: 2, term: 1, kind: Raft.EntryKind.Version, data: Versions.data(1)),
  ]

  try disk.save_vote.call(1, none)
  disk.write.call(none, entries, -> { nil })
end

def test_a_version_entry_that_lowers_the_version_ends_the_member_as_corrupt() -> Result[Void]
  store = Memstore.new()
  try lowering(store)
  clock = Raft.manual(50)
  net = Memnet.new()
  member = try Raft.start(
    Raft.Config(members: ["a"]),
    Group.machine(2),
    Memnet.transport(net, "a"),
    Memstore.storage(store),
    clock.ticks,
  )

  try clock.advance.call(25)
  try Test.eq(Sites.kind_of(Raft.leader(member)), Raft.CLOSED)
  _ = Raft.stop(member)
  ok()
end

def test_a_version_below_zero_is_refused_at_the_start() -> Result[Void]
  machine = Group.machine(-1)
  started = Raft.start(
    Raft.Config(members: ["a"]),
    machine,
    Memnet.transport(Memnet.new(), "a"),
    Memstore.storage(Memstore.new()),
    Raft.manual().ticks,
  )

  Test.eq(Sites.kind_of(started), Raft.ARGUMENT)
end
