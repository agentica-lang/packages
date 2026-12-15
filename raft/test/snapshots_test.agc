import Prop from "pkg/prop/prop"
import Cluster from "cluster"
import Core from "../src/core/core"
import Log from "../src/core/log"
import Rpc from "../src/core/rpc"
import Snapshots from "../src/core/snapshots"
import Types from "../src/types"

# The snapshots of the core: a snapshot cut in chunks and put together again whatever the order of the chunks, the
# leader that sends one to a follower whose entries it no longer has, the follower that installs it (and keeps the
# entries after it when it has the entry that it ends with), and the node that asks for one every `snapshot_every`
# entries. The whole of it, with a network that loses and a disk that is slow, is in sim_test.agc.
private

MEMBERS = ["a", "b", "c"]
# Not the version of the package, so a snapshot that a follower puts together shows that it carried the leader's.
VERSION = 3

def bytes_of(size: Int) -> Bytes = Bytes.concat(List.repeat(Bytes.from_list([7]).unwrap!, size))

def snapshot(index: Int, term: Int, size: Int) -> Types.Snapshot
  Types.Snapshot(
    index: index,
    term: term,
    members: Types.voters(MEMBERS),
    bytes: bytes_of(size).slice(0, size),
    machine_version: VERSION,
  )
end

def install(snapshot: Types.Snapshot, chunk: Snapshots.Chunk, term: Int = 1) -> Rpc.InstallSnapshot
  Rpc.InstallSnapshot(
    term: term,
    leader: "b",
    last_index: snapshot.index,
    last_term: snapshot.term,
    members: snapshot.members,
    offset: chunk.offset,
    data: chunk.data,
    done: chunk.done,
    machine_version: snapshot.machine_version,
  )
end

# The chunks of a snapshot, from the start, each at most `limit` long.
def chunks(snapshot: Types.Snapshot, limit: Int) -> List[Snapshots.Chunk]
  parts: List[Snapshots.Chunk] = []
  offset = 0
  while true
    part = Snapshots.chunk(snapshot, offset, limit)
    parts = parts.push(part)
    break if part.done

    offset = offset + part.data.size
  end

  parts
end

# What a follower holds after the leader sends the snapshot one chunk at a time, going on from the offset that
# each reply
# gives, with `stale` chunks (by position, modulo the number of chunks) that the network delivers before each
# fresh one.
def delivered(snapshot: Types.Snapshot, limit: Int, stale: List[Int]) -> Result[Optional[Types.Snapshot]]
  held: Optional[Snapshots.Incoming] = none
  whole: Optional[Types.Snapshot] = none
  parts = chunks(snapshot, limit)
  offset = 0
  step = 0
  while whole.none?
    return error("the snapshot was not put together after #{step} chunks") if step > parts.size * (stale.size + 2)

    if not stale.empty?
      late = Snapshots.take(held, 1, install(snapshot, parts[stale[step % stale.size] % parts.size]))
      held = late.incoming
      whole = late.snapshot
    end

    part = Snapshots.chunk(snapshot, offset, limit)
    taken = Snapshots.take(held, 1, install(snapshot, part))
    held = taken.incoming
    whole = either(whole, taken.snapshot)
    offset = taken.received
    step = step + 1
  end

  ok(whole)
end

def either(a: Optional[Types.Snapshot], b: Optional[Types.Snapshot]) -> Optional[Types.Snapshot]
  case a
    some(_) -> a
    none -> b
  end
end

def sizes() -> Prop.Gen[Prop.Pair[Int, Prop.Pair[Int, List[Int]]]]
  Prop.pair(Prop.int(0, 300), Prop.pair(Prop.int(1, 80), Prop.list(Prop.int(0, 20), 6)))
end

