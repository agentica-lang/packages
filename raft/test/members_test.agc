import Cluster from "cluster"
import Core from "../src/core/core"
import Invariants from "invariants"
import Log from "../src/core/log"
import Members from "../src/core/members"
import Rpc from "../src/core/rpc"
import Types from "../src/types"

# The rules of the members of a group in the core (thesis 4.1), one at a time: a `Config` entry holds in a log from
# the moment it is appended, a leader makes one change after another and only after an entry of its term is committed,
# and the quorums are those of the list that the node holds. The runs with faults are the simulator's (sim_test.agc,
# scenarios_test.agc), whose rules check the same after every step.
private

def names() -> List[String] = ["a", "b", "c"]

def four() -> List[String] = ["a", "b", "c", "d"]

def change(members: List[String]) -> Core.Input = Core.Input.Change(Types.voters(members))

def config_entry(index: Int, term: Int, members: List[String]) -> Types.Entry
  config_entry_of(index, term, Types.voters(members))
end

def config_entry_of(index: Int, term: Int, members: List[Types.Member]) -> Types.Entry
  Types.Entry(index: index, term: term, kind: Types.EntryKind.Config, data: Members.data(members).unwrap!)
end

def command_entry(index: Int, term: Int) -> Types.Entry
  Types.Entry(index: index, term: term, kind: Types.EntryKind.Command, data: Cluster.command(index))
end

def node_of(me: String, saved: Core.Saved) -> Core.Node
  Core.recover(Cluster.config(names(), me, 3), 0, saved).unwrap!
end

def reply(term: Int, match: Int) -> Rpc.Message
  Rpc.Message.Appended(Rpc.AppendReply(term: term, success: true, match_index: match, round: 0))
end

def hear(node: Core.Node, from: String, message: Rpc.Message) -> Core.Node
  Core.step(node, Core.Input.Received(from, message)).node
end

# `a` leads term 1 of the group of three, and its no-op at index 1 is on the disks of `a` and `b`: committed.
def committed() -> Core.Node = committed_under(Cluster.config(names(), "a", 3))

def committed_under(config: Core.Config) -> Core.Node
  node = Core.recover(config, 0, Cluster.fresh()).unwrap!
  candidate = Core.step(node, Core.Input.Tick(node.deadline)).node
  vote = Rpc.Message.Voted(Rpc.VoteReply(term: 1, granted: true))
  led = hear(candidate, "b", vote)
  written = Core.step(led, Core.Input.Persisted(1, 1)).node
  hear(written, "b", reply(1, 1))
end

def rejected(stepped: Core.Stepped) -> List[String]
  stepped.effects.flat_map(
    ->(effect) {
      case effect
        Core.Effect.Rejected(kind, _) -> [kind]
        _ -> []
      end
    },
  )
end

def appends_to(stepped: Core.Stepped) -> List[String]
  stepped.effects.flat_map(
    ->(effect) {
      case effect
        Core.Effect.Send(to, Rpc.Message.Append(_)) -> [to]
        _ -> []
      end
    },
  )
end

def test_a_leader_takes_no_change_before_an_entry_of_its_term_is_committed() -> Result[Void]
  node = node_of("a", Cluster.fresh())
  candidate = Core.step(node, Core.Input.Tick(node.deadline)).node
  led = hear(candidate, "b", Rpc.Message.Voted(Rpc.VoteReply(term: 1, granted: true)))
  try Test.eq(led.role, Core.Role.Leader)
  stepped = Core.step(led, change(four()))
  try Test.eq(rejected(stepped), [Types.CHANGE_NOT_PERMITTED])
  try Test.eq(Types.names(stepped.node.members), names())
  Test.eq(Log.last_index(stepped.node.log), 1)
end

def test_a_change_holds_from_its_entry_and_the_new_list_counts_for_the_commit() -> Result[Void]
  stepped = Core.step(committed(), change(four()))
  leader = stepped.node
  try Test.eq(Types.names(leader.members), four())
  try Test.eq(leader.commit_index, 1)
  try Test.eq(Log.entry_at(leader.log, 2).unwrap!.kind, Types.EntryKind.Config)
  try Test.assert(stepped.effects.any?(->(effect) { effect == Core.Effect.Accepted(2, 1) }), "no Accepted")
  # The new member gets the entry at once, and so does a member that is not waiting for an answer (`c` is).
  try Test.eq(appends_to(stepped).sort, ["b", "d"])
  # Two of four are not a majority: `a` and `b` have the entry and it is not committed; `c` makes three.
  written = Core.step(leader, Core.Input.Persisted(2, 1)).node
  held = hear(written, "b", reply(1, 2))
  try Test.eq(held.commit_index, 1)
  Test.eq(hear(held, "c", reply(1, 2)).commit_index, 2)
end

def test_a_leader_takes_one_change_at_a_time_and_of_one_member() -> Result[Void]
  first = Core.step(committed(), change(four())).node
  second = Core.step(first, change(["a", "b", "c", "d", "e"]))
  try Test.eq(rejected(second), [Types.CHANGE_NOT_PERMITTED])
  try Test.eq(Log.last_index(second.node.log), 2)
  # The first is committed: the next goes in.
  written = Core.step(first, Core.Input.Persisted(2, 1)).node
  done = hear(hear(written, "b", reply(1, 2)), "c", reply(1, 2))
  try Test.eq(Core.step(done, change(["a", "b", "c", "d", "e"])).node.members.size, 5)
  # Two at once, none, a list that repeats a member or the same list are not changes of one member.
  for members in [["a", "b"], [], ["a", "b", "c", "d", "d"], four()]
    try Test.eq(rejected(Core.step(done, change(members))), [Types.ARGUMENT])
  end

  ok()
end

def edited(node: Core.Node, edit: Types.Edit) -> Core.Stepped = Core.step(node, Core.Input.Edit(edit))

# A leader makes the list of an edit from its own, and one that changes nothing says where the entry that holds it is.
def test_a_leader_plans_an_edit_from_its_own_list_and_one_that_changes_nothing_waits_for_its_entry() -> Result[Void]
  leader = committed()
  added = edited(leader, Types.Edit.Add("d", "ud"))
  try Test.assert(added.effects.any?(->(effect) { effect == Core.Effect.Accepted(2, 1) }), "no Accepted")
  d = added.node.members.select(->(member) { member.name == "d" })
  try Test.eq(d.map(->(member) { member.membership }), [Types.Membership.Promotable])
  try Test.eq(d.map(->(member) { member.uid }), ["ud"])
  try Test.eq(d.map(->(member) { member.target }), [some(2)])
  # Asked again while the entry is not committed: the same record, so it waits for that entry. The options say it is
  # committed when the log has no entry.
  try Test.eq(edited(added.node, Types.Edit.Add("d", "ud")).effects, [Core.Effect.Settled(2)])
  try Test.eq(edited(leader, Types.Edit.Remove("z")).effects, [Core.Effect.Settled(0)])
  removed = edited(leader, Types.Edit.Remove("c"))
  try Test.eq(Types.names(removed.node.members), ["a", "b"])
  # The refusals: another uid for a name, the last voter, a name or uid that is not valid, and a change that is open.
  try Test.eq(rejected(edited(added.node, Types.Edit.Add("d", "other"))), [Types.ALREADY_MEMBER])
  try Test.eq(rejected(edited(leader, Types.Edit.Add("a", "x"))), [Types.ALREADY_MEMBER])
  try Test.eq(rejected(edited(added.node, Types.Edit.Add("e", "ue"))), [Types.CHANGE_NOT_PERMITTED])
  for bad in [Types.Edit.Add("e", ""), Types.Edit.Add("e", "a b"), Types.Edit.Add("", "u"), Types.Edit.Add("e f", "u")]
    try Test.eq(rejected(edited(leader, bad)), [Types.ARGUMENT])
  end

  single = Core.recover(Cluster.config(["a"], "a", 3), 0, Cluster.fresh()).unwrap!
  alone = Core.step(single, Core.Input.Tick(single.deadline)).node
  try Test.eq(alone.role, Core.Role.Leader)
  try Test.eq(rejected(edited(alone, Types.Edit.Remove("a"))), [Types.ARGUMENT])
  Test.eq(edited(node_of("b", Cluster.fresh()), Types.Edit.Remove("c")).effects, [Core.Effect.NotLeader(none)])
