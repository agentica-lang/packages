import Group from "group"
import Memnet from "../src/adapters/memnet"
import Memstore from "../src/adapters/memstore"
import Raft from "../src/raft"
import Rpc from "../src/core/rpc"
import Types from "../src/types"

# The changes of the members through the API of the member, on real actors: a group on a memory network with a manual
# clock, and a member that joins started on its own storage. A change is asked of any member and answered when its
# entry is committed and applied where it was asked.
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

def follower_of(group: Group.Group, leader: String) -> String = group.names.find(->(name) { name != leader }).unwrap!

# A member that waits to be added to the group, on a storage of its own and the network and clock of the group.
def joiner(group: Group.Group, name: String, election: Int = 10) -> Result[Raft.Ref[List[Int]]]
  Raft.start(
    Raft.Config(
      members: group.names,
      group: group.name,
      join: true,
      election_min: election,
      election_max: election + 10,
    ),
    Group.machine(),
    Memnet.transport(group.net, name),
    Memstore.storage(Memstore.new()),
    group.clock.ticks,
  )
end

def membership_of(member: Raft.Ref[List[Int]], name: String) -> Result[Optional[Raft.Membership]]
  status = try Raft.status(member)
  held = status.members.select(->(record) { record.name == name })
  if held.empty?
    ok(none)
  else
    ok(some(held[0].membership))
  end
end

# Gives ticks until the member lists `name` with that membership.
def wait_for(
  group: Group.Group,
  member: Raft.Ref[List[Int]],
  name: String,
  want: Optional[Raft.Membership],
) -> Result[Void]
  for _ in 1..200
    return ok() if try membership_of(member, name) == want

    try group.clock.advance.call(1)
  end

  error("#{name} is not #{want} after 200 ticks")
end

# A call that a follower forwards: it is answered when the follower has applied the entry, which it learns with the
# heartbeat of the leader, so the call waits in a task while the group gets its ticks.
def asked(group: Group.Group, change: Fn[Result[Void]], ticks: Int = 6) -> Result[Void]
  waiting = Task.spawn(change)
  try group.clock.advance.call(ticks)
  Task.await(waiting)
end

# Asks again, as a caller does when the answer was `raft.not_leader` or `raft.change_not_permitted`.
def edit_until_ok(group: Group.Group, change: Fn[Result[Void]]) -> Result[Void]
  for _ in 1..200
    outcome = asked(group, change)
    return ok() if outcome.ok?

    kind = kind_of(outcome)
    try Test.assert(kind == Raft.NOT_LEADER or kind == Raft.CHANGE_NOT_PERMITTED, "the call failed with #{kind}")
    try group.clock.advance.call(1)
  end

  error("the change was refused for 200 ticks")
end

# Gives ticks until a member that is not `old` leads, and gives its name. The old leader, cut off, still thinks that it
# leads, so the group has no leader that all of its members name.
def new_leader(group: Group.Group, old: String) -> Result[String]
  for _ in 1..300
    for name in group.names.select(->(name) { name != old })
      return ok(name) if (try Raft.status(group.members[name])).role == Raft.Role.Leader
    end

    try group.clock.advance.call(1)
  end

  error("no leader but #{old} after 300 ticks")
end

def hold_followers(group: Group.Group, leader: String) -> Void
  for name in group.names.select(->(name) { name != leader })
    Group.pause(group, name)
  end
end

def add_n3(member: Raft.Ref[List[Int]], uid: String) -> String = kind_of(Raft.add_member(member, "n3", uid))

def test_a_member_is_added_through_a_follower_and_through_the_leader_and_it_catches_up_and_votes() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  follower = follower_of(group, leader)
  try Group.add(group, leader, 5)
  n3 = try joiner(group, "n3")
  try Test.eq((try Raft.status(n3)).joined, false)
  try asked(group, -> { Raft.add_member(group.members[follower], "n3", Raft.uid(n3)) })
  # The member that was asked has the entry when it is answered.
  try Test.assert((try membership_of(group.members[follower], "n3")).some?, "the follower does not list n3")
  try wait_for(group, group.members[leader], "n3", some(Raft.Membership.Voter))
  try Test.eq(Group.sum_of(try Raft.command(n3, Group.command(7))), 12)
  try Test.eq((try Raft.status(n3)).joined, true)
  n4 = try joiner(group, "n4")
  try Raft.add_member(group.members[leader], "n4", Raft.uid(n4))
  try wait_for(group, group.members[leader], "n4", some(Raft.Membership.Voter))
  try Test.eq((try Raft.status(group.members[leader])).members.size, 5)
  try Raft.stop(n4)
  try Raft.stop(n3)
  leaves_no_tasks(before, group)
end

