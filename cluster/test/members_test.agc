import Actor from "std/actor"
import Cluster from "../src/cluster"
import Members from "../src/members"
import Types from "../src/types"

private

WAIT_MS = 1000
RETRY_MS = 100
POLL_MS = 10

# A node, and a listener that accepts and never answers, so that a dial of it waits. The node is called zeta, so that a
# link dialed by beta replaces one that zeta dialed.
struct Fixture
  actor: Actor.Ref[Types.State, Types.Msg]
  listener: TCP.Listener
  address: String
  port: Int
end

# A link of a peer: a task that owns a connection and sleeps until the node cancels it.
struct Link
  name: String
  dialer: String
  endpoint: String
  port: Int
  back: Channel[Types.Peer]
end

def fixture(
  retry_ms: Int = 500,
  retry_max_ms: Int = 30_000,
  discover_ms: Int = 10_000,
  left_ms: Int = 60_000,
) -> Fixture
  options = Types.Options(
    name: "zeta",
    cookie: "the-cookie-of-the-cluster",
    connect_ms: 5000,
    reconnect_ms: retry_ms,
    reconnect_max_ms: retry_max_ms,
    discover_ms: discover_ms,
    left_ms: left_ms,
  )

  counts: ATS[String, Int] = ATS.new()
  actor = Actor.start(Members.behaviour(options, counts))
  listener = TCP.listen("127.0.0.1", 0).unwrap!
  port = TCP.local_port(listener)
  Fixture(actor: actor, listener: listener, address: "127.0.0.1:#{port}", port: port)
end

# Stopping the node waits for its links and its dials to end, so no task outlives the test.
def finish(fix: Fixture) -> Result[Void]
  TCP.close_listener(fix.listener)
  stopped = Actor.stop(fix.actor, 2000)
  wait_for_tasks()
  stopped
end

# The links and dials that the node replaced were cancelled before the stop: they end on their next turn.
def wait_for_tasks() -> Void
  deadline = Time.monotonic_ms() + WAIT_MS
  while Task.pending_count() > 0 and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end
end

def idle(link: Link) -> Void
  socket = TCP.connect("127.0.0.1", link.port, 1000).unwrap!
  peer = Types.Peer(
    name: link.name,
    dialer: link.dialer,
    endpoint: link.endpoint,
    link: Task.current(),
    socket: socket,
    max_frame_bytes: Types.MAX_FRAME_BYTES,
  )

  _ = link.back.send(peer, 1000)
  Task.sleep(60_000)
end

def peer(fix: Fixture, name: String, dialer: String, endpoint: String) -> Result[Types.Peer]
  back: Channel[Types.Peer] = Channel.new(1)
  _ = Task.spawn(&idle, Link(name: name, dialer: dialer, endpoint: endpoint, port: fix.port, back: back))
  back.recv(1000)
end

def dial(fix: Fixture, node: String) -> Result[Actor.Request[Result[String]]]
  endpoint = Types.Endpoint(host: "127.0.0.1", port: fix.port, node: node)
  Actor.send(fix.actor.address, ->(reply) { Types.Msg.Dial(endpoint, reply) })
end

def dialed(fix: Fixture, node: String, wait_ms: Int) -> Result[Result[String]]
  Actor.await(try dial(fix, node), wait_ms)
end

# A link whose peer said no groups first.
def unsaid() -> Types.Opened = Types.Opened(groups: none, told: 0)

# A link of `name` that the node kept.
def kept_link(fix: Fixture, name: String, dialer: String, endpoint: String) -> Result[Types.Peer]
  linked = try peer(fix, name, dialer, endpoint)
  try Test.eq(try Actor.call(fix.actor.address, 1000, ->(reply) { Types.Msg.Linked(linked, unsaid(), reply) }), true)
  ok(linked)
end

def said(fix: Fixture, peer: Types.Peer, version: Int, memberships: List[Types.Membership]) -> Result[Void]
  Actor.cast(fix.actor.address, Types.Msg.Groups(peer.name, peer.link.id, version, memberships))
end

def link(fix: Fixture, name: String, dialer: String, endpoint: String) -> Result[Bool]
  linked = try peer(fix, name, dialer, endpoint)
  kept = try Actor.call(fix.actor.address, 1000, ->(reply) { Types.Msg.Linked(linked, unsaid(), reply) })
  if not kept
    Task.cancel(linked.link)
  end

  ok(kept)
