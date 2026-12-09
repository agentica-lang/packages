## Agentica nodes that connect with a shared cookie. A node listens, dials the peers of its list, proves the cookie to
## each (see docs/protocol.md), and knows which peers are connected.
##
## Start a node from `main` or from a supervisor: its actor and its tasks end with the task that started them.

import Actor from "std/actor"
import Check from "check"
import Endpoint from "endpoint"
import Listener from "listener"
import Members from "members"
import Names from "names"
import Types from "types"
import Wire from "wire"

export Types.PROTOCOL
export Types.REFUSED
export Types.ARGUMENT
export Types.UNREACHABLE
export Types.CLOSED
export Types.NOT_CONNECTED
export Types.TOO_LARGE
export Types.MAX_FRAME_BYTES
export Types.Options
export Types.Node
export Types.Delivery
export Types.Event
export Types.Member

## Starts a node: it listens on `host` and `port` (0 picks a free port) and dials each of `peers` in the background.
## A bad option is a `cluster.argument` error. Plain TCP is only for this machine unless `insecure_plaintext` is set.
## It is `new` and then `listen`: a peer may link before the program calls `watch` or `register`.
def start(options: Types.Options) -> Result[Types.Node]
  node = try new(options)
  case listen(node)
    ok(_) -> ok(node)
    error(e) ->
      _ = stop(node, ASK_MS)
      error(e.message, kind: e.kind)
  end
end

## Makes a node that is not live yet: it takes its port (so `port` knows it) but accepts no connection, dials none of
## `peers` and looks up nothing until `listen`, so the program can `watch` and `register` first and miss no peer. A peer
## that connects in between waits, until `listen` or the end of its handshake time (`connect_ms`), so call `listen`
## soon. It fails as `start` does.
def new(options: Types.Options) -> Result[Types.Node]
  endpoints = try Check.check(options)
  discovery = try Check.discovery(options)
  try Check.advertise(options)
  counts: ATS[String, Int] = ATS.new()
  actor = Actor.start(Members.behaviour(options, counts))
  ready: Channel[Result[Int]] = Channel.new(1)
  live: Channel[Bool] = Channel.new(1)
  config = Members.config(options, actor.address, counts)
  accept = Listener.Accept(config: config, host: options.host, port: options.port, ready: ready, live: live)
  acceptor = Task.spawn(&Listener.run, accept)
  case port_of(ready, options.connect_ms)
    error(e) -> abort(actor, acceptor, error(e.message, kind: e.kind))
    ok(port) ->
      plan = Types.Plan(endpoints: endpoints, discovery: discovery, advertise: advertise_of(options, port))
      ok(
        Types.Node(
          name: options.name,
          port: port,
          plan: plan,
          live: live,
          connect_ms: options.connect_ms,
          max_frame_bytes: options.max_frame_bytes,
          insecure_plaintext: options.insecure_plaintext,
          counts: counts,
          actor: actor,
          acceptor: acceptor,
        ),
      )
  end
end

## Makes a node of `new` live: it accepts connections and dials the peers of its list, and looks up `discover`. Once a
## call succeeded, another one does nothing, even after `stop`. It fails with `cluster.closed` when the node is stopped
## or too busy to take it; then a later call tries again.
def listen(node: Types.Node) -> Result[Void]
  return ok() if node.counts.add(Types.LISTENING, 1) > 1

  case Actor.cast(node.actor.address, Types.Msg.Keep(node.plan.endpoints))
    error(_) ->
      _ = node.counts.add(Types.LISTENING, -1)
      return error("cluster: the node is stopped or too busy", kind: Types.CLOSED)
    ok(_) -> nil
  end

  if not node.plan.advertise.empty?
    _ = Actor.cast(node.actor.address, Types.Msg.Advertise(node.plan.advertise))
  end

  case node.plan.discovery
    some(endpoint) -> _ = Actor.cast(node.actor.address, Types.Msg.Discover(endpoint))
    none -> nil
  end

  _ = node.live.send(true, 0)
  ok()
end

## The port that the node listens on.
def port(node: Types.Node) -> Int = node.port