def test_the_chunks_of_a_snapshot_put_together_are_the_snapshot_whatever_their_size() -> Result[Void]
  Prop.check(sizes(), Prop.Config(runs: 300)) do |p|
    made = snapshot(9, 2, p.first)
    parts = chunks(made, p.second.first)
    try Prop.eq(parts.all?(->(part) { part.data.size <= p.second.first }), true)
    try Prop.eq(parts.filter(->(part) { part.done }).size, 1)
    held: Optional[Snapshots.Incoming] = none
    whole: Optional[Types.Snapshot] = none
    for part in parts
      taken = Snapshots.take(held, 1, install(made, part))
      held = taken.incoming
      whole = taken.snapshot
    end

    Test.assert(whole == some(made), "the snapshot was not put together")
  end
end

# The shell gives the core a `max_bytes` of the frame less `Rpc.install_overhead`: every chunk but the last is that
# long, the last is not longer, and each one's frame, with the widest numbers a message can carry, fits the frame.
def test_every_chunk_but_the_last_fills_the_frame_and_no_frame_is_over_it() -> Result[Void]
  overhead = try Rpc.install_overhead("g", "b", Types.voters(MEMBERS))
  Prop.check(Prop.pair(Prop.int(1, 400), Prop.int(1, 60)), Prop.Config(runs: 200)) do |p|
    limit = p.second
    widest = snapshot(Rpc.WIDEST_INT, Rpc.WIDEST_INT, p.first).with(machine_version: Rpc.WIDEST_INT)
    parts = chunks(widest, limit)
    try Prop.eq(parts.take(parts.size - 1).all?(->(part) { part.data.size == limit }), true)
    try Prop.eq(parts.last.data.size >= 1 and parts.last.data.size <= limit, true)
    for part in parts
      sent = install(widest, part, Rpc.WIDEST_INT).with(offset: Rpc.WIDEST_INT, round: Rpc.WIDEST_INT)
      frame = try Rpc.encode(Rpc.Envelope(group: "g", from: "b", message: Rpc.Message.Install(sent)))
      try Prop.eq(frame.size <= limit + overhead, true)
    end

    ok()
  end
end

def test_chunks_that_come_again_or_ahead_of_their_turn_change_nothing_and_the_snapshot_is_whole() -> Result[Void]
  Prop.check(sizes(), Prop.Config(runs: 300)) do |p|
    made = snapshot(9, 2, p.first)
    whole = try delivered(made, p.second.first, p.second.second)
    Test.assert(whole == some(made), "the snapshot was not put together")
  end
end

def test_a_chunk_that_is_not_the_next_is_answered_with_how_far_the_follower_is_and_another_snapshot_restarts() -> Result[Void]
  made = snapshot(9, 2, 100)
  parts = chunks(made, 30)
  first = Snapshots.take(none, 1, install(made, parts[0]))
  try Test.eq(first.received, 30)
  ahead = Snapshots.take(first.incoming, 1, install(made, parts[2]))
  try Test.eq(ahead.received, 30)
  try Test.eq(ahead.snapshot.none?, true)
  again = Snapshots.take(ahead.incoming, 1, install(made, parts[0]))
  try Test.eq(again.received, 30)
  # Another snapshot, another leader or another term begins from its first chunk, and a late chunk of it is not taken.
  other = snapshot(12, 2, 100)
  starts = Snapshots.take(first.incoming, 1, install(other, chunks(other, 30)[0]))
  try Test.eq(starts.received, 30)
  late = Snapshots.take(starts.incoming, 1, install(made, parts[1]))
  try Test.eq(late.received, 0)
  try Test.eq(late.incoming.unwrap!.last_index, 12)
  moved = Snapshots.take(first.incoming, 2, install(made, parts[1], 2))
  Test.eq(moved.received, 0)
end

# A follower of the group a, b, c at term 1, with the entries 1 to `last` of term 1 in its log.
def follower(last: Int, every: Int = 4_096) -> Core.Node
  saved = Core.Saved(term: 1, voted_for: none, log: Cluster.log_of(List.repeat(1, last)))
  Core.recover(Cluster.config(MEMBERS, "a", 3, 64, every, 40), 0, saved).unwrap!
