import Prop from "pkg/prop/prop"
import Cluster from "cluster"
import Core from "../src/core/core"
import Log from "../src/core/log"
import Rpc from "../src/core/rpc"
import Types from "../src/types"

# The replication and the commit of the core. First the properties, over the small simulated cluster, which checks
# after every step the rules of Figure 3 of the Raft paper that a core alone can break (Log Matching, Leader
# Append-Only, Leader Completeness, State Machine Safety), that a commit is on the disks of a majority and is of the
# term of the leader, and that a reply that vouches for entries is sent after they are on the disk. Then the schedule
# of Figure 8, and the rules one by one, as scripts. A test file runs with a budget of a million steps for each test it
# has, so the runs of a property are sized for this file.
private

struct Case
  size: Int
  seed: Int
  batch: Int
  logs: List[List[Int]]
  ops: List[Cluster.Op]
end

def show_case(c: Case) -> String
  "#{c.size} nodes, batch #{c.batch}, seed #{c.seed}, logs #{c.logs}: #{Cluster.ops_text(c.ops)}"
end

# Logs that a cluster could hold, from the branches of `Cluster.branch_logs`.
def logs() -> Prop.Gen[List[List[Int]]]
  shape = Prop.list(Prop.int(0, 3), 5)
  holds = Prop.list(Prop.pair(Prop.int(0, 2), Prop.int(0, 6)), 5)
  Prop.map(
    Prop.pair(shape, holds),
    ->(p) {
      Cluster.branch_logs(p.first + List.repeat(0, 5 - p.first.size), p.second.map(->(h) { [h.first, h.second] }))
    },
  )
end

def cases() -> Prop.Gen[Case]
  step = Prop.pair(Prop.int(0, 15), Prop.pair(Prop.int(0, 4), Prop.int(0, 19)))
  head = Prop.pair(Prop.pair(Prop.one_of([3, 5]), Prop.one_of([1, 2, 64])), Prop.int(0, 1000))
  Prop.map_shown(Prop.pair(head, Prop.pair(logs(), Prop.list(step, 120))), &show_case) do |p|
    size = p.first.first.first
    Case(
      size: size,
      seed: p.first.second,
      batch: p.first.first.second,
      logs: p.second.first,
      ops: p.second.second.map(->(s) { Cluster.op_of(s.first, s.second.first, s.second.second, size) }),
    )
  end
end

def leader_of(c: Cluster.Cluster) -> Int = c.nodes.find_index(->(node) { node.role == Core.Role.Leader }).unwrap!

def terms(c: Cluster.Cluster, i: Int) -> List[Int] = Log.to_list(c.nodes[i].log).map(->(entry) { entry.term })

def test_the_rules_of_replication_and_commit_hold_under_any_schedule() -> Result[Void]
  Prop.check(cases(), Prop.Config(runs: 30)) do |c|
    try Cluster.run(Cluster.batched(c.size, c.seed, c.logs, c.batch), c.ops)
    ok()
  end
end

def test_a_fair_network_commits_every_command_on_every_member() -> Result[Void]
  gen = Prop.pair(
    Prop.pair(Prop.pair(Prop.int(1, 5), Prop.one_of([1, 2, 64])), Prop.int(0, 1000)),
    Prop.pair(logs(), Prop.int(1, 4)),
  )

  Prop.check(gen, Prop.Config(runs: 15)) do |p|
    size = p.first.first.first
    count = p.second.second
    start = Cluster.batched(size, p.first.second, p.second.first, p.first.first.second)
    found = try Cluster.elected(start, 60)
    leader = leader_of(found)
    sent = try Cluster.run(found, (0...count).map(->(_) { Cluster.Op.Propose(leader) }))
    settled = try Cluster.fair(sent, 20)
    expected = settled.nodes[leader].log
    try Cluster.must(Log.last_index(expected) >= count, "the leader lost a command")
    commands = Log.to_list(expected).drop(Log.last_index(expected) - count).map(->(entry) { entry.data })
    try Test.eq(commands, (0...count).map(->(k) { Cluster.command(k) }))
    for node in settled.nodes
      try Cluster.must(
        node.log == expected,
        "#{node.config.me} has #{Log.to_list(node.log).size} entries, not the leader's",
      )

      try Cluster.must(
        node.commit_index == Log.last_index(expected),
        "#{node.config.me} committed #{node.commit_index}",
      )
    end

    ok()
  end