## The names of the peers that are connected now, in order.
def nodes(node: Types.Node) -> List[String]
  names: Result[List[String]] = Actor.call(node.actor.address, ASK_MS, ->(reply) { Types.Msg.Names(reply) })
  # A node that is stopped has no peers.
  names.unwrap_or([])
end

## How many handshakes the node refused so far: a peer that did not know the cookie, or that used a name that it may
## not.
def refused(node: Types.Node) -> Int
  count: Result[Int] = Actor.call(node.actor.address, ASK_MS, ->(reply) { Types.Msg.Refusals(reply) })
  # A node that is stopped refused nothing more.
  count.unwrap_or(0)
end

## Connects to `host:port` (or `name@host:port`, which also checks the name of the node there) and waits for the
## handshake: it gives the name of the peer, or an error of the kind `cluster.unreachable`, `cluster.refused`,
## `cluster.closed`, `cluster.protocol` or `cluster.too_large` (the first frame of the peer is over `max_frame_bytes`).
## A node already connected to that peer keeps its link.
def connect(node: Types.Node, address: String) -> Result[String]
  endpoint = try Check.endpoint(address, node.insecure_plaintext)
  ask_dial(node.actor.address, endpoint, ASK_MS, -> { node.connect_ms + ASK_MS })
end

## Joins the cluster through `seed`, a member (`host:port` or `name@host:port`): it connects to the seed, asks it for
## the members that it is linked with, and dials each one at the address that the member advertises (`advertise` of its
## options). It gives the names of the peers that it linked to, the seed among them, in order; a member that cannot be
## reached is left out, as is one at an address that plain TCP may not reach. The node dials the seed and the members
## that it linked to again when their links end, as it does the peers of its list, until they leave, another node
## answers there, or 20 dials in a row fail. It fails as `connect` does for the seed, with `cluster.argument`
## (`timeout_ms` is less than 1) or with `cluster.closed` (the seed did not hand its members within `timeout_ms`, or the
## node is stopped). The dials of the members take at most `connect_ms` more.
def join(node: Types.Node, seed: String, timeout_ms: Int = ASK_MS) -> Result[List[String]]
  return error("cluster: timeout_ms is at least 1", kind: Types.ARGUMENT) if timeout_ms < 1

  name = try connect(node, seed)
  deadline = Time.monotonic_ms() + timeout_ms
  members = try members_of(node, name, deadline)
  endpoints = members.select { |member| member.node != node.name and member.node != name }
    .map { |member| Check.endpoint("#{member.node}@#{member.address}", node.insecure_plaintext) }
    .select { |parsed| parsed.ok? }
    .map { |parsed| parsed.unwrap! }

  jobs = endpoints.map { |endpoint|
    Dialing(actor: node.actor.address, endpoint: endpoint, connect_ms: node.connect_ms, deadline: deadline)
  }

  dialed: List[Result[String]] = Task.map(jobs, jobs.size.clamp(1, MAX_DIALS_AT_ONCE), left_until(deadline), &dial)
  linked = dialed.select { |result| result.ok? }.map { |result| result.unwrap! }
  seed_endpoint = try seed_of(node, seed, name, members)
  reached = endpoints.select { |endpoint| linked.include?(endpoint.node) }
  _ = Actor.cast(node.actor.address, Types.Msg.Remember([seed_endpoint] + reached))
  ok(([name] + linked).uniq.sort)
end

## Registers the mailbox `name` of this node: what a peer sends to it comes to `address`, as a `Delivery` that `wrap`
## turns into the message type `M` of that address (`->(delivery) { delivery }` for a channel of deliveries). The
## capacity of the channel is the bound of the mailbox: a message that does not fit at once, and a message for a
## mailbox that does not exist, are dropped and counted (`dropped`). An unbounded channel never drops, and one that
## nobody reads fills the memory. `wrap` runs in the actor of the node, so it must be pure and cheap. Registering a
## name again replaces the mailbox.
def register[M](node: Types.Node, name: String, address: Address[M], wrap: Fn[Types.Delivery, M]) -> Result[Void]
  if not Names.mailbox_name?(name)
    return error("cluster: a mailbox name has 1 to #{Types.MAX_MAILBOX_BYTES} bytes", kind: Types.ARGUMENT)
  end

  take = ->(delivery: Types.Delivery) { address.send(wrap.call(delivery), 0).ok? }
  _ = try ask(node, ->(reply: Actor.Reply[Bool]) { Types.Msg.Register(name, take, reply) })
  ok()