end

def test_a_link_that_replaces_the_dialed_one_still_answers_the_callers() -> Result[Void]
  fix = fixture()
  waiting = try dial(fix, "")
  try Test.eq(try link(fix, "beta", "zeta", fix.address), true)
  try Test.eq(try link(fix, "beta", "beta", ""), true)
  try Test.eq(try Actor.await(waiting, 1000), ok("beta"))
  # The address is not being dialed any more: a new connect is answered by the link that stayed.
  try Test.eq(try dialed(fix, "beta", 500), ok("beta"))
  finish(fix)
end

def test_a_peer_that_dialed_us_gets_no_second_socket() -> Result[Void]
  fix = fixture()
  try Test.eq(try link(fix, "beta", "beta", ""), true)
  try Test.eq(try dialed(fix, "beta", 500), ok("beta"))
  finish(fix)
end

def test_each_caller_gets_the_answer_for_the_name_that_it_gave() -> Result[Void]
  fix = fixture()
  right = try dial(fix, "beta")
  wrong = try dial(fix, "gamma")
  try Test.eq(try link(fix, "beta", "zeta", fix.address), true)
  try Test.eq(try Actor.await(right, 1000), ok("beta"))
  try Test.eq(kind_of(try Actor.await(wrong, 1000)), Types.REFUSED)
  finish(fix)
end

def test_stopping_the_node_answers_the_callers_that_wait() -> Result[Void]
  fix = fixture()
  waiting = try dial(fix, "")
  try finish(fix)
  Test.eq(kind_of(try Actor.await(waiting, 1000)), Types.CLOSED)
end

def kind_of(result: Result[String]) -> String
  case result
    ok(_) -> ""
    error(e) -> e.kind
  end
end

def test_stopping_the_node_ends_its_links() -> Result[Void]
  fix = fixture()
  linked = try peer(fix, "beta", "beta", "")
  try Test.eq(try Actor.call(fix.actor.address, 1000, ->(reply) { Types.Msg.Linked(linked, unsaid(), reply) }), true)

  gone: Channel[Int] = Channel.new(1)
  Task.monitor(linked.link, gone, ->(down) { down.task_id })
  try Actor.stop(fix.actor, 2000)
  try Test.eq(try gone.recv(WAIT_MS), linked.link.id)
  finish(fix)
end

# A listener that takes a connection and drops it, so that every dial fails in the handshake and the node tries again.
def attempts(fix: Fixture, wanted: Int) -> List[Int]
  times: List[Int] = []
  while times.size < wanted
    case TCP.accept(fix.listener, 3000)
      ok(socket) ->
        times = times.push(Time.monotonic_ms())
        TCP.close(socket)

      error(_) -> return times
    end
  end

  times
end

def test_a_peer_of_the_list_is_dialed_again_with_a_wait_that_doubles_up_to_the_bound() -> Result[Void]
  fix = fixture(RETRY_MS, 4 * RETRY_MS)
  _ = Actor.cast(fix.actor.address, Types.Msg.Keep([Types.Endpoint(host: "127.0.0.1", port: fix.port)]))
  times = attempts(fix, 6)
  try Test.eq(times.size, 6)
  gaps = (1..5).map { |i| times[i] - times[i - 1] }
  # The waits are 100, 200, 400, 400, 400 ms, and up to a fifth more: never less, and not far over.
  try Test.assert(
    gaps[0] >= RETRY_MS and gaps[1] >= 2 * RETRY_MS and gaps[2] >= 4 * RETRY_MS,
    "the waits were #{gaps}",
  )

  try Test.assert(gaps[3] >= 4 * RETRY_MS and gaps[4] >= 4 * RETRY_MS, "the waits were #{gaps}")
  try Test.assert(gaps[3] < 6 * RETRY_MS and gaps[4] < 6 * RETRY_MS, "the wait went over the bound: #{gaps}")
  finish(fix)
end

def found(fix: Fixture, host: String = "127.0.0.1") -> Result[Void]
  Actor.cast(fix.actor.address, Types.Msg.Found([Types.Endpoint(host: host, port: fix.port)]))