end

def test_a_node_that_does_not_lead_takes_no_change() -> Result[Void]
  follower = node_of("b", Cluster.fresh())
  try Test.eq(Core.step(follower, change(four())).effects, [Core.Effect.NotLeader(none)])
  Test.eq(Types.names(Core.step(follower, change(four())).node.members), names())
end

def test_a_follower_holds_a_config_entry_when_it_is_appended_and_goes_back_when_it_is_cut() -> Result[Void]
  follower = node_of("b", Cluster.fresh())
  entry = config_entry(1, 1, four())
  append = Rpc.AppendEntries(term: 1, leader: "a", prev_index: 0, prev_term: 0, entries: [entry], leader_commit: 0)
  held = hear(follower, "a", Rpc.Message.Append(append))
  try Test.eq(Types.names(held.members), four())
  try Test.eq(held.commit_index, 0)
  # A leader of a later term has another entry there: the entry is cut, and the list is the one before.
  other = Rpc.AppendEntries(
    term: 2,
    leader: "c",
    prev_index: 0,
    prev_term: 0,
    entries: [command_entry(1, 2)],
    leader_commit: 0,
  )

  Test.eq(Types.names(hear(held, "c", Rpc.Message.Append(other)).members), names())
end

def test_a_node_that_is_not_a_member_starts_no_election_until_a_config_entry_has_it() -> Result[Void]
  learner = node_of("d", Cluster.fresh())
  try Test.eq(Types.names(learner.members), names())
  late = Core.step(learner, Core.Input.Tick(learner.deadline + 1000))
  try Test.eq(late.effects, [])
  try Test.eq(late.node.term, 0)
  try Test.assert(late.node.deadline > learner.deadline + 1000, "the timer was not moved")
  # It votes and follows the leader of a group whose members it knows, and the entry that has it makes it a voter.
  append = Rpc.AppendEntries(
    term: 1,
    leader: "a",
    prev_index: 0,
    prev_term: 0,
    entries: [config_entry(1, 1, four())],
    leader_commit: 0,
  )

  member = hear(late.node, "a", Rpc.Message.Append(append))
  try Test.eq(Types.names(member.members), four())
  asking = Core.step(member, Core.Input.Tick(member.deadline))
  try Test.eq(asking.node.term, 2)
  Test.eq(asking.effects.filter(->(effect) { effect != Core.Effect.SaveVote(2, some("d")) }).size, 3)
end

def test_the_votes_and_replies_of_a_node_that_is_not_a_member_are_not_heard_but_its_leader_is() -> Result[Void]
  follower = node_of("b", Cluster.fresh())
  asked = Core.step(follower, Core.Input.Received("z", Cluster.request(5, "z", 0, 0)))
  try Test.eq(asked.effects, [])
  try Test.eq(asked.node.term, 0)
  append = Rpc.AppendEntries(term: 1, leader: "z", prev_index: 0, prev_term: 0, entries: [], leader_commit: 0)
  heard = Core.step(follower, Core.Input.Received("z", Rpc.Message.Append(append)))
  try Test.eq(heard.node.term, 1)
  Test.eq(Core.leader(heard.node), some("z"))
end

def test_a_group_of_two_voters_may_lose_one() -> Result[Void]
  small = committed_under(Cluster.config(two(), "a", 3))
  try Test.eq(rejected(Core.step(small, change(["b"]))), [])
  stepped = Core.step(small, change(["a"]))
  try Test.eq(rejected(stepped), [])
  Test.eq(Types.names(stepped.node.members), ["a"])
end

def test_a_member_that_a_change_removes_is_left_out_of_the_commit() -> Result[Void]
  leader = Core.step(committed(), change(["a", "b"])).node
  # `c` has not answered the entry and is not needed: `a` and `b` are the group.
  written = Core.step(leader, Core.Input.Persisted(2, 1)).node
  try Test.eq(written.commit_index, 1)
  try Test.eq(hear(written, "b", reply(1, 2)).commit_index, 2)
  # It gets the log up to the change until the change commits, and then until it has said that it heard the commit, so
  # that it learns that it left and campaigns no more; after that nothing more is sent to it.
  beat = Core.step(leader, Core.Input.Tick(leader.heartbeat_at))
  try Test.eq(appends_to(beat).sort, ["b", "c"])
  committed_change = hear(written, "b", reply(1, 2))
  # Reads start rounds of their own, which the member need not answer: it answers the round of the commit.
  reading = Core.step(committed_change, Core.Input.Read(7)).node
  told = Core.step(reading, Core.Input.Tick(reading.heartbeat_at))
  try Test.eq(appends_to(told).sort, ["b", "c"])
  stale = hear(told.node, "c", reply(1, 2))
  try Test.eq(appends_to(Core.step(stale, Core.Input.Tick(stale.heartbeat_at))).sort, ["b", "c"])
  heard = Rpc.AppendReply(term: 1, success: true, match_index: 2, round: committed_change.round)
  answered = hear(told.node, "c", Rpc.Message.Appended(heard))
  Test.eq(appends_to(Core.step(answered, Core.Input.Tick(answered.heartbeat_at))), ["b"])
end

def test_a_node_comes_back_with_the_members_of_its_log_and_of_its_snapshot() -> Result[Void]
  log = Log.append(Log.empty(), [command_entry(1, 1), config_entry(2, 1, four()), command_entry(3, 1)])
  saved = Core.Saved(term: 1, voted_for: none, log: log)
  back = node_of("a", saved)
  try Test.eq(Types.names(back.members), four())
  try Test.eq(Types.names(Core.members_at(back, 1)), names())
  try Test.eq(Types.names(Core.members_at(back, 2)), four())
  # With a snapshot the list of its index is the base, and a `Config` entry after it takes over.
  held = Types.Snapshot(index: 5, term: 1, members: Types.voters(["a", "b"]), bytes: "".bytes)
  from_snapshot = Core.Saved(term: 1, voted_for: none, log: Log.based(5, 1), snapshot: some(held))
  try Test.eq(Types.names(node_of("a", from_snapshot).members), ["a", "b"])
  after = Log.append(Log.based(5, 1), [config_entry(6, 1, names())])
  Test.eq(Types.names(node_of("a", from_snapshot.with(log: after)).members), names())
end

def test_a_node_does_not_come_back_on_a_config_entry_that_holds_no_members() -> Result[Void]
  broken = Types.Entry(index: 1, term: 1, kind: Types.EntryKind.Config, data: "x".bytes)
  saved = Core.Saved(term: 1, voted_for: none, log: Log.append(Log.empty(), [broken]))
  try Test.eq(Core.recover(Cluster.config(names(), "a", 1), 0, saved).message.include?("members"), true)
  empty = Types.Snapshot(index: 1, term: 1, members: [], bytes: "".bytes)
  none_left = Core.Saved(term: 1, voted_for: none, log: Log.based(1, 1), snapshot: some(empty))
  # A snapshot with no members, as raft 0.2.0 wrote, has those of the options.
  try Test.eq(Types.names(node_of("a", none_left).members), names())
  entry = config_entry(1, 1, ["x", "y"])
  try Test.eq(Members.read(entry), ok(Types.voters(["x", "y"])))
  Test.eq(Members.read(config_entry(1, 1, [])).ok?, false)
end

def test_a_snapshot_of_the_leader_gives_the_follower_its_members() -> Result[Void]
  follower = node_of("d", Cluster.fresh())
  held = Types.Snapshot(index: 3, term: 1, members: Types.voters(four()), bytes: "state".bytes)
  install = Rpc.InstallSnapshot(
    term: 1,
    leader: "a",
    last_index: 3,
    last_term: 1,
    members: held.members,
    offset: 0,
    data: held.bytes,
    done: true,
    machine_version: 0,
  )

  Test.eq(Types.names(hear(follower, "a", Rpc.Message.Install(install)).members), four())
