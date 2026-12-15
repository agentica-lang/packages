import Group from "group"
import Slow from "slow"
import Memnet from "../src/adapters/memnet"
import Memstore from "../src/adapters/memstore"
import Raft from "../src/raft"
import Rpc from "../src/core/rpc"
import Types from "../src/types"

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

def role_of(name: String, leader: String) -> Raft.Role
  return Raft.Role.Leader if name == leader

  Raft.Role.Follower
end

def test_status_gives_the_role_the_term_the_leader_and_the_indexes_of_every_member() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  try Group.add(group, leader, 5)
  try Group.converge(group, 1)
  leader_term = (try Raft.status(group.members[leader])).term
  for name in group.names
    status = try Raft.status(group.members[name])
    try Test.eq(status.role, role_of(name, leader))
    try Test.eq(status.leader, some(leader))
    try Test.eq(status.term, leader_term)
    try Test.eq(status.applied, status.commit)
    try Test.assert(status.applied >= 2, "the no-op and the command are applied")
  end

  leaves_no_tasks(before, group)
end

def test_status_of_a_member_that_knows_no_leader_and_of_a_candidate() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  fresh = try Raft.status(group.members["n0"])
  try Test.eq(fresh.role, Raft.Role.Follower)
  try Test.eq(fresh.leader, none)
  try Test.eq(fresh.term, 0)
  # Nothing reaches anyone, so the members ask for votes and nobody answers.
  for name in group.names
    Group.deafen(group, name)
  end

  try group.clock.advance.call(30)
  asking = try Raft.status(group.members["n0"])
  try Test.eq(asking.role, Raft.Role.Candidate)
  try Test.eq(asking.leader, none)
  try Test.assert(asking.term >= 1, "a candidate has a new term")
  leaves_no_tasks(before, group)
end

def test_the_leader_is_stopped_a_new_one_is_elected_and_committed_state_survives() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  first = try Group.elect(group)
  try Group.add(group, first, 4)
  try Group.add(group, first, 6)
  # No heartbeat has told the followers about the commit: they hold the entries, and the next leader must too.
  # With a follower behind the election takes up to 226 ticks in 20,000 seeds: it keeps pushing the other's timer back.
  stopped = try Group.kill(group, first)
  second = try Group.elect(stopped, 400)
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
  # It comes back with the entry and the term that it had, applies from the first and learns the rest from the
  # leader.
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

def test_a_member_that_does_not_start_leaves_its_storage_to_the_caller() -> Result[Void]
  closes: ATS[String, Int] = ATS.new()
  clock = Raft.manual(50)
  net = Memnet.new()
  config = Raft.Config(members: ["a"])
  first = try Raft.start(
    config,
    Group.machine(),
    Memnet.transport(net, "a"),
    Memstore.storage(Memstore.new()),
    clock.ticks,
  )

  taken = Raft.start(config, Group.machine(), Memnet.transport(net, "a"), closing(Memstore.new(), closes), clock.ticks)
  try Test.eq(kind_of(taken), Raft.ARGUMENT)
  try Test.eq(closes.get("closed").unwrap_or(0), 0)
  Raft.stop(first)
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

# A storage that counts its closes, by the member that holds it.
def closing(store: Memstore.Store, closes: ATS[String, Int]) -> Raft.Storage
  inner = Memstore.storage(store)
  Raft.Storage(
    load: inner.load,
    save_vote: inner.save_vote,
    write: inner.write,
    save_snapshot: inner.save_snapshot,
    save_commit: inner.save_commit,
    failed: inner.failed,
    close: -> { _ = closes.add("closed", 1) },
  )
end

