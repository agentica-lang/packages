import Group from "group"
import Slow from "slow"
import Raft from "../src/raft"

# The machine versions on real actors: a group that is upgraded one member at a time, and a member whose program is
# older than its group.
private

def kind_of[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> e.kind
  end
end

def wait_for(member: Raft.Ref[List[Int]]) -> String = kind_of(Raft.command(member, Group.command(1)))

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

def test_a_member_on_an_older_program_than_its_group_ends_with_unsupported_version_and_its_callers_get_it() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(1, version: 2)
  try Group.add(group, try Group.elect(group), 4)
  try Test.eq(try Group.numbers(group, "n0"), [4 + Group.UPGRADED])
  # It comes back on version 1 with its disk held, leads, and takes a command that waits for the disk. The log that
  # the disk lets through holds the version 2 that the program cannot apply.
  Group.pause(group, "n0")
  older = try Group.restart(group, "n0", 1)
  try older.clock.advance.call(25)
  waiting = Task.spawn(&wait_for, older.members["n0"])
  for _ in 1..20_000
    break if Slow.held(older.slow["n0"]) >= 2

    try Raft.leader(older.members["n0"])
  end

  Slow.flush(older.slow["n0"])
  try Test.eq(Task.await(waiting), Raft.UNSUPPORTED_VERSION)
  try Test.eq(kind_of(Raft.leader(older.members["n0"])), Raft.CLOSED)
  try Test.eq(kind_of(Raft.stop(older.members["n0"])), Raft.UNSUPPORTED_VERSION)
  try Test.eq(Task.pending_count(), before)
  ok()
end

def test_a_member_does_not_start_on_a_snapshot_of_a_version_that_its_program_does_not_support() -> Result[Void]
  group = try Group.start(1, version: 2, every: 3)
  leader = try Group.elect(group)
  for number in 1..6
    try Group.add(group, leader, number)
  end

  try Group.finish(group)
  older = group.with(versions: group.versions.put("n0", 1))
  Test.eq(kind_of(Group.start_over(older)), Raft.UNSUPPORTED_VERSION)
end
