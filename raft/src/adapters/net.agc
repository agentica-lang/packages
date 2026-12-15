## The transport of the members of one node over `cluster`: the members of the nodes of a cluster are the names of the
## nodes. A node registers one mailbox, `raft`, for all the groups it holds. Two tasks that the `Net` owns do all of its
## work, and a member only tells them: the pump (it gives each delivery to the member of its group, and holds the
## members, the watchers and the links that are up) and the keeper (it makes the writers and holds their queues, see
## `Keeper`). A `send` is one message to the keeper, which never makes the member wait; a `listen`, `watch` or `close`
## is one to the pump. A member that is cancelled in the middle of any of them leaves nothing taken.
##
## Each peer has a queue and a writer task: a peer that is slow or gone never holds the actor of a member, and a full
## queue drops its oldest message, which Raft sends again. Delivery is at most once, as in `cluster`. The first message
## to a name makes its writer (a member must answer a name that its own configuration does not list yet: a joiner
## answers its leader, and a member that lags answers a candidate that a later entry added), and a writer ends once its
## peer had nothing for `idle_ms`, after it wrote what was queued, so the farewell to a member that left goes out first.
## A message for a name whose writer is ending waits for the next one: the order of a name holds. Groups on a node share
## the writer of a name, and a name that is sent to while it is down keeps its writer. The names of `start` are made at
## once.
##
## The pump and the keeper are children of the task that calls `start`: they end when it is cancelled or crashes (they
## go on when it returns), and from then on every send and `listen` is `raft.closed` (and the mailbox stays in the node
## until `stop`), so call `stop` before that task ends. A `Net` may start on a node whose peers are linked already: the
## watch of `cluster` tells a `NodeUp` for each of them. A node has one live `Net`, since `stop` unregisters the mailbox
## by its name.
##
## What the transport holds is bounded by a count of messages, each as large as `max_bytes` at most: 1024 deliveries
## wait for the pump, 1024 sends wait for the keeper, and for each name that has a writer `capacity` messages wait in
## its queue and `capacity` more while the writer ends. The 1024 sends are for the whole node, all its groups and names
## together: when they are all waiting the newest send is dropped and counted, whichever group sent it, so a flood of
## one group can drop the heartbeats of another. A send never waits.

import Cluster from "pkg/cluster/cluster"
import Logger from "std/logger"
import Rpc from "../core/rpc"
import Ports from "../ports"
import Types from "../types"
import Keeper from "keeper"

## The mailbox that a node registers in `cluster`.
MAILBOX = "raft"
## The messages that wait for one peer before the oldest is dropped.
QUEUE = 32
## The most that a queue can hold: the capacity of a channel.
MAX_QUEUE = 1_048_576
## How long a peer has nothing to send before its task ends.
IDLE_MS = 30_000

## What the transport lost: messages dropped from a full queue, from a full wait for the keeper, or that were held when
## it stopped; messages that `cluster` refused (the peer is not connected, the link broke, nobody is there); and
## deliveries that went to no member (an unknown group, a message that does not decode or that names another sender, a
## member whose inbox is full).
struct Stats
  dropped: Int
  failed: Int
  lost: Int
end

## A member that listens for the messages of a group, and who put it there: a `close` of another owner leaves it.
struct Inbox
  owner: Int
  deliver: Fn[Bytes, Result[Void]]
end

struct Net
  node: Cluster.Node
  max_bytes: Int
  mail: Channel[Inbound]
  pump: Task[Result[Void]]
  ops: Channel[Keeper.Op]
  keeper: Task[Result[Void]]
  watch_id: Int
  live: ATS[String, Int]
  counts: ATS[String, Int]
  owners: ATS[String, Int]
end