end

## Takes the mailbox `name` of this node away, and out of each group that it is in (the peers are told): a message for
## it from then on is dropped and counted, as for a name that never was registered. A name that is not registered is
## not an error. It fails with `cluster.argument` (a name that is not valid) or `cluster.closed` (the node is stopped).
def unregister(node: Types.Node, name: String) -> Result[Void]
  if not Names.mailbox_name?(name)
    return error("cluster: a mailbox name has 1 to #{Types.MAX_MAILBOX_BYTES} bytes", kind: Types.ARGUMENT)
  end

  _ = try ask(node, ->(reply: Actor.Reply[Bool]) { Types.Msg.Unregister(name, reply) })
  ok()
end

## Sends `body` to the mailbox `mailbox` of the connected peer `peer`. The body is the bytes of `Term.encode(value)`:
## the receiver decodes them into its own type with `Term.decode`, so what does not fit is an error there, not a crash.
## The call returns once the bytes are in the socket, which says nothing about the mailbox: delivery is at most once,
## with no reply and no retry. It fails with `cluster.argument` (`timeout_ms` is less than 1), `cluster.not_connected`
## (no link to that peer), `cluster.too_large` (the frame is over `max_frame_bytes` of this node or of the peer, which
## the peer said when the link opened; the link stays) or `cluster.closed` (the node stopped, the link broke, or the
## write took more than `timeout_ms`: that closes the link, and the peer is down until it is connected again). A body
## of at most `max_frame_bytes - frame_overhead(mailbox)` bytes, with the smaller `max_frame_bytes` of the two nodes,
## is never too large.
def send(node: Types.Node, peer: String, mailbox: String, body: Bytes, timeout_ms: Int = ASK_MS) -> Result[Void]
  return error("cluster: timeout_ms is at least 1", kind: Types.ARGUMENT) if timeout_ms < 1

  asked = try ask(node, ->(reply: Actor.Reply[Optional[Types.Peer]]) { Types.Msg.Route(peer, reply) })
  case asked
    some(linked) ->
      frame = try Wire.encode(Types.Message.Mail(mailbox, body), linked.max_frame_bytes)
      write(linked.socket, frame, timeout_ms)
    none -> error("cluster: that peer is not connected", kind: Types.NOT_CONNECTED)
  end
end

## The most bytes that a mail frame for `mailbox` adds to a body, against `max_frame_bytes` (the length of 4 bytes in
## front of a frame is not counted there): a body of at most `max_frame_bytes - frame_overhead(mailbox)` bytes fits. It
## is exact for a body of 65,536 bytes or more, and a smaller body needs up to 4 bytes less. It is 25 for `raft`.
def frame_overhead(mailbox: String) -> Int = Wire.mail_overhead(mailbox)

## Puts the registered mailbox `mailbox` of this node in the group `group` (a name of 1 to 255 bytes, as a mailbox
## has), and tells the connected peers; the ones that connect later hear it when they connect. Joining twice is one
## membership. It fails with `cluster.argument` (a name that is not valid, or a mailbox that is not registered here) or
## `cluster.too_large` (the groups of the node do not fit in a frame). The membership stays until `group_leave` or
## `unregister`, even if the mailbox is registered again.
def group_join(node: Types.Node, group: String, mailbox: String) -> Result[Void]
  try named_group(group, mailbox)
  joined = try ask(node, ->(reply: Actor.Reply[Result[Void]]) { Types.Msg.Join(group, mailbox, reply) })
  joined
end

