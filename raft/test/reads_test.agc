import Cluster from "cluster"
import Core from "../src/core/core"
import Log from "../src/core/log"
import Rpc from "../src/core/rpc"
import Sim from "sim"

# The reads of the leader (thesis 6.4) in the core, one rule at a time. The properties are the simulator's: its
# `Read` act asks every leader, and `Invariants.reading` checks every answer after every step (see sim_test.agc).
private

def names() -> List[String] = ["a", "b", "c"]

# `a` leads term 1 of a group of three, with its no-op at index 1 sent to b and c, and no disk report yet.
def leader() -> Core.Node
  node = Core.recover(Cluster.config(names(), "a", 3), 0, Cluster.fresh()).unwrap!
  candidate = Core.step(node, Core.Input.Tick(node.deadline)).node
  Core.step(candidate, Core.Input.Received("b", Rpc.Message.Voted(Rpc.VoteReply(term: 1, granted: true)))).node
end

def reply(round: Int, success: Bool = true, match: Int = 1) -> Rpc.Message
  Rpc.Message.Appended(Rpc.AppendReply(term: 1, success: success, match_index: match, round: round))
end

def hear(node: Core.Node, from: String, message: Rpc.Message) -> Core.Stepped
  Core.step(node, Core.Input.Received(from, message))
end

# The no-op is on the disk of `a` and of `b`: committed at index 1.
def committed() -> Core.Node
  written = Core.step(leader(), Core.Input.Persisted(1, 1)).node
  hear(written, "b", reply(0)).node
end

def rounds(effects: List[Core.Effect]) -> List[Int]
  effects.flat_map(
    ->(effect) {
      case effect
        Core.Effect.Send(_, Rpc.Message.Append(append)) -> [append.round]
        _ -> []
      end
    },
  )
end

# The kind of each effect, in order: the contract of `Core.step` is the order of this list.
def shape(effects: List[Core.Effect]) -> List[String]
  effects.map(
    ->(effect) {
      case effect
        Core.Effect.SaveVote(_, _) -> "save"
        Core.Effect.SaveCommit(_, _) -> "commit"
        Core.Effect.Persist(_, _) -> "persist"
        Core.Effect.Send(_, Rpc.Message.Append(append)) -> "send #{append.round}"
        Core.Effect.Send(_, _) -> "send"
        Core.Effect.Apply(entries) -> "apply #{entries.size}"
        Core.Effect.Snapshot(index, _) -> "snapshot #{index}"
        Core.Effect.SaveSnapshot(_, _) -> "save_snapshot"
        Core.Effect.Restore(_) -> "restore"
        Core.Effect.Accepted(_, _) -> "accepted"
        Core.Effect.NotLeader(_) -> "not_leader"
        Core.Effect.Rejected(_, _) -> "rejected"
        Core.Effect.Settled(_) -> "settled"
        Core.Effect.ReadReady(id, _) -> "ready #{id}"
        Core.Effect.ReadFailed(id, _) -> "failed #{id}"
        Core.Effect.Deposed -> "deposed"
      end
    },
  )
end

def readies(effects: List[Core.Effect]) -> List[Core.Effect]
  effects.select(
    ->(effect) {
      case effect
        Core.Effect.ReadReady(_, _) -> true
        Core.Effect.ReadFailed(_, _) -> true
        Core.Effect.Deposed -> true
        _ -> false
      end
    },
  )
end

def test_a_read_waits_for_an_entry_of_the_term_to_commit_then_for_a_round_of_heartbeats() -> Result[Void]
  asked = Core.step(leader(), Core.Input.Read(7))
  # Nothing is sent for it yet: the commit index may be behind what earlier leaders committed.
  try Test.eq(asked.effects, [])
  written = Core.step(asked.node, Core.Input.Persisted(1, 1))
  try Test.eq(readies(written.effects), [])
  # The no-op commits with the ack of b: the read takes the commit index and a round starts, for both peers.
  committing = hear(written.node, "b", reply(0))
  try Test.eq(committing.node.commit_index, 1)
  try Test.eq(committing.node.reads, [Core.Read(id: 7, index: 1, round: 1)])
  try Test.eq(rounds(committing.effects), [1, 1])
  try Test.eq(readies(committing.effects), [])
  # An ack of the round before is no confirmation: it may have been sent before the read.
  try Test.eq(readies(hear(committing.node, "c", reply(0)).effects), [])
  Test.eq(readies(hear(committing.node, "c", reply(1)).effects), [Core.Effect.ReadReady(7, 1)])
