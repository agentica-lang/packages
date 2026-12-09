import Group from "group"
import Memnet from "../src/adapters/memnet"
import Raft from "../src/raft"
import Rpc from "../src/core/rpc"

# The reads and the forwarding of the member, on real actors: a group on a memory network with a manual clock. A call
# that waits for a tick runs in a task of its own while the test gives the ticks, and no test waits for time: the
# timeouts are the ticks of the group, except the one of a caller that gives up, which is a few milliseconds.
private

# The kind that a leader sends in a failed answer, and the kind that the caller gets.
struct Failure
  sent: String
  got: String
end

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

def follower_of(group: Group.Group, leader: String) -> String = group.names.find(->(name) { name != leader }).unwrap!

# What a call gave, as text: the numbers that a read saw, the sum that a command answered, or the kind of the error.
def numbers_text(member: Raft.Ref[List[Int]]) -> String
  case Raft.query(member, ->(s: List[Int]) { s })
    ok(numbers) -> "#{numbers}"
    error(e) -> e.kind
  end
end

def sum_text(call: Result[Bytes]) -> String
  case call
    ok(reply) -> "#{Group.sum_of(reply)}"
    error(e) -> e.kind
  end
end

def add_one(member: Raft.Ref[List[Int]]) -> String = sum_text(Raft.command(member, Group.command(1)))

def test_a_query_on_the_leader_sees_every_command_that_was_answered() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  try Group.add(group, leader, 5)
  try Group.add(group, leader, 7)
  try Test.eq(try Group.read(group, leader), [5, 7])
  alone = try Group.start(1)
  try Group.elect(alone)
  try Group.add(alone, "n0", 3)
  try Test.eq(try Group.read(alone, "n0"), [3])
  try Group.finish(alone)
  leaves_no_tasks(before, group)
end

def test_a_query_on_a_follower_asks_the_leader_and_waits_for_its_own_state_to_reach_the_read_index() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  follower = follower_of(group, leader)
  try Group.add(group, leader, 5)
  try Group.add(group, leader, 7)
  # The follower has not been told of the last commit: its own state does not have 7, and the read must.
  reading = Task.spawn(&numbers_text, group.members[follower])
  try Group.wait_sent(group, follower, "forward:#{follower}")
  try group.clock.advance.call(3)
  try Test.eq(Task.await(reading), "[5, 7]")
  leaves_no_tasks(before, group)
end

# The read index that the leader gives is ahead of what the follower has applied (as when the heartbeat that carried
# the commit index was lost): the follower holds the read until its state gets there. The answer of the leader is made
# by hand, for an index that the leader reaches later.
def test_a_follower_holds_a_read_until_its_state_has_applied_up_to_the_read_index() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  follower = follower_of(group, leader)
  Group.deafen(group, leader)
  reading = Task.spawn(&numbers_text, group.members[follower])
  try Group.wait_sent(group, follower, "forward:#{follower}")
  # The log will be the no-op, 5 and 7.
  id = Group.last_id(group, follower)
  try Group.inject(group, leader, follower, Rpc.Message.Forwarded(Rpc.Forwarded(id: id, answer: Rpc.Answer.Index(3))))
  try Group.settle(group)
  Group.heal(group, leader)
  try Group.add(group, leader, 5)
  try Group.add(group, leader, 7)
  try group.clock.advance.call(3)
  try Test.eq(Task.await(reading), "[5, 7]")
  leaves_no_tasks(before, group)
end

def test_a_command_on_a_follower_goes_to_the_leader_and_its_reply_comes_back() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  follower = follower_of(group, leader)
  try Test.eq(try Group.add(group, leader, 5), 5)
  try Test.eq(try Group.add(group, follower, 7), 12)
  try Test.eq(try Group.add(group, follower, 1), 13)
  try Group.converge(group, 3)
  for name in group.names
    try Test.eq(try Group.numbers(group, name), [5, 7, 1])
  end

  # The command that no frame can carry does not reach the leader, and the group goes on.
  big = Group.start(3, 4_096)
  try Test.eq(kind_of(big), "ok")
  small = try big
  head = try Group.elect(small)
  other = follower_of(small, head)
  try Test.eq(
    kind_of(Raft.command(small.members[other], Bytes.from_list(List.repeat(7, 5_000)).unwrap!)),
    Raft.TOO_LARGE,
  )

  try Test.eq(try Group.add(small, other, 2), 2)
  try Group.finish(small)
  leaves_no_tasks(before, group)
end