## Takes the mailbox `mailbox` of this node out of the group `group`, and tells the peers. A mailbox that is not in the
## group is not an error.
def group_leave(node: Types.Node, group: String, mailbox: String) -> Result[Void]
  try named_group(group, mailbox)
  _ = try ask(node, ->(reply: Actor.Reply[Bool]) { Types.Msg.Leave(group, mailbox, reply) })
  ok()
end

## The members of the group `group`, this node's and the peers' that are connected now, ordered by node and mailbox. A
## peer that is down is not there: its memberships end with its link, and come back when it connects again.
def group_members(node: Types.Node, group: String) -> Result[List[Types.Member]]
  ask(node, ->(reply: Actor.Reply[List[Types.Member]]) { Types.Msg.Members(group, reply) })
end

## Sends `body` (the bytes of `Term.encode(value)`, as for `send`) to the mailbox of each member of the group `group`.
## This node's own members get it through the queue of the node. The members of a peer are written to its link one after
## the other, in the order of `group_members`, and the peers are written at the same time (at most 64 at once).
## `timeout_ms` is for all the frames of one peer: a write that fails or times out closes the link, and the members not
## yet written are not counted, while the other peers are not held. When the time passes between two frames, the link
## stays open and the rest are not counted. With more than 64 peers the call can take `ceil(peers / 64)` times
## `timeout_ms`. It gives how many members it reached, which says that the bytes are in the socket of the link (or in
## the queue of this node), not that the mailbox took them: the mailbox may be full, not registered there, or the peer
## may die after the write. A member of this node is not counted if the queue of the node is full. A peer that is not
## connected is not counted, and the call goes on, so it is `0` for a group with no members. The memberships are the
## ones that this node has now: a peer's memberships from when its link opened are known at its `NodeUp`, but a peer
## that joined a group a moment ago may not get it. Delivery is at most once, as for `send`. It fails with
## `cluster.argument` (a name that is not valid, or `timeout_ms` is less than 1), `cluster.too_large` (a frame is over
## `max_frame_bytes`: then nothing is sent) or `cluster.closed` (the node is stopped). A peer with a smaller limit is
## sent no frame over it, and its members from that frame on are not counted.
def group_send(node: Types.Node, group: String, body: Bytes, timeout_ms: Int = ASK_MS) -> Result[Int]
  return error("cluster: timeout_ms is at least 1", kind: Types.ARGUMENT) if timeout_ms < 1

  try named_group(group, group)
  members = try group_members(node, group)
  try fits(node, members, body)
  jobs = peer_jobs(node, members, body, timeout_ms)
  reached = (
    members.select { |member| member.node == node.name }
      .select { |member| deliver_here(node, member, body) }
      .size
  )

  written: List[Result[Int]] = Task.map(
    jobs,
    jobs.size.clamp(1, MAX_PEERS_AT_ONCE),
    timeout_ms + ASK_MS,
    &write_to_peer,
  )

  ok(reached + written.map { |count| count.unwrap_or(0) }.sum)
end

## Tells `address` when a peer comes or goes: `Event.NodeUp(name)` when the first link to a peer is kept, with the
## groups that the peer was in when the link opened known by then, `Event.NodeDown(name)` when its link ends (the
## socket closed, or it was silent for 3 heartbeats), and `Event.NodeLeft(name)` when the peer said that it leaves
## (`leave`). `wrap` makes the message of that address from the event, and it runs in the actor of the node, so it must
## be pure and cheap. As with a mailbox, a watcher that cannot take an event at once misses it, so the capacity of its
## channel is its bound. A link that replaces another one of the same peer is not an event. A peer that is connected
## when the watch starts is told first, as a `NodeUp`, in order of name, so a watch misses no peer. It gives the id of
## the watch, for `unwatch`, and fails with `cluster.closed` when the node is stopped.
def watch[M](node: Types.Node, address: Address[M], wrap: Fn[Types.Event, M]) -> Result[Int]
  tell = ->(event: Types.Event) { address.send(wrap.call(event), 0).ok? }
  ask(node, ->(reply: Actor.Reply[Int]) { Types.Msg.Watch(tell, reply) })
end

