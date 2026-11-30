import Cluster from "../src/cluster"
import RawPeer from "raw_peer"
import Types from "../src/types"

private

HEARTBEAT_MS = 10_000
LEAVE_MS = 500
POLL_MS = 10

def node() -> Cluster.Node
  Cluster.start(Cluster.Options(name: "alpha", cookie: RawPeer.COOKIE, heartbeat_ms: HEARTBEAT_MS)).unwrap!
end

def watching(alpha: Cluster.Node) -> Channel[Cluster.Event]
  events: Channel[Cluster.Event] = Channel.new(16)
  Cluster.watch(alpha, events.address, ->(event) { event }).unwrap!
  events
end

def next_event(events: Channel[Cluster.Event]) -> String
  case events.recv(RawPeer.READ_MS)
    ok(Cluster.Event.NodeUp(name)) -> "up #{name}"
    ok(Cluster.Event.NodeDown(name)) -> "down #{name}"
    ok(Cluster.Event.NodeLeft(name)) -> "left #{name}"
    error(_) -> "none"
  end
end

def kind_of[T](result: Result[T]) -> String
  case result
    ok(_) -> ""
    error(e) -> e.kind
  end
end

# What a test did, and then the node stopped whatever happened, and no task is left.
def finished(before: Int, alpha: Cluster.Node, outcome: Result[Void]) -> Result[Void]
  _ = Cluster.stop(alpha, 1000)
  deadline = Time.monotonic_ms() + RawPeer.READ_MS
  while Task.pending_count() > before and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  try outcome
  Test.eq(Task.pending_count(), before)
end

# A peer that says bye with a reason that is not `leave` is down; one that says `leave` has left.
def bye_says(alpha: Cluster.Node, reason: String) -> Result[String]
  events = watching(alpha)
  peer = try RawPeer.connect(Cluster.port(alpha), "raw")
  up = next_event(events)
  try RawPeer.write(peer, Types.Message.Bye(reason))
  gone = next_event(events)
  TCP.close(peer)
  try Test.eq(up, "up raw")
  ok(gone)
end

def bye_of_another_reason_is_down(alpha: Cluster.Node) -> Result[Void] = Test.eq(try bye_says(alpha, "x"), "down raw")

def bye_of_leave_is_left(alpha: Cluster.Node) -> Result[Void] = Test.eq(try bye_says(alpha, Types.LEAVE), "left raw")

# A peer that hears the bye and never closes its side holds the leave for its time, and no more.
def silent_peer_holds_the_leave_for_its_time(alpha: Cluster.Node) -> Result[Void]
  peer = try RawPeer.connect(Cluster.port(alpha), "raw")
  deadline = Time.monotonic_ms() + RawPeer.READ_MS
  while Cluster.nodes(alpha).empty? and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  started = Time.monotonic_ms()
  left = Cluster.leave(alpha, LEAVE_MS)
  took = Time.monotonic_ms() - started
  said = RawPeer.read_frame(peer)
  TCP.close(peer)
  try Test.eq(left, ok())
  try Test.eq(said, ok(Types.Message.Bye(Types.LEAVE)))
  Test.assert(took < 3 * LEAVE_MS, "the leave took #{took} ms with a time of #{LEAVE_MS} ms")
end

def test_a_bye_of_another_reason_is_down() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, alpha, bye_of_another_reason_is_down(alpha))
end

def test_a_bye_of_the_reason_leave_is_left() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, alpha, bye_of_leave_is_left(alpha))
end

def test_a_peer_that_never_closes_holds_the_leave_for_its_time() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, alpha, silent_peer_holds_the_leave_for_its_time(alpha))
end

def test_a_leave_with_no_time_is_an_argument_error() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, alpha, Test.eq(kind_of(Cluster.leave(alpha, 0)), Types.ARGUMENT))
end

def test_the_calls_after_a_leave_are_closed() -> Result[Void]
  alpha = node()
  try Cluster.leave(alpha, LEAVE_MS)
  try Test.eq(kind_of(Cluster.send(alpha, "beta", "jobs", "x".bytes)), Types.CLOSED)
  try Test.eq(kind_of(Cluster.connect(alpha, "127.0.0.1:1")), Types.CLOSED)
  try Test.eq(kind_of(Cluster.group_send(alpha, "workers", "x".bytes)), Types.CLOSED)
  Test.eq(kind_of(Cluster.leave(alpha, LEAVE_MS)), Types.CLOSED)
end
