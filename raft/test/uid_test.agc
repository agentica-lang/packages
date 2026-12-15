import Cluster from "cluster"
import Core from "../src/core/core"
import Effects from "../src/shell/effects"
import Log from "../src/core/log"
import Members from "../src/core/members"
import Rpc from "../src/core/rpc"
import Types from "../src/types"

# The data of a member is named by its uid (ra keeps one in its membership record): a vote or a reply counts only from
# the uid that the record of
# its sender holds, and one of other data (a node that came back under the same name on a wiped disk) is not heard,
# term included. The records here have uids, as the members that a `Config` entry added; the runs with a wiped node
# are the simulator's.
private

def record(name: String, uid: String) -> Types.Member = Types.Member(name: name, uid: uid)

def group() -> List[Types.Member] = [record("a", "ua"), record("b", "ub"), record("c", "uc")]

def config_entry(index: Int, members: List[Types.Member]) -> Types.Entry
  Types.Entry(index: index, term: 1, kind: Types.EntryKind.Config, data: Members.data(members).unwrap!)
end

def saved_group() -> Core.Saved
  Core.Saved(term: 1, voted_for: none, log: Log.append(Log.empty(), [config_entry(1, group())]))
end

# Each node of the group of three on a disk that has its `Config` entry, with the uid that its record holds.
def node_of(me: String, uid: String) -> Core.Node
  Core.recover(Cluster.config(["a", "b", "c"], me, 3, uid: uid), 0, saved_group()).unwrap!
end

def hear(node: Core.Node, from: String, message: Rpc.Message) -> Core.Node
  Core.step(node, Core.Input.Received(from, message)).node
end

# The message was dropped and counted, and nothing else moved.
def dropped(before: Core.Node, after: Core.Node) -> Result[Void]
  try Test.eq(after.refused, before.refused + 1)
  Test.eq(after.with(refused: before.refused), before)
end

def vote(uid: String, term: Int = 2) -> Rpc.Message
  Rpc.Message.Voted(Rpc.VoteReply(term: term, granted: true, uid: uid))
end

def ack(match: Int, uid: String, term: Int = 2, round: Int = 0) -> Rpc.Message
  Rpc.Message.Appended(Rpc.AppendReply(term: term, success: true, match_index: match, round: round, uid: uid))
end

def chunk(uid: String, term: Int) -> Rpc.Message
  Rpc.Message.Installed(Rpc.SnapshotReply(term: term, last_index: 1, received: 0, uid: uid))
end

def request(uid: String, term: Int) -> Rpc.Message
  Rpc.Message.Request(Rpc.RequestVote(term: term, candidate: "b", last_log_index: 1, last_log_term: 1, uid: uid))
end

def candidate() -> Core.Node
  node = node_of("a", "ua")
  Core.step(node, Core.Input.Tick(node.deadline)).node
end

# `a` leads term 2 with its no-op at index 2 on its disk.
def leader() -> Core.Node
  led = hear(candidate(), "b", vote("ub"))
  Core.step(led, Core.Input.Persisted(2, 2)).node
end

# The same, with the no-op committed: a change may start.
def committed() -> Core.Node = hear(leader(), "b", ack(2, "ub"))

def sent_uids(stepped: Core.Stepped) -> List[String]
  stepped.effects.flat_map(
    ->(effect) {
      case effect
        Core.Effect.Send(_, Rpc.Message.Request(message)) -> [message.uid]
        Core.Effect.Send(_, Rpc.Message.Voted(message)) -> [message.uid]
        Core.Effect.Send(_, Rpc.Message.Appended(message)) -> [message.uid]
        Core.Effect.Send(_, Rpc.Message.Installed(message)) -> [message.uid]
        _ -> []
      end
    },
  )
end