end

# Where the leader n0 stands with its peer: the first message of a peer that answered.
def matched(c: Cluster.Cluster, leader: Int, peer: String) -> Int
  c.nodes[leader].progress.get(peer, Core.Progress(next_index: 0, match_index: 0)).match_index
end

# One step of the network among the nodes `up` only: a message to or from another is lost, a node that has a write to
# do does it first, and else the first message is delivered.
def step_among(c: Cluster.Cluster, up: List[Int]) -> Result[Cluster.Cluster]
  among = c.with(wire: c.wire.select(->(f) { up.include?(f.to) and up.include?(f.from) }))
  waiting = up.select(->(i) { not among.writes[i].empty? })
  if waiting.empty?
    Cluster.deliver(among, 0)
  else
    Cluster.flush(among, waiting[0])
  end
end

def until(c: Cluster.Cluster, up: List[Int], done: Fn[Cluster.Cluster, Bool]) -> Result[Cluster.Cluster]
  current = c
  for _ in 0...400
    return ok(current) if done.call(current)

    current = try step_among(current, up)
  end

  error("the condition never came")
end

def quiet(c: Cluster.Cluster, up: List[Int]) -> Result[Cluster.Cluster]
  until(c, up, ->(now) { now.writes.all?(->(waiting) { waiting.empty? }) and silent?(now, up) })
end

def silent?(c: Cluster.Cluster, up: List[Int]) -> Bool
  c.wire.all?(->(f) { not (up.include?(f.to) and up.include?(f.from)) })
end

def led_by(name: String) -> Fn[Cluster.Cluster, Bool]
  ->(c) { c.nodes.any?(->(node) { node.config.me == name and node.role == Core.Role.Leader }) }
end

# Figure 8 of the paper, with the nodes S1 to S5 as n0 to n4, one entry in a message so that the window of the figure
# is there to see. In (a) S1 led term 2 and gave index 2 to S2 only. In (b) S5 is elected in term 3 by S3 and S4, and
# dies before it sends anything. In (c) S1, back, is elected in term 4 and gives index 2 (of term 2) to S3: that is
# three of five, and the entry must not be committed, as it would be lost in (d), where S5, back and elected, replaces
# it. Had S1 committed an entry of term 4 before it died, as in (e), S5 could not be elected.
# What each of the five has on its disk in (a): the term 2 and its vote for S1, and a log.
def held(terms: List[Int]) -> Core.Saved = Core.Saved(term: 2, voted_for: some("n0"), log: Cluster.log_of(terms))

def fig8_window() -> Result[Cluster.Cluster]
  start = Cluster.build(11, 1, [held([1, 2]), held([1, 2]), held([1]), held([1]), held([1])])
  # (b)
  stood = try Cluster.apply(start, Cluster.Op.Tick(4, 20))
  elected = try until(stood, [2, 3, 4], led_by("n4"))
  try Test.eq(elected.nodes[4].term, 3)
  dead = (try Cluster.flush(elected, 4)).with(wire: [])
  # (c) n0 stands in term 3 and is refused by those that voted for S5, and in term 4 it wins.
  back = try Cluster.apply(dead, Cluster.Op.Restart(0))
  up = [0, 1, 2, 3]
  refused = try quiet(try Cluster.apply(back, Cluster.Op.Tick(0, 20)), up)
  try Test.eq(refused.nodes[0].role, Core.Role.Candidate(["n0", "n1"]))
  won = try until(try Cluster.apply(refused, Cluster.Op.Tick(0, 20)), up, led_by("n0"))
  try Test.eq(won.nodes[0].term, 4)
  until(won, up, ->(c) { matched(c, 0, "n2") == 2 })
end

def test_a_leader_does_not_commit_an_entry_of_an_earlier_term_by_counting_it() -> Result[Void]
  window = try fig8_window()
  # The entry at index 2, of term 2, is on S1, S2 and S3, and S4 and S5 do not have it.
  try Test.eq(terms(window, 0), [1, 2, 4])
  try Test.eq(terms(window, 1), [1, 2, 4])
  try Test.eq(terms(window, 2), [1, 2])
  try Test.eq(window.nodes[0].commit_index, 0)
  try Test.eq(window.history.committed.size, 0)
  # (d) S1 dies, S5 is back and wins in term 5 with S3 and S4, and its index 2, of term 3, replaces the one of term 2.
  up = [1, 2, 3, 4]
  back = try Cluster.apply(window, Cluster.Op.Restart(4))
  tied = try quiet(try Cluster.apply(back, Cluster.Op.Tick(4, 20)), up)
  try Test.eq(Cluster.leaders_now(tied), ["n0"])
  five = try until(try Cluster.apply(tied, Cluster.Op.Tick(4, 20)), up, led_by("n4"))
  try Test.eq(five.nodes[4].term, 5)
  all = try quiet(five, up)
  for i in up
    try Test.eq(terms(all, i), [1, 3, 5])
  end

  Test.eq(all.nodes[4].commit_index, 3)