## Starts the transport on `node`, with a writer at once for each of the names `peers`. An error when `capacity` is
## under 1 or over `MAX_QUEUE`, `idle_ms` is under 1, or the node is stopped.
def start(node: Cluster.Node, peers: List[String], capacity: Int = QUEUE, idle_ms: Int = IDLE_MS) -> Result[Net]
  if capacity < 1 or capacity > MAX_QUEUE or idle_ms < 1
    return error(
      "raft: a queue holds 1 to #{MAX_QUEUE} messages and a task waits at least 1 ms, not #{capacity} and #{idle_ms}",
      kind: Types.ARGUMENT,
    )
  end

  mail: Channel[Inbound] = Channel.new(MAIL)
  try Cluster.register(node, MAILBOX, mail.address, ->(delivery: Cluster.Delivery) { Inbound.Mail(delivery) })
  watching = Cluster.watch(node, mail.address, ->(event: Cluster.Event) { Inbound.Event(event) })
  if not watching.ok?
    _ = Cluster.unregister(node, MAILBOX)
  end

  watch_id = try watching
  counts: ATS[String, Int] = ATS.new()
  live: ATS[String, Int] = ATS.new()
  ops: Channel[Keeper.Op] = Channel.new(Keeper.WAITING)
  ready: Channel[Bool] = Channel.new(1)
  keeper = Task.spawn(
    &Keeper.run,
    Keeper.Keeper(
      node: node,
      mailbox: MAILBOX,
      capacity: capacity,
      idle_ms: idle_ms,
      ops: ops,
      live: live,
      taken: ATS.new(),
      counts: counts,
      peers: peers.uniq.select(->(peer: String) { peer != node.name }),
      ready: ready,
    ),
  )

  pump = Task.spawn(&run_pump, Pump(mail: mail, linked: ATS.new(), counts: counts, name: node.name))
  # A task that ends on its own is told to the other one, which logs it; the notice is never dropped for want of room.
  Task.monitor(keeper, mail) do |_down| Inbound.Down("keeper") end
  Task.monitor(pump, ops) do |_down| Keeper.Op.Down("pump") end
  net = Net(
    node: node,
    max_bytes: node.max_frame_bytes - Cluster.frame_overhead(MAILBOX),
    mail: mail,
    pump: pump,
    ops: ops,
    keeper: keeper,
    watch_id: watch_id,
    live: live,
    counts: counts,
    owners: ATS.new(),
  )

  if not ready.recv(OPEN_MS).ok?
    stop(net)
    return error("raft: the transport did not start", kind: Types.BUSY)
  end

  ok(net)
end

## The transport of the member of `group` on this node: `me` is the name of the node, and a message of the group goes to
## the member that listens for it. A node has one member of a group. Each transport made here is its own owner, so the
## `close` of the transport of a member that is gone never removes the member that took its place.
def transport(net: Net, group: String) -> Ports.Transport
  owner = net.owners.add("owner", 1)
  Ports.Transport(
    me: net.node.name,
    max_bytes: net.max_bytes,
    send: ->(to: String, bytes: Bytes) { push(net, to, bytes) },
    listen: ->(deliver: Fn[Bytes, Result[Void]]) { claim(net, group, Inbox(owner: owner, deliver: deliver)) },
    watch: ->(up: Fn[String, Void]) { watch(net, group, Watcher(owner: owner, up: up, heard: ATS.new())) },
    close: -> { release(net, group, owner) },
  )
end

## Gives the bytes of a delivery to the member of its group, among `groups`. An error says why they went no further:
## they do not decode (`raft.corrupt`), they name another sender than the node that sent them (`raft.argument`), no
## member of the group listens here (`raft.closed`), or the member took none (its error).
def route(groups: Map[String, Inbox], delivery: Cluster.Delivery) -> Result[Void]
  envelope = try Rpc.decode(delivery.body)
  if envelope.from != delivery.from
    return error("raft: #{delivery.from} sent a message from #{envelope.from}", kind: Types.ARGUMENT)
  end

  case groups.get(envelope.group)
    some(inbox) -> inbox.deliver.call(delivery.body)
    none -> error("raft: no member of the group #{envelope.group} listens here", kind: Types.CLOSED)
  end
end

## Whether the pump and the keeper run: false once the transport is stopped, or when one of them ended on its own
## (which is logged). A writer that ends on its own is logged too, and its name gets another with its next message.
def alive?(net: Net) -> Bool = net.pump.alive? and net.keeper.alive?

## The names of the peers that have a writer now, one that is ending included. None once the keeper has ended, as its
## writers end with it.
def writers(net: Net) -> List[String]
  return [] if not net.keeper.alive?

  net.live.keys.sort
end

## What the transport lost so far.
def stats(net: Net) -> Stats
  Stats(
    dropped: net.counts.get(Keeper.DROPPED).unwrap_or(0),
    failed: net.counts.get(Keeper.FAILED).unwrap_or(0),
    lost: net.counts.get(LOST).unwrap_or(0),
  )
end

