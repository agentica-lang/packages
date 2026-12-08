import Cluster from "../src/cluster"
import RawPeer from "raw_peer"
import Types from "../src/types"
import Wire from "../src/wire"

private

HEARTBEAT_MS = 10_000
JOIN_MS = 500
LONG_JOIN_MS = 20_000
SLACK_MS = 3000
QUIET_MS = 500
EARLY_MS = 100
SLOW_CONNECT_MS = 30_000
POLL_MS = 10

# One end of a proxy: what one socket reads, the other writes, until either ends.
struct Pipe
  from: TCP.Socket
  to: TCP.Socket
end

def node(name: String = "alpha") -> Cluster.Node
  Cluster.start(Cluster.Options(name: name, cookie: RawPeer.COOKIE, heartbeat_ms: HEARTBEAT_MS)).unwrap!
end

# A node whose dials wait long for a handshake, longer than a join.
def slow_node() -> Cluster.Node
  options = Cluster.Options(
    name: "alpha",
    cookie: RawPeer.COOKIE,
    heartbeat_ms: HEARTBEAT_MS,
    connect_ms: SLOW_CONNECT_MS,
  )

  Cluster.start(options).unwrap!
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

# Two asks that come together get two answers: an answer never replaces one that is not written yet.
def asked_twice(alpha: Cluster.Node) -> Result[Void]
  peer = try RawPeer.connect(Cluster.port(alpha), "raw")
  ask = try Wire.encode(Types.Message.AskMembers)
  try TCP.send_bytes(peer, ask + ask, RawPeer.READ_MS)
  first = RawPeer.read_frame(peer)
  second = RawPeer.read_frame(peer)
  TCP.close(peer)
  try Test.eq(first, ok(Types.Message.Members([Types.Contact(node: "alpha", address: address_of(alpha))])))
  Test.eq(second, first)
end

# The groups go once on a link, as its first frame: neither the writer of the link nor an answer to a join sends them
# again.
def groups_once(alpha: Cluster.Node) -> Result[Void]
  inbox: Channel[Cluster.Delivery] = Channel.new(4)
  try Cluster.register(alpha, "jobs", inbox.address, ->(delivery) { delivery })
  try Cluster.group_join(alpha, "workers", "jobs")
  peer = try RawPeer.shake_only(Cluster.port(alpha), "raw")
  try RawPeer.write(peer, Types.Message.Pong)
  groups = RawPeer.read_frame(peer)
  try Test.eq(try RawPeer.read_frame(peer), Types.Message.Ping)
  try Test.eq(try RawPeer.read_frame(peer), Types.Message.Address(address_of(alpha)))
  try RawPeer.write(peer, Types.Message.AskMembers)
  members = RawPeer.read_frame(peer)
  more = TCP.recv_bytes(peer, 1, QUIET_MS)
  TCP.close(peer)
  try Test.eq(groups, ok(Types.Message.Groups(1, [Types.Membership(group: "workers", mailbox: "jobs")])))
  try Test.eq(members, ok(Types.Message.Members([Types.Contact(node: "alpha", address: address_of(alpha))])))
  Test.assert(not more.ok?, "the node wrote more after the members: #{more}")
end

# A member whose dial hangs (a port that listens and never shakes hands) is left out when the time of the join is up.
def bounded(alpha: Cluster.Node) -> Result[Void]
  hole = try TCP.listen("127.0.0.1", 0)
  peer = try linked_raw(alpha)
  started = Time.monotonic_ms()
  joining = Task.spawn do Cluster.join(alpha, "raw@127.0.0.1:1", JOIN_MS) end

  try Test.eq(try RawPeer.read_frame(peer), Types.Message.AskMembers)
  hanging = Types.Contact(node: "beta", address: "127.0.0.1:#{TCP.local_port(hole)}")
  try RawPeer.write(peer, Types.Message.Members([hanging]))
  joined = Task.await(joining)
  took = Time.monotonic_ms() - started
  TCP.close(peer)
  TCP.close_listener(hole)
  try Test.eq(joined, ok(["raw"]))
  try Test.assert(took >= JOIN_MS - EARLY_MS, "the join took #{took} ms: the hanging dial did not hold it")
  Test.assert(took < JOIN_MS + SLACK_MS, "the join took #{took} ms with a time of #{JOIN_MS} ms")