end

def test_an_entry_of_the_term_of_the_leader_commits_the_earlier_ones_and_keeps_them() -> Result[Void]
  window = try fig8_window()
  # (e) S1 gives S3 its entry of term 4 as well: it is committed, and index 2 with it.
  committed = try quiet(window, [0, 1, 2, 3])
  try Test.eq(committed.nodes[0].commit_index, 3)
  try Test.eq(committed.history.committed.size, 3)
  # S1 dies. S5 comes back and stands in term 5 and 6, and the others have a later term in their logs: it is refused.
  up = [1, 2, 3, 4]
  back = try Cluster.apply(committed, Cluster.Op.Restart(4))
  stood = try quiet(try Cluster.apply(back, Cluster.Op.Tick(4, 20)), up)
  again = try quiet(try Cluster.apply(stood, Cluster.Op.Tick(4, 20)), up)
  try Test.eq(again.nodes[4].role, Core.Role.Candidate(["n4"]))
  # S2 leads, and S5 gets what the cluster committed in place of its own entry.
  next_leader = try until(try Cluster.apply(again, Cluster.Op.Tick(1, 30)), up, led_by("n1"))
  settled = try quiet(next_leader, up)
  for i in up
    try Test.eq(terms(settled, i).take(3), [1, 2, 4])
  end

  Test.eq(settled.nodes[1].commit_index, 4)
end

def leader_a() -> Core.Node = leader_with(Cluster.config(["a", "b", "c"], "a", 3))

# The node a of a, b and c, elected in term 1 with the vote of b: its log is its no-op, and it has sent it to b and c.
def leader_with(config: Core.Config) -> Core.Node
  node = Core.recover(config, 0, Cluster.fresh()).unwrap!
  stood = Core.step(node, Core.Input.Tick(node.deadline)).node
  voted = Rpc.Message.Voted(Rpc.VoteReply(term: 1, granted: true))
  Core.step(stood, Core.Input.Received("b", voted)).node
end

def test_a_new_leader_appends_a_noop_and_writes_it_while_it_sends_it() -> Result[Void]
  config = Cluster.config(["a", "b", "c"], "a", 3)
  node = Core.recover(config, 0, Cluster.fresh()).unwrap!
  stood = Core.step(node, Core.Input.Tick(node.deadline)).node
  voted = Rpc.Message.Voted(Rpc.VoteReply(term: 1, granted: true))
  won = Core.step(stood, Core.Input.Received("b", voted))
  noop = Types.Entry(index: 1, term: 1, kind: Types.EntryKind.Noop, data: Bytes.from_list([]).unwrap!)
  try Test.eq(won.node.role, Core.Role.Leader)
  try Test.eq(Log.to_list(won.node.log), [noop])
  heartbeat = Rpc.AppendEntries(term: 1, leader: "a", prev_index: 0, prev_term: 0, entries: [noop], leader_commit: 0)
  # The disk write is told before the sends, and the sends do not wait for it.
  Test.eq(
    won.effects,
    [
      Core.Effect.Persist(none, [noop]),
      Core.Effect.Send("b", Rpc.Message.Append(heartbeat)),
      Core.Effect.Send("c", Rpc.Message.Append(heartbeat)),
    ],
  )
end