end

def replies(effects: List[Core.Effect]) -> List[Rpc.Message]
  effects.flat_map(
    ->(effect) {
      case effect
        Core.Effect.Send(_, message) -> [message]
        _ -> []
      end
    },
  )
end

def received(node: Core.Node, made: Types.Snapshot, chunk: Snapshots.Chunk) -> Core.Stepped
  Core.step(node, Core.Input.Received("b", Rpc.Message.Install(install(made, chunk))))
end

def match_of(message: Rpc.Message) -> Int
  case message
    Rpc.Message.Appended(reply) -> reply.match_index
    _ -> -1
  end
end

def test_a_follower_installs_the_snapshot_when_the_last_chunk_comes_and_replies_when_the_disk_has_it() -> Result[Void]
  made = snapshot(3, 1, 60)
  parts = chunks(made, 25)
  node = follower(2)
  first = received(node, made, parts[0])
  try Test.eq(replies(first.effects), [Rpc.Message.Installed(Rpc.SnapshotReply(term: 1, last_index: 3, received: 25))])
  middle = received(first.node, made, parts[1])
  last = received(middle.node, made, parts[2])
  try Test.eq(last.node.commit_index, 3)
  try Test.eq(Log.base_index(last.node.log), 3)
  try Test.eq(last.node.snapshot, some(made))
  # The entries before the snapshot are dropped and the one after it is not there: the log replaces what it held.
  try Test.eq(Log.last_index(last.node.log), 3)
  shape = last.effects.map(
    ->(effect) {
      case effect
        Core.Effect.SaveSnapshot(held, tail) -> "save #{held.index} #{tail}"
        Core.Effect.Restore(held) -> "restore #{held.index}"
        Core.Effect.Send(_, _) -> "send"
        _ -> "other"
      end
    },
  )

  # The log has the entries 1 and 2 and not 3: the snapshot replaces it, and the reply waits for the disk.
  try Test.eq(shape, ["save 3 Tail.Drop", "restore 3"])
  done = Core.step(last.node, Core.Input.Persisted(3, 1))
  try Test.eq(replies(done.effects).map(&match_of), [3])
  # A chunk that comes again, now that the snapshot is held, is confirmed and installs nothing.
  again = received(done.node, made, parts[2])
  try Test.eq(replies(again.effects).map(&match_of), [3])
  Test.eq(again.effects.size, 1)
end

def test_a_follower_keeps_the_entries_after_the_snapshot_when_its_log_has_the_entry_that_it_ends_with() -> Result[Void]
  made = snapshot(3, 1, 10)
  node = follower(5)
  stepped = received(node, made, chunks(made, 100)[0])
  try Test.eq(Log.base_index(stepped.node.log), 3)
  try Test.eq(Log.last_index(stepped.node.log), 5)
  try Test.eq(stepped.node.commit_index, 3)
  tails = stepped.effects.filter(
    ->(effect) {
      case effect
        Core.Effect.SaveSnapshot(_, tail) -> tail == Types.Tail.Keep
        _ -> false
      end
    },
  )

  try Test.eq(tails.size, 1)
  # The entries are on the disk, so the reply does not wait for the snapshot.
  Test.eq(replies(stepped.effects).map(&match_of), [3])
end

def test_a_follower_drops_its_whole_log_when_the_snapshot_ends_in_an_entry_that_it_does_not_have() -> Result[Void]
  made = snapshot(3, 2, 10)
  stepped = received(follower(5), made, chunks(made, 100)[0])
  try Test.eq(Log.base_index(stepped.node.log), 3)
  try Test.eq(Log.base_term(stepped.node.log), 2)
  try Test.eq(Log.last_index(stepped.node.log), 3)
  try Test.eq(stepped.node.persisted, 0)
  Test.eq(stepped.effects[0], Core.Effect.SaveSnapshot(made, Types.Tail.Drop))
