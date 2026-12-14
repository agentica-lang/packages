import Log from "../src/core/log"
import Memstore from "../src/adapters/memstore"
import Raft from "../src/raft"
import Sites from "sites"

# Raft over real sockets: three nodes of `cluster` in one program on 127.0.0.1 (port 0), a member on each. The
# ticks are
# manual and give an election the time it needs; where a message has to cross a socket the test waits for a condition
# with a deadline, never for a time.
private

NAMES = ["n0", "n1", "n2"]

def others(sites: Sites.Sites, name: String) -> List[String] = Sites.running(sites).select(->(n: String) { n != name })

def read(sites: Sites.Sites, name: String) -> Result[List[Int]]
  Raft.query(sites.running[name].member, ->(state: List[Int]) { state })
end

# A write on the leader and one on a follower (which forwards it), and a linearizable read on each member.
def writes_and_reads(sites: Sites.Sites, leader: String) -> Result[Void]
  try Test.eq(try Sites.add(sites, leader, 5), 5)
  try Test.eq(try Sites.add(sites, leader, 7), 12)
  follower = others(sites, leader)[0]
  try Test.eq(try Sites.add(sites, follower, 1), 13)
  for name in Sites.running(sites)
    try Test.eq(try read(sites, name), [5, 7, 1])
  end

  Sites.converge(sites, [5, 7, 1])
end

def test_three_nodes_elect_a_leader_replicate_and_survive_the_loss_of_the_leader_and_its_return() -> Result[Void]
  before = Task.pending_count()
  sites = try Sites.start(NAMES)
  first = try Sites.elect(sites)
  try writes_and_reads(sites, first)

  # The leader goes away with its node: the two that are left elect another, and what was committed is still there.
  gone = try Sites.kill(sites, first)
  second = try Sites.elect(gone, some(first))
  try Test.eq(try Sites.add(gone, second, 2), 15)
  try Sites.converge(gone, [5, 7, 1, 2])

  # The node comes back on the log it had and gets its entries from the leader's heartbeat on the new link, without a
  # tick: nobody moves the clock until it has them.
  back = try Sites.boot(gone, first)
  try Sites.eventually(
    "the node that returned to apply what it missed",
    -> { ok(try Sites.numbers(back, first) == [5, 7, 1, 2]) },
  )

  try Test.eq(try read(back, first), [5, 7, 1, 2])
  try Test.eq(try Sites.add(back, first, 3), 18)
  try Sites.finish(back)
  Sites.quiet(before)
end

def numbers_of(count: Int) -> List[Int] = (1..count).map(->(n) { n * 1_000_003 })

# A node that was away while the leader compacted its log gets the snapshot over the sockets, in chunks of frames of
# 512 bytes.
def test_a_node_that_missed_a_compacted_log_catches_up_by_the_snapshot_in_chunks_over_the_sockets() -> Result[Void]
  before = Task.pending_count()
  sites = try Sites.start(NAMES, 10, 512)
  leader = try Sites.elect(sites)
  away = others(sites, leader)[0]
  try Sites.add(sites, leader, 1)
  gone = try Sites.kill(sites, away)
  missed = Log.last_index(Memstore.saved(gone.stores[away]).log)
  for number in numbers_of(150)
    try Sites.add(gone, leader, number)
  end

  # The leader's own state has the 150 numbers and the one before them.
  kept = Memstore.saved(gone.stores[leader])
  try Test.assert(Log.base_index(kept.log) > missed, "the leader still has the entries that #{away} misses")
  frame = gone.running[leader].net.max_bytes
  try Test.assert(
    kept.snapshot.unwrap!.bytes.size > frame,
    "the snapshot of #{kept.snapshot.unwrap!.bytes.size} bytes fits a frame",
  )

  back = try Sites.boot(gone, away)
  want = [1] + numbers_of(150)
  try Sites.converge(back, want)
  try Test.assert(Memstore.saved(back.stores[away]).snapshot.some?, "#{away} has no snapshot")
  try Sites.finish(back)
  Sites.quiet(before)
end