end

# A member that leaves no longer holds the version of the group back: the leader writes the `Version` entry in the
# step of the change, as it would once the member had answered.
def test_a_member_that_leaves_no_longer_holds_the_version_back() -> Result[Void]
  config = Cluster.config(names(), "a", 3, 64, 4_096, 262_144, 2)
  node = Core.recover(config, 0, Cluster.fresh()).unwrap!
  candidate = Core.step(node, Core.Input.Tick(node.deadline)).node
  led = hear(candidate, "b", Rpc.Message.Voted(Rpc.VoteReply(term: 1, granted: true)))
  written = Core.step(led, Core.Input.Persisted(1, 1)).node
  answer = Rpc.AppendReply(term: 1, success: true, match_index: 1, round: 0, version: 2)
  # `c` has said nothing, so the group stays at version 0 while it is a member.
  committed = hear(written, "b", Rpc.Message.Appended(answer))
  try Test.eq(Log.last_index(committed.log), 1)
  stepped = Core.step(committed, change(["a", "b"]))
  try Test.eq(Log.entry_at(stepped.node.log, 2).unwrap!.kind, Types.EntryKind.Config)
  Test.eq(Log.entry_at(stepped.node.log, 3).unwrap!.kind, Types.EntryKind.Version)
end

def learner() -> Types.Member = Types.Member(name: "d", membership: Types.Membership.NonVoter)

def requests_to(stepped: Core.Stepped) -> List[String]
  stepped.effects.flat_map(
    ->(effect) {
      case effect
        Core.Effect.Send(to, Rpc.Message.Request(_)) -> [to]
        _ -> []
      end
    },
  )
end

# A member that does not vote gets the log and holds the version of the group back, as ra's non-voters do, and counts
# in no majority: not in a commit, not in an election.
def test_a_member_that_does_not_vote_gets_the_log_and_is_not_counted_in_a_commit_or_an_election() -> Result[Void]
  stepped = Core.step(committed(), Core.Input.Change(Types.voters(names()) + [learner()]))
  try Test.eq(rejected(stepped), [])
  try Test.eq(appends_to(stepped).sort, ["b", "d"])
  # Two of the three voters are a majority, with `d` having said nothing.
  written = Core.step(stepped.node, Core.Input.Persisted(2, 1)).node
  try Test.eq(hear(written, "b", reply(1, 2)).commit_index, 2)
  # The one that does not vote and has the entry makes no majority with the leader.
  try Test.eq(hear(written, "d", reply(1, 2)).commit_index, 1)
  # A node that comes back on that log asks every member, and counts the votes of the voters only: it wins with one.
  log = Log.append(Log.empty(), [config_entry_of(1, 1, Types.voters(names()) + [learner()])])
  back = node_of("a", Core.Saved(term: 1, voted_for: none, log: log))
  asking = Core.step(back, Core.Input.Tick(back.deadline))
  try Test.eq(requests_to(asking).sort, ["b", "c", "d"])
  vote = Rpc.Message.Voted(Rpc.VoteReply(term: 2, granted: true))
  try Test.eq(hear(asking.node, "d", vote).role == Core.Role.Leader, false)
  Test.eq(hear(asking.node, "b", vote).role, Core.Role.Leader)
end

def two() -> List[String] = ["a", "b"]

def listen(node: Core.Node, from: String, message: Rpc.Message) -> Core.Stepped
  Core.step(node, Core.Input.Received(from, message))
end

def sent_to(stepped: Core.Stepped, name: String) -> List[Rpc.Message]
  stepped.effects.flat_map(
    ->(effect) {
      case effect
        Core.Effect.Send(who, message) if who == name -> [message]
        _ -> []
      end
    },
  )
end

# The disk reports the last entry that a `Persist` asks for.
def written(stepped: Core.Stepped) -> Core.Stepped
  current = stepped
  for effect in stepped.effects
    case effect
      Core.Effect.Persist(_, entries) if not entries.empty? ->
        last = entries[entries.size - 1]
        done = Core.step(current.node, Core.Input.Persisted(last.index, last.term))
        current = Core.Stepped(node: done.node, effects: current.effects + done.effects)
      _ -> current = current
    end
  end

  current
end

def feed(node: Core.Node, from: String, messages: List[Rpc.Message]) -> Core.Stepped
  current = Core.Stepped(node: node, effects: [])
  for message in messages
    next_step = written(listen(current.node, from, message))
    current = Core.Stepped(node: next_step.node, effects: current.effects + next_step.effects)
  end

  current
end

def other_of(who: String) -> String
  if who == "b"
    "c"
  else
    "b"
  end
end

# The group of `a` and `b` adds `c`: the entry reaches `c` and not `b`, `a` commits it with `c` and dies. `b` and `c`
# are two of the three members of a committed list, and `c` must be able to win the votes of `b`, which does not
# know it.
def test_the_new_voter_is_elected_by_the_old_one_that_lacks_the_entry() -> Result[Void]
  a0 = Core.recover(Cluster.config(two(), "a", 3), 0, Cluster.fresh()).unwrap!
  b = Core.recover(Cluster.config(two(), "b", 5), 0, Cluster.fresh()).unwrap!
  c = Core.recover(Cluster.config(two(), "c", 7), 0, Cluster.fresh()).unwrap!
  candidate = Core.step(a0, Core.Input.Tick(a0.deadline))
  vote = feed(b, "a", sent_to(candidate, "b"))
  led = Core.step(candidate.node, Core.Input.Received("b", sent_to(vote, "a")[0]))
  noop = feed(vote.node, "a", sent_to(led, "b"))
  leader = Core.step(
    Core.step(led.node, Core.Input.Persisted(1, 1)).node,
    Core.Input.Received("b", sent_to(noop, "a")[0]),
  )

  try Test.eq(leader.node.commit_index, 1)
  stepped = Core.step(leader.node, change(["a", "b", "c"]))
  try Test.eq(stepped.effects.any?(->(effect) { effect == Core.Effect.Accepted(2, 1) }), true)
  to_c = feed(c, "a", sent_to(stepped, "c"))
  try Test.eq(Types.names(to_c.node.members), names())
  acked = Core.step(stepped.node, Core.Input.Persisted(2, 1))
  committed_with_c = Core.step(acked.node, Core.Input.Received("c", sent_to(to_c, "a")[0]))
  try Test.eq(committed_with_c.node.commit_index, 2)
  try Test.eq(Types.names(noop.node.members), two())
  nodes: Map[String, Core.Node] = {"b": noop.node, "c": to_c.node}
  leaders = 0
  for now in 1...400
    for who in ["b", "c"]
      other = other_of(who)
      asked = written(Core.step(nodes[who], Core.Input.Tick(now)))
      nodes = nodes.put(who, asked.node)
      answered = feed(nodes[other], who, sent_to(asked, other))
      nodes = nodes.put(other, answered.node)
      counted = feed(nodes[who], other, sent_to(answered, who))
      nodes = nodes.put(who, counted.node)
      last = feed(nodes[other], who, sent_to(counted, other))
      nodes = nodes.put(other, last.node)
    end

    if nodes["b"].role == Core.Role.Leader or nodes["c"].role == Core.Role.Leader
      leaders = leaders + 1
    end
  end

  Test.assert(leaders > 0, "no leader was elected by b and c")
end

# A candidate that the node does not know is heard when its log is ahead of the node's, and not otherwise: a removed
# node, whose log stops at the change that removed it, moves no term.
def test_a_request_of_a_name_that_is_not_known_is_heard_only_from_a_log_that_is_ahead() -> Result[Void]
  log = Log.append(Log.empty(), [command_entry(1, 1), command_entry(2, 2)])
  follower = node_of("b", Core.Saved(term: 2, voted_for: none, log: log))
  for ahead in [Cluster.request(3, "z", 3, 2), Cluster.request(3, "z", 1, 3)]
    heard = Core.step(follower, Core.Input.Received("z", ahead))
    try Test.eq(heard.node.term, 3)
    try Test.eq(heard.node.voted_for, some("z"))
  end

  for behind in [Cluster.request(3, "z", 2, 2), Cluster.request(3, "z", 1, 2), Cluster.request(3, "z", 9, 1)]
    heard = Core.step(follower, Core.Input.Received("z", behind))
    try Test.eq(heard.effects, [])
    try Test.eq(heard.node.term, 2)
  end

  ok()
