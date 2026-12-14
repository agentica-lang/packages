import Cluster from "cluster"
import Core from "../src/core/core"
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
def committed() -> Core.Node
  node = node_of("a", Cluster.fresh())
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
        Core.Effect.Rejected(kind) -> [kind]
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
  try Test.eq(Members.names(stepped.node.members), names())
  Test.eq(Log.last_index(stepped.node.log), 1)
end

def test_a_change_holds_from_its_entry_and_the_new_list_counts_for_the_commit() -> Result[Void]
  stepped = Core.step(committed(), change(four()))
  leader = stepped.node
  try Test.eq(Members.names(leader.members), four())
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

def test_a_node_that_does_not_lead_takes_no_change() -> Result[Void]
  follower = node_of("b", Cluster.fresh())
  try Test.eq(Core.step(follower, change(four())).effects, [Core.Effect.NotLeader(none)])
  Test.eq(Members.names(Core.step(follower, change(four())).node.members), names())
end

def test_a_follower_holds_a_config_entry_when_it_is_appended_and_goes_back_when_it_is_cut() -> Result[Void]
  follower = node_of("b", Cluster.fresh())
  entry = config_entry(1, 1, four())
  append = Rpc.AppendEntries(term: 1, leader: "a", prev_index: 0, prev_term: 0, entries: [entry], leader_commit: 0)
  held = hear(follower, "a", Rpc.Message.Append(append))
  try Test.eq(Members.names(held.members), four())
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

  Test.eq(Members.names(hear(held, "c", Rpc.Message.Append(other)).members), names())
end

def test_a_node_that_is_not_a_member_starts_no_election_until_a_config_entry_has_it() -> Result[Void]
  learner = node_of("d", Cluster.fresh())
  try Test.eq(Members.names(learner.members), names())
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
  try Test.eq(Members.names(member.members), four())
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

def test_a_leader_takes_no_change_that_leaves_it_out() -> Result[Void]
  stepped = Core.step(committed(), change(["b", "c"]))
  try Test.eq(rejected(stepped), [Types.ARGUMENT])
  try Test.eq(Members.names(stepped.node.members), names())
  Test.eq(Log.last_index(stepped.node.log), 1)
end

def test_a_member_that_a_change_removes_is_left_out_of_the_commit() -> Result[Void]
  leader = Core.step(committed(), change(["a", "b"])).node
  # `c` has not answered the entry and is not needed: `a` and `b` are the group.
  written = Core.step(leader, Core.Input.Persisted(2, 1)).node
  try Test.eq(written.commit_index, 1)
  try Test.eq(hear(written, "b", reply(1, 2)).commit_index, 2)
  # It gets no more messages from the leader, and what it says is not heard.
  beat = Core.step(leader, Core.Input.Tick(leader.heartbeat_at))
  try Test.eq(appends_to(beat), ["b"])
  Test.eq(hear(leader, "c", reply(1, 2)).progress.has_key?("c"), false)
end

def test_a_node_comes_back_with_the_members_of_its_log_and_of_its_snapshot() -> Result[Void]
  log = Log.append(Log.empty(), [command_entry(1, 1), config_entry(2, 1, four()), command_entry(3, 1)])
  saved = Core.Saved(term: 1, voted_for: none, log: log)
  back = node_of("a", saved)
  try Test.eq(Members.names(back.members), four())
  try Test.eq(Members.names(Core.members_at(back, 1)), names())
  try Test.eq(Members.names(Core.members_at(back, 2)), four())
  # With a snapshot the list of its index is the base, and a `Config` entry after it takes over.
  held = Types.Snapshot(index: 5, term: 1, members: Types.voters(["a", "b"]), bytes: "".bytes)
  from_snapshot = Core.Saved(term: 1, voted_for: none, log: Log.based(5, 1), snapshot: some(held))
  try Test.eq(Members.names(node_of("a", from_snapshot).members), ["a", "b"])
  after = Log.append(Log.based(5, 1), [config_entry(6, 1, names())])
  Test.eq(Members.names(node_of("a", from_snapshot.with(log: after)).members), names())
end

def test_a_node_does_not_come_back_on_a_config_entry_that_holds_no_members() -> Result[Void]
  broken = Types.Entry(index: 1, term: 1, kind: Types.EntryKind.Config, data: "x".bytes)
  saved = Core.Saved(term: 1, voted_for: none, log: Log.append(Log.empty(), [broken]))
  try Test.eq(Core.recover(Cluster.config(names(), "a", 1), 0, saved).message.include?("members"), true)
  empty = Types.Snapshot(index: 1, term: 1, members: [], bytes: "".bytes)
  none_left = Core.Saved(term: 1, voted_for: none, log: Log.based(1, 1), snapshot: some(empty))
  # A snapshot with no members, as raft 0.2.0 wrote, has those of the options.
  try Test.eq(Members.names(node_of("a", none_left).members), names())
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

  Test.eq(Members.names(hear(follower, "a", Rpc.Message.Install(install)).members), four())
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
  # A node that comes back on that log asks the voters only, and wins with one of them.
  log = Log.append(Log.empty(), [config_entry_of(1, 1, Types.voters(names()) + [learner()])])
  back = node_of("a", Core.Saved(term: 1, voted_for: none, log: log))
  asking = Core.step(back, Core.Input.Tick(back.deadline))
  try Test.eq(requests_to(asking).sort, ["b", "c"])
  vote = Rpc.Message.Voted(Rpc.VoteReply(term: 2, granted: true))
  try Test.eq(hear(asking.node, "d", vote).role == Core.Role.Leader, false)
  Test.eq(hear(asking.node, "b", vote).role, Core.Role.Leader)
end
