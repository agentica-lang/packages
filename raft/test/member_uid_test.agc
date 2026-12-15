import Group from "group"
import Logger from "std/logger"
import Disk from "../src/adapters/disk"
import Members from "../src/core/members"
import Memnet from "../src/adapters/memnet"
import Memstore from "../src/adapters/memstore"
import Places from "places"
import Ports from "../src/ports"
import Raft from "../src/raft"
import Rpc from "../src/core/rpc"
import Types from "../src/types"
import Vote from "../src/adapters/disk/vote"

# What a member makes of the uid that its storage keeps: a member that is to join a group waits to be added and never
# makes a group of its own, a restart does not change that until its storage holds the list that has it, a storage that
# is not the one of the member that the group lists is refused, and a directory of raft 0.2.0 starts as it did.
private

def started(store: Memstore.Store, config: Raft.Config) -> Result[Raft.Ref[List[Int]]]
  Raft.start(
    config,
    Group.machine(),
    Memnet.transport(Memnet.new(), "n0"),
    Memstore.storage(store),
    Raft.manual().ticks,
  )
end

def listing(uid: String, membership: Types.Membership) -> Types.Entry
  members = [Types.Member(name: "a"), Types.Member(name: "n0", membership: membership, uid: uid)]
  Types.Entry(index: 1, term: 1, kind: Types.EntryKind.Config, data: Members.data(members).unwrap!)
end

def kept(store: Memstore.Store, entry: Types.Entry, committed: Bool = true) -> Result[Void]
  disk = Memstore.storage(store)
  try disk.save_vote.call(1, none)
  try disk.write.call(none, [entry], -> { nil })
  if committed
    disk.save_commit.call(1, false)
  end

  disk.close.call()
  ok()
end

def blank(saved: Ports.Saved) -> Ports.Saved = saved.with(uid: "")