def test_the_second_member_of_a_group_of_one_is_added_and_the_same_call_again_is_ok_with_the_same_uid() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(1)
  try Group.elect(group)
  try Group.add(group, "n0", 4)
  n1 = try joiner(group, "n1")
  uid = Raft.uid(n1)
  try Raft.add_member(group.members["n0"], "n1", uid)
  try Raft.add_member(group.members["n0"], "n1", uid)
  try wait_for(group, group.members["n0"], "n1", some(Raft.Membership.Voter))
  try Test.eq(kind_of(Raft.add_member(group.members["n0"], "n1", "other")), Raft.ALREADY_MEMBER)
  try Test.eq(kind_of(Raft.add_member(group.members["n0"], "n0", uid)), Raft.ALREADY_MEMBER)
  try Test.eq(kind_of(Raft.add_member(group.members["n0"], "n2", "")), Raft.ARGUMENT)
  try Test.eq(kind_of(Raft.add_member(group.members["n0"], "n2", "no good")), Raft.ARGUMENT)
  try Test.eq(kind_of(Raft.add_member(group.members["n0"], "a b", "u")), Raft.ARGUMENT)
  try Test.eq(kind_of(Raft.add_member(group.members["n0"], "", "u")), Raft.ARGUMENT)
  try Test.eq(kind_of(Raft.add_member(group.members["n0"], "x" * 256, "u")), Raft.ARGUMENT)
  try Test.eq(kind_of(Raft.remove_member(group.members["n0"], "")), Raft.ARGUMENT)
  try Test.eq(Group.sum_of(try Raft.command(n1, Group.command(6))), 10)
  try Raft.stop(n1)
  leaves_no_tasks(before, group)
end

def test_a_member_is_removed_once_and_the_same_call_again_is_ok_also_for_a_member_that_is_down() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  follower = follower_of(group, leader)
  down = group.names.find(->(name) { name != leader and name != follower }).unwrap!
  try Group.settle(group)
  stopped = try Group.kill(group, down)
  try Raft.remove_member(stopped.members[leader], down)
  try Test.eq((try membership_of(stopped.members[leader], down)).none?, true)
  try asked(stopped, -> { Raft.remove_member(stopped.members[follower], down) })
  try Test.eq((try Raft.status(stopped.members[follower])).members.size, 2)
  try Test.eq(try Group.add(stopped, leader, 1), 1)
  leaves_no_tasks(before, stopped)
end

def test_the_leader_is_removed_by_itself_and_the_rest_elect_another() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  old = try Group.elect(group)
  try Group.settle(group)
  try Raft.remove_member(group.members[old], old)
  new = try Group.elect_other(group, old)
  try Test.eq(try Group.add(group, new, 2), 2)
  try Test.eq((try membership_of(group.members[new], old)).none?, true)
  leaves_no_tasks(before, group)
end

def test_the_last_voter_cannot_be_removed() -> Result[Void]
  before = Task.pending_count()
  alone = try Group.start(1)
  try Group.elect(alone)
  try Test.eq(kind_of(Raft.remove_member(alone.members["n0"], "n0")), Raft.ARGUMENT)
  leaves_no_tasks(before, alone)
end

def test_the_leader_is_removed_by_a_follower() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  old = try Group.elect(group)
  follower = follower_of(group, old)
  try Group.settle(group)
  try asked(group, -> { Raft.remove_member(group.members[follower], old) }, 60)
  new = try Group.elect_other(group, old)
  try Test.eq(try Group.add(group, new, 3), 3)
  leaves_no_tasks(before, group)
end

# One change is open at a time: the second is refused at once and nothing is done, and the first is answered when it
# commits. The same addition asked again while it is not committed waits for that commit.
def test_a_change_asked_while_another_is_open_is_refused_and_the_same_one_again_waits_for_the_commit() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  try Group.settle(group)
  hold_followers(group, leader)
  first = Task.spawn(-> { add_n3(group.members[leader], "u3") })
  try Group.wait_logged(group, leader, 2)
  try Test.eq(
    kind_of(Raft.remove_member(group.members[leader], follower_of(group, leader))),
    Raft.CHANGE_NOT_PERMITTED,
  )

  again = Task.spawn(-> { add_n3(group.members[leader], "u3") })
  try group.clock.advance.call(110)
  try Test.eq(Task.await(again), Raft.TIMEOUT)
  try Group.flush(group)
  try Test.eq(Task.await(first), "ok")
  try Raft.add_member(group.members[leader], "n3", "u3")
  leaves_no_tasks(before, group)
end

# The leader that took the change is cut off before it commits: the follower that asked is told that it may have been
# done, and asks again.
def test_a_change_that_a_leader_took_and_lost_before_the_commit_is_unknown_and_can_be_asked_again() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  old = try Group.elect(group)
  follower = follower_of(group, old)
  try Group.settle(group)
  Group.mute(group, old)
  asking = Task.spawn(-> { add_n3(group.members[follower], "u3") })
  try Group.wait_sent(group, follower, "forward:#{follower}")
  try Group.elect_other(group, old)
  try Test.eq(Task.await(asking), Raft.UNKNOWN)
  Group.heal(group, old)
  try edit_until_ok(group, -> { Raft.add_member(group.members[follower], "n3", "u3") })
  try Test.assert((try membership_of(group.members[follower], "n3")).some?, "n3 is not listed")
  leaves_no_tasks(before, group)
end

