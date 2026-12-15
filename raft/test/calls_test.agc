import Calls from "../src/core/calls"
import Core from "../src/core/core"
import Rpc from "../src/core/rpc"
import Types from "../src/types"

# The rules of the calls that wait in a member, with no actor: what a call becomes at each event, as the actions that
# the shell would do. A caller is a token, so a test reads the answers it gets by token and kind, never by text.
private

# What came of a call, for the shell: the calls, and the actions as `shape` shows them, with `propose` and `ask`
# for the
# calls that the core takes as its own.
struct Arrived
  calls: Calls.Calls
  actions: List[String]
end

# A member that follows `a`, and one that leads: the call is given up 50 ticks after it comes.
def view(now: Int = 0, term: Int = 1, applied: Int = 0) -> Calls.View = shown(some("a"), now, term, applied)

def leading(now: Int = 0, applied: Int = 0) -> Calls.View = shown(none, now, 1, applied)

def shown(leader: Optional[String], now: Int, term: Int, applied: Int) -> Calls.View
  Calls.View(now: now, term: term, leader: leader, until: now + 50, applied: applied)
end

def desk(max_pending: Int = 4) -> Calls.Calls = Calls.start(100, max_pending)

def local(token: Int) -> Calls.Who = Calls.Who.Local(token)

def remote(id: Int) -> Calls.Who = Calls.Who.Remote("p", id)

def command() -> Rpc.Ask = Rpc.Ask.Command("x".bytes)

def forwarded(id: Int, answer: Rpc.Answer) -> Rpc.Forwarded = Rpc.Forwarded(id: id, answer: answer)

def told(answer: Rpc.Answer) -> String
  case answer
    Rpc.Answer.Reply(_) -> "reply"
    Rpc.Answer.Index(index) -> "index #{index}"
    Rpc.Answer.Failed(kind) -> kind
  end
end

def shape(actions: List[Calls.Action]) -> List[String]
  actions.map(
    ->(action) {
      case action
        Calls.Action.Done(token, _) -> "done #{token}"
        Calls.Action.Fail(_, token, kind, _) -> "fail #{token} #{kind}"
        Calls.Action.Serve(token) -> "serve #{token}"
        Calls.Action.Tell(to, id, answer) -> "tell #{to} #{id} #{told(answer)}"
        Calls.Action.Hand(to, forward) -> "hand #{to} #{forward.id}"
        Calls.Action.Abandon(ids) -> "abandon #{ids}"
        Calls.Action.Confirm(id) -> "confirm #{id}"
      end
    },
  )
end

# The call comes to a member that follows `a`, which hands it to the leader as the forwarded call 100.
def arrive(calls: Calls.Calls, view: Calls.View, who: Calls.Who, ask: Rpc.Ask) -> Arrived
  case Calls.arrive(calls, view, who, ask)
    Calls.Arrival.Settled(step) -> Arrived(calls: step.calls, actions: shape(step.actions))
    Calls.Arrival.Propose(_, caller) -> Arrived(calls: calls, actions: ["propose #{caller}"])
    Calls.Arrival.Edit(_, caller) -> Arrived(calls: calls, actions: ["edit #{caller}"])
    Calls.Arrival.Ask(next, id) -> Arrived(calls: next, actions: ["ask #{id}"])
  end
end

# The call of a follower that knows the leader, which hands it over.
def handed(ask: Rpc.Ask, token: Int = 1) -> Calls.Step
  case Calls.arrive(desk(), view(), local(token), ask)
    Calls.Arrival.Settled(step) -> step
    _ -> Calls.Step(calls: desk(), actions: [])
  end
end

def test_a_follower_hands_a_command_to_the_leader_and_gives_its_caller_the_reply() -> Result[Void]
  step = handed(command())
  try Test.eq(shape(step.actions), ["hand a 100"])
  try Test.eq(step.calls.outbound.size, 1)
  # An answer of another member, or for a call that is not held, does nothing.
  other = Calls.answered(step.calls, view(), "b", forwarded(100, Rpc.Answer.Reply("r".bytes)))
  try Test.eq(shape(other.actions), [])
  try Test.eq(other.calls, step.calls)
  stale = Calls.answered(step.calls, view(), "a", forwarded(7, Rpc.Answer.Reply("r".bytes)))
  try Test.eq(shape(stale.actions), [])
  answered = Calls.answered(step.calls, view(), "a", forwarded(100, Rpc.Answer.Reply("r".bytes)))
  try Test.eq(shape(answered.actions), ["done 1"])
  try Test.eq(answered.calls.outbound, {})
  # Once: the same answer again finds nothing.
  Test.eq(shape(Calls.answered(answered.calls, view(), "a", forwarded(100, Rpc.Answer.Reply("r".bytes))).actions), [])