end

def accepted(listener: TCP.Listener, wait_ms: Int) -> List[TCP.Socket]
  case TCP.accept(listener, wait_ms)
    ok(socket) -> [socket] + accepted(listener, wait_ms)
    error(_) -> []
  end
end

def connections(listener: TCP.Listener, wait_ms: Int) -> Int
  case TCP.accept(listener, wait_ms)
    ok(socket) ->
      TCP.close(socket)
      1 + connections(listener, wait_ms)

    error(_) -> 0
  end
end

# The dials of the test are held open, so that their failure does not come before the answers that the test makes up.
def test_an_address_that_the_name_gave_is_not_dialed_again_once_its_peer_is_linked() -> Result[Void]
  fix = fixture()
  address = "127.0.0.1:#{fix.port}"
  try found(fix)
  held = accepted(fix.listener, 500)
  try Test.eq(held.size, 1)
  # The peer came in on a link of its own, and the dial of the address answered with its name.
  try Test.eq(try link(fix, "beta", "beta", ""), true)
  try Actor.cast(fix.actor.address, Types.Msg.Dialed(address, ok("beta")))
  # The link of this test opened a connection of its own.
  try Test.eq(connections(fix.listener, 300), 1)
  try found(fix)
  try Test.eq(connections(fix.listener, 500), 0)
  for socket in held
    TCP.close(socket)
  end

  finish(fix)
end

def test_a_dial_that_fails_makes_the_node_forget_the_address() -> Result[Void]
  fix = fixture()
  address = "127.0.0.1:#{fix.port}"
  try found(fix)
  try Test.eq(connections(fix.listener, 500), 1)
  try Actor.cast(
    fix.actor.address,
    Types.Msg.Dialed(address, error("cluster: no node answers", kind: Types.UNREACHABLE)),
  )

  # A name that comes late is not kept for an address that nothing asks for.
  try Actor.cast(fix.actor.address, Types.Msg.Dialed(address, ok("beta")))
  try Test.eq(try link(fix, "beta", "beta", ""), true)
  try Test.eq(connections(fix.listener, 300), 1)
  try found(fix)
  try Test.eq(connections(fix.listener, 500), 1)
  finish(fix)
end

def refused_at_least(fix: Fixture, count: Int) -> Bool
  deadline = Time.monotonic_ms() + WAIT_MS
  while Time.monotonic_ms() < deadline
    refused: Result[Int] = Actor.call(fix.actor.address, WAIT_MS, ->(reply) { Types.Msg.Refusals(reply) })
    return true if refused.unwrap_or(0) >= count

    Task.sleep(POLL_MS)
  end

  false
end

def test_an_address_of_the_list_that_the_name_gives_is_dialed_with_the_name_of_the_list() -> Result[Void]
  fix = fixture(60_000, 60_000)
  alpha = try Cluster.start(Cluster.Options(name: "alpha", cookie: "the-cookie-of-the-cluster"))
  port = Cluster.port(alpha)
  listed = Types.Endpoint(host: "127.0.0.1", port: port, node: "gamma")
  try Actor.cast(fix.actor.address, Types.Msg.Keep([listed]))
  try Test.assert(refused_at_least(fix, 1), "the dial of the list was not refused")
  try Actor.cast(fix.actor.address, Types.Msg.Found([Types.Endpoint(host: "127.0.0.1", port: port)]))
  try Test.assert(refused_at_least(fix, 2), "the dial of the found address was not refused")
  try Test.eq(Cluster.nodes(alpha), [])
  try Cluster.stop(alpha, 1000)
  finish(fix)
end

def test_an_ipv6_address_is_dialed() -> Result[Void]
  fix = fixture()
  six = try TCP.listen("::1", 0)
  try Actor.cast(fix.actor.address, Types.Msg.Found([Types.Endpoint(host: "::1", port: TCP.local_port(six))]))

  try Test.eq(connections(six, 1000), 1)
  TCP.close_listener(six)
  finish(fix)
end