end

def promotable() -> Types.Member = Types.Member(name: "d", membership: Types.Membership.Promotable, target: some(2))

def committed_with(members: List[Types.Member]) -> Core.Node
  stepped = Core.step(committed(), Core.Input.Change(members))
  index = Log.last_index(stepped.node.log)
  held = Core.step(stepped.node, Core.Input.Persisted(index, 1)).node
  hear(hear(held, "b", reply(1, index)), "c", reply(1, index))
end

# One member that changes its record is one change, as promoting a member is, and the others stay as they are.
def test_a_change_is_counted_by_name_so_that_a_member_may_change_its_membership() -> Result[Void]
  with_learner = Types.voters(names()) + [promotable()]
  leader = committed_with(with_learner)
  try Test.eq(leader.members.size, 4)
  promoted = Types.voters(names()) + [Types.Member(name: "d")]
  stepped = Core.step(leader, Core.Input.Change(promoted))
  try Test.eq(rejected(stepped), [])
  try Test.eq(stepped.node.members, promoted)
  # A member that changes while another is added, or one that does not change at all, is not one change.
  try Test.eq(
    rejected(Core.step(leader, Core.Input.Change(Types.voters(names()) + [Types.Member(name: "e")]))),
    [Types.ARGUMENT],
  )

  try Test.eq(rejected(Core.step(leader, Core.Input.Change(with_learner))), [Types.ARGUMENT])
  both = [
    Types.Member(name: "a"),
    Types.Member(name: "b", membership: Types.Membership.NonVoter),
    Types.Member(name: "c"),
  ]

  Test.eq(rejected(Core.step(leader, Core.Input.Change(both + [Types.Member(name: "d")]))), [Types.ARGUMENT])
end

def test_a_refused_change_says_what_is_wrong_with_it() -> Result[Void]
  leader = committed()
  twice = Members.permitted(leader, Types.voters(["a", "b", "c", "c"]))
  try Test.eq(twice.message.include?("each name once"), true)
  none_voting = Members.permitted(leader, [Types.Member(name: "a", membership: Types.Membership.NonVoter)])
  try Test.eq(none_voting.message.include?("a voter"), true)
  two_at_once = Members.permitted(leader, Types.voters(["a", "b"]) + Types.voters(["d", "e"]))
  try Test.eq(two_at_once.message.include?("one member"), true)
  Test.eq(Members.permitted(leader, Types.voters(four())).ok?, true)
end

def test_a_message_with_members_that_no_group_has_is_not_heard() -> Result[Void]
  follower = node_of("b", Cluster.fresh())
  broken = Types.Entry(index: 1, term: 5, kind: Types.EntryKind.Config, data: "x".bytes)
  append = Rpc.AppendEntries(term: 5, leader: "a", prev_index: 0, prev_term: 0, entries: [broken], leader_commit: 0)
  heard = Core.step(follower, Core.Input.Received("a", Rpc.Message.Append(append)))
  try Test.eq(heard.effects, [])
  try Test.eq(heard.node.term, 0)
  install = Rpc.InstallSnapshot(
    term: 5,
    leader: "a",
    last_index: 3,
    last_term: 5,
    members: Types.voters(["a", "a"]),
    offset: 0,
    data: "state".bytes,
    done: true,
    machine_version: 0,
  )

  installed = Core.step(follower, Core.Input.Received("a", Rpc.Message.Install(install)))
  try Test.eq(installed.effects, [])
  try Test.eq(installed.node.term, 0)
  # What a node loads is refused the same way.
  held = Types.Snapshot(index: 1, term: 1, members: Types.voters(["a", "a"]), bytes: "".bytes)
  saved = Core.Saved(term: 1, voted_for: none, log: Log.based(1, 1), snapshot: some(held))
  Test.eq(Core.recover(Cluster.config(names(), "a", 1), 0, saved).message.include?("members"), true)
end

# The snapshot of an index holds the members of that index even when the leader has an entry of a change after it.
def test_a_snapshot_below_an_uncommitted_change_keeps_the_old_members_and_the_node_the_new_ones() -> Result[Void]
  config = Cluster.config(names(), "a", 3, 64, 1)
  node = Core.recover(config, 0, Cluster.fresh()).unwrap!
  candidate = Core.step(node, Core.Input.Tick(node.deadline)).node
  led = hear(candidate, "b", Rpc.Message.Voted(Rpc.VoteReply(term: 1, granted: true)))
  proposed = Core.step(Core.step(led, Core.Input.Persisted(1, 1)).node, Core.Input.Propose(Cluster.command(2)))
  both = hear(hear(Core.step(proposed.node, Core.Input.Persisted(2, 1)).node, "b", reply(1, 2)), "c", reply(1, 2))
  try Test.eq(both.commit_index, 2)
  grown = Core.step(both, change(four())).node
  try Test.eq(Log.entry_at(grown.log, 3).unwrap!.kind, Types.EntryKind.Config)
  try Test.eq(grown.commit_index, 2)
  members = Core.members_at(grown, 2)
  try Test.eq(Types.names(members), names())
  snapshot = Types.Snapshot(index: 2, term: 1, members: members, bytes: "state".bytes)
  taken = Core.step(grown, Core.Input.Snapshotted(snapshot)).node
  try Test.eq(taken.snapshot, some(snapshot))
  try Test.eq(Types.names(taken.members), four())
  try Test.eq(Types.names(Core.members_at(taken, 2)), names())
  Test.eq(Types.names(Core.members_at(taken, 3)), four())
end

# A frame that leaves a chunk of a snapshot less than an eighth of `max_bytes` would make a member's snapshot take
# eight times the round trips or never end: the leader does not start the change.
def test_a_leader_takes_no_change_whose_members_leave_less_than_an_eighth_of_max_bytes_for_a_chunk() -> Result[Void]
  fits = try Rpc.install_overhead("g", "a", Types.voters(four()))
  base = Cluster.config(names(), "a", 3).with(group: "g", max_bytes: 800)
  tight = base.with(frame_bytes: fits + 99)
  try Test.eq(rejected(Core.step(committed_under(tight), change(four()))), [Types.TOO_LARGE])
  roomy = base.with(frame_bytes: fits + 100)
  Test.eq(rejected(Core.step(committed_under(roomy), change(four()))), [])
end

# A vote outlives the member it was for: the entries that held it are gone with the snapshot.
def test_a_node_comes_back_with_a_vote_for_a_member_that_left() -> Result[Void]
  held = Types.Snapshot(index: 3, term: 1, members: Types.voters(names()), bytes: "".bytes)
  saved = Core.Saved(term: 2, voted_for: some("d"), log: Log.based(3, 1), snapshot: some(held))
  back = try Core.recover(Cluster.config(names(), "a", 3), 0, saved)
  Test.eq(back.voted_for, some("d"))
end

def test_a_leader_ignores_a_candidate_that_it_does_not_know_even_when_its_log_is_ahead() -> Result[Void]
  leader = committed()
  heard = Core.step(leader, Core.Input.Received("z", Cluster.request(9, "z", 9, 1)))
  try Test.eq(heard.effects, [])
  try Test.eq(heard.node.term, 1)
  # A voter that it knows is heard, as always.
  Test.eq(Core.step(leader, Core.Input.Received("b", Cluster.request(9, "b", 9, 1))).node.term, 9)
end