## Stops the tasks of the transport and refuses what the members send after it: when it returns the pump, the keeper
## and every writer have ended, none starts again, `writers` is empty, and every message that a send took is written,
## refused by `cluster`, or counted as dropped, but for the one that each writer held when it was cancelled: it is
## counted when the writer was writing it, written or not, and not when the writer had just taken it. What a keeper that
## died by itself held in its queues is not counted: it is logged.
## The node is not stopped: its mailbox and its watch are gone, so what comes to the mailbox is dropped and counted
## by `Cluster.dropped`, and a `Net` that starts again on the node hears each event once. Stopping twice does nothing.
def stop(net: Net) -> Void
  if net.counts.add(Keeper.STOPPING, 1) == 1
    _ = Cluster.unwatch(net.node, net.watch_id)
    _ = Cluster.unregister(net.node, MAILBOX)
  end

  net.mail.close
  Task.cancel(net.pump)
  _ = Task.await(net.pump)
  # The flag ends the keeper: a keeper that waits in `recv` on an empty channel is woken by this message, and one with
  # a full channel is not waiting, so it looks at the flag after the message that it takes. No wait for room is needed.
  _ = net.ops.send(Keeper.Op.Stop, 0)
  case Task.await(net.keeper, STOP_MS)
    Await.Done(_) -> nil
    Await.TimedOut ->
      Logger.err("raft: the keeper of the transport did not stop", {"node": net.node.name})
      Task.cancel(net.keeper)
      _ = Task.await(net.keeper)
  end

  # What a send put in after the keeper looked for the last time is counted, and a send after this is refused.
  net.ops.close
  while true
    case net.ops.recv(0)
      ok(Keeper.Op.Send(_, _)) -> _ = net.counts.add(Keeper.DROPPED, 1)
      ok(_) -> nil
      error(_) -> break
    end
  end

  net.live.clear
end

private

MAIL = 1_024
LOST = "lost"
POLL_MS = 1_000
# The wait of a member for the pump to take a call or answer it, and of `start` for the keeper to make its first
# writers: a few steps of a task that never waits for anything else.
OPEN_MS = 5_000
CALL_MS = 5_000
# What `stop` gives the keeper to end its writers, which a cancel does at once.
STOP_MS = 10_000
# How many times a member asks the pump for a `watch` or a `close` that it did not take.
TRIES = 3

# What the pump is told: the deliveries and the events of the node, the calls of the members, and the end of
# the keeper.
enum Inbound
  Mail(Cluster.Delivery)
  Event(Cluster.Event)
  Claim(String, Inbox, Channel[Result[Void]])
  Release(String, Int)
  Watch(String, Watcher)
  Down(String)
end

struct Watcher
  owner: Int
  up: Fn[String, Void]
  heard: ATS[String, Int]
end

struct Pump
  mail: Channel[Inbound]
  linked: ATS[String, Int]
  counts: ATS[String, Int]
  name: String
end

# What the pump holds: only it reads and writes these, so they are no table that tasks share.
struct Table
  groups: Map[String, Inbox]
  watchers: Map[String, Watcher]
end

# One message to the keeper, which never makes the sender wait: a member that is cancelled in the middle of it leaves
# no lock taken. When the keeper has 1024 messages to look at, this one is dropped and counted, as a full queue of a
# peer drops one; Raft sends it again.
def push(net: Net, to: String, bytes: Bytes) -> Result[Void]
  if bytes.size > net.max_bytes
    return error("raft: #{bytes.size} bytes are over the limit of #{net.max_bytes}", kind: Types.TOO_LARGE)
  end

  return error("raft: #{to} is this node", kind: Types.CLOSED) if to == net.node.name

  return closed() if stopped?(net)

  if net.ops.send(Keeper.Op.Send(to, bytes), 0).ok?
    ok()
  elsif net.ops.closed?
    closed()
  else
    _ = net.counts.add(Keeper.DROPPED, 1)
    ok()
  end
end

# A member does not start on a transport that cannot send. A claim that the pump did not answer in time may be taken
# later, with no member to close it: the release that follows it in the mail of the pump frees the group.
def claim(net: Net, group: String, inbox: Inbox) -> Result[Void]
  return closed() if stopped?(net)

  reply: Channel[Result[Void]] = Channel.new(1)
  try call(net, Inbound.Claim(group, inbox, reply))
  case reply.recv(CALL_MS)
    ok(answer) -> answer
    error(_) ->
      release(net, group, inbox.owner)
      error("raft: the transport is busy", kind: Types.BUSY)
  end