def test_a_member_closes_its_storage_once_when_it_stops_and_when_it_crashes() -> Result[Void]
  closes: ATS[String, Int] = ATS.new()
  clock = Raft.manual(50)
  net = Memnet.new()
  config = Raft.Config(members: ["a"])
  stopped = try Raft.start(
    config,
    Group.machine(),
    Memnet.transport(net, "a"),
    closing(Memstore.new(), closes),
    clock.ticks,
  )

  try Test.eq(closes.get("closed").unwrap_or(0), 0)
  try Raft.stop(stopped)
  try Raft.stop(stopped)
  try Test.eq(closes.get("closed").unwrap_or(0), 1)
  machine = Group.numbered(->(state: Int, command: Bytes) { crash(state, command) })
  crashing = try Raft.start(config, machine, Memnet.transport(net, "a"), closing(Memstore.new(), closes), clock.ticks)

  try clock.advance.call(25)
  try Test.eq(kind_of(Raft.command(crashing, Group.command(1), 100)), Raft.TIMEOUT)
  try Test.eq(kind_of(Raft.stop(crashing)), "task.crashed")
  Test.eq(closes.get("closed").unwrap_or(0), 2)
end

def test_a_state_machine_that_crashes_ends_its_member_and_stop_reports_it_and_frees_what_it_held() -> Result[Void]
  before = Task.pending_count()
  clock = Raft.manual(50)
  net = Memnet.new()
  machine = Group.numbered(->(state: Int, command: Bytes) { crash(state, command) })
  config = Raft.Config(members: ["a"])
  member = try Raft.start(config, machine, Memnet.transport(net, "a"), Memstore.storage(Memstore.new()), clock.ticks)
  try clock.advance.call(25)
  try Test.eq(kind_of(Raft.command(member, Group.command(1), 100)), Raft.TIMEOUT)
  try Test.eq(kind_of(Raft.leader(member)), Raft.CLOSED)
  try Test.eq(kind_of(Raft.stop(member)), "task.crashed")
  # The address, the ticks and the count of the report that was being handled when it crashed are free again.
  try clock.settle.call()
  store = Memstore.new()
  again = try Raft.start(config, Group.machine(), Memnet.transport(net, "a"), Memstore.storage(store), clock.ticks)
  try clock.advance.call(25)
  try Test.eq(try Raft.leader(again), some("a"))
  try Raft.stop(again)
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

def test_a_leader_that_is_deposed_before_its_command_is_applied_answers_raft_unknown() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  old = try Group.elect(group)
  # Nothing that the leader sends gets out: it logs the command and cannot replicate it.
  Group.mute(group, old)
  waiting = Task.spawn(&wait_for, group.members[old])
  try Group.wait_logged(group, old, 2)
  # The others elect a leader, and its request for votes tells the old one that its term is over.
  new = try Group.elect_other(group, old)
  try Test.eq(Task.await(waiting), Raft.UNKNOWN)
  Group.heal(group, old)
  try Test.eq(try Group.add(group, new, 4), 4)
  try Group.converge(group, 1)
  try Test.eq(try Group.numbers(group, old), [4])
  leaves_no_tasks(before, group)
end

def test_a_member_that_starts_again_gets_the_ticks_again() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(1)
  try Test.eq(try Group.add(group, try Group.elect(group), 1), 1)
  stopped = try Group.kill(group, "n0")
  again = try Group.boot(stopped, "n0")
  # Only a tick makes it a leader, and a tick goes to the members that the source knows.
  try Test.eq(try Group.add(again, try Group.elect(again), 2), 3)
  leaves_no_tasks(before, again)
end

def test_a_command_at_the_limit_of_a_frame_is_sent_and_one_over_is_refused_for_a_long_group_name() -> Result[Void]
  before = Task.pending_count()
  name = "g" * 1_500
  max = 4_096
  group = try Group.start(3, max, name)
  leader = try Group.elect(group)
  # One limit serves the entries and the chunks of a snapshot, so the wider of the two messages sets it.
  overhead = try Rpc.install_overhead(name, leader, Types.voters(group.names))
  try Test.assert(overhead > try Rpc.append_overhead(name, leader), "a chunk carries more than an append")
  room = max - overhead
  # The largest command that the group takes: it is near what a frame holds, and the followers get it.
  size = room
  taken = false
  while not taken
    taken = Raft.command(group.members[leader], Bytes.from_list(List.repeat(7, size)).unwrap!).ok?
    size = size - 1
  end

  try Test.assert(size > room - 64, "the largest command is #{size + 1} bytes, of #{room}")
  try Group.converge(group, 1)
  try Test.eq(
    kind_of(Raft.command(group.members[leader], Bytes.from_list(List.repeat(7, size + 2)).unwrap!)),
    Raft.TOO_LARGE,
  )

  leaves_no_tasks(before, group)