def test_a_vote_counts_only_from_the_data_that_the_record_of_its_sender_names() -> Result[Void]
  asking = candidate()
  try Test.eq(asking.role, Core.Role.Candidate(["a"]))
  try dropped(asking, hear(asking, "b", vote("other")))
  try dropped(asking, hear(asking, "b", vote("")))
  try Test.eq(hear(asking, "b", vote("ub")).role, Core.Role.Leader)
  # A vote that is not of the node that the group lists under that name does not even move the term.
  try dropped(asking, hear(asking, "b", Rpc.Message.Voted(Rpc.VoteReply(term: 9, granted: false, uid: "other"))))
  Test.eq(hear(asking, "b", Rpc.Message.Voted(Rpc.VoteReply(term: 9, granted: false, uid: "ub"))).term, 9)
end

def test_a_reply_moves_the_commit_only_from_the_data_that_the_record_of_its_sender_names() -> Result[Void]
  written = leader()
  try dropped(written, hear(written, "b", ack(2, "other")))
  try Test.eq(hear(written, "b", ack(2, "other")).commit_index, 0)
  Test.eq(hear(written, "b", ack(2, "ub")).commit_index, 2)
end

def test_a_message_of_other_data_moves_no_term_and_is_not_answered() -> Result[Void]
  leading = committed()
  for message in [vote("other", term: 9), ack(2, "other", term: 9), chunk("other", 9), request("other", 9)]
    ignored = Core.step(leading, Core.Input.Received("b", message))
    try dropped(leading, ignored.node)
    try Test.eq(ignored.effects, [])
  end

  for message in [ack(2, "ub", term: 9), chunk("ub", 9), request("ub", 9)]
    try Test.eq(hear(leading, "b", message).term, 9)
  end

  follower = node_of("c", "uc")
  refused = Core.step(follower, Core.Input.Received("b", request("other", 3)))
  try dropped(follower, refused.node)
  try Test.eq(refused.effects, [])

  Test.eq(hear(follower, "b", request("ub", 3)).voted_for, some("b"))
end

def ahead_request(uid: String, term: Int) -> Rpc.Message
  Rpc.Message.Request(Rpc.RequestVote(term: term, candidate: "b", last_log_index: 2, last_log_term: 1, uid: uid))
end

def test_a_candidate_of_other_data_is_heard_only_when_its_log_is_ahead_and_the_node_does_not_lead() -> Result[Void]
  follower = node_of("c", "uc")
  try dropped(follower, hear(follower, "b", request("other", 9)))
  try Test.eq(hear(follower, "b", ahead_request("other", 9)).term, 9)
  leading = committed()
  try dropped(leading, hear(leading, "b", ahead_request("other", 9)))
  Test.eq(hear(leading, "b", ahead_request("ub", 9)).term, 9)
end

def five() -> List[String] = ["a", "b", "c", "d", "e"]

def five_with(buid: String) -> List[Types.Member]
  [record("a", "ua"), record("b", buid), record("c", "uc"), record("d", "ud"), record("e", "ue")]
end

def lagging(me: String, uid: String, entries: List[Types.Entry]) -> Core.Node
  saved = Core.Saved(term: 1, voted_for: none, log: Log.append(Log.empty(), entries))
  Core.recover(Cluster.config(five(), me, 3, uid: uid), 0, saved).unwrap!
end

def sent_to(stepped: Core.Stepped, to: String) -> List[Rpc.Message]
  stepped.effects.flat_map(
    ->(effect) {
      case effect
        Core.Effect.Send(peer, message) if peer == to -> [message]
        _ -> []
      end
    },
  )
end

def deliver(to_node: Core.Node, from: String, stepped: Core.Stepped, to: String) -> Core.Stepped
  Core.step(to_node, Core.Input.Received(from, sent_to(stepped, to)[0]))
end