end

def stopped?(net: Net) -> Bool = net.counts.has_key?(Keeper.STOPPING) or not net.keeper.alive? or not net.pump.alive?

def closed() -> Result[Void] = error("raft: the transport is stopped", kind: Types.CLOSED)

def call(net: Net, message: Inbound) -> Result[Void]
  if net.mail.closed? or not net.pump.alive?
    closed()
  elsif net.mail.send(message, CALL_MS).ok?
    ok()
  elsif net.mail.closed?
    closed()
  else
    error("raft: the transport is busy", kind: Types.BUSY)
  end
end

# A call that nobody can answer for (it has no result) is asked again, and logged when the pump never took it: a
# `close` that is lost leaves the group claimed.
def tell(net: Net, message: Inbound, what: String, group: String) -> Void
  tries = 0
  while tries < TRIES
    tries = tries + attempt(net, message)
  end

  if tries == TRIES
    Logger.err("raft: the transport lost a call", {"node": net.node.name, "call": what, "group": group})
  end
end

# How much of the tries a call took: one if the pump did not, and all of them when it did or the transport is stopped.
def attempt(net: Net, message: Inbound) -> Int
  if call(net, message).ok? or net.mail.closed? or not net.pump.alive?
    TRIES + 1
  else
    1
  end
end

def watch(net: Net, group: String, watcher: Watcher) -> Void
  tell(net, Inbound.Watch(group, watcher), "watch", group)
end

def release(net: Net, group: String, owner: Int) -> Void
  tell(net, Inbound.Release(group, owner), "close", group)
end

# The deliveries, the events and the calls of the members, one at a time and in order.
def run_pump(pump: Pump) -> Result[Void]
  table = Table(groups: {}, watchers: {})
  while true
    case pump.mail.recv(POLL_MS)
      ok(Inbound.Mail(delivery)) ->
        if not route(table.groups, delivery).ok?
          _ = pump.counts.add(LOST, 1)
        end

      ok(Inbound.Event(Cluster.Event.NodeUp(name))) ->
        pump.linked.put(name, 1)
        announce(table.watchers, name)

      ok(Inbound.Event(Cluster.Event.NodeDown(name))) -> forget(pump.linked, table.watchers, name)
      ok(Inbound.Event(Cluster.Event.NodeLeft(name))) -> forget(pump.linked, table.watchers, name)
      ok(Inbound.Claim(group, inbox, reply)) ->
        if table.groups.has_key?(group)
          _ = reply.send(error("raft: the group #{group} has a member here already", kind: Types.ARGUMENT), 0)
        else
          table = table.with(groups: table.groups.put(group, inbox))
          _ = reply.send(ok(), 0)
        end

      ok(Inbound.Release(group, owner)) ->
        table = Table(
          groups: without(table.groups, group, ->(held: Inbox) { held.owner == owner }),
          watchers: without(table.watchers, group, ->(held: Watcher) { held.owner == owner }),
        )

      ok(Inbound.Watch(group, watcher)) ->
        if not table.watchers.has_key?(group)
          table = table.with(watchers: table.watchers.put(group, watcher))

          # A watcher that comes after a `NodeUp` is told the peers that are linked.
          for peer in pump.linked.keys
            hear(watcher, peer)
          end
        end

      ok(Inbound.Down(name)) -> Keeper.ended(pump.counts, pump.name, name, "")
      error(_) -> break if pump.mail.closed? and pump.mail.empty?
    end
  end

  ok()
end

def without[V](table: Map[String, V], name: String, same: Fn[V, Bool]) -> Map[String, V]
  case table.get(name)
    some(held) if same.call(held) -> table.delete(name)
    _ -> table
  end
end

# The `heard` table of a watcher keeps a peer from being told twice.
def hear(watcher: Watcher, peer: String) -> Void
  if watcher.heard.put_new(peer, 1)
    watcher.up.call(peer)
  end
end

def forget(linked: ATS[String, Int], watchers: Map[String, Watcher], name: String) -> Void
  linked.delete(name)
  for group in watchers.keys
    watchers[group].heard.delete(name)
  end
end

def announce(watchers: Map[String, Watcher], name: String) -> Void
  for group in watchers.keys
    hear(watchers[group], name)
  end
end