end

def test_a_failed_answer_gives_its_kind_to_the_caller_and_a_wrong_shape_is_corrupt() -> Result[Void]
  refused = Calls.answered(handed(command()).calls, view(), "a", forwarded(100, Rpc.Answer.Failed(Types.TOO_LARGE)))
  try Test.eq(shape(refused.actions), ["fail 1 raft.too_large"])
  index = Calls.answered(handed(command()).calls, view(), "a", forwarded(100, Rpc.Answer.Index(3)))
  try Test.eq(shape(index.actions), ["fail 1 raft.corrupt"])
  reply = Calls.answered(handed(Rpc.Ask.Read).calls, view(), "a", forwarded(100, Rpc.Answer.Reply("r".bytes)))
  Test.eq(shape(reply.actions), ["fail 1 raft.corrupt"])
end

# A kind that a peer made up is `raft.unknown` when the message is decoded, so a caller never sees it.
def test_a_kind_that_a_peer_made_up_reaches_the_caller_as_unknown() -> Result[Void]
  message = Rpc.Message.Forwarded(forwarded(100, Rpc.Answer.Failed("made.up")))
  bytes = try Rpc.encode(Rpc.Envelope(group: "g", from: "a", message: message))
  envelope = try Rpc.decode(bytes)
  case envelope.message
    Rpc.Message.Forwarded(reply) ->
      step = Calls.answered(handed(command()).calls, view(), "a", reply)
      Test.eq(shape(step.actions), ["fail 1 raft.unknown"])

    _ -> error("a forwarded call decoded as another message")
  end
end

def test_a_read_that_is_handed_over_waits_for_the_state_to_reach_the_index() -> Result[Void]
  step = handed(Rpc.Ask.Read, 2)
  try Test.eq(shape(step.actions), ["hand a 100"])
  waiting = Calls.answered(step.calls, view(applied: 3), "a", forwarded(100, Rpc.Answer.Index(5)))
  try Test.eq(shape(waiting.actions), [])
  try Test.eq(waiting.calls.parked.size, 1)
  behind = Calls.settle(waiting.calls, view(applied: 4))
  try Test.eq(shape(behind.actions), [])
  reached = Calls.settle(behind.calls, view(applied: 5))
  try Test.eq(shape(reached.actions), ["serve 2"])
  try Test.eq(reached.calls.parked, [])
  # A state that is past the index answers at once.
  Test.eq(
    shape(Calls.answered(step.calls, view(applied: 9), "a", forwarded(100, Rpc.Answer.Index(5))).actions),
    ["serve 2"],
  )
end

def test_a_call_whose_term_moved_on_is_unknown_for_a_command_and_not_leader_for_a_read() -> Result[Void]
  both = arrive(handed(command(), 1).calls, view(), local(2), Rpc.Ask.Read)
  try Test.eq(both.actions, ["hand a 101"])
  later = Calls.settle(both.calls, view(term: 2))
  try Test.eq(shape(later.actions), ["fail 1 raft.unknown", "fail 2 raft.not_leader"])
  try Test.eq(later.calls.outbound, {})
  # The same when the term is the same and the leader is another, or none.
  other = Calls.settle(both.calls, shown(some("b"), 0, 1, 0))
  try Test.eq(shape(other.actions), ["fail 1 raft.unknown", "fail 2 raft.not_leader"])
  none_known = Calls.settle(both.calls, leading())
  try Test.eq(shape(none_known.actions), ["fail 1 raft.unknown", "fail 2 raft.not_leader"])
  # While the leader and the term hold, the call waits.
  Test.eq(shape(Calls.settle(both.calls, view(now: 10)).actions), [])
end