# The kind in the answer of a leader is a free string on the wire: a caller gets one of the kinds of the package.
def test_a_caller_never_gets_a_kind_that_the_leader_made_up_for_a_forwarded_call() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  follower = follower_of(group, leader)
  Group.deafen(group, leader)
  cases = [Failure(sent: Raft.BUSY, got: Raft.BUSY), Failure(sent: "db.constraint", got: Raft.UNKNOWN)]
  for k in 1..cases.size
    asking = Task.spawn(&add_one, group.members[follower])
    try Group.wait_sent(group, follower, "forward:#{follower}", k)
    failure = Rpc.Answer.Failed(cases[k - 1].sent)
    id = Group.last_id(group, follower)
    try Group.inject(group, leader, follower, Rpc.Message.Forwarded(Rpc.Forwarded(id: id, answer: failure)))
    try Test.eq(Task.await(asking), cases[k - 1].got)
  end

  leaves_no_tasks(before, group)
end

def test_a_member_that_knows_no_leader_refuses_commands_and_queries() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  try Test.eq(kind_of(Raft.command(group.members["n0"], Group.command(1))), Raft.NOT_LEADER)
  try Test.eq(kind_of(Group.read(group, "n0")), Raft.NOT_LEADER)
  leaves_no_tasks(before, group)
end

# The follower that is asked to take a call that another member forwarded does not pass it on, to the leader it follows
# or to anyone: it refuses it, and nothing is applied.
def test_a_forwarded_call_is_never_forwarded_again() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  follower = follower_of(group, leader)
  try Group.inject(
    group,
    leader,
    follower,
    Rpc.Message.Forward(Rpc.Forward(id: 90, ask: Rpc.Ask.Command(Group.command(9)))),
  )

  try Group.inject(group, leader, follower, Rpc.Message.Forward(Rpc.Forward(id: 91, ask: Rpc.Ask.Read)))
  try Group.wait_sent(group, follower, "failed:#{follower}:#{Raft.NOT_LEADER}", 2)
  try Group.settle(group)
  try Test.eq(Group.sent_count(group, "forward:#{follower}"), 0)
  try group.clock.advance.call(3)
  for name in group.names
    try Test.eq(try Group.numbers(group, name), [])
  end

  leaves_no_tasks(before, group)
end

def test_a_leader_that_is_deposed_in_a_partition_answers_no_query_and_fails_the_one_it_holds() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  old = try Group.elect(group)
  try Group.add(group, old, 1)
  try Group.converge(group, 1)
  others = group.names.select(->(name) { name != old })
  # The old leader is cut off both ways, and a read that it is asked for waits for a majority that never comes.
  Group.mute(group, old)
  Group.deafen(group, old)
  holding = Task.spawn(&numbers_text, group.members[old])
  try Group.wait_sent(group, old, "round:#{old}")
  new = ""
  for _ in 1..300
    known = try Raft.leader(group.members[others[0]])
    if known.some? and known != some(old) and try Raft.leader(group.members[others[1]]) == known
      new = known.unwrap!
      break
    end

    try group.clock.advance.call(1)
  end

  try Test.assert(new != "", "the others elected no leader")
  try Test.eq(try Group.add(group, new, 4), 5)
  # It still takes itself for the leader, and what it knows is older than an answered command.
  try Test.eq(try Raft.leader(group.members[old]), some(old))
  try Test.eq(kind_of(Group.read(group, old, 50)), Raft.TIMEOUT)
  try Test.eq(try Group.read(group, new), [1, 4])
  # The cut heals: it hears of the later term, steps down, and fails the read that it held.
  Group.heal(group, old)
  try group.clock.advance.call(3)
  try Test.eq(Task.await(holding), Raft.NOT_LEADER)
  leaves_no_tasks(before, group)
end

def test_a_query_without_a_majority_times_out() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  others = group.names.select(->(name) { name != leader })
  alone = try Group.kill(try Group.kill(group, others[0]), others[1])
  try Test.eq(kind_of(Group.read(alone, leader, 50)), Raft.TIMEOUT)
  leaves_no_tasks(before, alone)
end

def test_a_forwarded_call_that_the_leader_never_answers_times_out_by_the_ticks_of_the_group() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  follower = follower_of(group, leader)
  # What is sent to the leader is lost, and it goes on with its heartbeats: the follower keeps it as its leader.
  Group.deafen(group, leader)
  command = Task.spawn(&add_one, group.members[follower])
  query = Task.spawn(&numbers_text, group.members[follower])
  try Group.wait_sent(group, follower, "forward:#{follower}", 2)
  try group.clock.advance.call(110)
  try Test.eq(Task.await(command), Raft.TIMEOUT)
  try Test.eq(Task.await(query), Raft.TIMEOUT)
  leaves_no_tasks(before, group)
end

