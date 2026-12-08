import Group from "group"
import Memnet from "../src/memnet"
import Memstore from "../src/memstore"
import Raft from "../src/raft"

# The member on real actors: a group on a memory network with a manual clock, so that a test gives the ticks and no
# test waits for time. Each test ends with the members stopped and checks that no task is left.
private

def kind_of[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> e.kind
  end
end

def leaves_no_tasks(before: Int, group: Group.Group) -> Result[Void]
  try Group.finish(group)
  Test.eq(Task.pending_count(), before)
end

# A command is applied on every member and answered by the leader, in a group of `size`.
def applies_everywhere(size: Int) -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(size)
  leader = try Group.elect(group)
  try Test.eq(try Group.add(group, leader, 5), 5)
  try Test.eq(try Group.add(group, leader, 7), 12)
  try Group.converge(group, 2)
  for name in group.names
    try Test.eq(try Group.numbers(group, name), [5, 7])
  end

  leaves_no_tasks(before, group)
end

def test_a_single_member_elects_itself_and_applies_a_command() -> Result[Void] = applies_everywhere(1)

def test_three_members_elect_a_leader_and_apply_a_command_on_every_member() -> Result[Void] = applies_everywhere(3)

def test_five_members_elect_a_leader_and_apply_a_command_on_every_member() -> Result[Void] = applies_everywhere(5)

def test_a_follower_refuses_a_command_and_names_the_leader() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  follower = group.names.find(->(name) { name != leader }).unwrap!
  refused = Raft.command(group.members[follower], Group.command(1))
  try Test.eq(kind_of(refused), Raft.NOT_LEADER)
  try Test.assert(refused.message.include?(leader), "the error does not name the leader: #{refused.message}")
  try Test.eq(try Raft.leader(group.members[follower]), some(leader))
  try Test.eq(try Group.numbers(group, leader), [])
  leaves_no_tasks(before, group)
end

def test_the_leader_is_stopped_a_new_one_is_elected_and_committed_state_survives() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  first = try Group.elect(group)
  try Group.add(group, first, 4)
  try Group.add(group, first, 6)
  # No heartbeat has told the followers about the commit: they hold the entries, and the next leader must too.
  stopped = try Group.kill(group, first)
  second = try Group.elect(stopped)
  try Test.assert(second != first, "the stopped member leads")
  try Test.eq(try Group.add(stopped, second, 1), 11)
  try Group.converge(stopped, 3)
  for name in Group.running(stopped)
    try Test.eq(try Group.numbers(stopped, name), [4, 6, 1])
  end

  leaves_no_tasks(before, stopped)
end

def test_a_member_that_restarts_finds_its_log_and_catches_up() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  follower = group.names.find(->(name) { name != leader }).unwrap!
  try Group.add(group, leader, 1)
  try Group.converge(group, 1)
  down = try Group.kill(group, follower)
  try Group.add(down, leader, 2)
  try Group.add(down, leader, 3)
  # It comes back with the entry and the term that it had, applies from the first and learns the rest from the leader.
  up = try Group.boot(down, follower)
  try Test.eq(try Group.numbers(up, follower), [])
  try Group.converge(up, 3)
  try Test.eq(try Group.numbers(up, follower), [1, 2, 3])
  try Test.eq(try Raft.leader(up.members[follower]), some(leader))
  leaves_no_tasks(before, up)
end

def test_the_whole_group_restarts_from_its_storage_and_keeps_what_it_acknowledged() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  try Group.add(group, leader, 8)
  try Group.add(group, leader, 9)
  try Group.finish(group)
  try Test.eq(Task.pending_count(), before)
  again = try Group.start_over(group)
  next = try Group.elect(again)
  try Test.eq(try Group.add(again, next, 1), 18)
  try Group.converge(again, 3)
  leaves_no_tasks(before, again)
end

def test_a_command_over_what_a_frame_holds_is_refused() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3, 4_096)
  leader = try Group.elect(group)
  big = Bytes.from_list(List.repeat(7, 5_000)).unwrap!
  try Test.eq(kind_of(Raft.command(group.members[leader], big)), Raft.TOO_LARGE)
  # The group goes on.
  try Test.eq(try Group.add(group, leader, 2), 2)
  leaves_no_tasks(before, group)
