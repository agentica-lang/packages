import Cluster from "../src/cluster"
import RawPeer from "raw_peer"
import Types from "../src/types"
import Wire from "../src/wire"

private

HEARTBEAT_MS = 10_000
READ_MS = 2000
POLL_MS = 10
TRIES = 40
SEND_MS = 1000
ROUNDS = 3
# How long a node waits for the first frame of a peer before the test says that it did not keep the link yet.
QUIET_MS = 200

# A peer that reads every frame and tells the time that each one arrived.
struct Reader
  socket: TCP.Socket
  arrivals: Channel[Int]
end

def node() -> Cluster.Node
  Cluster.start(Cluster.Options(name: "alpha", cookie: RawPeer.COOKIE, heartbeat_ms: HEARTBEAT_MS)).unwrap!
end

# A peer that shakes hands and says that its mailboxes are in the group `workers`. It reads nothing, unless the test
# does.
def raw_member(alpha: Cluster.Node, name: String, mailboxes: List[String]) -> Result[TCP.Socket]
  socket = try RawPeer.connect(Cluster.port(alpha), name)
  try TCP.send_bytes(socket, try says(mailboxes), READ_MS)
  ok(socket)
end

def says(mailboxes: List[String]) -> Result[Bytes]
  Wire.encode(Types.Message.Groups(1, mailboxes.map { |name| Types.Membership(group: "workers", mailbox: name) }))
end

def members_within(alpha: Cluster.Node, count: Int) -> Bool
  deadline = Time.monotonic_ms() + READ_MS
  while Cluster.group_members(alpha, "workers").unwrap!.size < count and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  Cluster.group_members(alpha, "workers").unwrap!.size >= count
end

def group_emptied(alpha: Cluster.Node) -> Bool
  deadline = Time.monotonic_ms() + READ_MS
  while not Cluster.group_members(alpha, "workers").unwrap!.empty? and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  Cluster.group_members(alpha, "workers").unwrap!.empty?
end

def drain(reader: Reader) -> Void
  while RawPeer.read_frame(reader.socket).ok?
    _ = reader.arrivals.send(Time.monotonic_ms(), 0)
  end
end

# The time of the last frame that arrives within `wait_ms`.
def last_arrival(arrivals: Channel[Int], wait_ms: Int) -> Int
  last = 0
  while true
    case arrivals.recv(wait_ms)
      ok(at) -> last = at
      error(_) -> return last
    end
  end

  last
end

def body_of(kilobytes: Int) -> Bytes
  chunk = Bytes.from_list((1..1000).map { |_| 7 }).unwrap!
  Bytes.concat((1..kilobytes).map { |_| chunk })
end

def mailbox_of(message: Types.Message) -> String
  case message
    Types.Message.Mail(mailbox, _) -> mailbox
    _ -> "not a mail"
  end
end

# The members of one peer are written to its link in the order of the members.
def in_order(alpha: Cluster.Node) -> Result[Void]
  peer = try raw_member(alpha, "raw", ["m3", "m1", "m2"])
  try Test.assert(members_within(alpha, 3), "alpha did not hear the members")
  case Cluster.group_send(alpha, "workers", body_of(2000))
    error(e) -> try Test.eq(e.kind, Types.TOO_LARGE)
    ok(count) -> return error("oversized group send reached #{count} members")
  end

  try Test.eq(Cluster.group_send(alpha, "workers", "x".bytes), ok(3))
  first = try RawPeer.read_frame(peer)
  second = mailbox_of(try RawPeer.read_frame(peer))
  third = mailbox_of(try RawPeer.read_frame(peer))
  TCP.close(peer)
  try Test.eq(first, Types.Message.Mail("m1", "x".bytes))
  Test.eq([second, third], ["m2", "m3"])
end