## Ends the watch `id` that `watch` gave: its address hears no more events. An id that does not watch (it ended
## already) is not an error. It fails with `cluster.closed` when the node is stopped.
def unwatch(node: Types.Node, id: Int) -> Result[Void]
  _ = try ask(node, ->(reply: Actor.Reply[Bool]) { Types.Msg.Unwatch(id, reply) })
  ok()
end

## How many messages the node dropped: for a mailbox that does not exist, one that could not take them, or because the
## node was too busy to look at them.
def dropped(node: Types.Node) -> Int = node.counts.get(Types.DROPPED).unwrap_or(0)

## Leaves the cluster on purpose and stops the node: it tells each peer, which then drops it with `Event.NodeLeft`
## and not `Event.NodeDown`, and leaves it alone for its `left_ms`: no dial of the list and no address of discovery
## until then (a node that left comes back by dialing a peer). The node does not dial anyone while it leaves, and its
## own watchers hear nothing. It waits at most `timeout_ms` for the peers to be told and for the links to end, and then
## stops, as `stop` does, with at least 100 ms for that (so the call can take `timeout_ms` and 100 ms). A peer that cannot be told sees the link end as a `stop` would (`node_down`). It fails with
## `cluster.argument` (`timeout_ms` is less than 1) or `cluster.closed` (the node is stopped).
def leave(node: Types.Node, timeout_ms: Int = ASK_MS) -> Result[Void]
  return error("cluster: timeout_ms is at least 1", kind: Types.ARGUMENT) if timeout_ms < 1

  deadline = Time.monotonic_ms() + timeout_ms
  departed = ask(node, ->(reply: Actor.Reply[Bool]) { Types.Msg.Depart(reply) }, [ASK_MS, timeout_ms].min.unwrap!)
  if departed.ok?
    say_goodbye_to_all(node, deadline)
  end

  stopped = stop(node, [deadline - Time.monotonic_ms(), MIN_STOP_MS].max.unwrap!)
  _ = try departed
  stopped
end

## Stops the node: the listener, the links, the connections that are being dialed and the actor. It waits at most
## `timeout_ms` for the actor to end, and gives the error of `std/actor` if it does not.
def stop(node: Types.Node, timeout_ms: Int) -> Result[Void]
  Task.cancel(node.acceptor)
  Actor.stop(node.actor, timeout_ms)
end

private

ASK_MS = 5000
MAX_PEERS_AT_ONCE = 64
MAX_DIALS_AT_ONCE = 32
MIN_STOP_MS = 100
POLL_MS = 10

# What the task that tells one peer that the node leaves needs.
struct Goodbye
  actor: Address[Types.Msg]
  peer: String
  frame: Bytes
  timeout_ms: Int
end

# What the task that dials one member of a join needs.
struct Dialing
  actor: Address[Types.Msg]
  endpoint: Types.Endpoint
  connect_ms: Int
  deadline: Int
end

# What the task that writes to one peer needs: its mailboxes, in order. The node is only its address, since a task
# takes data and not the node.
struct Job
  actor: Address[Types.Msg]
  peer: String
  mailboxes: List[String]
  body: Bytes
  timeout_ms: Int
end

def ask[R](node: Types.Node, make: Fn[Actor.Reply[R], Types.Msg], wait_ms: Int = ASK_MS) -> Result[R]
  case Actor.call(node.actor.address, wait_ms, make)
    ok(answer) -> ok(answer)
    error(_) -> error("cluster: the node is stopped or too busy", kind: Types.CLOSED)
  end
end

def named_group(group: String, mailbox: String) -> Result[Void]
  return ok() if Names.mailbox_name?(group) and Names.mailbox_name?(mailbox)

  error("cluster: a group and a mailbox name have 1 to #{Types.MAX_MAILBOX_BYTES} bytes", kind: Types.ARGUMENT)
end

# The biggest frame of the call is the one for the longest mailbox name: if that one fits, all do, and a body that is
# too big sends to nobody. No frame is kept: each one is made when its peer is written.
def fits(node: Types.Node, members: List[Types.Member], body: Bytes) -> Result[Void]
  return ok() if members.empty?

  longest = members.map { |member| member.mailbox }.max_by { |name| name.bytes.size }.unwrap!
  _ = try Wire.encode(Types.Message.Mail(longest, body), node.max_frame_bytes)
  ok()