end

def test_a_refusal_in_the_term_confirms_the_leader_as_an_ack_does() -> Result[Void]
  asked = Core.step(committed(), Core.Input.Read(7))
  try Test.eq(rounds(asked.effects), [1, 1])
  Test.eq(readies(hear(asked.node, "c", reply(1, false, 0)).effects), [Core.Effect.ReadReady(7, 1)])
end

def test_reads_that_come_while_a_round_is_out_share_the_next_one() -> Result[Void]
  first = Core.step(committed(), Core.Input.Read(1))
  try Test.eq(rounds(first.effects), [1, 1])
  second = Core.step(first.node, Core.Input.Read(2))
  third = Core.step(second.node, Core.Input.Read(3))
  try Test.eq(second.effects, [])
  try Test.eq(third.effects, [])
  # The first round confirms the first read, and the next round starts for the two that waited.
  confirmed = hear(third.node, "b", reply(1))
  try Test.eq(readies(confirmed.effects), [Core.Effect.ReadReady(1, 1)])
  try Test.eq(rounds(confirmed.effects), [2, 2])
  later = hear(confirmed.node, "c", reply(2))
  try Test.eq(readies(later.effects), [Core.Effect.ReadReady(2, 1), Core.Effect.ReadReady(3, 1)])
  Test.eq(later.node.reads, [])
end

def test_a_commit_with_a_read_ready_and_a_round_due_sends_then_applies_then_answers() -> Result[Void]
  first = Core.step(committed(), Core.Input.Read(7))
  # The second read waits for the round after the first, which is out.
  second = Core.step(first.node, Core.Input.Read(8))
  proposed = Core.step(second.node, Core.Input.Propose("x".bytes))
  durable = Core.step(proposed.node, Core.Input.Persisted(2, 1))
  committing = hear(durable.node, "b", reply(1, true, 2))
  try Test.eq(committing.node.commit_index, 2)
  Test.eq(shape(committing.effects), ["send 2", "send 2", "apply 1", "ready 7", "commit"])
end

def test_the_sends_of_a_round_go_before_the_read_that_an_ack_answers() -> Result[Void]
  first = Core.step(committed(), Core.Input.Read(7))
  second = Core.step(first.node, Core.Input.Read(8))
  Test.eq(shape(hear(second.node, "b", reply(1)).effects), ["send 2", "send 2", "ready 7"])
end

def test_a_leader_that_steps_down_says_so_once_and_drops_the_reads_it_holds() -> Result[Void]
  waiting = Core.step(leader(), Core.Input.Read(1)).node
  round = Core.step(Core.step(committed(), Core.Input.Read(2)).node, Core.Input.Read(3)).node
  higher = Rpc.Message.Voted(Rpc.VoteReply(term: 2, granted: false))
  try Test.eq(readies(hear(waiting, "b", higher).effects), [Core.Effect.Deposed])
  stopped = hear(round, "c", higher)
  try Test.eq(readies(stopped.effects), [Core.Effect.Deposed])
  try Test.eq(hear(stopped.node, "c", higher).effects, [])
  try Test.eq(stopped.node.reads, [])
  # A read that is late finds a node that follows nobody.
  Test.eq(Core.step(stopped.node, Core.Input.Read(4)).effects, [Core.Effect.ReadFailed(4, none)])
end