end

def address_of(node: Cluster.Node) -> String = "127.0.0.1:#{Cluster.port(node)}"

def test_two_asks_together_get_two_answers() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, [alpha], asked_twice(alpha))
end

def test_an_answer_to_a_join_does_not_send_the_groups_again() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, [alpha], groups_once(alpha))
end

def test_a_member_that_hangs_is_left_out_when_the_time_of_the_join_is_up() -> Result[Void]
  before = Task.pending_count()
  alpha = slow_node()
  finished(before, [alpha], bounded(alpha))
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

# The dial cannot be sent to a node that ended: `connect` and `join` say that it is stopped, not that it
# is unreachable.
def test_connect_and_join_on_a_stopped_node_give_closed() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  try Cluster.stop(alpha, 1000)
  try Test.eq(kind_of(Cluster.connect(alpha, "127.0.0.1:1")), Types.CLOSED)
  finished(before, [alpha], Test.eq(kind_of(Cluster.join(alpha, "127.0.0.1:1", JOIN_MS)), Types.CLOSED))
end

# A node that dials again fast, so that what it dials shows within the time of a test.
def quick(name: String, port: Int = 0, max_ms: Int = 40) -> Result[Cluster.Node]
  options = Cluster.Options(
    name: name,
    cookie: RawPeer.COOKIE,
    port: port,
    heartbeat_ms: HEARTBEAT_MS,
    reconnect_ms: 5,
    reconnect_max_ms: max_ms,
  )

  Cluster.start(options)
end

def linked_within(node: Cluster.Node, peers: List[String], wait_ms: Int) -> Bool
  deadline = Time.monotonic_ms() + wait_ms
  while Cluster.nodes(node) != peers and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  Cluster.nodes(node) == peers
end

# A member that leaves while the join still waits for another one is not kept: when a node starts again at its
# address, the node that joined does not dial it.
def left_during_the_join(alpha: Cluster.Node) -> Result[Void]
  hole = try TCP.listen("127.0.0.1", 0)
  beta = try quick("beta")
  port = Cluster.port(beta)
  peer = try linked_raw(alpha)
  joining = Task.spawn do Cluster.join(alpha, "raw@127.0.0.1:1", JOIN_MS) end

  try Test.eq(try RawPeer.read_frame(peer), Types.Message.AskMembers)
  hanging = Types.Contact(node: "delta", address: "127.0.0.1:#{TCP.local_port(hole)}")
  try RawPeer.write(peer, Types.Message.Members([Types.Contact(node: "beta", address: "127.0.0.1:#{port}"), hanging]))
  try Test.assert(linked_within(alpha, ["beta", "raw"], RawPeer.READ_MS), "alpha did not link to beta")
  try Cluster.leave(beta, 1000)
  joined = Task.await(joining)
  TCP.close_listener(hole)
  again = try quick("beta", port)
  linked = linked_within(alpha, ["beta", "raw"], QUIET_MS)
  TCP.close(peer)
  try Cluster.stop(again, 1000)
  try Test.eq(joined, ok(["beta", "raw"]))
  Test.assert(not linked, "alpha dialed beta again after it left")
end

def test_a_member_that_leaves_during_the_join_is_not_dialed_again() -> Result[Void]
  before = Task.pending_count()
  alpha = quick("alpha").unwrap!
  finished(before, [alpha], left_during_the_join(alpha))
end

# Gamma joined through alpha and linked to beta. Beta stops, and what answers at its address then decides.
def joined_trio() -> Result[List[Cluster.Node]]
  alpha = try quick("alpha")
  beta = try quick("beta")
  try Cluster.connect(beta, "alpha@127.0.0.1:#{Cluster.port(alpha)}")
  gamma = try quick("gamma")
  try Test.eq(Cluster.join(gamma, "127.0.0.1:#{Cluster.port(alpha)}"), ok(["alpha", "beta"]))
  ok([alpha, beta, gamma])
end