def test_a_member_that_does_not_vote_grants_no_vote() -> Result[Void]
  log = Log.append(Log.empty(), [config_entry_of(1, 1, Types.voters(names()) + [learner()])])
  learner = node_of("d", Core.Saved(term: 1, voted_for: none, log: log))
  asked = Core.step(learner, Core.Input.Received("a", Cluster.request(2, "a", 1, 1)))
  try Test.eq(asked.node.term, 2)
  try Test.eq(asked.node.voted_for, none)
  try Test.eq(sent_to(asked, "a"), [Rpc.Message.Voted(Rpc.VoteReply(term: 2, granted: false))])
  # A candidate whose log is ahead may have the entry that makes the member a voter, and needs its vote.
  ahead = Core.step(learner, Core.Input.Received("a", Cluster.request(2, "a", 2, 1)))
  Test.eq(sent_to(ahead, "a"), [Rpc.Message.Voted(Rpc.VoteReply(term: 2, granted: true))])
end

# A node that no list has yet may be a voter by an entry that it has not got: the leader that wrote the entry and
# crashed needs its vote to be elected again.
def test_a_node_that_is_in_no_list_yet_still_grants_its_vote() -> Result[Void]
  joining = node_of("d", Cluster.fresh())
  asked = Core.step(joining, Core.Input.Received("a", Cluster.request(1, "a", 0, 0)))
  try Test.eq(asked.node.voted_for, some("a"))
  Test.eq(sent_to(asked, "a"), [Rpc.Message.Voted(Rpc.VoteReply(term: 1, granted: true))])
end

def joining() -> Types.Member = Types.Member(name: "d", membership: Types.Membership.Promotable)

def with_joining() -> List[Types.Member] = Types.voters(names()) + [joining()]

def reply_with(match: Int, version: Int) -> Rpc.Message
  Rpc.Message.Appended(Rpc.AppendReply(term: 1, success: true, match_index: match, round: 0, version: version))
end

# `a` led term 1 with the no-op committed, and `d` is added as a member that is to catch up: its entry is at 2.
def adding() -> Core.Stepped = Core.step(committed(), Core.Input.Change(with_joining()))

def config_entries(node: Core.Node) -> Int = Log.of_kind(node.log, Types.EntryKind.Config).size

def test_a_member_added_as_promotable_gets_the_index_of_its_entry_as_target_and_counts_in_no_majority() -> Result[Void]
  added = adding()
  try Test.eq(rejected(added), [])
  try Test.eq(added.node.members[3], Types.Member(name: "d", membership: Types.Membership.Promotable, target: some(2)))
  # It has the entry and is not a voter: the leader and `b` commit it, the leader and `d` do not.
  written = Core.step(added.node, Core.Input.Persisted(2, 1)).node
  try Test.eq(hear(written, "d", reply_with(2, 0)).commit_index, 1)
  Test.eq(hear(written, "b", reply(1, 2)).commit_index, 2)
end

def test_a_member_altered_to_promotable_gets_a_target_too_and_a_target_below_one_is_refused() -> Result[Void]
  leader = committed()
  slow = Types.Member(name: "c", membership: Types.Membership.Promotable)
  altered = Core.step(leader, Core.Input.Change([Types.Member(name: "a"), Types.Member(name: "b"), slow]))
  try Test.eq(rejected(altered), [])
  try Test.eq(altered.node.members[2].target, some(2))
  refused = Core.step(
    leader,
    Core.Input.Change([Types.Member(name: "a"), Types.Member(name: "b"), slow.with(target: some(0))]),
  )

  Test.eq(rejected(refused), [Types.ARGUMENT])
end

def test_a_promotable_becomes_a_voter_when_its_match_reaches_the_target_and_not_before() -> Result[Void]
  written = Core.step(adding().node, Core.Input.Persisted(2, 1)).node
  caught = hear(written, "b", reply(1, 2))
  try Test.eq(caught.commit_index, 2)
  behind = hear(caught, "d", reply_with(1, 0))
  try Test.eq(config_entries(behind), 1)
  try Test.eq(Invariants.voter_named?(behind.members, "d"), false)
  stepped = listen(caught, "d", reply_with(2, 0))
  try Test.eq(Invariants.voter_named?(stepped.node.members, "d"), true)
  try Test.eq(Log.entry_at(stepped.node.log, 3).unwrap!.kind, Types.EntryKind.Config)
  # The new entry is in force for the leader and goes to the members that wait for nothing (`c` has not answered yet).
  try Test.eq(appends_to(stepped).sort, ["b", "d"])
  try Test.eq(stepped.node.members[3].target, some(2))
  # It is one change: with `d` a voter, a majority of the four is three.
  held = hear(Core.step(stepped.node, Core.Input.Persisted(3, 1)).node, "b", reply(1, 3))
  try Test.eq(held.commit_index, 2)
  Test.eq(hear(held, "d", reply_with(3, 0)).commit_index, 3)
end

def test_a_promotion_waits_for_the_change_that_is_not_committed_and_the_next_commit_makes_it() -> Result[Void]
  written = Core.step(adding().node, Core.Input.Persisted(2, 1)).node
  early = hear(written, "d", reply_with(2, 0))
  try Test.eq(config_entries(early), 1)
  try Test.eq(Invariants.voter_named?(early.members, "d"), false)
  Test.eq(Invariants.voter_named?(hear(early, "b", reply(1, 2)).members, "d"), true)
end

def test_a_promotable_whose_machine_is_older_than_the_group_is_never_promoted() -> Result[Void]
  written = Core.step(adding().node, Core.Input.Persisted(2, 1)).node
  caught = hear(written, "b", reply(1, 2)).with(logged_version: 2)
  old = hear(caught, "d", reply_with(2, 1))
  try Test.eq(Invariants.voter_named?(old.members, "d"), false)
  try Test.eq(config_entries(old), 1)
  try Test.eq(Core.outdated(old), ["d"])
  try Test.eq(Core.blocked(old), [Types.Blocked(name: "d", why: Types.Blocker.OlderMachine)])
  try Test.eq(Core.status(old, 0, 0).blocked, Core.blocked(old))
  newer = hear(old, "d", reply_with(2, 2))
  try Test.eq(Invariants.voter_named?(newer.members, "d"), true)
  try Test.eq(Core.outdated(newer), [])
  # A promotion that does not fit is named too: here the limit is lowered after the member caught up.
  small = hear(caught.with(config: caught.config.with(max_bytes: 10)), "d", reply_with(2, 3))
  Test.eq(Core.blocked(small), [Types.Blocked(name: "d", why: Types.Blocker.TooLarge)])
end

def versions_in(node: Core.Node) -> Int = Log.of_kind(node.log, Types.EntryKind.Version).size

# A member that is not a voter yet applies the log all the same: the group does not raise its version until it has said
# what its machine supports, as it would end on the first entry that it does not.
def test_the_version_of_the_group_waits_for_a_member_that_is_not_a_voter_and_has_not_answered() -> Result[Void]
  leader = Core.step(adding().node, Core.Input.Persisted(2, 1)).node
  newer = leader.with(config: leader.config.with(version: 2))
  heard = hear(hear(newer, "b", reply_with(2, 2)), "c", reply_with(2, 2))
  try Test.eq(versions_in(heard), 0)
  Test.eq(versions_in(hear(heard, "d", reply_with(2, 2))), 1)
end

def caught(target: Int) -> Core.Progress
  Core.Progress(next_index: target + 1, match_index: target, version: some(Types.MACHINE_VERSION))
end

# Two members have the log up to their targets: the first goes in with the commit, the second with the next one, as one
# change at a time. (The change of each has the same size, so a refusal by size is always for both: the loop that
# skips a refused one is for a rule that would tell them apart.)
def test_members_that_have_caught_up_are_promoted_one_change_at_a_time() -> Result[Void]
  d = Types.Member(name: "d", membership: Types.Membership.Promotable, target: some(1))
  e = Types.Member(name: "e", membership: Types.Membership.Promotable, target: some(1))
  leader = Core.step(committed(), Core.Input.Propose(Cluster.command(2))).node
  held = leader.with(
    members: Types.voters(names()) + [d, e],
    progress: leader.progress.put("d", caught(1)).put("e", caught(1)),
  )

  try Test.eq(Core.blocked(held), [])
  written = Core.step(held, Core.Input.Persisted(2, 1)).node
  first = hear(written, "b", reply(1, 2))
  try Test.eq(Invariants.voter_named?(first.members, "d"), true)
  try Test.eq(Invariants.voter_named?(first.members, "e"), false)
  next_write = Core.step(first, Core.Input.Persisted(3, 1)).node
  second = hear(hear(next_write, "b", reply(1, 3)), "c", reply(1, 3))
  Test.eq(Invariants.voter_named?(second.members, "e"), true)
