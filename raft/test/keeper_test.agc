import Cluster from "pkg/cluster/cluster"
import Keeper from "../src/adapters/keeper"
import Net from "../src/adapters/net"
import Sites from "sites"

# The steps of the keeper that a run of `Net` reaches by chance, taken on purpose: the keeper is driven by hand
# here, in
# the order that a test chooses, on a real socket. A writer that is told to end while messages come, one that is
# cancelled, and the messages that wait for the next one.
private

struct Rig
  keeper: Keeper.Keeper
  node: Cluster.Node
  taker: Cluster.Node
  inbox: Channel[Cluster.Delivery]
end

def rig(capacity: Int) -> Result[Rig]
  node = try Sites.node("a")
  taker = try Sites.node("c")
  inbox: Channel[Cluster.Delivery] = Channel.new(64)
  try Cluster.register(taker, Net.MAILBOX, inbox.address, ->(delivery: Cluster.Delivery) { delivery })
  try Sites.link(node, taker)
  ready: Channel[Bool] = Channel.new(1)
  ops: Channel[Keeper.Op] = Channel.new(Keeper.WAITING)
  live: ATS[String, Int] = ATS.new()
  taken: ATS[String, Int] = ATS.new()
  counts: ATS[String, Int] = ATS.new()
  keeper = Keeper.Keeper(
    node: node,
    mailbox: Net.MAILBOX,
    capacity: capacity,
    idle_ms: 30_000,
    ops: ops,
    live: live,
    taken: taken,
    counts: counts,
    peers: [],
    ready: ready,
  )

  ok(Rig(keeper: keeper, node: node, taker: taker, inbox: inbox))
end

def heard(rig: Rig, want: String) -> Result[Void]
  delivery = try rig.inbox.recv(Sites.WAIT_MS)
  Test.eq(String.from_bytes(delivery.body).unwrap!, want)
end

def sent(rig: Rig, held: Keeper.Held, text: String) -> Keeper.Held = Keeper.sent(rig.keeper, held, "c", text.bytes)

# The notice that the monitor of the writer of `c` gives the keeper when it has ended.
def ending(rig: Rig) -> Result[Int]
  while true
    case rig.keeper.ops.recv(Sites.WAIT_MS)
      ok(Keeper.Op.Ended(_, id)) -> return ok(id)
      ok(_) -> nil
      error(_) -> return error("no writer ended")
    end
  end

  error("unreachable")
end

def finish(rig: Rig, held: Keeper.Held, before: Int) -> Result[Void]
  id = held.boxes["c"].id
  _ = Keeper.retired(held, "c", id)
  try Test.eq(try ending(rig), id)
  try Cluster.stop(rig.node, 5_000)
  try Cluster.stop(rig.taker, 5_000)
  Sites.quiet(before)
end

def test_messages_for_a_writer_that_ends_wait_for_the_next_one_in_order_and_the_overflow_is_counted() -> Result[Void]
  before = Task.pending_count()
  rig = try rig(5)
  held = sent(rig, Keeper.empty(), "1")
  first = held.boxes["c"].id
  held = Keeper.retired(held, "c", first)
  # Six messages for a writer that is ending: the five newest wait, the oldest is dropped and counted.
  for n in 2..7
    held = sent(rig, held, "#{n}")
  end

  try Test.eq(rig.keeper.counts.get(Keeper.DROPPED).unwrap_or(0), 1)
  try Test.eq(try ending(rig), first)
  held = Keeper.ended_writer(rig.keeper, held, "c", first)
  try Test.eq(held.boxes["c"].id == first, false)
  try heard(rig, "1")
  for n in 3..7
    try heard(rig, "#{n}")
  end

  held = sent(rig, held, "8")
  try heard(rig, "8")

  try Test.eq(rig.inbox.recv(50).ok?, false)
  finish(rig, held, before)
end

def test_a_writer_that_is_cancelled_is_seen_and_its_name_gets_another_with_the_next_message() -> Result[Void]
  before = Task.pending_count()
  rig = try rig(4)
  held = sent(rig, Keeper.empty(), "1")
  try heard(rig, "1")
  first = held.boxes["c"].id
  Task.cancel(held.boxes["c"].task)
  try Test.eq(try ending(rig), first)
  held = Keeper.ended_writer(rig.keeper, held, "c", first)
  try Test.eq(held.boxes.has_key?("c"), false)
  try Test.eq(rig.keeper.live.keys, [])

  held = sent(rig, held, "2")
  try Test.eq(held.boxes["c"].id == first, false)
  try heard(rig, "2")
  finish(rig, held, before)
end