def test_a_call_is_a_timeout_from_the_tick_it_is_given_up_at() -> Result[Void]
  both = arrive(handed(command(), 1).calls, view(), local(2), Rpc.Ask.Read)
  try Test.eq(shape(Calls.settle(both.calls, view(now: 49)).actions), [])
  late = Calls.settle(both.calls, view(now: 50))
  try Test.eq(shape(late.actions), ["fail 1 raft.timeout", "fail 2 raft.timeout"])
  Test.eq(late.calls.outbound, {})
end

def test_a_read_that_waits_for_the_state_is_a_timeout_when_it_never_comes() -> Result[Void]
  step = Calls.answered(handed(Rpc.Ask.Read).calls, view(), "a", forwarded(100, Rpc.Answer.Index(5)))
  try Test.eq(shape(Calls.settle(step.calls, view(now: 49, applied: 4)).actions), [])
  late = Calls.settle(step.calls, view(now: 50, applied: 4))
  try Test.eq(shape(late.actions), ["fail 1 raft.timeout"])
  try Test.eq(late.calls.parked, [])
  # The index that is reached in the tick that it expires is served, not failed.
  Test.eq(shape(Calls.settle(step.calls, view(now: 50, applied: 5)).actions), ["serve 1"])
end

# A leader takes the call as its own: the core is given it, and tells what became of it.
def test_a_command_that_the_leader_took_is_answered_once_when_it_is_applied() -> Result[Void]
  lead = leading()
  mine = arrive(desk(), lead, local(1), command())
  try Test.eq(mine.actions, ["propose #{local(1)}"])
  theirs = arrive(mine.calls, lead, remote(7), command())
  try Test.eq(theirs.actions, ["propose #{remote(7)}"])
  first = Calls.hear(theirs.calls, lead, Core.Effect.Accepted(3, 1), some(local(1)))
  second = Calls.hear(first.calls, lead, Core.Effect.Accepted(4, 1), some(remote(7)))
  try Test.eq(second.calls.waiting.size, 2)
  nothing = Calls.applied(second.calls, 2, "r".bytes)
  try Test.eq(shape(nothing.actions), [])
  one = Calls.applied(second.calls, 3, "r".bytes)
  try Test.eq(shape(one.actions), ["done 1"])
  two = Calls.applied(one.calls, 4, "r".bytes)
  try Test.eq(shape(two.actions), ["tell p 7 reply"])
  try Test.eq(two.calls.waiting, {})
  Test.eq(shape(Calls.applied(two.calls, 4, "r".bytes).actions), [])
end

def edit() -> Rpc.Ask = Rpc.Ask.Edit(Types.Edit.Remove("c"))

# An edit waits like a command, in the same lane, for the `Config` entry that it appended, and the member that asked
# for it is told when that entry is applied: a caller of this member is done, and a member that forwarded the call
# gets the index, which it waits to apply in its own state.
def test_an_edit_that_the_leader_took_is_answered_when_its_entry_is_applied() -> Result[Void]
  lead = leading()
  mine = arrive(desk(), lead, local(1), edit())
  try Test.eq(mine.actions, ["edit #{local(1)}"])
  first = Calls.hear(mine.calls, lead, Core.Effect.Accepted(4, 1), some(local(1)))
  second = Calls.hear(first.calls, lead, Core.Effect.Accepted(5, 1), some(remote(7)))
  try Test.eq(shape(Calls.applied_change(second.calls, 3).actions), [])
  one = Calls.applied_change(second.calls, 4)
  try Test.eq(shape(one.actions), ["done 1"])
  two = Calls.applied_change(one.calls, 5)
  try Test.eq(shape(two.actions), ["tell p 7 index 5"])
  try Test.eq(two.calls.waiting, {})
  refused = Calls.hear(two.calls, lead, Core.Effect.Rejected(Types.ALREADY_MEMBER, "text"), some(local(3)))
  try Test.eq(shape(refused.actions), ["fail 3 raft.already_member"])
  # A leader that is deposed may have made the change: its callers are told so.
  deposed = Calls.hear(second.calls, lead, Core.Effect.Deposed, none)
  try Test.eq(shape(deposed.actions), ["fail 1 raft.unknown", "tell p 7 raft.unknown"])
  full = desk(1)
  full = Calls.hear(full, lead, Core.Effect.Accepted(2, 1), some(local(1))).calls
  Test.eq(arrive(full, lead, local(9), edit()).actions, ["fail 9 raft.busy"])
end