end

def test_a_leader_that_removes_itself_leads_until_the_change_commits_and_then_steps_down() -> Result[Void]
  removing = Core.step(committed(), change(["b", "c"]))
  try Test.eq(rejected(removing), [])
  leader = removing.node
  try Test.eq(leader.role, Core.Role.Leader)
  beat = Core.step(leader, Core.Input.Tick(leader.heartbeat_at))
  try Test.eq(appends_to(beat).sort, ["b", "c"])
  # It is no voter of the new list, so its own disk is no part of the majority of `b` and `c`.
  written = Core.step(leader, Core.Input.Persisted(2, 1)).node
  held = hear(written, "b", reply(1, 2))
  try Test.eq(held.commit_index, 1)
  try Test.eq(held.role, Core.Role.Leader)
  done = listen(held, "c", reply(1, 2))
  try Test.eq(done.node.commit_index, 2)
  try Test.eq(done.node.role, Core.Role.Follower(none))
  # What the commit applies is answered before the leader says that it is deposed.
  names = done.effects.map(
    ->(effect) {
      case effect
        Core.Effect.Apply(_) -> "apply"
        Core.Effect.Deposed -> "deposed"
        _ -> "other"
      end
    },
  )

  try Test.eq(names, ["apply", "deposed", "other"])
  try Test.eq(done.effects[done.effects.size - 1], Core.Effect.SaveCommit(2, true))
  # It is no member any more and starts no election.
  Test.eq(Core.step(done.node, Core.Input.Tick(done.node.deadline)).effects, [])
end

# An entry after the change is on its way to a member that has not got it: the leader that retires sends it nothing.
def test_a_leader_that_retires_sends_no_more_entries_in_the_step_that_commits_its_removal() -> Result[Void]
  removing = Core.step(committed(), change(["b", "c"])).node
  proposed = Core.step(removing, Core.Input.Propose(Cluster.command(3))).node
  held = hear(proposed, "b", reply(1, 2))
  done = listen(held, "c", reply(1, 2))
  try Test.eq(done.node.role, Core.Role.Follower(none))
  try Test.eq(appends_to(done), [])
  Test.eq(done.node.progress.keys, [])
end

def installs_to(stepped: Core.Stepped, name: String) -> Int
  sent_to(stepped, name).select(
    ->(message) {
      case message
        Rpc.Message.Install(_) -> true
        _ -> false
      end
    },
  ).size
end

# `c` left by the entry at 2 and needs entries that a snapshot at `index` replaced.
def beat_after_snapshot(index: Int) -> Core.Stepped
  removing = Core.step(committed(), change(["a", "b"])).node
  proposed = Core.step(removing, Core.Input.Propose(Cluster.command(3))).node
  snapshot = Types.Snapshot(index: index, term: 1, members: Types.voters(["a", "b"]), bytes: "".bytes)
  behind = proposed.progress["c"].with(next_index: 1, inflight: false)
  compacted = proposed.with(
    snapshot: some(snapshot),
    log: Log.compact(proposed.log, index, 1),
    progress: proposed.progress.put("c", behind),
  )

  Core.step(compacted, Core.Input.Tick(compacted.heartbeat_at))
end

# What a snapshot holds after the entry that removes a member may be a version that its machine does not support.
def test_a_member_that_left_gets_a_snapshot_of_the_state_up_to_its_removal_and_not_of_a_later_one() -> Result[Void]
  try Test.eq(installs_to(beat_after_snapshot(2), "c"), 1)
  try Test.eq(installs_to(beat_after_snapshot(3), "c"), 0)
  Test.eq(appends_to(beat_after_snapshot(3)).include?("c"), false)
end

def test_a_leader_of_a_group_that_removes_its_leader_confirms_reads_with_the_new_voters() -> Result[Void]
  leader = Core.step(committed(), change(["b", "c"])).node
  asked = Core.step(leader, Core.Input.Read(1))
  try Test.eq(sent_to(asked, "b").size, 1)
  ready = listen(
    asked.node,
    "b",
    Rpc.Message.Appended(Rpc.AppendReply(term: 1, success: true, match_index: 1, round: 1)),
  )

  try Test.eq(ready.effects.any?(->(effect) { effect == Core.Effect.ReadReady(1, 1) }), false)
  more = listen(
    ready.node,
    "c",
    Rpc.Message.Appended(Rpc.AppendReply(term: 1, success: true, match_index: 1, round: 1)),
  )

  Test.eq(more.effects.any?(->(effect) { effect == Core.Effect.ReadReady(1, 1) }), true)
end

# A leader that does not know a member that the uncommitted entry removes sends it the log all the same.
def test_a_leader_that_inherits_an_uncommitted_removal_sends_the_log_to_the_member_it_removes() -> Result[Void]
  log = Log.append(Log.empty(), [config_entry(1, 1, ["a", "b"])])
  back = node_of("a", Core.Saved(term: 1, voted_for: none, log: log))
  asking = Core.step(back, Core.Input.Tick(back.deadline))
  led = listen(asking.node, "b", Rpc.Message.Voted(Rpc.VoteReply(term: 2, granted: true)))
  try Test.eq(led.node.role, Core.Role.Leader)
  Test.eq(appends_to(led).sort, ["b", "c"])
end

def entries_to(stepped: Core.Stepped, name: String) -> List[Int]
  sent_to(stepped, name).flat_map(
    ->(message) {
      case message
        Rpc.Message.Append(append) -> append.entries.map(->(entry) { entry.index })
        _ -> []
      end
    },
  )
end

def leads_on(entries: List[Types.Entry]) -> Core.Stepped
  back = node_of("a", Core.Saved(term: 1, voted_for: none, log: Log.append(Log.empty(), entries)))
  asking = Core.step(back, Core.Input.Tick(back.deadline))
  listen(asking.node, "b", Rpc.Message.Voted(Rpc.VoteReply(term: 2, granted: true)))
end

# A leader that has not learned the commit of an older change (after a restart it knows none) holds two entries that
# are not committed: the member that the second removes gets the log up to the second, not up to the first.
def test_a_new_leader_sends_a_member_the_log_up_to_the_entry_that_removes_it_and_not_to_an_older_change() -> Result[Void]
  led = leads_on([config_entry(1, 1, four()), command_entry(2, 1), config_entry(3, 1, ["a", "b", "d"])])
  try Test.eq(led.node.role, Core.Role.Leader)
  try Test.eq(led.node.progress["c"].leaves_at, 3)
  try Test.eq(led.node.progress["d"].leaves_at, 0)
  refusal = Rpc.Message.Appended(Rpc.AppendReply(term: 2, success: false, match_index: 0, round: 0))
  try Test.eq(entries_to(listen(led.node, "c", refusal), "c"), [1, 2, 3])
  # A member that an open entry removes and a later one adds back is not leaving.
  back = leads_on([config_entry(1, 1, ["a", "b"]), config_entry(2, 1, names())])
  Test.eq(back.node.progress["c"].leaves_at, 0)
end

# `c` had the log up to 1, was removed, and never answered since: the leader still holds what it knew of it. A node of
# that name that is added again may be on an empty disk, so nothing of the old one is kept.
def test_a_member_that_is_added_again_starts_from_nothing_whatever_was_known_of_the_one_that_left() -> Result[Void]
  matched = hear(committed(), "c", reply(1, 1))
  removing = Core.step(matched, change(["a", "b"])).node
  removed = hear(Core.step(removing, Core.Input.Persisted(2, 1)).node, "b", reply(1, 2))
  try Test.eq(removed.commit_index, 2)
  try Test.eq(removed.progress["c"].match_index, 1)
  try Test.assert(removed.progress["c"].farewell > 0, "the leader does not wait for the member that left")
  added = Core.step(removed, change(names()))
  try Test.eq(rejected(added), [])
  known = added.node.progress["c"]
  try Test.eq([known.match_index, known.next_index, known.farewell, known.acked_round], [0, 1, 0, 0])
  try Test.eq(known.version, none)
  Test.eq(entries_to(added, "c"), [1, 2, 3])