def test_a_leader_counts_itself_only_for_what_its_disk_has_and_a_follower_replies_after_its_own() -> Result[Void]
  leader = leader_a()
  accepted = Core.step(leader, Core.Input.Propose(Cluster.command(7)))
  try Test.eq(accepted.effects[0], Core.Effect.Accepted(2, 1))
  try Test.eq(accepted.effects[1], Core.Effect.Persist(none, [Log.entry_at(accepted.node.log, 2).unwrap!]))
  # b has both entries on its disk, and a does not: two of three have index 2, but the leader is not one of them yet.
  ack = Rpc.Message.Appended(Rpc.AppendReply(term: 1, success: true, match_index: 2))
  waiting = Core.step(accepted.node, Core.Input.Received("b", ack))
  try Test.eq(waiting.node.commit_index, 0)
  try Test.eq(waiting.effects, [])
  # a's disk has the entry 1, then 2: now it counts, and the entries are for the state machine.
  one = Core.step(waiting.node, Core.Input.Persisted(1, 1))
  try Test.eq(one.node.commit_index, 1)
  try Test.eq(one.effects, [applying(one.node, 1)])
  both = Core.step(one.node, Core.Input.Persisted(2, 1))
  try Test.eq(both.node.commit_index, 2)
  Test.eq(both.effects, [applying(both.node, 2)])
end

def test_a_follower_replies_when_the_entries_are_on_its_disk_and_not_before() -> Result[Void]
  entry = Types.Entry(index: 1, term: 1, kind: Types.EntryKind.Command, data: Cluster.command(1))
  append = Rpc.AppendEntries(term: 1, leader: "a", prev_index: 0, prev_term: 0, entries: [entry], leader_commit: 1)
  follower = Cluster.voter(Cluster.fresh())
  heard = Core.step(follower, Core.Input.Received("a", Rpc.Message.Append(append)))
  # The term goes first, the entry to the disk, the commit to the state machine, and no reply yet.
  try Test.eq(
    heard.effects,
    [Core.Effect.SaveVote(1, none), Core.Effect.Persist(none, [entry]), Core.Effect.Apply([entry])],
  )

  # A report for an entry that is not the one in the log (another term) changes nothing.
  try Test.eq(Core.step(heard.node, Core.Input.Persisted(1, 9)).effects, [])
  durable = Core.step(heard.node, Core.Input.Persisted(1, 1))
  try Test.eq(
    durable.effects,
    [Core.Effect.Send("a", Rpc.Message.Appended(Rpc.AppendReply(term: 1, success: true, match_index: 1)))],
  )

  # The same message again changes nothing and is answered at once: what it vouches for is on the disk.
  again = Core.step(durable.node, Core.Input.Received("a", Rpc.Message.Append(append)))
  try Test.eq(again.node.log, durable.node.log)
  Test.eq(again.effects, durable.effects)
end

def test_a_follower_does_not_delete_a_committed_entry_even_when_a_leader_asks_it() -> Result[Void]
  first = Types.Entry(index: 1, term: 1, kind: Types.EntryKind.Command, data: Cluster.command(1))
  second = Types.Entry(index: 2, term: 1, kind: Types.EntryKind.Command, data: Cluster.command(2))
  first_two = Rpc.AppendEntries(
    term: 1,
    leader: "a",
    prev_index: 0,
    prev_term: 0,
    entries: [first, second],
    leader_commit: 2,
  )

  follower = Core.step(Cluster.voter(Cluster.fresh()), Core.Input.Received("a", Rpc.Message.Append(first_two))).node
  try Test.eq(follower.commit_index, 2)
  other = Types.Entry(index: 2, term: 2, kind: Types.EntryKind.Command, data: Cluster.command(9))
  wrong = Rpc.AppendEntries(term: 2, leader: "b", prev_index: 1, prev_term: 1, entries: [other], leader_commit: 2)
  stepped = Core.step(follower, Core.Input.Received("b", Rpc.Message.Append(wrong)))
  try Test.eq(stepped.node.log, follower.log)
  try Test.eq(stepped.node.commit_index, 2)
  Test.eq(
    stepped.effects,
    [
      Core.Effect.SaveVote(2, none),
      Core.Effect.Send("b", Rpc.Message.Appended(Rpc.AppendReply(term: 2, success: false, match_index: 0))),
    ],
  )
end