end

def test_a_follower_does_not_install_a_snapshot_of_an_older_term_or_one_that_it_has_committed() -> Result[Void]
  made = snapshot(3, 1, 10)
  stale = Core.step(follower(5), Core.Input.Received("b", Rpc.Message.Install(install(made, chunks(made, 100)[0], 0))))
  try Test.eq(replies(stale.effects), [Rpc.Message.Installed(Rpc.SnapshotReply(term: 1, last_index: 3, received: 0))])
  try Test.eq(Log.base_index(stale.node.log), 0)
  committed = follower(5).with(commit_index: 4)
  covered = received(committed, made, chunks(made, 100)[0])
  try Test.eq(Log.base_index(covered.node.log), 0)
  Test.eq(replies(covered.effects).map(&match_of), [3])
end

# A node asks for a snapshot after the step that moves its commit index `snapshot_every` past the snapshot. Its log
# keeps the last `snapshot_every` entries before it, and what the storage gives back starts after it.
def test_a_node_asks_for_a_snapshot_every_so_many_entries_and_drops_the_entries_that_it_covers() -> Result[Void]
  node = follower(6, 4)
  entries = Log.to_list(node.log)
  append = Rpc.AppendEntries(term: 1, leader: "b", prev_index: 6, prev_term: 1, entries: [], leader_commit: 5)
  early = Core.step(node, Core.Input.Received("b", Rpc.Message.Append(append)))
  try Test.eq(early.effects.filter(->(effect) { effect == Core.Effect.Snapshot(5, 1) }).size, 1)
  try Test.eq(early.effects[early.effects.size - 1], Core.Effect.Snapshot(5, 1))
  try Test.eq(
    Core.step(node, Core.Input.Received("b", Rpc.Message.Append(append.with(leader_commit: 3)))).effects.size,
    3,
  )

  made = snapshot(5, 1, 20)
  taken = Core.step(early.node, Core.Input.Snapshotted(made))
  try Test.eq(Log.base_index(taken.node.log), 1)
  try Test.eq(Log.to_list(taken.node.log), entries.drop(1))
  try Test.eq(Log.base_index(Core.saved(taken.node).log), 5)
  try Test.eq(Log.to_list(Core.saved(taken.node).log), entries.drop(5))
  try Test.eq(taken.effects, [Core.Effect.SaveSnapshot(made, Types.Tail.Keep)])
  # An answer for an index that is behind the base, or ahead of the commit, or of another term, changes nothing.
  try Test.eq(Core.step(taken.node, Core.Input.Snapshotted(snapshot(4, 1, 20))).effects, [])
  try Test.eq(Core.step(taken.node, Core.Input.Snapshotted(snapshot(6, 1, 20))).effects, [])
  Test.eq(Core.step(early.node, Core.Input.Snapshotted(snapshot(5, 2, 20))).node.snapshot, none)
end

# The leader of the group, in term 2, whose log starts after a snapshot at 6 and has the entries up to 8, and the
# follower b that has nothing of it.
def leader_after_snapshot() -> Core.Node
  made = snapshot(6, 1, 100)
  log = Log.append(Log.based(6, 1), [entry(7, 2), entry(8, 2)])
  saved = Core.Saved(term: 2, voted_for: some("a"), log: log, snapshot: some(made))
  node = Core.recover(Cluster.config(MEMBERS, "a", 3, 64, 4_096, 40), 0, saved).unwrap!
  stood = Core.step(node, Core.Input.Tick(node.deadline)).node
  voted = Rpc.Message.Voted(Rpc.VoteReply(term: 3, granted: true))
  Core.step(stood, Core.Input.Received("b", voted)).node
end