# A peer that reads nothing fills its buffers, and then a write takes the whole time that the call has: it is not
# counted, its link is closed, and the call comes back in about that time.
def silent_peer(alpha: Cluster.Node) -> Result[Void]
  peer = try raw_member(alpha, "raw", ["m1"])
  try Test.assert(members_within(alpha, 1), "alpha did not hear the members")
  body = body_of(900)
  slowest = 0
  last = 1
  tries = 0
  while last > 0 and tries < TRIES
    started = Time.monotonic_ms()
    last = try Cluster.group_send(alpha, "workers", body, 200)
    slowest = [slowest, Time.monotonic_ms() - started].max.unwrap!
    tries += 1
  end

  TCP.close(peer)
  try Test.eq(last, 0)
  try Test.assert(slowest < 1500, "a call took #{slowest} ms with a time of 200 ms")
  # The write that timed out closed the link, so the peer and its members are gone.
  Test.assert(members_within(alpha, 0) and group_emptied(alpha), "the members of the peer are still there")
end

# One peer reads nothing and the other one reads everything: the call is held for the time that it has, by the one that
# is silent, and the healthy peer gets all its messages. The silent peer is the first in the order of the members, so
# the healthy one is written at the same time and not after it: its last message arrives before the time is up.
def one_silent_one_healthy(alpha: Cluster.Node) -> Result[Void]
  silent = try raw_member(alpha, "rawa", ["m1"])
  healthy = try raw_member(alpha, "rawb", ["m2"])
  arrivals: Channel[Int] = Channel.new(TRIES + 1)
  _ = Task.spawn(&drain, Reader(socket: healthy, arrivals: arrivals))
  try Test.assert(members_within(alpha, 2), "alpha did not hear the members")
  body = body_of(900)
  last = 2
  tries = 0
  started = 0
  while last == 2 and tries < TRIES
    started = Time.monotonic_ms()
    last = try Cluster.group_send(alpha, "workers", body, SEND_MS)
    tries += 1
  end

  arrived = last_arrival(arrivals, 500) - started
  TCP.close(silent)
  TCP.close(healthy)
  try Test.eq(last, 1)
  Test.assert(
    arrived >= 0 and arrived < SEND_MS / 2,
    "the healthy peer got its last message at #{arrived} ms of the call",
  )
end

# What a test did, and then the node stopped whatever happened, and no task is left.
def finished(before: Int, alpha: Cluster.Node, outcome: Result[Void]) -> Result[Void]
  _ = Cluster.stop(alpha, 1000)
  deadline = Time.monotonic_ms() + READ_MS
  while Task.pending_count() > before and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  try outcome
  Test.eq(Task.pending_count(), before)
end

def test_a_peer_gets_group_mail_in_order_after_an_oversized_send_is_refused() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, alpha, in_order(alpha))
end

def test_a_peer_that_reads_nothing_costs_one_call_its_time_and_no_task() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, alpha, silent_peer(alpha))
end

def test_a_silent_peer_does_not_hold_a_healthy_one() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, alpha, one_silent_one_healthy(alpha))
end

# A peer that is in a group when it links is a member at its `node_up`: a message to the group right then reaches it.
# Each round is a new pair of nodes, so each one is the first moment of a link.
def reached_at_node_up(round: Int) -> Result[Void]
  alpha = try Cluster.start(Cluster.Options(name: "alpha", cookie: RawPeer.COOKIE, heartbeat_ms: HEARTBEAT_MS))
  outcome = reached_by(alpha, round)
  try Cluster.stop(alpha, 1000)
  outcome
end

def reached_by(alpha: Cluster.Node, round: Int) -> Result[Void]
  events: Channel[Cluster.Event] = Channel.new(8)
  try Cluster.watch(alpha, events.address, ->(event) { event })
  options = Cluster.Options(
    name: "beta",
    cookie: RawPeer.COOKIE,
    heartbeat_ms: HEARTBEAT_MS,
    peers: ["alpha@127.0.0.1:#{Cluster.port(alpha)}"],
  )

  beta = try Cluster.new(options)
  outcome = reached_beta(alpha, beta, events, round)
  try Cluster.stop(beta, 1000)
  outcome
end