def test_a_follower_does_not_take_a_read_and_says_who_leads() -> Result[Void]
  appended = Rpc.Message.Append(
    Rpc.AppendEntries(term: 1, leader: "a", prev_index: 0, prev_term: 0, entries: [], leader_commit: 0),
  )

  follower = hear(Cluster.voter(Cluster.fresh()), "a", appended).node
  try Test.eq(Core.step(follower, Core.Input.Read(1)).effects, [Core.Effect.ReadFailed(1, some("a"))])
  candidate = Core.step(Cluster.voter(Cluster.fresh()), Core.Input.Tick(10)).node
  Test.eq(Core.step(candidate, Core.Input.Read(1)).effects, [Core.Effect.ReadFailed(1, none)])
end

def test_a_group_of_one_answers_once_its_entry_is_committed() -> Result[Void]
  node = Core.start(Cluster.config(["a"], "a", 1), 0).unwrap!
  led = Core.step(node, Core.Input.Tick(node.deadline)).node
  asked = Core.step(led, Core.Input.Read(5))
  try Test.eq(asked.effects, [])
  Test.eq(readies(Core.step(asked.node, Core.Input.Persisted(1, 1)).effects), [Core.Effect.ReadReady(5, 1)])
end

def test_a_follower_echoes_the_round_in_its_reply_whether_it_agrees_or_not_and_after_its_disk() -> Result[Void]
  entry = Log.entry_at(Cluster.log_of([1]), 1).unwrap!
  append = Rpc.AppendEntries(
    term: 1,
    leader: "a",
    prev_index: 0,
    prev_term: 0,
    entries: [entry],
    leader_commit: 0,
    round: 4,
  )

  held = Core.step(Cluster.voter(Cluster.fresh()), Core.Input.Received("a", Rpc.Message.Append(append)))
  # The reply waits for the disk, and a later round that comes meanwhile is the one it echoes.
  try Test.eq(held.node.ack, some(Core.Ack(leader: "a", match_index: 1, round: 4)))
  again = Core.step(held.node, Core.Input.Received("a", Rpc.Message.Append(append.with(round: 6))))
  written = Core.step(again.node, Core.Input.Persisted(1, 1))
  try Test.eq(
    written.effects,
    [Core.Effect.Send("a", Rpc.Message.Appended(Rpc.AppendReply(term: 1, success: true, match_index: 1, round: 6)))],
  )

  gap = append.with(prev_index: 5, prev_term: 1, round: 9)
  refused = Core.step(Cluster.voter(Cluster.fresh()), Core.Input.Received("a", Rpc.Message.Append(gap)))
  Test.eq(
    refused.effects.drop(1),
    [Core.Effect.Send("a", Rpc.Message.Appended(Rpc.AppendReply(term: 1, success: false, match_index: 0, round: 9)))],
  )
end

# A leader in a minority hears nothing, so a read that is asked of it is not answered, and it is failed when it hears
# of the term of the new leader.
def test_a_leader_cut_off_answers_no_read_and_fails_it_when_it_hears_of_the_new_term() -> Result[Void]
  quiet = Sim.Plan(
    size: 3,
    sim_seed: 11,
    batch: 64,
    snapshot_every: 1_000_000,
    rates: Sim.Rates(drop: 0, duplicate: 0, jitter: 0, disk: 0),
    moves: [],
    tail: 100_000,
  )

  s = try Sim.until(Sim.start(quiet), 300, ->(x) { Sim.stable?(x) }, "no stable leader")
  old = Sim.leaders(s)[0]
  cut = try Sim.act(s, Sim.Act.Isolate(0, 80))
  asked = try Sim.act(cut, Sim.Act.Read(0))
  replaced = try Sim.until(asked, asked.clock + 100, ->(x) { Sim.leaders(x).size == 2 }, "no new leader")
  # Both leaders are asked: the new one answers, and the old one holds its read, as no majority acks it.
  again = try Sim.act(replaced, Sim.Act.Read(0))
  settled = try Sim.until(
    again,
    again.clock + 30,
    ->(x) { x.cluster.history.reads.size == 2 and x.cluster.nodes[old].reads.size == 2 },
    "the old leader did not hold its reads",
  )

  try Test.eq(settled.cluster.history.reads.keys.select(->(at) { at.start_with?("#{old}/") }).size, 2)
  healed = try Sim.until(settled, settled.clock + 200, ->(x) { x.cluster.history.reads.empty? }, "never failed")
  Test.eq(healed.cluster.nodes[old].role == Core.Role.Leader, false)