def chunk_sent_to(stepped: Core.Stepped, peer: String) -> List[Rpc.InstallSnapshot]
  stepped.effects.flat_map(
    ->(effect) {
      case effect
        Core.Effect.Send(to, Rpc.Message.Install(sent)) if to == peer -> [sent]
        _ -> []
      end
    },
  )
end

def entry(index: Int, term: Int) -> Types.Entry
  Types.Entry(index: index, term: term, kind: Types.EntryKind.Command, data: Bytes.from_list([index]).unwrap!)
end

def test_a_leader_sends_a_follower_that_needs_the_entries_it_dropped_the_snapshot_in_chunks() -> Result[Void]
  leader = leader_after_snapshot()
  try Test.eq(leader.role, Core.Role.Leader)
  # b does not have the entry before the new ones: the leader goes back until it has no entries to send.
  refused = Rpc.Message.Appended(Rpc.AppendReply(term: 3, success: false, match_index: 0))
  backed = Core.step(leader, Core.Input.Received("b", refused))
  sent = chunk_sent_to(backed, "b")
  try Test.eq(sent.size, 1)
  try Test.eq(sent[0].last_index, 6)
  try Test.eq(sent[0].offset, 0)
  try Test.eq(sent[0].data.size, 40)
  try Test.eq(sent[0].done, false)
  # The heartbeat sends it again from where the follower is.
  beat = Core.step(backed.node, Core.Input.Tick(backed.node.heartbeat_at))
  try Test.eq(chunk_sent_to(beat, "b").map(->(chunk) { chunk.offset }), [0])
  # The reply says how far the follower is, and the next chunk goes from there.
  reply = Rpc.Message.Installed(Rpc.SnapshotReply(term: 3, last_index: 6, received: 40))
  next = Core.step(beat.node, Core.Input.Received("b", reply))
  try Test.eq(chunk_sent_to(next, "b").map(->(chunk) { chunk.offset }), [40])
  # The same reply again (a duplicate, or the answer to the repeat of a heartbeat) must not start a second chain.
  again = Core.step(next.node, Core.Input.Received("b", reply))
  try Test.eq(chunk_sent_to(again, "b"), [])
  # A reply that lost the start sends it again, and one for another snapshot is not a reason to send.
  restart = Rpc.Message.Installed(Rpc.SnapshotReply(term: 3, last_index: 6, received: 0))
  lost = Core.step(again.node, Core.Input.Received("b", restart))
  try Test.eq(chunk_sent_to(lost, "b").map(->(chunk) { chunk.offset }), [0])
  elsewhere = Rpc.Message.Installed(Rpc.SnapshotReply(term: 3, last_index: 5, received: 40))
  other = Core.step(lost.node, Core.Input.Received("b", elsewhere))
  try Test.eq(chunk_sent_to(other, "b"), [])
  # When the follower has it all, the entries go after the snapshot.
  held = Rpc.Message.Appended(Rpc.AppendReply(term: 3, success: true, match_index: 6))
  after = Core.step(other.node, Core.Input.Received("b", held))
  appended = replies(after.effects).filter(
    ->(message) {
      case message
        Rpc.Message.Append(append) -> append.prev_index == 6 and append.entries.size >= 1
        _ -> false
      end
    },
  )

  Test.eq(appended.size, 1)
end

# A leader at term 3 with 10 entries, `snapshot_every` 4, and a snapshot of its state at 11 (b has acknowledged
# the no-op
# that it appended): its log keeps the 4 entries before the snapshot.
def leader_with_a_window() -> Result[Core.Node]
  leader_holding(Cluster.config(MEMBERS, "a", 3, 64, 4, 40), snapshot(11, 3, 40))
end