# How many connections the listener takes in `wait_ms`, each one closed at once, so that each dial fails.
def connections_within(listener: TCP.Listener, wait_ms: Int) -> Int
  deadline = Time.monotonic_ms() + wait_ms
  count = 0
  while Time.monotonic_ms() < deadline
    case TCP.accept(listener, deadline - Time.monotonic_ms())
      ok(socket) ->
        TCP.close(socket)
        count += 1

      error(_) -> nil
    end
  end

  count
end

def own(fix: Fixture) -> Result[Void] = Actor.cast(fix.actor.address, Types.Msg.Own("127.0.0.1:#{fix.port}"))

# An address of the list that is the node itself is dialed once, and not again when its wait ends: the control, with no
# `Own`, dials at every wait.
def dials_of_the_list(itself: Bool) -> Result[Int]
  fix = fixture(RETRY_MS, RETRY_MS)
  if itself
    try own(fix)
  end

  try Actor.cast(fix.actor.address, Types.Msg.Keep([Types.Endpoint(host: "127.0.0.1", port: fix.port)]))
  count = connections_within(fix.listener, 6 * RETRY_MS)
  try finish(fix)
  ok(count)
end

def test_an_address_of_the_list_that_is_this_node_is_not_dialed_again_when_its_wait_ends() -> Result[Void]
  try Test.assert(try dials_of_the_list(false) >= 3, "the control did not dial again")
  Test.eq(try dials_of_the_list(true), 1)
end

# An address that the name gives, sent again and again (each one finds the earlier dial over): the control dials each
# time.
def dials_of_the_name(itself: Bool) -> Result[Int]
  fix = fixture(60_000, 60_000)
  if itself
    try own(fix)
  end

  count = 0
  for _ in 1..2
    try found(fix)
    count += connections_within(fix.listener, 2 * RETRY_MS)
  end

  try finish(fix)
  ok(count)
end

def test_an_address_that_the_name_gives_and_is_this_node_is_not_dialed() -> Result[Void]
  try Test.assert(try dials_of_the_name(false) == 2, "the control did not dial each time")
  Test.eq(try dials_of_the_name(true), 0)
end

def test_discovery_dials_its_old_address_after_expiry_or_removal() -> Result[Void]
  for expires in [true, false]
    try dials_old_address(expires)
  end

  ok()
end

def dials_old_address(expires: Bool) -> Result[Void]
  fix = fixture(60_000, 60_000, 50)
  try own(fix)
  try found(fix)
  try Test.eq(connections_within(fix.listener, RETRY_MS), 0)
  if expires
    Task.sleep(500)
  else
    try Actor.cast(fix.actor.address, Types.Msg.Found([]))
  end

  try found(fix)
  socket = try TCP.accept(fix.listener, 2 * RETRY_MS)
  TCP.close(socket)
  finish(fix)
end

def dialed_by(alpha: Cluster.Node) -> Int = alpha.counts.get(Types.DIALS).unwrap_or(0)

# Whether a dial is in its handshake: it has a mark in the table that the tasks of the node share.
def dialing?(alpha: Cluster.Node) -> Bool = alpha.counts.keys.any? { |key| key.start_with?("dial:") }

# A node that finds its own address by the name dials it once, hears from itself and leaves it alone, with nothing
# refused. The dials are counted, and they stay one over four lookups.
def test_a_node_that_finds_its_own_address_dials_it_once_and_counts_no_refusal() -> Result[Void]
  options = Cluster.Options(name: "alpha", cookie: "the-cookie-of-the-cluster", discover_ms: 200)
  alpha = try Cluster.start(options)
  try Actor.cast(alpha.actor.address, Types.Msg.Discover(Types.Endpoint(host: "127.0.0.1", port: Cluster.port(alpha))))
  deadline = Time.monotonic_ms() + 2000
  while (dialed_by(alpha) < 1 or dialing?(alpha)) and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  Task.sleep(400)
  try Test.eq(dialed_by(alpha), 1)
  try Test.eq(Cluster.refused(alpha), 0)
  try Test.eq(Cluster.nodes(alpha), [])
  Cluster.stop(alpha, 1000)
end

def members_of(fix: Fixture, group: String) -> Result[List[Types.Member]]
  Actor.call(fix.actor.address, 1000, ->(reply) { Types.Msg.Members(group, reply) })
end

