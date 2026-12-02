import Cluster from "../src/cluster"
import RawPeer from "raw_peer"
import Types from "../src/types"

private

HEARTBEAT_MS = 10_000
# Longer than a handshake on this machine: a node that were live would link to the peer in that time.
WINDOW_MS = 300
WAIT_MS = 3000
# Much longer than the window, so that a peer that waits for the node does not give up.
CONNECT_MS = 5000
POLL_MS = 10

def options(name: String, peers: List[String] = []) -> Cluster.Options
  Cluster.Options(name: name, cookie: RawPeer.COOKIE, peers: peers, heartbeat_ms: HEARTBEAT_MS, connect_ms: CONNECT_MS)
end

def has_peer(node: Cluster.Node, peer: String) -> Bool
  deadline = Time.monotonic_ms() + WAIT_MS
  while not Cluster.nodes(node).include?(peer) and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  Cluster.nodes(node).include?(peer)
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
  Task.sleep(WINDOW_MS)
  events: Channel[Cluster.Event] = Channel.new(8)
  inbox: Channel[Cluster.Delivery] = Channel.new(8)
  try Cluster.watch(alpha, events.address, ->(event) { event })
  try Cluster.register(alpha, "inbox", inbox.address, ->(delivery) { delivery })
  try Test.eq(Cluster.nodes(alpha), [])
  try Cluster.listen(alpha)
  try Test.eq(events.recv(WAIT_MS), ok(Cluster.Event.NodeUp("beta")))
  try Test.eq(beta_events.recv(WAIT_MS), ok(Cluster.Event.NodeUp("alpha")))
  try Cluster.send(beta, "alpha", "inbox", "hi".bytes)
  got = try inbox.recv(WAIT_MS)
  try Test.eq(got.body, "hi".bytes)
  Test.eq(Cluster.dropped(alpha), 0)
end

# A raw peer that connects before `listen` hears nothing: not even the preamble. The test task connects, so that it
# owns the socket (a socket closes with the task that opened it); another task makes the node live after the window.
def silent_until_listen(alpha: Cluster.Node) -> Result[Void]
  opening = Task.spawn do went_live(alpha) end

  connected = RawPeer.connect(Cluster.port(alpha), "raw")
  linked = connected.ok? and has_peer(alpha, "raw")
  case connected
    ok(peer) -> TCP.close(peer)
    error(_) -> nil
  end

  # What went wrong in the window says more than the connect that it held up.
  try Task.await(opening)
  _ = try connected
  Test.assert(linked, "the raw peer is not linked after listen")
end

# Nobody is linked during the window, and a second `listen` does nothing.
def went_live(alpha: Cluster.Node) -> Result[Void]
  Task.sleep(WINDOW_MS)
  try Test.eq(Cluster.nodes(alpha), [])
  try Cluster.listen(alpha)
  Cluster.listen(alpha)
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

def test_a_peer_that_links_before_the_watch_is_told_and_its_mail_arrives() -> Result[Void]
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