def leader_holding(config: Core.Config, taken: Types.Snapshot) -> Result[Core.Node]
  saved = Core.Saved(term: 2, voted_for: some("a"), log: Cluster.log_of(List.repeat(2, 10)))
  node = Core.recover(config, 0, saved).unwrap!
  stood = Core.step(node, Core.Input.Tick(node.deadline)).node
  voted = Core.step(stood, Core.Input.Received("b", Rpc.Message.Voted(Rpc.VoteReply(term: 3, granted: true)))).node
  held = Rpc.Message.Appended(Rpc.AppendReply(term: 3, success: true, match_index: 11))
  written = Core.step(voted, Core.Input.Persisted(11, 3)).node
  committed = Core.step(written, Core.Input.Received("b", held))
  try Test.eq(committed.effects.filter(->(effect) { effect == Core.Effect.Snapshot(11, 3) }).size, 1)
  ok(Core.step(committed.node, Core.Input.Snapshotted(taken)).node)
end

def sent_to(stepped: Core.Stepped, peer: String) -> List[Rpc.Message]
  stepped.effects.flat_map(
    ->(effect) {
      case effect
        Core.Effect.Send(to, message) if to == peer -> [message]
        _ -> []
      end
    },
  )
end

def test_a_follower_that_is_a_little_behind_the_snapshot_gets_entries_and_one_far_behind_gets_the_snapshot() -> Result[Void]
  leader = try leader_with_a_window()
  try Test.eq(Log.base_index(leader.log), 7)
  try Test.eq(leader.snapshot.unwrap!.index, 11)
  near = Core.step(
    leader,
    Core.Input.Received("c", Rpc.Message.Appended(Rpc.AppendReply(term: 3, success: false, match_index: 8))),
  )

  try Test.eq(chunk_sent_to(near, "c"), [])
  try Test.eq(
    sent_to(near, "c").filter(
      ->(message) {
        case message
          Rpc.Message.Append(append) -> append.prev_index == 8 and append.entries.size >= 1
          _ -> false
        end
      },
    ).size,
    1,
  )

  far = Core.step(
    leader,
    Core.Input.Received("c", Rpc.Message.Appended(Rpc.AppendReply(term: 3, success: false, match_index: 2))),
  )

  Test.eq(chunk_sent_to(far, "c").map(->(chunk) { chunk.last_index }), [11])
end

def grown() -> List[Types.Member]
  (0...12).map(->(k) { Types.Member(name: "node-#{k}", uid: "0123456789abcdef0123456789abcdef#{k}") })
end

# The members that a snapshot carries grow with the group: a chunk is cut to what the frame leaves for them, and not to
# what it left for the members of the options.
def test_the_chunks_of_a_snapshot_of_a_group_that_grew_fit_the_frame() -> Result[Void]
  frame = 1_500
  small = try Rpc.install_overhead("g", "a", Types.voters(MEMBERS))
  config = Cluster.config(MEMBERS, "a", 3, 64, 4, frame - small).with(group: "g", frame_bytes: frame)
  big = snapshot(11, 3, 3_000).with(members: grown())
  try Test.assert(try Rpc.install_overhead("g", "a", big.members) > small + 600, "the members did not grow")
  leader = try leader_holding(config, big)
  refused = Rpc.Message.Appended(Rpc.AppendReply(term: 3, success: false, match_index: 0))
  current = Core.step(leader, Core.Input.Received("c", refused))
  frames: List[Int] = []
  while true
    sent = chunk_sent_to(current, "c")
    try Test.assert(sent.size == 1, "no chunk went after #{frames.size}")
    envelope = Rpc.Envelope(group: "g", from: "a", message: Rpc.Message.Install(sent[0]))
    frames = frames.push((try Rpc.encode(envelope)).size)
    break if sent[0].done

    received = Rpc.SnapshotReply(term: 3, last_index: 11, received: sent[0].offset + sent[0].data.size)
    current = Core.step(current.node, Core.Input.Received("c", Rpc.Message.Installed(received)))
  end

  try Test.assert(frames.size > 1, "the snapshot went in one frame")
  Test.assert(frames.all?(->(size) { size <= frame }), "a frame is over #{frame}: #{frames}")
end
