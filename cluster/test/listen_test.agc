import Cluster from "../src/cluster"
import RawPeer from "raw_peer"
import Types from "../src/types"

private

HEARTBEAT_MS = 10_000
PREAMBLE_WAIT_MS = 100
WAIT_MS = 3000
CONNECT_MS = 5000
POLL_MS = 10

def options(name: String, peers: List[String] = []) -> Cluster.Options
  Cluster.Options(name: name, cookie: RawPeer.COOKIE, peers: peers, heartbeat_ms: HEARTBEAT_MS, connect_ms: CONNECT_MS)
end

# A peer dials the node before the program watches and registers: it waits, and once the node listens the watcher
# hears it come up and its first message arrives.
def peer_in_the_window(alpha: Cluster.Node) -> Result[Void]
  beta = try Cluster.new(options("beta", ["alpha@127.0.0.1:#{Cluster.port(alpha)}"]))
  outcome = linked_in_the_window(alpha, beta)
  try Cluster.stop(beta, 1000)
  outcome
end

def linked_in_the_window(alpha: Cluster.Node, beta: Cluster.Node) -> Result[Void]
  beta_events: Channel[Cluster.Event] = Channel.new(8)
  try Cluster.watch(beta, beta_events.address, ->(event) { event })
  try Cluster.listen(beta)
  deadline = Time.monotonic_ms() + WAIT_MS
  while beta.counts.get(Types.DIALS).unwrap_or(0) == 0 and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  try Test.eq(beta.counts.get(Types.DIALS), ok(1))
  events: Channel[Cluster.Event] = Channel.new(8)
  inbox: Channel[Cluster.Delivery] = Channel.new(8)
  try Cluster.watch(alpha, events.address, ->(event) { event })
  try Cluster.register(alpha, "inbox", inbox.address, ->(delivery) { delivery })
  try Test.eq(Cluster.nodes(alpha), [])
  try Cluster.listen(alpha)
  try Test.eq(events.recv(WAIT_MS), ok(Cluster.Event.NodeUp("beta")))
  try Test.eq(beta_events.recv(WAIT_MS), ok(Cluster.Event.NodeUp("alpha")))
  try Test.eq(beta.counts.get(Types.DIALS), ok(1))
  try Cluster.send(beta, "alpha", "inbox", "hi".bytes)
  got = try inbox.recv(WAIT_MS)
  try Test.eq(got.body, "hi".bytes)
  Test.eq(Cluster.dropped(alpha), 0)
end

def silent_until_listen(alpha: Cluster.Node) -> Result[Void]
  peer = try TCP.connect("127.0.0.1", Cluster.port(alpha), WAIT_MS)
  nonce = try RawPeer.greet(peer, "raw")
  first_byte: Channel[Result[Bytes]] = Channel.new(1)
  _ = Task.spawn do _ = first_byte.send(TCP.recv_bytes(peer, 1, WAIT_MS), 0) end

  early = first_byte.recv(PREAMBLE_WAIT_MS)
  try Test.assert(not early.ok?, "the connection answered before listen: #{early}")
  events: Channel[Cluster.Event] = Channel.new(1)
  try Cluster.watch(alpha, events.address, ->(event) { event })
  try Cluster.listen(alpha)
  try Cluster.listen(alpha)
  prefix = try try first_byte.recv(WAIT_MS)
  try Test.eq(prefix, "A".bytes)
  _ = try RawPeer.finish_handshake(peer, "raw", nonce, prefix)
  try RawPeer.write(peer, Types.Message.Pong)
  up = events.recv(WAIT_MS)
  TCP.close(peer)
  Test.eq(up, ok(Cluster.Event.NodeUp("raw")))
end

# What a test did, and then the node stopped whatever happened, and no task is left.
def finished(before: Int, alpha: Cluster.Node, outcome: Result[Void]) -> Result[Void]
  _ = Cluster.stop(alpha, 1000)
  deadline = Time.monotonic_ms() + WAIT_MS
  while Task.pending_count() > before and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  try outcome
  Test.eq(Task.pending_count(), before)
end

def test_a_peer_that_dials_before_listen_is_announced_and_its_mail_arrives() -> Result[Void]
  before = Task.pending_count()
  alpha = Cluster.new(options("alpha")).unwrap!
  finished(before, alpha, peer_in_the_window(alpha))
end

def test_a_node_that_is_not_live_answers_no_handshake_until_listen() -> Result[Void]
  before = Task.pending_count()
  alpha = Cluster.new(options("alpha")).unwrap!
  finished(before, alpha, silent_until_listen(alpha))
end

def test_a_node_that_never_listens_stops_and_cannot_listen_after() -> Result[Void]
  before = Task.pending_count()
  alpha = Cluster.new(options("alpha")).unwrap!
  stopped = Cluster.stop(alpha, 1000)
  listened = Cluster.listen(alpha)
  try finished(before, alpha, stopped)
  case listened
    error(e) -> Test.eq(e.kind, Types.CLOSED)
    ok(_) -> Test.assert(false, "listen after stop gave ok")
  end
end