# What a peer says of its groups is the one with the highest number, and only a peer that is linked says it.
def test_a_peer_that_is_linked_gives_its_highest_snapshot_and_a_stranger_gives_none() -> Result[Void]
  fix = fixture()
  beta = try kept_link(fix, "beta", "beta", "")
  workers = [Types.Membership(group: "workers", mailbox: "jobs")]
  try said(fix, beta, 2, workers)
  try said(fix, beta, 1, [])
  try said(fix, beta.with(name: "gamma"), 5, workers)
  try Test.eq(try members_of(fix, "workers"), [Types.Member(node: "beta", mailbox: "jobs")])
  finish(fix)
end

# A new link of a peer starts from nothing: the numbers of the old one say nothing about the new one.
def test_a_peer_that_is_linked_again_is_heard_from_its_first_number() -> Result[Void]
  before = Task.pending_count()
  fix = fixture()
  old = try kept_link(fix, "beta", "zeta", fix.address)
  workers = [Types.Membership(group: "workers", mailbox: "jobs")]
  try said(fix, old, 5, workers)
  try Test.eq(try members_of(fix, "workers"), [Types.Member(node: "beta", mailbox: "jobs")])
  beta = try kept_link(fix, "beta", "beta", "")
  try Test.eq(try members_of(fix, "workers"), [])
  try said(fix, beta, 1, [Types.Membership(group: "other", mailbox: "audit")])
  try Test.eq(try members_of(fix, "workers"), [])
  try Test.eq(try members_of(fix, "other"), [Types.Member(node: "beta", mailbox: "audit")])
  try finish(fix)
  Test.eq(Task.pending_count(), before)
end

# A new run of a peer starts its numbers again: a link that replaces the old one takes the groups of its first frame,
# even with a lower number, and the frames after it.
def test_a_link_that_replaces_another_takes_the_groups_of_its_first_frame() -> Result[Void]
  before = Task.pending_count()
  fix = fixture()
  old = try kept_link(fix, "beta", "zeta", fix.address)
  try Test.eq(try link(fix, "beta", "zeta", ""), false)
  workers = [Types.Membership(group: "workers", mailbox: "jobs")]
  try said(fix, old, 5, workers)
  try Test.eq(try members_of(fix, "workers"), [Types.Member(node: "beta", mailbox: "jobs")])
  replacing = try peer(fix, "beta", "beta", "")
  audit = [Types.Membership(group: "other", mailbox: "audit")]
  opened = Types.Opened(groups: some(Types.Remote(version: 1, memberships: audit)), told: 0)
  try Test.eq(try Actor.call(fix.actor.address, 1000, ->(reply) { Types.Msg.Linked(replacing, opened, reply) }), true)
  try Test.eq(try link(fix, "beta", "beta", ""), false)
  try Test.eq(try link(fix, "beta", "zeta", ""), false)
  try Test.eq(try members_of(fix, "workers"), [])
  try Test.eq(try members_of(fix, "other"), [Types.Member(node: "beta", mailbox: "audit")])
  try said(fix, replacing, 2, workers)
  try Test.eq(try members_of(fix, "workers"), [Types.Member(node: "beta", mailbox: "jobs")])
  try finish(fix)
  Test.eq(Task.pending_count(), before)
end

# The reader of a link that was replaced may still hand a frame that it held: it says nothing of the new link, even
# with a higher number than the new one's.
def test_a_groups_frame_of_a_replaced_link_is_not_taken_for_the_new_one() -> Result[Void]
  before = Task.pending_count()
  fix = fixture()
  old = try kept_link(fix, "beta", "zeta", fix.address)
  beta = try kept_link(fix, "beta", "beta", "")
  audit = [Types.Membership(group: "other", mailbox: "audit")]
  try said(fix, beta, 1, audit)
  try said(fix, old, 5, [Types.Membership(group: "workers", mailbox: "jobs")])
  try Test.eq(try members_of(fix, "workers"), [])
  try Test.eq(try members_of(fix, "other"), [Types.Member(node: "beta", mailbox: "audit")])
  try finish(fix)
  Test.eq(Task.pending_count(), before)
end