end

def test_a_command_times_out_without_a_quorum() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  others = group.names.select(->(name) { name != leader })
  alone = try Group.kill(try Group.kill(group, others[0]), others[1])
  try Test.eq(kind_of(Raft.command(alone.members[leader], Group.command(1), 50)), Raft.TIMEOUT)
  leaves_no_tasks(before, alone)
end

def test_a_member_whose_address_is_taken_does_not_start_and_does_not_take_it_from_the_other() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  # The member that has the address goes on.
  try Test.eq(kind_of(Group.boot(group, "n0")), Raft.ARGUMENT)
  leader = try Group.elect(group)
  try Test.eq(try Group.add(group, leader, 1), 1)
  leaves_no_tasks(before, group)
end

def test_options_that_do_not_hold_are_refused_before_any_task_starts() -> Result[Void]
  before = Task.pending_count()
  net = Memnet.new()
  store = Memstore.new()
  clock = Raft.manual()
  names = ["a", "b", "c"]
  # This member is not one of the members, and the heartbeat is not under the election timeout.
  stranger = Raft.start(
    Raft.Config(members: names),
    Group.machine(),
    Memnet.transport(net, "z"),
    Memstore.storage(store),
    clock.ticks,
  )

  try Test.eq(kind_of(stranger), Raft.ARGUMENT)
  slow = Raft.Config(members: names, heartbeat: 10)
  beating = Raft.start(slow, Group.machine(), Memnet.transport(net, "a"), Memstore.storage(store), clock.ticks)
  try Test.eq(kind_of(beating), Raft.ARGUMENT)
  Test.eq(Task.pending_count(), before)
end

def wait_for(member: Raft.Ref[List[Int]]) -> String = kind_of(Raft.command(member, Group.command(1)))

def test_a_caller_that_waits_for_a_command_is_released_when_the_member_stops() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  others = group.names.select(->(name) { name != leader })
  alone = try Group.kill(try Group.kill(group, others[0]), others[1])
  waiting = Task.spawn(&wait_for, alone.members[leader])
  try Raft.stop(alone.members[leader])
  try Test.eq(Task.await(waiting), Raft.CLOSED)
  Test.eq(Task.pending_count(), before)
end

def crash(state: Int, command: Bytes) -> Raft.Applied[Int]
  nothing: Optional[Int] = none
  Raft.Applied(state: state + nothing.unwrap!, reply: command)
end

def test_a_state_machine_that_crashes_ends_its_member_and_stop_reports_it() -> Result[Void]
  before = Task.pending_count()
  clock = Raft.manual()
  machine = Raft.Machine(
    init: -> { 0 },
    apply: ->(state: Int, command: Bytes) { crash(state, command) },
    encode: ->(_state: Int) { ok(Bytes.from_list([]).unwrap!) },
    decode: ->(_bytes: Bytes) { ok(0) },
  )

  transport = Memnet.transport(Memnet.new(), "a")
  member = try Raft.start(
    Raft.Config(members: ["a"]),
    machine,
    transport,
    Memstore.storage(Memstore.new()),
    clock.ticks,
  )

  try clock.advance.call(25)
  try Test.eq(kind_of(Raft.command(member, Group.command(1), 100)), Raft.TIMEOUT)
  try Test.eq(kind_of(Raft.leader(member)), Raft.CLOSED)
  try Test.eq(kind_of(Raft.stop(member)), "task.crashed")
  Test.eq(Task.pending_count(), before)
end

def test_nothing_is_acknowledged_or_applied_before_the_disk_of_a_majority_has_it() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  try Group.settle(group)
  # The followers' disks are slow: the leader has the entry and is not enough.
  for name in group.names.select(->(name) { name != leader })
    Group.pause(group, name)
  end

  try Test.eq(kind_of(Raft.command(group.members[leader], Group.command(3), 50)), Raft.TIMEOUT)
  try Test.eq(try Group.numbers(group, leader), [])
  try Group.flush(group)
  try Group.converge(group, 1)
  try Test.eq(try Group.numbers(group, leader), [3])
  leaves_no_tasks(before, group)
end