end

def removed_by(leader_commit: Int) -> Core.Node
  follower = node_of("c", Cluster.fresh())
  entry = config_entry(1, 1, ["a", "b"])
  append = Rpc.AppendEntries(
    term: 1,
    leader: "a",
    prev_index: 0,
    prev_term: 0,
    entries: [entry],
    leader_commit: leader_commit,
  )

  heard = Core.step(follower, Core.Input.Received("a", Rpc.Message.Append(append))).node
  Core.step(heard, Core.Input.Persisted(1, 1)).node
end

def test_a_member_that_a_committed_entry_removes_starts_no_election() -> Result[Void]
  heard = removed_by(1)
  try Test.eq(Types.names(heard.members), ["a", "b"])
  Test.eq(requests_to(Core.step(heard, Core.Input.Tick(heard.deadline))), [])
end

# The leader may have crashed with the entry on this member only: the group needs it until the entry commits.
def test_a_member_that_an_uncommitted_entry_removes_campaigns_with_the_votes_of_the_voters_that_stay() -> Result[Void]
  heard = removed_by(0)
  asked = Core.step(heard, Core.Input.Tick(heard.deadline))
  try Test.eq(requests_to(asked).sort, ["a", "b"])
  try Test.eq(asked.node.role, Core.Role.Candidate([]))
  vote = Rpc.Message.Voted(Rpc.VoteReply(term: 2, granted: true))
  one = listen(asked.node, "a", vote)
  try Test.eq(one.node.role, Core.Role.Candidate(["a"]))
  two = listen(one.node, "b", vote)
  try Test.eq(two.node.role, Core.Role.Leader)
  # It leads until the entry commits, and then it steps down like a leader that removed itself.
  written = Core.step(two.node, Core.Input.Persisted(2, 2)).node
  try Test.eq(written.commit_index, 0)
  held = hear(written, "a", reply(2, 2))
  try Test.eq(held.commit_index, 0)
  done = hear(held, "b", reply(2, 2))
  try Test.eq(done.commit_index, 2)
  Test.eq(done.role, Core.Role.Follower(none))
end

def hears_entries(entries: List[Types.Entry], leader_commit: Int) -> Core.Node
  append = Rpc.AppendEntries(
    term: 1,
    leader: "a",
    prev_index: 0,
    prev_term: 0,
    entries: entries,
    leader_commit: leader_commit,
  )

  heard = Core.step(node_of("c", Cluster.fresh()), Core.Input.Received("a", Rpc.Message.Append(append))).node
  Core.step(heard, Core.Input.Persisted(entries.size, 1)).node
end

# Only a voter may be needed for a majority: a member that was catching up when an entry removed it asks for no vote,
# and a voter that an entry that is not committed makes a member that does not vote asks, as one that it removes.
def test_a_node_campaigns_for_an_uncommitted_entry_only_when_the_entry_took_it_out_of_the_voters() -> Result[Void]
  catching = Types.voters(["a", "b"]) + [Types.Member(name: "c", membership: Types.Membership.Promotable)]
  never = hears_entries([config_entry_of(1, 1, catching), config_entry(2, 1, ["a", "b"])], 1)
  try Test.eq(Types.names(never.members), ["a", "b"])
  try Test.eq(requests_to(Core.step(never, Core.Input.Tick(never.deadline))), [])
  learning = Types.voters(["a", "b"]) + [Types.Member(name: "c", membership: Types.Membership.NonVoter)]
  demoted = hears_entries([config_entry_of(1, 1, learning)], 0)
  asked = Core.step(demoted, Core.Input.Tick(demoted.deadline))
  try Test.eq(requests_to(asked).sort, ["a", "b"])
  Test.eq(asked.node.role, Core.Role.Candidate([]))
end

# A node whose storage kept no commit index (a kill in the last second, or a storage that keeps none) that restarts
# on a log whose last `Config` entry removes it takes the entry for one that is not committed. The group is not moved
# by it: a node whose log is not ahead is not heard.
def test_a_member_that_its_log_removes_campaigns_again_after_a_restart_and_the_group_does_not_hear_it() -> Result[Void]
  removed = Log.append(Log.empty(), [command_entry(1, 1), config_entry(2, 1, ["a", "b"])])
  back = node_of("c", Core.Saved(term: 1, voted_for: none, log: removed))
  try Test.eq(Types.names(back.members), ["a", "b"])
  asked = Core.step(back, Core.Input.Tick(back.deadline))
  try Test.eq(requests_to(asked).sort, ["a", "b"])
  request = Cluster.request(asked.node.term, "c", 2, 1)
  same = node_of("a", Core.Saved(term: 1, voted_for: none, log: removed))
  ignored = Core.step(same, Core.Input.Received("c", request))
  try Test.eq(ignored.effects, [])
  try Test.eq(ignored.node.term, 1)
  shorter = node_of("a", Core.Saved(term: 1, voted_for: none, log: Log.append(Log.empty(), [command_entry(1, 1)])))
  Test.eq(Core.step(shorter, Core.Input.Received("c", request)).node.term, asked.node.term)
end

def joining_config() -> Core.Config = Cluster.config(["d"], "d", 3).with(joining: true)

def test_a_node_that_is_joining_does_not_elect_itself_from_its_own_options() -> Result[Void]
  group_of_one = Core.recover(Cluster.config(["d"], "d", 3), 0, Cluster.fresh()).unwrap!
  try Test.eq(Core.step(group_of_one, Core.Input.Tick(group_of_one.deadline)).node.role, Core.Role.Leader)
  joining = Core.recover(joining_config(), 0, Cluster.fresh()).unwrap!
  try Test.eq(joining.members, [])
  asked = Core.step(joining, Core.Input.Tick(joining.deadline))
  try Test.eq(asked.node.role, Core.Role.Follower(none))
  try Test.eq(asked.effects, [])
  # The group that it joins lists it, as a member that catches up and then as a voter, and it campaigns only as one.
  entry = config_entry_of(
    1,
    1,
    [Types.Member(name: "a"), Types.Member(name: "d", membership: Types.Membership.Promotable)],
  )

  append = Rpc.AppendEntries(term: 1, leader: "a", prev_index: 0, prev_term: 0, entries: [entry], leader_commit: 0)
  held = Core.step(joining, Core.Input.Received("a", Rpc.Message.Append(append))).node
  try Test.eq(Core.step(held, Core.Input.Tick(held.deadline)).effects, [])
  voter = Log.append(Log.empty(), [config_entry(1, 1, ["a", "d"])])
  back = Core.recover(joining_config(), 0, Core.Saved(term: 1, voted_for: none, log: voter)).unwrap!
  Test.eq(requests_to(Core.step(back, Core.Input.Tick(back.deadline))), ["a"])
end

# The state of packages#523 with a, b, c as the committed voters: `d` was added as a member that catches up (entry 2),
# and has the no-op of term 2 that a leader that is gone wrote after it; `a` holds an entry of term 1 that makes `d` a
# voter, and `b` has only the entries up to the addition.
def stray(record: String = "", uid: String = "") -> Core.Node
  added = config_entry_of(2, 1, Types.voters(names()) + [joining().with(uid: record)])
  log = Log.append(Log.empty(), [Cluster.noop(1, 1), added, Cluster.noop(3, 2)])
  Core.recover(Cluster.config(names(), "d", 3, uid: uid), 0, Core.Saved(term: 2, voted_for: none, log: log)).unwrap!
end

def behind(me: String, promoted: Bool) -> Core.Node
  entries = [Cluster.noop(1, 1), config_entry_of(2, 1, Types.voters(names()) + [joining()])]
  node_of(me, Core.Saved(term: 1, voted_for: none, log: Log.append(Log.empty(), entries + promotion(promoted))))