# `b` was removed and added again with other data; `d` has the removal and `e` neither, and `a` and `c` are gone for
# good. Only the members that know the new record can count `b`, and the others must still vote for it, or three of
# five never answer.
def test_a_member_added_again_is_elected_by_voters_that_lag_its_removal_and_its_new_record() -> Result[Void]
  first = config_entry(1, five_with("ub1"))
  second = config_entry(2, [record("a", "ua"), record("c", "uc"), record("d", "ud"), record("e", "ue")])
  third = config_entry(3, five_with("ub2"))
  b = lagging("b", "ub2", [first, second, third])
  d = lagging("d", "ud", [first, second])
  e = lagging("e", "ue", [first])
  asking = Core.step(b, Core.Input.Tick(b.deadline))
  at_d = deliver(d, "b", asking, "d")
  at_e = deliver(e, "b", asking, "e")
  after_d = deliver(asking.node, "d", at_d, "b")
  after_e = deliver(after_d.node, "e", at_e, "b")
  Test.eq(after_e.node.role, Core.Role.Leader)
end

def test_a_member_that_catches_up_is_made_a_voter_only_by_the_replies_of_its_own_data() -> Result[Void]
  learner = Types.Member(name: "d", membership: Types.Membership.Promotable, uid: "ud")
  added = Core.step(committed(), Core.Input.Change(group() + [learner])).node
  try Test.eq(Log.last_index(added.log), 3)
  written = Core.step(added, Core.Input.Persisted(3, 2)).node
  # The commit of its entry is what starts its promotion, as soon as the leader has its log up to the target.
  wiped = hear(hear(written, "d", ack(3, "other")), "b", ack(3, "ub"))
  try Test.eq(wiped.commit_index, 3)
  try Test.eq(Log.last_index(wiped.log), 3)
  promoted = hear(hear(written, "d", ack(3, "ud")), "b", ack(3, "ub"))
  Test.eq(Log.last_index(promoted.log), 4)
end

def test_a_node_whose_record_names_other_data_neither_campaigns_nor_votes() -> Result[Void]
  wiped = node_of("b", "new")
  try Test.eq(Core.step(wiped, Core.Input.Tick(wiped.deadline)).effects, [])
  asked = Core.step(wiped, Core.Input.Received("a", request("ua", 3)))
  try Test.eq(asked.node.voted_for, none)
  # The same node that came back with its data grants the vote, and so does one that started before records had uids.
  kept = node_of("b", "ub")
  try Test.eq(
    hear(
      kept,
      "a",
      Rpc.Message.Request(Rpc.RequestVote(term: 3, candidate: "a", last_log_index: 1, last_log_term: 1, uid: "ua")),
    ).voted_for,
    some("a"),
  )

  back = Core.recover(Cluster.config(["a", "b", "c"], "b", 5, uid: "ub"), 0, Core.saved(kept)).unwrap!
  try Test.eq(sent_uids(Core.step(back, Core.Input.Tick(back.deadline))), ["ub", "ub"])
  bare = Core.recover(Cluster.config(["a", "b", "c"], "b", 5), 0, Cluster.fresh()).unwrap!
  Test.eq(sent_uids(Core.step(bare, Core.Input.Tick(bare.deadline))), ["", ""])
end

# Its log removes it from the voters while the entry is open, which would make it campaign as the group may need
# it, but
# the record that does is of other data.
def test_a_node_that_an_open_change_demotes_does_not_campaign_when_the_record_is_of_other_data() -> Result[Void]
  demoted = [
    record("a", "ua"),
    record("b", "ub"),
    Types.Member(name: "c", membership: Types.Membership.Promotable, uid: "uc"),
  ]

  log = Log.append(Log.empty(), [config_entry(1, group()), config_entry(2, demoted)])
  saved = Core.Saved(term: 1, voted_for: none, log: log)
  own = Core.recover(Cluster.config(["a", "b", "c"], "c", 3, uid: "uc"), 0, saved).unwrap!
  try Test.assert(Core.step(own, Core.Input.Tick(own.deadline)).effects != [], "its own data did not campaign")
  foreign = Core.recover(Cluster.config(["a", "b", "c"], "c", 3, uid: "new"), 0, saved).unwrap!
  Test.eq(Core.step(foreign, Core.Input.Tick(foreign.deadline)).effects, [])