# An edit that asks for what the list has already is a read: it waits for a majority to confirm that this member still
# leads, and then for the last `Config` entry to be applied, whoever asked. A leader that does not confirm gives what
# a read gives.
def test_an_edit_that_changes_nothing_is_answered_as_a_read_and_after_its_entry_is_applied() -> Result[Void]
  lead = leading()
  mine = Calls.hear(desk(), lead, Core.Effect.Settled(4), some(local(1)))
  try Test.eq(shape(mine.actions), ["confirm 100"])
  theirs = Calls.hear(mine.calls, lead, Core.Effect.Settled(4), some(remote(7)))
  try Test.eq(shape(theirs.actions), ["confirm 101"])
  try Test.eq(theirs.calls.waiting, {})
  # Confirmed at the index 3 of the commit, and the entry is the one at 4: nothing is told before it is applied.
  ready = Calls.hear(theirs.calls, lead, Core.Effect.ReadReady(100, 3), none)
  ready = Calls.hear(ready.calls, lead, Core.Effect.ReadReady(101, 3), none)
  try Test.eq(shape(Calls.settle(ready.calls, leading(applied: 3)).actions), [])
  told = Calls.settle(ready.calls, leading(applied: 4))
  try Test.eq(shape(told.actions), ["done 1", "tell p 7 index 4"])
  # Not confirmed: the call that a read would get, and the core is told to drop the round.
  failed = Calls.hear(theirs.calls, lead, Core.Effect.ReadFailed(100, some("b")), none)
  try Test.eq(shape(failed.actions), ["fail 1 raft.not_leader"])
  late = Calls.settle(theirs.calls, leading(now: 50))
  try Test.eq(shape(late.actions), ["fail 1 raft.timeout", "tell p 7 raft.timeout", "abandon [100, 101]"])
  # A leader that is deposed after the confirmation, before it applied the entry, answers nothing that is true.
  waiting = Calls.hear(theirs.calls, lead, Core.Effect.ReadReady(100, 3), none)
  deposed = Calls.hear(waiting.calls, lead, Core.Effect.Deposed, none)
  try Test.eq(shape(deposed.actions), ["tell p 7 raft.not_leader", "fail 1 raft.not_leader"])
  try Test.eq(shape(Calls.settle(deposed.calls, leading(applied: 9)).actions), [])
  # What its state has applied already is answered before the refusal, as when the entry removes the leader.
  applied = Calls.hear(waiting.calls, leading(applied: 4), Core.Effect.Deposed, none)
  try Test.eq(shape(applied.actions), ["done 1", "tell p 7 raft.not_leader"])
  full = desk(1)
  full = Calls.hear(full, lead, Core.Effect.Settled(2), some(local(1))).calls
  Test.eq(shape(Calls.hear(full, lead, Core.Effect.Settled(2), some(local(2))).actions), ["fail 2 raft.busy"])
end

def test_a_follower_hands_an_edit_to_the_leader_and_is_done_when_its_state_has_the_entry() -> Result[Void]
  step = handed(edit(), 3)
  try Test.eq(shape(step.actions), ["hand a 100"])
  told = Calls.answered(step.calls, view(applied: 3), "a", forwarded(100, Rpc.Answer.Index(5)))
  try Test.eq(shape(told.actions), [])
  try Test.eq(shape(Calls.settle(told.calls, view(applied: 4)).actions), [])
  try Test.eq(shape(Calls.settle(told.calls, view(applied: 5)).actions), ["done 3"])
  try Test.eq(shape(Calls.settle(told.calls, view(now: 50, applied: 4)).actions), ["fail 3 raft.timeout"])
  refused = Calls.answered(step.calls, view(), "a", forwarded(100, Rpc.Answer.Failed(Types.CHANGE_NOT_PERMITTED)))
  try Test.eq(shape(refused.actions), ["fail 3 raft.change_not_permitted"])
  reply = Calls.answered(step.calls, view(), "a", forwarded(100, Rpc.Answer.Reply("r".bytes)))
  try Test.eq(shape(reply.actions), ["fail 3 raft.corrupt"])
  # The index is of a committed entry: a member that became the leader and fell before it applied it still gets it.
  fell = Calls.hear(told.calls, leading(applied: 4), Core.Effect.Deposed, none)
  try Test.eq(shape(fell.actions), [])
  try Test.eq(shape(Calls.settle(fell.calls, view(applied: 5)).actions), ["done 3"])
  # The leader that took it may have been replaced, and a member that ends gives its caller the end.
  try Test.eq(shape(Calls.settle(step.calls, view(term: 2)).actions), ["fail 3 raft.unknown"])
  Test.eq(shape(Calls.closed(told.calls)), ["fail 3 raft.closed"])