def kind_of[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> e.kind
  end
end

# A started member and what it says after `ticks` ticks of its source.
def quiet(config: Raft.Config, store: Memstore.Store, ticks: Int) -> Result[Types.Status]
  clock = Raft.manual()
  member = try Raft.start(
    config,
    Group.machine(),
    Memnet.transport(Memnet.new(), "n0"),
    Memstore.storage(store),
    clock.ticks,
  )

  try clock.advance.call(ticks)
  status = try Raft.status(member)
  try Raft.stop(member)
  ok(status)
end

def test_a_member_that_is_to_join_waits_and_never_campaigns_whatever_its_seeds_say_and_a_restart_keeps_so() -> Result[Void]
  store = Memstore.new()
  config = Raft.Config(members: ["a", "b", "n0"], join: true)
  for _ in 1..2
    status = try quiet(config, store, 300)
    try Test.eq(status.role, Raft.Role.Follower)
    try Test.eq(status.term, 0)
    try Test.eq(status.leader, none)
    try Test.eq(status.joined, false)
  end

  # Alone in its seeds, it does not make a group of one.
  alone = try quiet(Raft.Config(members: ["n0"], join: true), store, 300)
  try Test.eq(alone.role, Raft.Role.Follower)
  Test.eq(alone.joined, false)
end

def test_a_member_that_is_not_to_join_makes_a_group_from_an_empty_storage_as_before() -> Result[Void]
  status = try quiet(Raft.Config(members: ["n0"]), Memstore.new(), 100)
  try Test.eq(status.role, Raft.Role.Leader)
  Test.eq(status.joined, true)
end

def test_a_member_that_is_to_join_is_held_when_its_storage_has_the_list_with_its_uid_and_not_by_the_name() -> Result[Void]
  config = Raft.Config(members: ["a"], join: true)
  mine = Memstore.new()
  try kept(mine, listing(Memstore.saved(mine).uid, Types.Membership.Voter))
  try Test.eq((try quiet(config, mine, 1)).joined, true)
  # The record of its name has the data of another member, and nothing says that this one is added.
  other = Memstore.new()
  try kept(other, listing("0123456789abcdef0123456789abcdef", Types.Membership.Voter))
  Test.eq((try quiet(config, other, 1)).joined, false)
end

def test_a_member_that_is_to_join_needs_a_storage_that_keeps_a_uid_and_one_that_is_not_to_join_does_not() -> Result[Void]
  store = Memstore.new()
  none_kept = Memstore.storage(store).with(load: -> { ok(blank(Memstore.saved(store))) })
  try Test.eq(
    kind_of(
      Raft.start(
        Raft.Config(members: ["a"], join: true),
        Group.machine(),
        Memnet.transport(Memnet.new(), "n0"),
        none_kept,
        Raft.manual().ticks,
      ),
    ),
    Raft.ARGUMENT,
  )

  member = try Raft.start(
    Raft.Config(members: ["n0"]),
    Group.machine(),
    Memnet.transport(Memnet.new(), "n0"),
    none_kept,
    Raft.manual().ticks,
  )

  try Test.eq(Raft.uid(member), "")
  Raft.stop(member)
end

def test_a_member_whose_storage_is_not_the_data_that_the_group_lists_under_its_name_is_raft_identity() -> Result[Void]
  store = Memstore.new()
  try kept(store, listing("0123456789abcdef0123456789abcdef", Types.Membership.Voter))
  try Test.eq(kind_of(started(store, Raft.Config(members: ["a", "n0"]))), Raft.IDENTITY)
  # With its own uid in the record, or a record with none (a member of the options), it starts.
  mine = Memstore.new()
  try kept(mine, listing(Memstore.saved(mine).uid, Types.Membership.Voter))
  member = try started(mine, Raft.Config(members: ["a", "n0"]))
  try Test.eq(Raft.uid(member), Memstore.saved(mine).uid)
  try Raft.stop(member)
  bare = Memstore.new()
  try kept(bare, listing("", Types.Membership.Voter))
  again = try started(bare, Raft.Config(members: ["a", "n0"]))
  Raft.stop(again)
end

# A directory that raft 0.2.0 filled has no uid file: its member starts as before, has no uid, and the directory is
# still without one after it.
def test_a_directory_of_raft_0_2_0_starts_a_member_with_no_uid_and_stays_so() -> Result[Void]
  dir = Places.fresh_dir()
  try Dir.mkdir(dir)
  try Vote.save(dir, Vote.Vote(term: 3, voted_for: some("n0")))
  for _ in 1..2
    disk = try Disk.storage(dir)
    clock = Raft.manual()
    member = try Raft.start(
      Raft.Config(members: ["n0"]),
      Group.machine(),
      Memnet.transport(Memnet.new(), "n0"),
      disk,
      clock.ticks,
    )

    try clock.advance.call(100)
    try Test.eq(Raft.uid(member), "")
    try Test.eq((try Raft.status(member)).role, Raft.Role.Leader)
    try Test.eq((try Raft.status(member)).term > 3, true)
    try Raft.stop(member)
    try Test.eq(Dir.list(dir).unwrap!.include?("uid"), false)
  end

  _ = Path.remove(dir)
  ok()
end

def test_the_uid_of_a_storage_is_bounded_and_made_of_plain_characters() -> Result[Void]
  store = Memstore.new()
  for uid in ["a" * 65, "has space", "ü", "a/b"]
    odd = Memstore.storage(store).with(load: -> { ok(blank(Memstore.saved(store)).with(uid: uid)) })
    try Test.eq(
      kind_of(
        Raft.start(
          Raft.Config(members: ["n0"]),
          Group.machine(),
          Memnet.transport(Memnet.new(), "n0"),
          odd,
          Raft.manual().ticks,
        ),
      ),
      Raft.ARGUMENT,
    )
  end

  ok()
end

# A joiner whose storage holds the name with other data waits for ever, and says so once when it starts.
def test_a_member_that_is_to_join_and_finds_its_name_listed_with_other_data_says_so_when_it_starts() -> Result[Void]
  seen: ATS[String, Int] = ATS.new()
  try Logger.attach("raft-join-test", Logger.Level.Warning) do |event|
    if event.message.include?("a first member of a group starts without `join`")
      seen.put("said", seen.get("said").unwrap_or(0) + 1)
    end
  end

  store = Memstore.new()
  try kept(store, listing("0123456789abcdef0123456789abcdef", Types.Membership.Voter))
  status = try quiet(Raft.Config(members: ["a"], join: true), store, 100)
  _ = Logger.detach("raft-join-test")
  try Test.eq(status.joined, false)
  Test.eq(seen.get("said").unwrap_or(0), 1)
end

# A joiner restarts with its Add in the log and not committed, and a leader of the group cuts that entry: it stays a
# follower of that leader and never makes a group of its own from its options.
def test_a_member_that_is_to_join_stays_a_follower_when_a_leader_cuts_its_add_after_a_restart() -> Result[Void]
  store = Memstore.new()
  try kept(store, listing(Memstore.saved(store).uid, Types.Membership.Promotable), false)
  net = Memnet.new()
  clock = Raft.manual()
  config = Raft.Config(members: ["n0"], join: true)
  member = try Raft.start(config, Group.machine(), Memnet.transport(net, "n0"), Memstore.storage(store), clock.ticks)
  cut = Rpc.AppendEntries(
    term: 2,
    leader: "a",
    prev_index: 0,
    prev_term: 0,
    entries: [Types.Entry(index: 1, term: 2, kind: Types.EntryKind.Noop, data: "".bytes)],
    leader_commit: 0,
  )

  frame = try Rpc.encode(Rpc.Envelope(group: config.group, from: "a", message: Rpc.Message.Append(cut)))
  try Memnet.transport(net, "a").send.call("n0", frame)
  try clock.advance.call(300)
  status = try Raft.status(member)
  try Raft.stop(member)
  try Test.eq(status.role, Raft.Role.Follower)
  try Test.eq(status.term, 2)
  try Test.eq(status.leader, some("a"))
  Test.eq(status.joined, false)
end

# A first member that has `join` by mistake (the members of the options have records with no uid) is told so.
def test_a_member_that_has_join_and_is_in_the_members_of_its_options_logs_that_it_is_not_held() -> Result[Void]
  seen: ATS[String, Int] = ATS.new()
  try Logger.attach("raft-join-options", Logger.Level.Warning) do |event|
    if event.message.include?("a first member of a group starts without `join`")
      seen.put("said", seen.get("said").unwrap_or(0) + 1)
    end
  end

  status = try quiet(Raft.Config(members: ["a", "n0"], join: true), Memstore.new(), 100)
  _ = Logger.detach("raft-join-options")
  try Test.eq(status.joined, false)
  Test.eq(seen.get("said").unwrap_or(0), 1)
end

# How many times a start of `config` on `store` says that the member is not held.
def warnings_of(config: Raft.Config, store: Memstore.Store) -> Result[Int]
  seen: ATS[String, Int] = ATS.new()
  try Logger.attach("raft-join-count", Logger.Level.Warning) do |event|
    if event.message.include?("a first member of a group starts without `join`")
      seen.put("said", seen.get("said").unwrap_or(0) + 1)
    end
  end

  started = quiet(config, store, 1)
  _ = Logger.detach("raft-join-count")
  _ = try started
  ok(seen.get("said").unwrap_or(0))
end

# The warning is for a member that no list holds, and not for a new joiner, nor for a member that was added and
# restarts with its commit hint behind its Add (it is a voter of its own record, whatever `members` say).
def test_a_member_that_is_to_join_logs_no_warning_when_it_waits_in_order_or_was_added() -> Result[Void]
  try Test.eq(try warnings_of(Raft.Config(members: ["a"], join: true), Memstore.new()), 0)
  added = Memstore.new()
  try kept(added, listing(Memstore.saved(added).uid, Types.Membership.Voter), false)
  Test.eq(try warnings_of(Raft.Config(members: ["a", "n0"], join: true), added), 0)
end