end

# A node joins under the name of a member that the group removed: its leader sends it the log from the start, so it
# holds the lists with the old data before its own `Add`. The old record has no uid (a member of the options) or an old
# one, and the node, which knows its uid, is held by neither: it starts no election and grants no vote until its own
# record is there, and then it is a member that does not vote, and a voter after the next change. With no record of its
# name at all it is as a node that is in no list yet, and it grants a vote.
def joined_by(old_uid: String, membership: Types.Membership) -> Result[Void]
  old = Types.Member(name: "c", uid: old_uid, membership: membership)
  first = Types.Member(name: "a")
  second = Types.Member(name: "b")
  own = Types.Member(name: "c", membership: Types.Membership.Promotable, uid: "new")
  node = Core.recover(Cluster.config(["c"], "c", 3, uid: "new", joining: true), 0, Cluster.fresh()).unwrap!
  listed = hear(node, "a", sent([config_entry(1, [first, second, old])], 0))
  try Test.eq(listed.members.size, 3)
  try refuses(listed)
  demoted = hear(listed, "a", sent([config_entry(2, [first, second])], 1))
  try silent(demoted)
  try grants(demoted)
  # The removal that is still open in the log of a node that holds both entries at once says it is out of the voters.
  both = hear(node, "a", sent([config_entry(1, [first, second, old]), config_entry(2, [first, second])], 0))
  try silent(both)
  try grants(both)
  added = hear(demoted, "a", sent([config_entry(3, [first, second, own])], 2))
  try silent(added)
  voter = hear(added, "a", sent([config_entry(4, [first, second, own.with(membership: Types.Membership.Voter)])], 3))
  Test.assert(
    Core.step(voter, Core.Input.Tick(voter.deadline)).effects != [],
    "its own record as a voter did not campaign",
  )
end

def sent(entries: List[Types.Entry], prev: Int) -> Rpc.Message
  term = [prev, 1].min.unwrap!
  Rpc.Message.Append(
    Rpc.AppendEntries(term: 1, leader: "a", prev_index: prev, prev_term: term, entries: entries, leader_commit: 0),
  )
end

def silent(node: Core.Node) -> Result[Void] = Test.eq(Core.step(node, Core.Input.Tick(node.deadline)).effects, [])

def refuses(node: Core.Node) -> Result[Void]
  try silent(node)
  Test.eq(hear(node, "b", Rpc.Message.Request(ask(node))).voted_for, none)
end

def grants(node: Core.Node) -> Result[Void]
  Test.eq(hear(node, "b", Rpc.Message.Request(ask(node))).voted_for, some("b"))
end

def ask(node: Core.Node) -> Rpc.RequestVote
  last = Log.last_index(node.log)
  Rpc.RequestVote(term: node.term + 1, candidate: "b", last_log_index: last, last_log_term: 1)
end

def test_a_node_that_joins_under_the_name_of_a_removed_member_does_not_campaign_or_vote_by_the_old_record() -> Result[Void]
  for membership in [Types.Membership.Voter, Types.Membership.NonVoter]
    try joined_by("", membership)
    try joined_by("old", membership)
  end

  ok()
end

def test_a_record_with_no_uid_is_not_checked() -> Result[Void]
  node = Core.recover(Cluster.config(["a", "b", "c"], "a", 3, uid: "ua"), 0, Cluster.fresh()).unwrap!
  asking = Core.step(node, Core.Input.Tick(node.deadline)).node
  try Test.eq(hear(asking, "b", vote("anything", term: 1)).role, Core.Role.Leader)
  Test.eq(hear(asking, "b", vote("", term: 1)).role, Core.Role.Leader)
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

# The leader with `c` made a member of that kind, the entry committed.
def settled_as(membership: Types.Membership) -> Core.Node
  kept = Types.Member(name: "c", membership: membership, uid: "uc")
  changed = Core.step(committed(), Core.Input.Change([record("a", "ua"), record("b", "ub"), kept])).node
  hear(Core.step(changed, Core.Input.Persisted(3, 2)).node, "b", ack(3, "ub"))
