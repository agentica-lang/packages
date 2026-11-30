import Cluster from "../cluster"
import RawPeer from "raw_peer"
import Types from "../src/types"

private

HEARTBEAT_MS = 10_000
JOIN_MS = 500
LONG_JOIN_MS = 20_000
SLACK_MS = 3000
POLL_MS = 10

def node(name: String = "alpha") -> Cluster.Node
  Cluster.start(Cluster.Options(name: name, cookie: RawPeer.COOKIE, heartbeat_ms: HEARTBEAT_MS)).unwrap!
end

def kind_of[T](result: Result[T]) -> String
  case result
    ok(_) -> ""
    error(e) -> e.kind
  end
end

# What a test did, and then the nodes stopped whatever happened, and no task is left.
def finished(before: Int, nodes: List[Cluster.Node], outcome: Result[Void]) -> Result[Void]
  for each in nodes
    _ = Cluster.stop(each, 1000)
  end

  deadline = Time.monotonic_ms() + RawPeer.READ_MS
  while Task.pending_count() > before and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  try outcome
  Test.eq(Task.pending_count(), before)
end

# A raw peer linked to the node, which the node can name as a seed: `raw@` an address where nothing listens, since a
# linked name answers with no dial.
def linked_raw(alpha: Cluster.Node) -> Result[TCP.Socket]
  peer = try RawPeer.connect(Cluster.port(alpha), "raw")
  deadline = Time.monotonic_ms() + RawPeer.READ_MS
  while Cluster.nodes(alpha).empty? and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  ok(peer)
end

def tells_its_address(alpha: Cluster.Node) -> Result[Void]
  peer = try RawPeer.shake(Cluster.port(alpha), "raw")
  said = RawPeer.read_frame(peer)
  TCP.close(peer)
  Test.eq(said, ok(Types.Message.Address("127.0.0.1:#{Cluster.port(alpha)}")))
end

# A seed of an older version skips the ask: the join waits for its time and fails.
def silent_seed(alpha: Cluster.Node) -> Result[Void]
  peer = try linked_raw(alpha)
  started = Time.monotonic_ms()
  joined = Cluster.join(alpha, "raw@127.0.0.1:1", JOIN_MS)
  took = Time.monotonic_ms() - started
  asked = RawPeer.read_frame(peer)
  TCP.close(peer)
  try Test.eq(kind_of(joined), Types.CLOSED)
  try Test.eq(asked, ok(Types.Message.AskMembers))
  Test.assert(took < JOIN_MS + SLACK_MS, "the join took #{took} ms with a time of #{JOIN_MS} ms")
end

# A seed whose link ends while the join waits fails it at once, not at the end of its time.
def closing_seed(alpha: Cluster.Node) -> Result[Void]
  peer = try linked_raw(alpha)
  started = Time.monotonic_ms()
  joining = Task.spawn do Cluster.join(alpha, "raw@127.0.0.1:1", LONG_JOIN_MS) end

  try Test.eq(try RawPeer.read_frame(peer), Types.Message.AskMembers)
  TCP.close(peer)
  joined = Task.await(joining)
  took = Time.monotonic_ms() - started
  try Test.eq(kind_of(joined), Types.CLOSED)
  Test.assert(took < LONG_JOIN_MS / 2, "the join took #{took} ms after the link of the seed ended")
end

# The members that a seed hands are dialed, except the node itself and an address that plain TCP may not reach.
def dials_the_members(alpha: Cluster.Node, beta: Cluster.Node) -> Result[Void]
  peer = try linked_raw(alpha)
  joining = Task.spawn do Cluster.join(alpha, "raw@127.0.0.1:1", 2000) end

  try Test.eq(try RawPeer.read_frame(peer), Types.Message.AskMembers)
  members = [
    Types.Contact(node: "beta", address: "127.0.0.1:#{Cluster.port(beta)}"),
    Types.Contact(node: "alpha", address: "127.0.0.1:1"),
    Types.Contact(node: "gamma", address: "192.0.2.10:7000"),
  ]

  try RawPeer.write(peer, Types.Message.Members(members))
  joined = Task.await(joining)
  TCP.close(peer)
  Test.eq(joined, ok(["beta", "raw"]))
end

def test_a_node_tells_its_address_on_each_link() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, [alpha], tells_its_address(alpha))
end

def test_a_seed_that_does_not_answer_fails_the_join_in_its_time() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, [alpha], silent_seed(alpha))
end

def test_the_members_that_a_seed_hands_are_dialed() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  beta = node("beta")
  finished(before, [alpha, beta], dials_the_members(alpha, beta))
end

def test_a_seed_whose_link_ends_fails_the_join_at_once() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, [alpha], closing_seed(alpha))
end

def test_an_address_on_every_interface_cannot_be_advertised() -> Result[Void]
  for address in ["0.0.0.0:7000", "[::]:7000"]
    options = Cluster.Options(name: "alpha", cookie: RawPeer.COOKIE, advertise: address, insecure_plaintext: true)
    try Test.eq(kind_of(Cluster.start(options)), Types.ARGUMENT)
  end

  ok()
end

def test_a_join_with_no_time_is_an_argument_error() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, [alpha], Test.eq(kind_of(Cluster.join(alpha, "127.0.0.1:1", 0)), Types.ARGUMENT))
end