def test_a_leader_goes_back_for_a_follower_that_is_behind_and_sends_what_fits() -> Result[Void]
  big = (0...4).map(
    ->(k) {
      Types.Entry(
        index: k + 1,
        term: 1,
        kind: Types.EntryKind.Command,
        data: Bytes.from_list(List.repeat(k, 100)).unwrap!,
      )
    },
  )

  size = Term.encode(big[0]).unwrap!.size
  config = Cluster.config(["a", "b"], "a", 3).with(max_bytes: size * 2 + 1)
  saved = Core.Saved(term: 1, voted_for: none, log: Log.append(Log.empty(), big))
  node = Core.recover(config, 0, saved).unwrap!
  stood = Core.step(node, Core.Input.Tick(node.deadline)).node
  won = Core.step(stood, Core.Input.Received("b", Rpc.Message.Voted(Rpc.VoteReply(term: 2, granted: true))))
  try Test.eq(won.node.role, Core.Role.Leader)
  # b has nothing: it says so and the leader sends from the start, two entries that fit and not the four.
  behind = Rpc.AppendReply(term: 2, success: false, match_index: 0)
  back = Core.step(won.node, Core.Input.Received("b", Rpc.Message.Appended(behind)))
  case back.effects[0]
    Core.Effect.Send(_, Rpc.Message.Append(append)) ->
      try Test.eq(append.prev_index, 0)
      try Test.eq(append.entries.map(->(entry) { entry.index }), [1, 2])
    _ -> return error("no message")
  end

  # The same answer again, late, does not make a second message or go below what is known.
  Test.eq(Core.step(back.node, Core.Input.Received("b", Rpc.Message.Appended(behind))).effects, [])
end

def test_a_node_that_does_not_lead_says_who_does() -> Result[Void]
  follower = Core.step(Cluster.voter(Cluster.fresh()), Core.Input.Received("a", append_from("a"))).node
  try Test.eq(Core.step(follower, Core.Input.Propose(Cluster.command(1))).effects, [Core.Effect.NotLeader(some("a"))])
  candidate = Core.step(Cluster.voter(Cluster.fresh()), Core.Input.Tick(10)).node
  Test.eq(Core.step(candidate, Core.Input.Propose(Cluster.command(1))).effects, [Core.Effect.NotLeader(none)])
end

def append_from(leader: String) -> Rpc.Message
  Rpc.Message.Append(
    Rpc.AppendEntries(term: 1, leader: leader, prev_index: 0, prev_term: 0, entries: [], leader_commit: 0),
  )
end

def test_a_single_node_commits_what_its_disk_has() -> Result[Void]
  node = Core.start(Cluster.config(["a"], "a", 1), 0).unwrap!
  led = Core.step(node, Core.Input.Tick(node.deadline))
  try Test.eq(led.node.commit_index, 0)
  written = Core.step(led.node, Core.Input.Persisted(1, 1))
  try Test.eq(written.effects, [applying(written.node, 1)])
  proposed = Core.step(written.node, Core.Input.Propose(Cluster.command(4)))
  try Test.eq(proposed.effects[0], Core.Effect.Accepted(2, 1))
  stored = Core.step(proposed.node, Core.Input.Persisted(2, 1))
  Test.eq(stored.effects, [applying(stored.node, 2)])
end

# The effect that hands the state machine the entry at `index` of the log of the node.
def applying(node: Core.Node, index: Int) -> Core.Effect = Core.Effect.Apply([Log.entry_at(node.log, index).unwrap!])

def entry(index: Int, term: Int) -> Types.Entry
  Types.Entry(index: index, term: term, kind: Types.EntryKind.Command, data: Cluster.command(index))
end

def appended(
  term: Int,
  leader: String,
  prev: Int,
  prev_term: Int,
  entries: List[Types.Entry],
  commit: Int,
) -> Rpc.Message
  Rpc.Message.Append(
    Rpc.AppendEntries(
      term: term,
      leader: leader,
      prev_index: prev,
      prev_term: prev_term,
      entries: entries,
      leader_commit: commit,
    ),
  )
end

def success(term: Int, index: Int) -> Rpc.Message
  Rpc.Message.Appended(Rpc.AppendReply(term: term, success: true, match_index: index))
end

def sends(effects: List[Core.Effect]) -> List[Core.Effect]
  effects.select(
    ->(effect) {
      case effect
        Core.Effect.Send(_, _) -> true
        _ -> false
      end
    },
  )
end