end

def renewed(node: Core.Node) -> List[Types.Member] = node.members.map(->(member) { other_data(member) })

def other_data(member: Types.Member) -> Types.Member
  if member.name == "c"
    member.with(uid: "uc2")
  else
    member
  end
end

def test_the_data_of_a_member_is_replaced_by_removing_it_and_adding_it_and_not_by_one_change() -> Result[Void]
  leading = committed()
  swapped = [record("a", "ua"), record("b", "ub"), record("c", "uc2")]
  try Test.eq(rejected(Core.step(leading, Core.Input.Change(swapped))), [Types.ARGUMENT])
  try Test.eq(
    rejected(Core.step(leading, Core.Input.Change([record("a", "ua"), record("b", ""), record("c", "uc")]))),
    [Types.ARGUMENT],
  )

  # Not even for a member that does not vote: its progress would be that of the data that left.
  for membership in [Types.Membership.Promotable, Types.Membership.NonVoter]
    held = settled_as(membership)
    try Test.eq(held.commit_index, 3)
    try Test.eq(rejected(Core.step(held, Core.Input.Change(renewed(held)))), [Types.ARGUMENT])
  end

  removed = Core.step(leading, Core.Input.Change([record("a", "ua"), record("b", "ub")]))
  try Test.eq(rejected(removed), [])
  try Test.eq(removed.node.members.size, 2)
  Test.eq(Log.last_index(removed.node.log), 3)
end

def beat(node: Core.Node) -> Core.Node = Core.step(node, Core.Input.Tick(node.heartbeat_at)).node

def test_a_member_that_left_is_told_when_its_own_data_answers() -> Result[Void]
  removing = Core.step(committed(), Core.Input.Change([record("a", "ua"), record("b", "ub")])).node
  written = Core.step(removing, Core.Input.Persisted(3, 2)).node
  settled = hear(written, "b", ack(3, "ub"))
  try Test.eq(settled.commit_index, 3)
  try Test.assert(settled.progress.has_key?("c"), "the leader dropped the member before it said the commit")
  round = settled.progress["c"].farewell
  wiped = beat(hear(settled, "c", ack(3, "other", round: round)))
  try Test.assert(wiped.progress.has_key?("c"), "the leader took the answer of another's data for a farewell")
  Test.assert(not beat(hear(settled, "c", ack(3, "uc", round: round))).progress.has_key?("c"), "no farewell")
end

# What the leader keeps of a member that left does not come from its log, which a snapshot cuts.
def test_a_member_that_left_is_still_checked_after_a_snapshot_past_its_removal() -> Result[Void]
  removing = Core.step(committed(), Core.Input.Change([record("a", "ua"), record("b", "ub")])).node
  settled = hear(Core.step(removing, Core.Input.Persisted(3, 2)).node, "b", ack(3, "ub"))
  round = settled.progress["c"].farewell
  made = Types.Snapshot(index: 3, term: 2, members: Core.members_at(settled, 3), bytes: "state".bytes)
  taken = Core.step(settled, Core.Input.Snapshotted(made)).node
  try Test.eq(taken.snapshot, some(made))
  try dropped(taken, hear(taken, "c", ack(3, "other", term: 9, round: round)))
  try Test.eq(beat(hear(taken, "c", ack(3, "other", round: round))).progress.has_key?("c"), true)
  try Test.eq(beat(hear(taken, "c", ack(3, "uc", round: round))).progress.has_key?("c"), false)
  nothing = taken.with(progress: taken.progress.put("c", taken.progress["c"].with(record: none)))
  dropped(nothing, hear(nothing, "c", ack(3, "uc", term: 9, round: round)))
end