end

def test_a_transport_that_cannot_hold_a_frame_of_the_group_is_refused() -> Result[Void]
  before = Task.pending_count()
  refused = Group.start(3, 500, "g" * 1_500)
  try Test.eq(kind_of(refused), Raft.ARGUMENT)
  Test.eq(Task.pending_count(), before)
end

# A frame can hold an append of the group and still not a chunk of a snapshot, which carries the members: the smallest
# frame that holds one byte of a chunk starts the group.
def test_a_transport_that_holds_an_append_frame_but_not_an_install_frame_is_refused() -> Result[Void]
  before = Task.pending_count()
  append = try Rpc.append_overhead("raft", "n0")
  install = try Rpc.install_overhead("raft", "n0", Types.voters(["n0", "n1", "n2"]))
  try Test.assert(append < install, "an install frame is not wider than an append frame")
  try Test.eq(kind_of(Group.start(3, install)), Raft.ARGUMENT)
  group = try Group.start(3, install + 1)
  leaves_no_tasks(before, group)
end

def test_ticks_that_come_from_a_timer_elect_a_leader_and_a_command_goes_through() -> Result[Void]
  before = Task.pending_count()
  net = Memnet.new()
  names = ["a", "b", "c"]
  config = Raft.Config(members: names, election_min: 5, election_max: 10, heartbeat: 1)
  members: List[Raft.Ref[List[Int]]] = []
  for name in names
    stored = Memstore.storage(Memstore.new())
    members = members.push(
      try Raft.start(config, Group.machine(), Memnet.transport(net, name), stored, Raft.Ticks.Every(5)),
    )
  end

  # A real timer is the thing under test, so the test can only look again until the leader is there. The bound is a
  # limit for a failure, not a wait: a run that works leaves the loop at the first look that finds a leader.
  led = ""
  for _ in 1..400
    known = try Raft.leader(members[0])
    if known.some? and try Raft.leader(members[1]) == known and try Raft.leader(members[2]) == known
      led = known.unwrap!
      break
    end

    Task.sleep(5)
  end

  try Test.assert(led != "", "no leader after two seconds of ticks of 5 ms")
  try Test.eq(
    Group.sum_of(try Raft.command(members[names.find_index(->(n: String) { n == led }).unwrap!], Group.command(6))),
    6,
  )

  for member in members
    try Raft.stop(member)
  end

  Test.eq(Task.pending_count(), before)
end

def test_a_tick_still_returns_when_a_message_cannot_reach_a_member_that_ended() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  follower = group.names.find(->(name) { name != leader }).unwrap!
  # The follower stops and its address stays on the network: the heartbeats to it are sent to an inbox that is
  # closed.
  Group.keep_address(group, follower)
  stopped = try Group.kill(group, follower)
  try stopped.clock.advance.call(10)
  try Test.eq(try Group.add(stopped, leader, 2), 2)
  leaves_no_tasks(before, stopped)
end

def test_the_callers_that_wait_are_answered_when_the_member_stops_and_a_late_write_is_ignored() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(1)
  leader = try Group.elect(group)
  Group.pause(group, leader)
  waiting = Task.spawn(&wait_for, group.members[leader])
  # The entry is in the log of the member, and the disk has not finished with it.
  try Group.wait_held(group, leader)
  try Test.eq(Raft.stop(group.members[leader]).ok?, true)
  try Test.eq(Task.await(waiting), Raft.CLOSED)
  # The disk finishes: its report goes to an inbox that is closed, and nobody is hurt.
  Slow.flush(group.slow[leader])
  Test.eq(Task.pending_count(), before)
end