def reached_beta(alpha: Cluster.Node, beta: Cluster.Node, events: Channel[Cluster.Event], round: Int) -> Result[Void]
  inbox: Channel[Cluster.Delivery] = Channel.new(8)
  try Cluster.register(beta, "jobs", inbox.address, ->(delivery) { delivery })
  try Cluster.group_join(beta, "workers", "jobs")
  try Cluster.listen(beta)
  try Test.eq(events.recv(READ_MS), ok(Cluster.Event.NodeUp("beta")))
  try Test.eq(Cluster.group_send(alpha, "workers", "round #{round}".bytes), ok(1))
  got = try inbox.recv(READ_MS)
  Test.eq(got.body, "round #{round}".bytes)
end

# The side that dials: once `connect` gives the name of the peer, the groups of that peer are known.
def reached_after_connect(round: Int) -> Result[Void]
  beta = try Cluster.start(Cluster.Options(name: "beta", cookie: RawPeer.COOKIE, heartbeat_ms: HEARTBEAT_MS))
  outcome = connected_to(beta, round)
  try Cluster.stop(beta, 1000)
  outcome
end

def connected_to(beta: Cluster.Node, round: Int) -> Result[Void]
  inbox: Channel[Cluster.Delivery] = Channel.new(8)
  try Cluster.register(beta, "jobs", inbox.address, ->(delivery) { delivery })
  try Cluster.group_join(beta, "workers", "jobs")
  alpha = try Cluster.start(Cluster.Options(name: "alpha", cookie: RawPeer.COOKIE, heartbeat_ms: HEARTBEAT_MS))
  outcome = sent_after_connect(alpha, beta, inbox, round)
  try Cluster.stop(alpha, 1000)
  outcome
end

def sent_after_connect(
  alpha: Cluster.Node,
  beta: Cluster.Node,
  inbox: Channel[Cluster.Delivery],
  round: Int,
) -> Result[Void]
  try Test.eq(Cluster.connect(alpha, "beta@127.0.0.1:#{Cluster.port(beta)}"), ok("beta"))
  try Test.eq(Cluster.group_send(alpha, "workers", "round #{round}".bytes), ok(1))
  got = try inbox.recv(READ_MS)
  Test.eq(got.body, "round #{round}".bytes)
end

# Each round a new pair of nodes, until one fails; then no task is left.
def every_round(make: Fn[Int, Result[Void]]) -> Result[Void]
  before = Task.pending_count()
  outcome: Result[Void] = ok()
  round = 0
  while round < ROUNDS and outcome.ok?
    round += 1
    outcome = make.call(round)
  end

  deadline = Time.monotonic_ms() + READ_MS
  while Task.pending_count() > before and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  try outcome
  Test.eq(Task.pending_count(), before)
end

def test_a_message_to_a_group_right_after_node_up_reaches_the_new_peer_every_time() -> Result[Void]
  every_round(&reached_at_node_up)
end

def test_a_message_to_a_group_right_after_connect_reaches_the_peer_every_time() -> Result[Void]
  every_round(&reached_after_connect)
end

def older_peer(alpha: Cluster.Node) -> Result[Void]
  events: Channel[Cluster.Event] = Channel.new(1)
  try Cluster.watch(alpha, events.address, ->(event) { event })
  peer = try RawPeer.shake_only(Cluster.port(alpha), "old")
  _ = try RawPeer.read_frame(peer)
  _ = try RawPeer.read_frame(peer)
  early = events.recv(QUIET_MS)
  before = Cluster.nodes(alpha)
  try RawPeer.write(peer, Types.Message.Pong)
  up = events.recv(READ_MS)
  after = Cluster.nodes(alpha)
  TCP.close(peer)
  try Test.assert(not early.ok?, "the peer was published before its first frame: #{early}")
  try Test.eq(before, [])
  try Test.eq(up, ok(Cluster.Event.NodeUp("old")))
  Test.eq(after, ["old"])
end

def test_an_older_peer_is_kept_only_after_its_first_frame() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, alpha, older_peer(alpha))
end