def test_a_reply_that_waits_for_the_disk_does_not_survive_a_new_term() -> Result[Void]
  # The leader a sent 1 to 3 of term 1, and v has them to write: its reply to a waits.
  held = Core.step(
    Cluster.voter(Cluster.fresh()),
    Core.Input.Received("a", appended(1, "a", 0, 0, [entry(1, 1), entry(2, 1), entry(3, 1)], 0)),
  )

  try Test.eq(held.node.ack, some(Core.Ack(leader: "a", match_index: 3, round: 0)))
  # a crashes, comes back with less and asks for a vote in term 2, which v refuses for its longer log, but the
  # term moves.
  asked = Core.step(held.node, Core.Input.Received("a", Cluster.request(2, "a", 0, 0)))
  try Test.eq(asked.node.term, 2)
  try Test.eq(asked.node.ack, none)
  # The disk of v gets to 3 of term 1: it says nothing, as it would be a reply of term 2 about entries of term 1.
  late = Core.step(asked.node, Core.Input.Persisted(3, 1))
  try Test.eq(late.effects, [])
  try Test.eq(late.node.persisted, 3)
  # The same when v stands for election itself in a later term.
  stood = Core.step(held.node, Core.Input.Tick(held.node.deadline)).node
  try Test.eq(stood.ack, none)
  Test.eq(Core.step(stood, Core.Input.Persisted(3, 1)).effects, [])
end

def test_a_leader_that_is_elected_again_starts_from_what_it_knows_nothing_of_its_peers() -> Result[Void]
  leader = leader_a()
  known = Core.step(leader, Core.Input.Received("b", success(1, 1))).node
  try Test.eq(known.progress.get("b", Core.Progress(next_index: 0, match_index: 0)).match_index, 1)
  # A later term makes it a follower, with no progress of a leader, whose deadline then comes: it stands and
  # wins again.
  deposed = Core.step(known, Core.Input.Received("b", Cluster.request(5, "b", 1, 1))).node
  try Test.eq(deposed.role, Core.Role.Follower(none))
  try Test.eq(deposed.progress.size, 0)
  stood = Core.step(deposed, Core.Input.Tick(deposed.deadline)).node
  try Test.eq(stood.progress.size, 0)
  again = Core.step(stood, Core.Input.Received("c", Rpc.Message.Voted(Rpc.VoteReply(term: 6, granted: true)))).node
  try Test.eq(again.role, Core.Role.Leader)
  Test.eq(
    again.progress.get("b", Core.Progress(next_index: 0, match_index: 9)),
    Core.Progress(next_index: 2, match_index: 0, inflight: true),
  )
end

def test_a_follower_commits_what_the_message_vouches_for_and_not_its_stale_suffix() -> Result[Void]
  # v has 1 to 3 from a leader of term 1. A leader of term 2 that has only 1 of them says that 3 are committed.
  stale = Core.step(
    Cluster.voter(Cluster.fresh()),
    Core.Input.Received("a", appended(1, "a", 0, 0, [entry(1, 1), entry(2, 1), entry(3, 1)], 0)),
  )

  heartbeat = Core.step(stale.node, Core.Input.Received("b", appended(2, "b", 1, 1, [], 3)))
  try Test.eq(heartbeat.node.commit_index, 1)
  Test.eq(heartbeat.effects.last, applying(heartbeat.node, 1))
end

def test_a_leader_does_not_believe_a_follower_that_matches_past_its_log() -> Result[Void]
  leader = leader_a()
  stepped = Core.step(leader, Core.Input.Received("b", success(1, 99)))
  try Test.eq(
    stepped.node.progress.get("b", Core.Progress(next_index: 0, match_index: 0)),
    Core.Progress(next_index: 2, match_index: 1, version: some(0)),
  )

  try Test.eq(Core.step(stepped.node, Core.Input.Received("c", success(1, 99))).node.commit_index, 1)
  Test.eq(stepped.node.commit_index, 0)
end

def test_a_new_entry_goes_to_a_peer_with_nothing_in_flight_and_the_heartbeat_is_the_retry() -> Result[Void]
  # The no-op is in flight to b and c until they answer, and two answers commit it.
  answered = Core.step(
    Core.step(leader_a(), Core.Input.Received("b", success(1, 1))).node,
    Core.Input.Received("c", success(1, 1)),
  )

  try Test.eq(answered.node.commit_index, 1)
  # Five commands before any reply: one message to each peer, for the first, and none for the rest.
  proposals = (0...5).map(->(k) { k })
  current = answered.node
  total: List[Core.Effect] = []
  for k in proposals
    stepped = Core.step(current, Core.Input.Propose(Cluster.command(k)))
    current = stepped.node
    total = total + sends(stepped.effects)
  end

  try Test.eq(total.size, 2)
  try Test.eq(Log.to_list(current.log).size, 6)
  # The heartbeat sends again to both, all they lack.
  beat = Core.step(current, Core.Input.Tick(current.heartbeat_at))
  try Test.eq(sends(beat.effects).size, 2)
  # b has the first of them on disk: it gets the rest in one message, before the entries that this commits are applied.
  written = Core.step(beat.node, Core.Input.Persisted(6, 1)).node
  reply = Core.step(written, Core.Input.Received("b", success(1, 2)))
  try Test.eq(reply.effects.size, 2)
  try Test.eq(reply.effects[1], applying(reply.node, 2))
  case reply.effects[0]
    Core.Effect.Send("b", Rpc.Message.Append(append)) -> Test.eq(append.entries.map(->(e) { e.index }), [3, 4, 5, 6])
    _ -> error("the first effect is not a send to b")
  end