def test_the_members_of_a_peer_end_with_its_link() -> Result[Void]
  fix = fixture()
  linked = try kept_link(fix, "beta", "beta", "")
  workers = [Types.Membership(group: "workers", mailbox: "jobs")]
  try said(fix, linked, 2, workers)
  try Test.eq(try members_of(fix, "workers"), [Types.Member(node: "beta", mailbox: "jobs")])
  Task.cancel(linked.link)
  try Actor.cast(fix.actor.address, Types.Msg.Closed("beta", linked.link.id))
  try Test.eq(try members_of(fix, "workers"), [])
  finish(fix)
end

def depart(fix: Fixture) -> Result[Bool] = Actor.call(fix.actor.address, 1000, ->(reply) { Types.Msg.Depart(reply) })

def test_the_first_redial_of_a_listed_peer_waits_for_the_leave_deadline() -> Result[Void]
  left_ms = 600
  fix = fixture(left_ms: left_ms)
  linked = try kept_link(fix, "beta", "beta", "")
  incoming = try TCP.accept(fix.listener, WAIT_MS)
  TCP.close(incoming)
  endpoint = Types.Endpoint(host: "127.0.0.1", port: fix.port, node: "beta")
  try Actor.cast(fix.actor.address, Types.Msg.Keep([endpoint]))
  started = Time.monotonic_ms()
  try Actor.cast(fix.actor.address, Types.Msg.Left("beta", linked.link.id))
  redial = TCP.accept(fix.listener, left_ms + WAIT_MS)
  elapsed_ms = Time.monotonic_ms() - started
  Task.cancel(linked.link)
  case redial
    ok(socket) -> TCP.close(socket)
    error(_) -> nil
  end

  try finish(fix)
  _ = try redial
  Test.assert(elapsed_ms >= left_ms, "first redial took #{elapsed_ms} ms, expected at least #{left_ms} ms")
end

# A node that leaves answers the dial that waits, refuses a link that comes in, and dials nobody.
def test_a_node_that_leaves_takes_no_link_and_dials_nobody() -> Result[Void]
  fix = fixture()
  waiting = try dial(fix, "")
  held = accepted(fix.listener, 300)
  try Test.eq(held.size, 1)
  try Test.eq(try depart(fix), true)
  try Test.eq(kind_of(try Actor.await(waiting, 1000)), Types.CLOSED)
  linked = try peer(fix, "beta", "beta", "")
  refused = Actor.call(fix.actor.address, 1000, ->(reply) { Types.Msg.Linked(linked, unsaid(), reply) })

  Task.cancel(linked.link)
  try Test.eq(refused, ok(false))
  try Test.eq(kind_of(try dialed(fix, "beta", 500)), Types.CLOSED)
  # The link of this test opened a connection of its own.
  try Test.eq(connections(fix.listener, 300), 1)
  try Actor.cast(fix.actor.address, Types.Msg.Keep([Types.Endpoint(host: "127.0.0.1", port: fix.port)]))
  try found(fix)
  try Test.eq(connections_within(fix.listener, 3 * RETRY_MS), 0)
  for socket in held
    TCP.close(socket)
  end

  finish(fix)
end

# The address that the name gave for a peer that left is skipped by discovery until `left_ms` ends.
def test_discovery_skips_the_address_of_a_peer_that_left_until_its_time_ends() -> Result[Void]
  fix = fixture(60_000, 60_000, 10_000, 3 * RETRY_MS)
  address = "127.0.0.1:#{fix.port}"
  try found(fix)
  held = accepted(fix.listener, 500)
  try Test.eq(held.size, 1)
  linked = try peer(fix, "beta", "beta", "")
  try Test.eq(try Actor.call(fix.actor.address, 1000, ->(reply) { Types.Msg.Linked(linked, unsaid(), reply) }), true)

  try Actor.cast(fix.actor.address, Types.Msg.Dialed(address, ok("beta")))
  # The link of this test opened a connection of its own.
  try Test.eq(connections(fix.listener, 300), 1)
  Task.cancel(linked.link)
  try Actor.cast(fix.actor.address, Types.Msg.Left("beta", linked.link.id))
  try found(fix)
  try Test.eq(connections_within(fix.listener, RETRY_MS), 0)
  Task.sleep(3 * RETRY_MS)
  try found(fix)
  try Test.eq(connections_within(fix.listener, 3 * RETRY_MS), 1)
  for socket in held
    TCP.close(socket)
  end

  finish(fix)
end