# The leader commits the change and its answer to the follower that asked is lost: the follower times out, and asking
# again is ok at once, as the list has the member.
def test_a_change_that_was_made_and_whose_answer_was_lost_is_ok_when_asked_again() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  follower = follower_of(group, leader)
  try Group.settle(group)
  Group.deafen(group, follower)
  asking = Task.spawn(-> { add_n3(group.members[follower], "u3") })
  try Group.wait_sent(group, follower, "forward:#{follower}")
  try wait_for(group, group.members[leader], "n3", some(Raft.Membership.Promotable))
  try Group.settle(group)
  Group.heal(group, follower)
  try group.clock.advance.call(110)
  try Test.eq(Task.await(asking), Raft.TIMEOUT)
  try edit_until_ok(group, -> { Raft.add_member(group.members[follower], "n3", "u3") })
  leaves_no_tasks(before, group)
end

# A group that has lost the majority of the members that stay cannot commit the removal.
def test_a_removal_that_leaves_no_majority_alive_is_not_committed() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  follower = follower_of(group, leader)
  down = group.names.find(->(name) { name != leader and name != follower }).unwrap!
  try Group.settle(group)
  stopped = try Group.kill(group, down)
  asking = Task.spawn(-> { kind_of(Raft.remove_member(stopped.members[leader], follower)) })
  try Group.wait_logged(stopped, leader, 2)
  try stopped.clock.advance.call(50)
  gone = try Group.kill(stopped, leader)
  # Nothing answered the call while the group could not commit, and it is released when its member ends.
  try Test.eq(Task.await(asking), Raft.CLOSED)
  leaves_no_tasks(before, gone)
end

# The leader that was cut off and does not know that it was replaced must not say ok to an edit that changes nothing in
# its list: the new leader removed the member, so the list of the old one is no longer so. It cannot confirm that it
# leads, so the call is not answered, and after the heal the answer is the true one.
def test_an_edit_that_changes_nothing_asked_of_a_replaced_leader_is_never_ok_and_is_after_the_heal() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  first = try Group.elect(group)
  try Group.settle(group)
  # The member that is added never starts an election, so the leader is one of the three that were there.
  n3 = try joiner(group, "n3", 100_000)
  uid = Raft.uid(n3)
  try Raft.add_member(group.members[first], "n3", uid)
  try wait_for(group, group.members[first], "n3", some(Raft.Membership.Voter))
  old = try Group.elect(group)
  try Group.settle(group)
  Group.mute(group, old)
  Group.deafen(group, old)
  new = try new_leader(group, old)
  try edit_until_ok(group, -> { Raft.remove_member(group.members[new], "n3") })
  try Test.eq((try Raft.status(group.members[old])).role, Raft.Role.Leader)
  try Test.assert((try membership_of(group.members[old], "n3")).some?, "the old leader dropped n3")
  asking = Task.spawn(-> { add_n3(group.members[old], uid) })
  try group.clock.advance.call(30)
  # It is still not answered when the old leader hears of the new term and steps down: not ok, as a read.
  Group.heal(group, old)
  try group.clock.advance.call(12)
  try Test.eq(Task.await(asking), Raft.NOT_LEADER)
  try edit_until_ok(group, -> { Raft.add_member(group.members[old], "n3", uid) })
  try Test.assert((try membership_of(group.members[old], "n3")).some?, "n3 is not listed after the heal")
  try Raft.stop(n3)
  leaves_no_tasks(before, group)
end

# A member that removes itself is answered once it has applied the entry that removes it, which the leader sends it
# with the commit: here that happens, and the docs say that it may not (ask another member).
def test_a_follower_that_removes_itself_is_answered_when_it_learns_the_commit() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  follower = follower_of(group, leader)
  try Group.settle(group)
  try asked(group, -> { Raft.remove_member(group.members[follower], follower) }, 12)
  try Test.eq((try membership_of(group.members[leader], follower)).none?, true)
  leaves_no_tasks(before, group)
end

# What a peer forwards is not trusted with sizes: the leader refuses a name or a uid that the caller would have
# refused, and nothing is added.
def test_a_forwarded_edit_with_a_name_or_a_uid_that_is_not_valid_is_refused_by_the_leader() -> Result[Void]
  before = Task.pending_count()
  group = try Group.start(3)
  leader = try Group.elect(group)
  follower = follower_of(group, leader)
  try Group.settle(group)
  edits = [
    Types.Edit.Add("a b", "u"),
    Types.Edit.Add("n3", ""),
    Types.Edit.Add("n3", "a/b"),
    Types.Edit.Add("x" * 256, "u"),
    Types.Edit.Remove("tab\t"),
  ]

  for edit in edits
    forward = Rpc.Forward(id: 7, ask: Rpc.Ask.Edit(edit))
    try Group.inject(group, follower, leader, Rpc.Message.Forward(forward))
  end

  try Group.settle(group)
  try Test.eq(Group.sent_count(group, "failed:#{leader}:#{Raft.ARGUMENT}"), 5)
  try Test.eq((try Raft.status(group.members[leader])).members.size, 3)
  leaves_no_tasks(before, group)
end