end

def test_a_command_over_the_limit_is_rejected_and_one_under_it_is_taken() -> Result[Void]
  leader = leader_with(Cluster.config(["a", "b", "c"], "a", 3).with(max_bytes: 80))
  big = Core.step(leader, Core.Input.Propose(Bytes.from_list(List.repeat(1, 100)).unwrap!))
  try Test.eq(big.effects, [Core.Effect.Rejected(Types.TOO_LARGE)])
  try Test.eq(big.node.log, leader.log)
  small = Core.step(leader, Core.Input.Propose(Cluster.command(1)))
  Test.eq(small.effects[0], Core.Effect.Accepted(2, 1))
end

# `Term` writes at most 64 MiB: an entry past that has no size to compare with `max_bytes`, and is too large however
# large the frames are.
def test_a_command_that_cannot_be_encoded_is_rejected_even_when_the_limit_is_above_what_term_writes() -> Result[Void]
  leader = leader_with(Cluster.config(["a", "b", "c"], "a", 3).with(max_bytes: 100_000_000))
  huge = Core.step(leader, Core.Input.Propose(("x" * 67_108_864).bytes))
  try Test.eq(huge.effects, [Core.Effect.Rejected(Types.TOO_LARGE)])
  try Test.eq(huge.node.log, leader.log)
  small = Core.step(leader, Core.Input.Propose(Cluster.command(1)))
  Test.eq(small.effects[0], Core.Effect.Accepted(2, 1))
end

def test_a_commit_of_several_entries_hands_them_to_the_state_machine_in_one_apply_in_order() -> Result[Void]
  entries = [entry(1, 1), entry(2, 1), entry(3, 1)]
  heard = Core.step(Cluster.voter(Cluster.fresh()), Core.Input.Received("a", appended(1, "a", 0, 0, entries, 3)))
  try Test.eq(heard.node.commit_index, 3)
  Test.eq(heard.effects.last, Core.Effect.Apply(entries))
end

def test_a_follower_sends_its_reply_before_it_applies() -> Result[Void]
  first = Core.step(Cluster.voter(Cluster.fresh()), Core.Input.Received("a", appended(1, "a", 0, 0, [entry(1, 1)], 0)))
  durable = Core.step(first.node, Core.Input.Persisted(1, 1))
  committed = Core.step(durable.node, Core.Input.Received("a", appended(1, "a", 1, 1, [], 1)))
  Test.eq(committed.effects, [Core.Effect.Send("a", success(1, 1)), applying(committed.node, 1)])
end

def test_a_leader_sends_a_peer_whose_link_came_up_what_it_lacks_and_moves_no_other_time() -> Result[Void]
  leader = leader_a()
  reached = Core.step(leader, Core.Input.Reached("c"))
  try Test.eq(reached.effects.size, 1)
  case reached.effects[0]
    Core.Effect.Send("c", Rpc.Message.Append(append)) ->
      try Test.eq(append.term, leader.term)
      try Test.eq(append.entries.map(->(e) { e.index }), [1])
    _ -> return error("the leader did not send to c alone")
  end

  # The next heartbeat is where it was, and the other peer is not sent a thing.
  try Test.eq(reached.node.heartbeat_at, leader.heartbeat_at)
  # A peer that is not a member, a follower and a candidate send nothing.
  try Test.eq(Core.step(leader, Core.Input.Reached("z")).effects, [])
  follower = Core.recover(Cluster.config(["a", "b", "c"], "a", 3), 0, Cluster.fresh()).unwrap!
  try Test.eq(Core.step(follower, Core.Input.Reached("b")).effects, [])
  candidate = Core.step(follower, Core.Input.Tick(follower.deadline)).node
  Test.eq(Core.step(candidate, Core.Input.Reached("b")).effects, [])
end