end

def promotion(promoted: Bool) -> List[Types.Entry]
  if promoted
    [config_entry(3, 1, four())]
  else
    []
  end
end

def test_a_member_that_does_not_vote_and_has_the_longest_log_is_elected_by_the_voters_and_steps_down_when_it_commits() -> Result[Void]
  d = stray()
  try Test.eq(requests_to(Core.step(d, Core.Input.Tick(d.deadline))), [])
  # `b` asks for votes with a log that is behind: it is refused, and then `d` is the node that may win.
  refused = listen(d, "b", Cluster.request(3, "b", 2, 1))
  try Test.eq(sent_to(refused, "b"), [Rpc.Message.Voted(Rpc.VoteReply(term: 3, granted: false))])
  asked = Core.step(refused.node, Core.Input.Tick(refused.node.deadline))
  try Test.eq(requests_to(asked).sort, ["a", "b", "c"])
  try Test.eq(asked.node.role, Core.Role.Candidate([]))
  try Test.eq(asked.node.term, 4)
  request = sent_to(asked, "a")[0]
  # `a` has `d` in its voters and `b` has it out of them: both hear it, and grant it as its log is ahead of theirs.
  from_a = listen(behind("a", true), "d", request)
  from_b = listen(behind("b", false), "d", request)
  try Test.eq(sent_to(from_a, "d"), [Rpc.Message.Voted(Rpc.VoteReply(term: 4, granted: true))])
  try Test.eq(sent_to(from_b, "d"), sent_to(from_a, "d"))
  one = listen(asked.node, "a", sent_to(from_a, "d")[0])
  try Test.eq(one.node.role, Core.Role.Candidate(["a"]))
  led = listen(one.node, "b", sent_to(from_b, "d")[0])
  try Test.eq(led.node.role, Core.Role.Leader)
  # It leads until an entry of its term is committed by the voters of its list, and does not count itself.
  written = Core.step(led.node, Core.Input.Persisted(4, 4)).node
  first = hear(written, "a", reply(4, 4))
  try Test.eq(first.role, Core.Role.Leader)
  try Test.eq(first.commit_index, 0)
  done = Core.step(first, Core.Input.Received("b", reply(4, 4)))
  try Test.eq(done.node.commit_index, 4)
  try Test.eq(done.node.role, Core.Role.Follower(none))
  try Test.eq(done.node.outpaced, false)
  Test.eq(done.effects.include?(Core.Effect.Deposed), true)
end

def test_a_member_that_does_not_vote_asks_for_votes_only_after_refusing_a_voter_whose_log_is_behind_its_own() -> Result[Void]
  d = stray()
  # A request that is not behind is no cause (a member that does not vote grants it only when it is ahead), one of a
  # name that is no voter is not heard, and a stale one is refused.
  ahead = listen(d, "b", Cluster.request(3, "b", 4, 2))
  try Test.eq(sent_to(ahead, "b"), [Rpc.Message.Voted(Rpc.VoteReply(term: 3, granted: true))])
  level = listen(d, "b", Cluster.request(3, "b", 3, 2))
  try Test.eq(level.node.outpaced, false)
  try Test.eq(requests_to(Core.step(level.node, Core.Input.Tick(level.node.deadline))), [])
  try Test.eq(listen(d, "z", Cluster.request(3, "z", 2, 1)).node.outpaced, false)
  try Test.eq(listen(d, "b", Cluster.request(1, "b", 2, 1)).node.outpaced, false)
  refused = listen(d, "b", Cluster.request(3, "b", 2, 1)).node
  try Test.eq(refused.outpaced, true)
  # A flagged node that hears a higher term and refuses nobody (it grants a request ahead of its log) loses the leave.
  higher = listen(refused, "c", Cluster.request(4, "c", 4, 2))
  try Test.eq(sent_to(higher, "c"), [Rpc.Message.Voted(Rpc.VoteReply(term: 4, granted: true))])
  try Test.eq(higher.node.outpaced, false)
  try Test.eq(requests_to(Core.step(higher.node, Core.Input.Tick(higher.node.deadline))), [])
  # The leave is for one election, and ends with the leader that it hears, and with a restart.
  once = Core.step(refused, Core.Input.Tick(refused.deadline)).node
  try Test.eq(once.outpaced, false)
  try Test.eq(requests_to(Core.step(once, Core.Input.Tick(once.deadline))), [])
  append = Rpc.AppendEntries(term: 3, leader: "a", prev_index: 0, prev_term: 0, entries: [], leader_commit: 0)
  followed = hear(refused, "a", Rpc.Message.Append(append))
  try Test.eq(followed.outpaced, false)
  try Test.eq(requests_to(Core.step(followed, Core.Input.Tick(followed.deadline))), [])
  install = Rpc.InstallSnapshot(
    term: 3,
    leader: "a",
    last_index: 0,
    last_term: 0,
    members: [],
    offset: 0,
    data: "".bytes,
    done: true,
  )

  try Test.eq(hear(refused, "a", Rpc.Message.Install(install)).outpaced, false)
  # A voter that refuses a log behind its own is no cause, and the member that a committed entry made a learner asks no
  # vote.
  voter = listen(behind("a", false), "b", Cluster.request(2, "b", 1, 1))
  try Test.eq(sent_to(voter, "b"), [Rpc.Message.Voted(Rpc.VoteReply(term: 2, granted: false))])
  try Test.eq(voter.node.outpaced, false)
  demoted = hears_entries(
    [
      config_entry_of(
        1,
        1,
        Types.voters(["a", "b"]) + [Types.Member(name: "c", membership: Types.Membership.NonVoter)],
      ),
    ],
    1,
  )

  try Test.eq(requests_to(Core.step(demoted, Core.Input.Tick(demoted.deadline))), [])
  back = Core.recover(Cluster.config(names(), "d", 3), 0, Core.saved(refused)).unwrap!
  try Test.eq(requests_to(Core.step(back, Core.Input.Tick(back.deadline))), [])
  # A node that holds the record of other data under its name is not that member: it asks for nothing.
  other = stray(record: "x", uid: "u")
  asked = listen(other, "b", Cluster.request(3, "b", 2, 1)).node
  Test.eq(requests_to(Core.step(asked, Core.Input.Tick(asked.deadline))), [])
end

# The entries that list `d` as a member that catches up are committed on `d` (the open change held it as a leader
# in the
# test above): it retires when an entry of its own term is, and not at an ack or a write before.
def test_a_member_that_does_not_vote_retires_only_when_an_entry_of_its_term_is_committed() -> Result[Void]
  entries = [Cluster.noop(1, 1), config_entry_of(2, 1, Types.voters(names()) + [joining()])]
  append = Rpc.AppendEntries(term: 1, leader: "a", prev_index: 0, prev_term: 0, entries: entries, leader_commit: 2)
  heard = Core.step(node_of("d", Cluster.fresh()), Core.Input.Received("a", Rpc.Message.Append(append))).node
  d = Core.step(heard, Core.Input.Persisted(2, 1)).node
  try Test.eq(d.commit_index, 2)
  refused = listen(d, "b", Cluster.request(2, "b", 1, 1)).node
  asked = Core.step(refused, Core.Input.Tick(refused.deadline)).node
  vote = Rpc.Message.Voted(Rpc.VoteReply(term: 3, granted: true))
  led = listen(listen(asked, "a", vote).node, "b", vote).node
  try Test.eq(led.role, Core.Role.Leader)
  try Test.eq(Log.last_term(led.log), 3)
  written = Core.step(led, Core.Input.Persisted(3, 3)).node
  try Test.eq(written.role, Core.Role.Leader)
  first = hear(written, "a", reply(3, 3))
  try Test.eq(first.role, Core.Role.Leader)
  try Test.eq(first.commit_index, 2)
  done = hear(first, "b", reply(3, 3))
  try Test.eq(done.commit_index, 3)
  Test.eq(done.role, Core.Role.Follower(none))
end