end

def test_a_command_that_the_core_refuses_fails_its_caller_with_the_kind_of_the_core() -> Result[Void]
  waiting = arrive(desk(), leading(), local(1), command()).calls
  follower = Calls.hear(waiting, view(), Core.Effect.NotLeader(some("a")), some(local(1)))
  try Test.eq(shape(follower.actions), ["fail 1 raft.not_leader"])
  big = Calls.hear(waiting, view(), Core.Effect.Rejected(Types.TOO_LARGE, "text"), some(remote(5)))
  try Test.eq(shape(big.actions), ["tell p 5 raft.too_large"])
  # An effect of a step that was not made for a caller refuses nobody.
  Test.eq(shape(Calls.hear(waiting, view(), Core.Effect.NotLeader(none), none).actions), [])
end

def test_a_read_of_the_leader_is_served_once_the_state_reaches_the_index_it_was_confirmed_at() -> Result[Void]
  lead = leading()
  mine = arrive(desk(), lead, local(1), Rpc.Ask.Read)
  try Test.eq(mine.actions, ["ask 100"])
  theirs = arrive(mine.calls, lead, remote(8), Rpc.Ask.Read)
  try Test.eq(theirs.actions, ["ask 101"])
  # The member that asked is given the index; the caller of this member waits for the state.
  index = Calls.hear(theirs.calls, lead, Core.Effect.ReadReady(101, 6), none)
  try Test.eq(shape(index.actions), ["tell p 8 index 6"])
  ready = Calls.hear(index.calls, lead, Core.Effect.ReadReady(100, 4), none)
  try Test.eq(shape(ready.actions), [])
  try Test.eq(shape(Calls.settle(ready.calls, view(applied: 3)).actions), [])
  served = Calls.settle(ready.calls, view(applied: 4))
  try Test.eq(shape(served.actions), ["serve 1"])
  try Test.eq(served.calls.reads, {})
  # The core says nothing more of a read that it gave up.
  Test.eq(shape(Calls.hear(served.calls, lead, Core.Effect.ReadReady(100, 4), none).actions), [])
end

def test_a_read_that_the_core_refuses_at_once_is_not_leader() -> Result[Void]
  asked = arrive(desk(), leading(), local(1), Rpc.Ask.Read)
  failed = Calls.hear(asked.calls, view(), Core.Effect.ReadFailed(100, some("a")), none)
  try Test.eq(shape(failed.actions), ["fail 1 raft.not_leader"])
  Test.eq(failed.calls.reads, {})
end

def test_a_read_that_is_not_confirmed_in_time_is_failed_and_the_core_is_told_to_drop_it() -> Result[Void]
  lead = leading()
  asked = arrive(arrive(desk(), lead, local(1), Rpc.Ask.Read).calls, lead, remote(8), Rpc.Ask.Read)
  try Test.eq(shape(Calls.settle(asked.calls, leading(now: 49)).actions), [])
  late = Calls.settle(asked.calls, leading(now: 50))
  try Test.eq(shape(late.actions), ["fail 1 raft.timeout", "tell p 8 raft.timeout", "abandon [100, 101]"])
  Test.eq(late.calls.reads, {})
end

# The one rule of a member that stopped leading: the commands it took may be done, the reads can be asked again.
def test_a_member_that_stopped_leading_fails_what_it_held_once() -> Result[Void]
  lead = leading()
  calls = desk()
  for who in [local(1), remote(7)]
    calls = Calls.hear(calls, lead, Core.Effect.Accepted(calls.waiting.size + 2, 1), some(who)).calls
  end

  for who in [local(2), remote(8)]
    calls = arrive(calls, lead, who, Rpc.Ask.Read).calls
  end

  step = Calls.hear(calls, lead, Core.Effect.Deposed, none)
  try Test.eq(
    shape(step.actions),
    ["fail 1 raft.unknown", "tell p 7 raft.unknown", "fail 2 raft.not_leader", "tell p 8 raft.not_leader"],
  )

  try Test.eq(step.calls.waiting, {})
  try Test.eq(step.calls.reads, {})
  Test.eq(shape(Calls.hear(step.calls, lead, Core.Effect.Deposed, none).actions), [])