end

# The members of the peers, one job for each peer, with its mailboxes in the order of the members.
def peer_jobs(node: Types.Node, members: List[Types.Member], body: Bytes, timeout_ms: Int) -> List[Job]
  remote = members.select { |member| member.node != node.name }
  remote.map { |member| member.node }.uniq.map do |peer|
    mailboxes = remote.select { |member| member.node == peer }.map { |member| member.mailbox }
    Job(actor: node.actor.address, peer: peer, mailboxes: mailboxes, body: body, timeout_ms: timeout_ms)
  end
end

# The members that the linked seed `seed` hands: the wait starts before the ask, so the answer cannot pass it by.
def members_of(node: Types.Node, seed: String, deadline: Int) -> Result[List[Types.Contact]]
  members: Channel[List[Types.Contact]] = Channel.new(1)
  waiting = try ask(node, ->(reply: Actor.Reply[Bool]) { Types.Msg.Await(seed, members, reply) }, left_until(deadline))
  return error("cluster: the seed is not connected", kind: Types.CLOSED) if not waiting

  linked = try ask(
    node,
    ->(reply: Actor.Reply[Optional[Types.Peer]]) { Types.Msg.Route(seed, reply) },
    left_until(deadline),
  )

  case linked
    some(peer) -> try write(peer.socket, Wire.encode(Types.Message.AskMembers).unwrap!, left_until(deadline))
    none -> return error("cluster: the seed is not connected", kind: Types.CLOSED)
  end

  case members.recv(left_until(deadline))
    ok(answer) -> ok(answer)
    error(_) ->
      Channel.close(members)
      _ = Actor.cast(node.actor.address, Types.Msg.Unawait(seed), 0)
      error("cluster: the seed did not hand its members, or its link ended", kind: Types.CLOSED)
  end
end

# Where the seed is dialed again: the address that it advertises, since the one that the program gave may be shared by
# several nodes (a service, a balancer); that one only when the seed advertises none.
def seed_of(node: Types.Node, seed: String, name: String, members: List[Types.Contact]) -> Result[Types.Endpoint]
  case members.find { |member| member.node == name }
    ok(own) ->
      case Check.endpoint("#{name}@#{own.address}", node.insecure_plaintext)
        ok(endpoint) -> return ok(endpoint)
        error(_) -> nil
      end

    error(_) -> nil
  end

  ok((try Check.endpoint(seed, node.insecure_plaintext)).with(node: name))
end

# A dial that the time of the join does not reach is not started; one that is still running when the time is up is not
# waited for, and its link may still come up.
def dial(job: Dialing) -> Result[String]
  return error("cluster: the time of the join is up", kind: Types.CLOSED) if Time.monotonic_ms() >= job.deadline

  ask_dial(
    job.actor,
    job.endpoint,
    left_until(job.deadline),
    -> { [job.connect_ms + ASK_MS, left_until(job.deadline)].min.unwrap! },
  )
end

# Tells each peer, and waits for the links to end, until the deadline. A node that cannot be asked, because it is
# stopped, has no peers to tell.
def say_goodbye_to_all(node: Types.Node, deadline: Int) -> Void
  frame = Wire.encode(Types.Message.Bye(Types.LEAVE)).unwrap!
  jobs = nodes(node).map do |peer|
    Goodbye(actor: node.actor.address, peer: peer, frame: frame, timeout_ms: left_until(deadline))
  end

  _ = Task.map(jobs, jobs.size.clamp(1, MAX_PEERS_AT_ONCE), left_until(deadline), &say_goodbye)
  while not nodes(node).empty? and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end
end

def left_until(deadline: Int) -> Int = [deadline - Time.monotonic_ms(), 1].max.unwrap!