end

def test_reads_that_are_abandoned_are_dropped_from_the_leader_and_the_queue() -> Result[Void]
  waiting = Core.step(leader(), Core.Input.Read(1)).node
  try Test.eq(waiting.queued, [1])
  try Test.eq(Core.step(waiting, Core.Input.Abandon([1])).node.queued, [])
  asked = Core.step(Core.step(committed(), Core.Input.Read(2)).node, Core.Input.Read(3)).node
  try Test.eq(asked.reads.size, 2)
  dropped = Core.step(asked, Core.Input.Abandon([2, 9])).node
  Test.eq(dropped.reads, [Core.Read(id: 3, index: 1, round: 2)])
end

# Delivers the messages that are in flight among the nodes `up`, and the writes of those nodes, until none is left.
def quiet(c: Cluster.Cluster, up: List[Int]) -> Result[Cluster.Cluster]
  current = c
  for _ in 0...400
    flight = current.wire.find_index(->(f) { up.include?(f.to) and up.include?(f.from) })
    waiting = up.select(->(i) { not current.writes[i].empty? })
    if flight.some?
      current = try Cluster.deliver(current, flight.unwrap!)
    elsif not waiting.empty?
      current = try Cluster.flush(current, waiting[0])
    else
      return ok(current)
    end
  end

  error("the nodes never went quiet")
end

# The replies to a round of heartbeats are late: the followers sent them, and then elected a leader that committed
# commands the old leader does not know. A read that the old leader is asked for after that must not be confirmed by
# those replies (they answer a message that was sent before the read), while the read that they do answer is ready.
def test_a_reply_to_a_round_that_was_sent_before_a_read_does_not_confirm_it() -> Result[Void]
  start = try Cluster.elected(Cluster.cluster(3, 5, [[], [], []]), 100)
  found = try Cluster.fair(start, 6)
  old = found.names.find_index(->(name) { name == Cluster.leaders_now(found)[0] }).unwrap!
  others = (0...3).select(->(i) { i != old })
  asked = try Cluster.apply(found, Cluster.Op.Read(old))
  # The followers get the round and reply; the replies are held back.
  heard = asked
  for _ in 1..2
    heard = try Cluster.deliver(heard, heard.wire.find_index(->(f) { f.from == old }).unwrap!)
  end

  try Test.eq(heard.wire.select(->(f) { f.to == old }).size, 2)
  # They elect a leader without the old one and commit a command that the old one does not know.
  elected = try quiet(try Cluster.apply(heard, Cluster.Op.Tick(others[0], 15)), others)
  try Test.eq(elected.nodes[others[0]].role, Core.Role.Leader)
  given = try quiet(try Cluster.apply(elected, Cluster.Op.Propose(others[0])), others)
  try Test.assert(given.history.committed.size > found.nodes[old].commit_index, "the new leader committed nothing")
  second = try Cluster.apply(given, Cluster.Op.Read(old))
  try Test.eq(second.history.reads.size, 2)
  # The late replies reach the old leader: they confirm the read that they answer, and not the one that came after.
  late = second
  for _ in 1..2
    late = try Cluster.deliver(late, late.wire.find_index(->(f) { f.to == old and reply?(f.message) }).unwrap!)
  end

  try Test.eq(late.nodes[old].reads.size, 1)
  Test.eq(late.history.reads.size, 1)
end

def reply?(message: Rpc.Message) -> Bool
  case message
    Rpc.Message.Appended(_) -> true
    _ -> false
  end
end