# Another node answers at the address of the member: the dial is refused once, and the address is forgotten.
def another_name_there(nodes: List[Cluster.Node]) -> Result[Void]
  gamma = nodes[2]
  port = Cluster.port(nodes[1])
  try Cluster.stop(nodes[1], 1000)
  delta = try quick("delta", port)
  deadline = Time.monotonic_ms() + RawPeer.READ_MS
  while Cluster.refused(gamma) == 0 and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  Task.sleep(QUIET_MS)
  refused = Cluster.refused(gamma)
  try Cluster.stop(delta, 1000)
  Test.eq(refused, 1)
end

# Nothing answers at the address of the member: after its dials fail in a row, it is forgotten, and a node that
# starts there later is not dialed.
def nobody_there(nodes: List[Cluster.Node]) -> Result[Void]
  gamma = nodes[2]
  port = Cluster.port(nodes[1])
  try Cluster.stop(nodes[1], 1000)
  try Test.assert(linked_within(gamma, ["alpha"], RawPeer.READ_MS), "gamma did not see beta go")
  # 20 dials with waits of at most 40 ms (and a fifth more) take less than a second.
  Task.sleep(4 * QUIET_MS)
  again = try quick("beta", port)
  linked = linked_within(gamma, ["alpha", "beta"], QUIET_MS)
  try Cluster.stop(again, 1000)
  Test.assert(not linked, "gamma still dials beta after its dials failed")
end

def test_a_member_whose_address_answers_under_another_name_is_forgotten() -> Result[Void]
  before = Task.pending_count()
  nodes = try joined_trio()
  finished(before, nodes, another_name_there(nodes))
end

def test_a_member_whose_dials_keep_failing_is_forgotten() -> Result[Void]
  before = Task.pending_count()
  nodes = try joined_trio()
  finished(before, nodes, nobody_there(nodes))
end

def pump(pipe: Pipe) -> Void
  while true
    case TCP.recv_bytes(pipe.from, 65_536)
      ok(bytes) if not bytes.empty? and TCP.send_bytes(pipe.to, bytes, RawPeer.READ_MS).ok? -> nil
      _ ->
        TCP.close(pipe.from)
        TCP.close(pipe.to)
        return
    end
  end
end

# A second address of the seed, as a service in front of it would be: it takes one connection and relays it to the
# seed. It gives the two sockets, so that the test can cut the link.
def relay(listener: TCP.Listener, port: Int) -> Result[List[TCP.Socket]]
  inner = try TCP.accept(listener, RawPeer.READ_MS)
  outer = try TCP.connect("127.0.0.1", port, RawPeer.READ_MS)
  _ = Task.spawn(&pump, Pipe(from: inner, to: outer))
  _ = Task.spawn(&pump, Pipe(from: outer, to: inner))
  ok([inner, outer])
end

# The node joined through another address of the seed; once that address is gone and the link is cut, the node dials
# the seed at the address that the seed advertises.
def seed_behind_a_relay(alpha: Cluster.Node, gamma: Cluster.Node) -> Result[Void]
  events: Channel[Cluster.Event] = Channel.new(8)
  try Cluster.watch(gamma, events.address, ->(event) { event })
  listener = try TCP.listen("127.0.0.1", 0)
  address = "127.0.0.1:#{TCP.local_port(listener)}"
  joining = Task.spawn do Cluster.join(gamma, address) end

  # The test task relays, so that it owns the sockets.
  sockets = try relay(listener, Cluster.port(alpha))
  joined = Task.await(joining)
  TCP.close_listener(listener)
  try Test.eq(joined, ok(["alpha"]))
  try Test.eq(events.recv(RawPeer.READ_MS), ok(Cluster.Event.NodeUp("alpha")))
  TCP.close(sockets[0])
  TCP.close(sockets[1])
  try Test.eq(events.recv(RawPeer.READ_MS), ok(Cluster.Event.NodeDown("alpha")))
  Test.eq(events.recv(RawPeer.READ_MS), ok(Cluster.Event.NodeUp("alpha")))
end

def test_a_seed_is_dialed_again_at_the_address_that_it_advertises() -> Result[Void]
  before = Task.pending_count()
  alpha = quick("alpha").unwrap!
  gamma = quick("gamma").unwrap!
  finished(before, [alpha, gamma], seed_behind_a_relay(alpha, gamma))
end