def test_calls_that_a_follower_forwarded_to_a_leader_that_is_replaced_fail_by_what_they_may_have_done() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  old = try Group.elect(group)
  follower = follower_of(group, old)
  # The old leader gets what the follower forwards and answers nothing.
  Group.mute(group, old)
  command = Task.spawn(&add_one, group.members[follower])
  query = Task.spawn(&numbers_text, group.members[follower])
  try Group.wait_sent(group, follower, "forward:#{follower}", 2)
  try Group.elect_other(group, old)
  # The command may have been taken by the old leader: unknown. A read has no effect: ask again.
  try Test.eq(Task.await(command), Raft.UNKNOWN)
  try Test.eq(Task.await(query), Raft.NOT_LEADER)
  Group.heal(group, old)
  leaves_no_tasks(before, group)
end

# The ids of the calls that a member forwards start somewhere else on each start: the answer of the leader that comes
# late for a read of the member before it restarted does not answer the read that it asks now.
def test_a_member_that_restarts_ignores_an_answer_for_a_call_of_its_earlier_start() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  follower = follower_of(group, leader)
  Group.deafen(group, leader)
  old = Task.spawn(&numbers_text, group.members[follower])
  try Group.wait_sent(group, follower, "forward:#{follower}")
  stale = Group.last_id(group, follower)
  stopped = try Group.kill(group, follower)
  try Test.eq(Task.await(old), Raft.CLOSED)
  again = try Group.boot(stopped, follower)
  try again.clock.advance.call(3)
  reading = Task.spawn(&numbers_text, again.members[follower])
  try Group.wait_sent(again, follower, "forward:#{follower}", 2)
  try Test.assert(Group.last_id(again, follower) != stale, "the new start reuses the id #{stale}")
  # The leader answers the old call, late: index 0 would let the read answer at once, with the state that it has.
  try Group.inject(
    again,
    leader,
    follower,
    Rpc.Message.Forwarded(Rpc.Forwarded(id: stale, answer: Rpc.Answer.Index(0))),
  )

  try Group.settle(again)
  try again.clock.advance.call(110)
  try Test.eq(Task.await(reading), Raft.TIMEOUT)
  leaves_no_tasks(before, again)
end

def ask_for_a_moment(member: Raft.Ref[List[Int]]) -> String = kind_of(Raft.query(member, ->(s: List[Int]) { s }, 5))

def add_for_a_moment(member: Raft.Ref[List[Int]]) -> String = kind_of(Raft.command(member, Group.command(1), 5))

# A leader that is cut off holds what it is asked for until its callers' answers, which never come: it takes only
# `max_pending` of them, refuses the rest with `raft.busy`, and drops the reads that nobody waits for any more when
# their time (in ticks) is over.
def test_a_leader_that_cannot_answer_holds_a_bounded_number_of_reads_and_commands_and_drops_old_reads() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3, Memnet.FRAME_BYTES, "raft", none, 3)
  leader = try Group.elect(group)
  Group.mute(group, leader)
  Group.deafen(group, leader)
  for _ in 1..3
    try Test.eq(ask_for_a_moment(group.members[leader]), Raft.TIMEOUT)
  end

  try Test.eq(ask_for_a_moment(group.members[leader]), Raft.BUSY)
  # Their time is over: the leader drops them, and takes new ones.
  try group.clock.advance.call(110)
  try Test.eq(ask_for_a_moment(group.members[leader]), Raft.TIMEOUT)
  for _ in 1..3
    try Test.eq(add_for_a_moment(group.members[leader]), Raft.TIMEOUT)
  end

  # The commands stay in the log of the leader, and with them their callers, until it is deposed.
  try Test.eq(add_for_a_moment(group.members[leader]), Raft.BUSY)
  leaves_no_tasks(before, group)
end

# A read that the leader confirmed (the index is ahead of the state of the follower) waits in the member, and it counts
# as one of the `max_pending` calls until it is answered.
def test_reads_that_wait_for_the_state_to_reach_their_index_count_as_pending() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3, Memnet.FRAME_BYTES, "raft", none, 2)
  leader = try Group.elect(group)
  follower = follower_of(group, leader)
  Group.deafen(group, leader)
  waiting: List[Task[String]] = []
  for k in 1..2
    waiting = waiting.push(Task.spawn(&numbers_text, group.members[follower]))
    try Group.wait_sent(group, follower, "forward:#{follower}", k)
    answer = Rpc.Answer.Index(1_000)
    id = Group.last_id(group, follower)
    try Group.inject(group, leader, follower, Rpc.Message.Forwarded(Rpc.Forwarded(id: id, answer: answer)))
    try Group.settle(group)
  end

  try Test.eq(ask_for_a_moment(group.members[follower]), Raft.BUSY)
  try Test.eq(add_for_a_moment(group.members[follower]), Raft.BUSY)
  try Group.finish(group)
  for reading in waiting
    try Test.eq(Task.await(reading), Raft.CLOSED)
  end

  Test.eq(Task.pending_count(), before)
end