# A leader that restarts, or is elected, with the removal of a member not committed in its log makes the progress of
# the leaver itself, from the entries.
def test_a_new_leader_keeps_the_record_of_a_member_whose_removal_it_inherits() -> Result[Void]
  log = Log.append(Log.empty(), [config_entry(1, group()), config_entry(2, [record("a", "ua"), record("b", "ub")])])
  saved = Core.Saved(term: 1, voted_for: none, log: log)
  node = Core.recover(Cluster.config(["a", "b", "c"], "a", 3, uid: "ua"), 0, saved).unwrap!
  asking = Core.step(node, Core.Input.Tick(node.deadline)).node
  leading = hear(asking, "b", vote("ub"))
  try Test.eq(leading.role, Core.Role.Leader)
  try Test.eq(leading.progress["c"].record, some(record("c", "uc")))
  try dropped(leading, hear(leading, "c", ack(2, "other", term: 9)))
  Test.eq(hear(leading, "c", ack(2, "uc", term: 9)).term, 9)
end

def test_every_message_that_a_node_sends_carries_its_uid() -> Result[Void]
  try Test.eq(sent_uids(Core.step(candidate(), Core.Input.Tick(candidate().deadline))), ["ua", "ua"])
  follower = node_of("b", "ub")
  asked = Core.step(
    follower,
    Core.Input.Received(
      "a",
      Rpc.Message.Request(Rpc.RequestVote(term: 3, candidate: "a", last_log_index: 1, last_log_term: 1, uid: "ua")),
    ),
  )

  try Test.eq(sent_uids(asked), ["ub"])
  stale = Rpc.AppendEntries(term: 0, leader: "a", prev_index: 0, prev_term: 0, entries: [], leader_commit: 0)
  try Test.eq(sent_uids(Core.step(follower, Core.Input.Received("a", Rpc.Message.Append(stale)))), ["ub"])
  behind = Rpc.AppendEntries(term: 1, leader: "a", prev_index: 5, prev_term: 1, entries: [], leader_commit: 0)
  try Test.eq(sent_uids(Core.step(follower, Core.Input.Received("a", Rpc.Message.Append(behind)))), ["ub"])
  install = Rpc.InstallSnapshot(
    term: 2,
    leader: "a",
    last_index: 3,
    last_term: 1,
    members: group(),
    offset: 0,
    data: "ab".bytes,
    done: false,
  )

  try Test.eq(sent_uids(Core.step(follower, Core.Input.Received("a", Rpc.Message.Install(install)))), ["ub"])
  old = Rpc.InstallSnapshot(
    term: 0,
    leader: "a",
    last_index: 3,
    last_term: 1,
    members: group(),
    offset: 0,
    data: "ab".bytes,
    done: false,
  )

  try Test.eq(sent_uids(Core.step(follower, Core.Input.Received("a", Rpc.Message.Install(old)))), ["ub"])
  success = Core.step(
    follower,
    Core.Input.Received(
      "a",
      Rpc.Message.Append(
        Rpc.AppendEntries(
          term: 2,
          leader: "a",
          prev_index: 1,
          prev_term: 1,
          entries: [Types.Entry(index: 2, term: 2, kind: Types.EntryKind.Noop, data: "".bytes)],
          leader_commit: 0,
        ),
      ),
    ),
  )

  Test.eq(sent_uids(Core.step(success.node, Core.Input.Persisted(2, 2))), ["ub"])
end

# The messages that are dropped for their uid are counted, shown in the status, and logged the first time and once in a
# thousand.
def test_the_messages_dropped_for_their_uid_are_counted_in_the_status_and_logged_once_in_a_while() -> Result[Void]
  node = candidate()
  try Test.eq(Core.status(node, 0, 0).refused, 0)
  once = hear(node, "b", vote("other"))
  twice = hear(once, "b", vote("other"))
  try Test.eq(Core.status(twice, 0, 0).refused, 2)
  try Test.eq(Core.status(twice, 0, 0).blocked, [])
  logged = (0..2_001).select(->(count) { Effects.log_refused?(count, count + 1) })
  Test.eq(logged, [0, 999, 1_999])
end