end

def test_a_member_at_its_bound_refuses_a_call_in_one_shape_in_each_lane() -> Result[Void]
  lead = leading()
  # Commands: the entries that wait for their apply.
  full = desk(2)
  for index in [2, 3]
    full = Calls.hear(full, lead, Core.Effect.Accepted(index, 1), some(local(index))).calls
  end

  try Test.eq(arrive(full, lead, local(9), command()).actions, ["fail 9 raft.busy"])
  try Test.eq(arrive(full, lead, remote(9), command()).actions, ["tell p 9 raft.busy"])
  # Reads: a read that was confirmed and waits to be applied counts as much as one that the core holds.
  reads = arrive(desk(2), lead, local(1), Rpc.Ask.Read).calls
  reads = Calls.hear(reads, lead, Core.Effect.ReadReady(100, 5), none).calls
  reads = arrive(reads, lead, local(2), Rpc.Ask.Read).calls
  try Test.eq(arrive(reads, lead, local(9), Rpc.Ask.Read).actions, ["fail 9 raft.busy"])
  try Test.eq(arrive(reads, lead, remote(9), Rpc.Ask.Read).actions, ["tell p 9 raft.busy"])
  # The commands have room still, and a read that is answered gives its room back.
  try Test.eq(arrive(reads, lead, local(9), command()).actions, ["propose #{local(9)}"])
  served = Calls.settle(reads, leading(applied: 5)).calls
  try Test.eq(arrive(served, lead, local(9), Rpc.Ask.Read).actions, ["ask 102"])
  # Forwards: the calls handed to the leader, with the reads that wait for the state.
  out = arrive(desk(2), view(), local(1), Rpc.Ask.Read).calls
  out = Calls.answered(out, view(), "a", forwarded(100, Rpc.Answer.Index(5))).calls
  out = arrive(out, view(), local(2), command()).calls
  try Test.eq(arrive(out, view(), local(9), command()).actions, ["fail 9 raft.busy"])
  freed = Calls.answered(out, view(), "a", forwarded(101, Rpc.Answer.Reply("r".bytes)))
  Test.eq(arrive(freed.calls, view(), local(9), command()).actions, ["hand a 102"])
end

def test_a_call_that_does_not_go_to_the_leader_is_refused_and_leaves_nothing_to_wait_for() -> Result[Void]
  step = handed(command())
  big = Calls.unsent(step.calls, 100, Types.TOO_LARGE)
  try Test.eq(shape(big.actions), ["fail 1 raft.too_large"])
  try Test.eq(big.calls.outbound, {})
  gone = Calls.unsent(step.calls, 100, Types.CLOSED)
  try Test.eq(shape(gone.actions), ["fail 1 raft.not_leader"])
  Test.eq(shape(Calls.unsent(gone.calls, 100, Types.CLOSED).actions), [])
end

def test_a_member_that_ends_closes_every_caller_of_its_own_and_none_of_the_others() -> Result[Void]
  lead = leading()
  calls = Calls.hear(desk(), lead, Core.Effect.Accepted(2, 1), some(local(1))).calls
  calls = Calls.hear(calls, lead, Core.Effect.Accepted(3, 1), some(remote(7))).calls
  calls = arrive(calls, lead, local(2), Rpc.Ask.Read).calls
  calls = arrive(calls, lead, remote(8), Rpc.Ask.Read).calls
  calls = Calls.hear(calls, lead, Core.Effect.ReadReady(100, 9), none).calls
  calls = arrive(calls, view(), local(3), command()).calls
  try Test.eq(shape(Calls.closed(calls)), ["fail 1 raft.closed", "fail 2 raft.closed", "fail 3 raft.closed"])
  try Test.eq(shape(Calls.closed(desk())), [])
  ended = Calls.closed(calls, Types.UNSUPPORTED_VERSION, "no")
  Test.eq(
    shape(ended),
    ["fail 1 raft.unsupported_version", "fail 2 raft.unsupported_version", "fail 3 raft.unsupported_version"],
  )
end