def say_goodbye(job: Goodbye) -> Result[Bool]
  asked: Result[Optional[Types.Peer]] = Actor.call(
    job.actor,
    [job.timeout_ms, ASK_MS].min.unwrap!,
    ->(reply) { Types.Msg.Route(job.peer, reply) },
  )

  case asked
    ok(some(peer)) -> ok(write(peer.socket, job.frame, job.timeout_ms).ok?)
    _ -> ok(false)
  end
end

# One Route, then the frames of the peer one after the other until the time is up or one fails. It gives how many were
# written.
def write_to_peer(job: Job) -> Result[Int]
  deadline = Time.monotonic_ms() + job.timeout_ms
  asked: Result[Optional[Types.Peer]] = Actor.call(
    job.actor,
    [job.timeout_ms, ASK_MS].min.unwrap!,
    ->(reply) { Types.Msg.Route(job.peer, reply) },
  )

  case asked
    ok(some(peer)) -> write_all(job, peer, deadline)
    _ -> ok(0)
  end
end

# A frame over the limit of the link is not written, and neither are the ones after it.
def write_all(job: Job, peer: Types.Peer, deadline: Int) -> Result[Int]
  written = 0
  for mailbox in job.mailboxes
    left = deadline - Time.monotonic_ms()
    return ok(written) if left < 1

    frame = Wire.encode(Types.Message.Mail(mailbox, job.body), peer.max_frame_bytes)
    return ok(written) if not frame.ok?
    return ok(written) if not write(peer.socket, frame.unwrap!, left).ok?

    written += 1
  end

  ok(written)
end

# A member of this node goes into the queue of the node, as a message from a peer does, and it counts as reached when
# the node took it.
def deliver_here(node: Types.Node, member: Types.Member, body: Bytes) -> Bool
  Actor.cast(node.actor.address, Types.Msg.Deliver(node.name, member.mailbox, body), 0).ok?
end

# A write that fails may have sent half a frame, so the link is closed: the reader of the link ends it. A cancel of the
# caller does not cut the write, which the runtime finishes (test/cancel_test.agc), so it needs no close.
def write(socket: TCP.Socket, frame: Bytes, timeout_ms: Int) -> Result[Void]
  case TCP.send_bytes(socket, frame, timeout_ms)
    ok(_) -> ok()
    error(_) ->
      TCP.close(socket)
      error("cluster: the link to that peer broke or is too slow", kind: Types.CLOSED)
  end
end

# Asks the node to dial: a node that takes no message in `send_ms` is stopped, and one that does not answer in the
# `wait_ms` that is asked after the send is unreachable, so a slow send takes from a wait that a deadline bounds. The
# dial answers (an error too) within `connect_ms`; the wait is a little longer, for the actor to pass it on. A wait
# that ends gives the request up, so a late answer is not kept.
def ask_dial(actor: Address[Types.Msg], endpoint: Types.Endpoint, send_ms: Int, wait_ms: Fn[Int]) -> Result[String]
  case Actor.send(actor, ->(reply) { Types.Msg.Dial(endpoint, reply) }, send_ms)
    error(_) -> error("cluster: the node is stopped", kind: Types.CLOSED)
    ok(request) ->
      case Actor.await(request, wait_ms.call())
        ok(answer) -> answer
        error(_) -> error("cluster: no answer in time", kind: Types.UNREACHABLE)
      end
  end
end

# The port that the listener took, or why it could not.
def port_of(ready: Channel[Result[Int]], wait_ms: Int) -> Result[Int]
  case ready.recv(wait_ms)
    ok(listened) -> listened
    error(_) -> error("cluster: the node did not start", kind: Types.ARGUMENT)
  end
end

# A node that listens on every address does not know which one its peers reach: it advertises only what its options
# say.
def advertise_of(options: Types.Options, port: Int) -> String
  return options.advertise if not options.advertise.empty?
  return "" if options.host == "0.0.0.0" or options.host == "::"

  Endpoint.address(options.host, port)
end

def abort[T](actor: Actor.Ref[Types.State, Types.Msg], acceptor: Task[Void], failure: Result[T]) -> Result[T]
  Task.cancel(acceptor)
  _ = Actor.stop(actor, ASK_MS)
  failure
end
