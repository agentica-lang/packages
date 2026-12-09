## The transport of the members of one node over `cluster`: the members of the nodes of a cluster are the names of the
## nodes. A node registers one mailbox, `raft`, for all the groups it holds, and a task gives each delivery to the member
## of its group. Each peer has an outbox and a task that writes it: a member only puts its message in the outbox and goes
## on, so a peer that is slow or gone never holds the actor of a member, and a full outbox drops its oldest message,
## which Raft sends again. Delivery is at most once, as in `cluster`.
##
## Make a `Net` from the task that stops it, as its tasks end with the task that started them. A `Net` may start on a
## node whose peers are linked already: the watch of `cluster` tells a `NodeUp` for each of them. A node has one live `Net`, since
## `stop` unregisters the mailbox by its name.
##
## The memory that the transport holds is bounded by a count of messages, not by bytes: 1024 deliveries wait for the
## pump and `capacity` messages for each peer, and each can be as large as `max_bytes`.

import Cluster from "pkg/cluster/cluster"
import Logger from "std/logger"
import Rpc from "../core/rpc"
import Ports from "../ports"
import Types from "../types"
import Outbox from "outbox"
import Registry from "registry"

## The mailbox that a node registers in `cluster`.
MAILBOX = "raft"
## The messages that wait for one peer before the oldest is dropped.
QUEUE = 32

## What the transport lost: messages dropped from a full outbox, messages that `cluster` refused (the peer is not
## connected, the link broke), and deliveries that went to no member (an unknown group, a message that does not decode
## or that names another sender, a member whose inbox is full).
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
  groups: Registry.Registry[Inbox]
  watchers: Registry.Registry[Watcher]
  peers: Map[String, Peer]
  mail: Channel[Inbound]
  pump: Task[Result[Void]]
  watch_id: Int
  linked: ATS[String, Int]
  counts: ATS[String, Int]
  owners: ATS[String, Int]
end

## Starts the transport on `node` for the members `peers`, the names of the other nodes of the groups. An error when
## `capacity` is under 1 or the node is stopped.
def start(node: Cluster.Node, peers: List[String], capacity: Int = QUEUE) -> Result[Net]
  if capacity < 1
    return error("raft: the outbox of a peer holds at least 1 message, not #{capacity}", kind: Types.ARGUMENT)
  end

  mail: Channel[Inbound] = Channel.new(MAIL)
  try Cluster.register(node, MAILBOX, mail.address, ->(delivery: Cluster.Delivery) { Inbound.Mail(delivery) })
  watching = Cluster.watch(node, mail.address, ->(event: Cluster.Event) { Inbound.Event(event) })
  if not watching.ok?
    _ = Cluster.unregister(node, MAILBOX)
  end

  watch_id = try watching
  counts: ATS[String, Int] = ATS.new()
  linked: ATS[String, Int] = ATS.new()
  groups: Registry.Registry[Inbox] = Registry.new()
  watchers: Registry.Registry[Watcher] = Registry.new()
  pump = Task.spawn(
    &run_pump,
    Pump(mail: mail, groups: groups, watchers: watchers, linked: linked, counts: counts, name: node.name),
  )

  writers: Map[String, Peer] = {}
  for peer in peers.uniq
    next if peer == node.name

    outbox = Outbox.new(capacity)
    task = Task.spawn(&run_writer, Writer(node: node, peer: peer, outbox: outbox, counts: counts))
    Task.monitor(task, mail) do |_down| Inbound.Ended(peer) end
    writers = writers.put(peer, Peer(outbox: outbox, task: task))
  end

  ok(
    Net(
      node: node,
      max_bytes: node.max_frame_bytes - Cluster.frame_overhead(MAILBOX),
      groups: groups,
      watchers: watchers,
      peers: writers,
      mail: mail,
      pump: pump,
      linked: linked,
      watch_id: watch_id,
      counts: counts,
      owners: ATS.new(),
    ),
  )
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

## Gives the bytes of a delivery to the member of its group. An error says why they went no further: they do not decode
## (`raft.corrupt`), they name another sender than the node that sent them (`raft.argument`), no member of the group
## listens here (`raft.closed`), or the member took none (its error).
def route(groups: Registry.Registry[Inbox], delivery: Cluster.Delivery) -> Result[Void]
  envelope = try Rpc.decode(delivery.body)
  if envelope.from != delivery.from
    return error("raft: #{delivery.from} sent a message from #{envelope.from}", kind: Types.ARGUMENT)
  end

  case Registry.get(groups, envelope.group)
    some(inbox) -> inbox.deliver.call(delivery.body)
    none -> error("raft: no member of the group #{envelope.group} listens here", kind: Types.CLOSED)
  end
end

## Whether the pump and every writer run: false once the transport is stopped, or when one of them ended on its own
## (which is logged).
def alive?(net: Net) -> Bool = net.pump.alive? and net.peers.values.all?(->(peer: Peer) { peer.task.alive? })

## What the transport lost so far.
def stats(net: Net) -> Stats
  dropped = net.peers.values.map(->(peer: Peer) { Outbox.dropped(peer.outbox) }).sum
  Stats(dropped: dropped, failed: net.counts.get(FAILED).unwrap_or(0), lost: net.counts.get(LOST).unwrap_or(0))
end

## Stops the tasks of the transport and refuses what the members send after it. The node is not stopped: its mailbox
## and its watch are gone, so what comes to the mailbox is dropped and counted by `Cluster.dropped`, and a `Net` that
## starts again on the node hears each event once. Stopping twice does nothing.
def stop(net: Net) -> Void
  if net.counts.add(STOPPING, 1) == 1
    _ = Cluster.unwatch(net.node, net.watch_id)
    _ = Cluster.unregister(net.node, MAILBOX)
  end

  net.mail.close
  Task.cancel(net.pump)
  _ = Task.await(net.pump)
  for name in net.peers.keys
    peer = net.peers[name]
    Outbox.close(peer.outbox)
    Task.cancel(peer.task)
    _ = Task.await(peer.task)
  end
end

private

MAIL = 1_024
FAILED = "failed"
LOST = "lost"
STOPPING = "stopping"
POLL_MS = 1_000
# A write that takes longer than this closes the link in `cluster`: the peer is down.
SEND_MS = 2_000

# `Ended` is the end of the writer for a peer, which the monitor of its task tells the pump.
enum Inbound
  Mail(Cluster.Delivery)
  Event(Cluster.Event)
  Ended(String)
end

struct Watcher
  owner: Int
  up: Fn[String, Void]
  heard: ATS[String, Int]
end

struct Peer
  outbox: Outbox.Outbox
  task: Task[Result[Void]]
end

struct Pump
  mail: Channel[Inbound]
  groups: Registry.Registry[Inbox]
  watchers: Registry.Registry[Watcher]
  linked: ATS[String, Int]
  counts: ATS[String, Int]
  name: String
end

struct Writer
  node: Cluster.Node
  peer: String
  outbox: Outbox.Outbox
  counts: ATS[String, Int]
end

def push(net: Net, to: String, bytes: Bytes) -> Result[Void]
  if bytes.size > net.max_bytes
    return error("raft: #{bytes.size} bytes are over the limit of #{net.max_bytes}", kind: Types.TOO_LARGE)
  end

  case net.peers.get(to)
    some(peer) -> Outbox.push(peer.outbox, bytes)
    none -> error("raft: #{to} is not a peer of #{net.node.name}", kind: Types.CLOSED)
  end
end

def claim(net: Net, group: String, inbox: Inbox) -> Result[Void]
  return error("raft: the transport is stopped", kind: Types.CLOSED) if net.mail.closed?

  if Registry.put_new(net.groups, group, inbox)
    ok()
  else
    error("raft: the group #{group} has a member here already", kind: Types.ARGUMENT)
  end
end

# A watcher that comes after a `NodeUp` is told the peers that are linked. Its `heard` table keeps the replay and the
# event from telling it the same peer twice.
def watch(net: Net, group: String, watcher: Watcher) -> Void
  if Registry.put_new(net.watchers, group, watcher)
    for peer in net.linked.keys
      hear(watcher, peer)

      # A `NodeDown` that came in between is not told again at its next `NodeUp`.
      if not net.linked.has_key?(peer)
        watcher.heard.delete(peer)
      end
    end
  end
end

def hear(watcher: Watcher, peer: String) -> Void
  if watcher.heard.put_new(peer, 1)
    watcher.up.call(peer)
  end
end

def release(net: Net, group: String, owner: Int) -> Void
  Registry.delete_when(net.groups, group, ->(held: Inbox) { held.owner == owner })
  Registry.delete_when(net.watchers, group, ->(held: Watcher) { held.owner == owner })
end

# The deliveries and the events of the node, one at a time and in order.
def run_pump(pump: Pump) -> Result[Void]
  while true
    case pump.mail.recv(POLL_MS)
      ok(Inbound.Mail(delivery)) ->
        if not route(pump.groups, delivery).ok?
          _ = pump.counts.add(LOST, 1)
        end

      ok(Inbound.Event(Cluster.Event.NodeUp(name))) ->
        pump.linked.put(name, 1)
        announce(pump.watchers, name)

      ok(Inbound.Event(Cluster.Event.NodeDown(name))) -> forget(pump, name)
      ok(Inbound.Event(Cluster.Event.NodeLeft(name))) -> forget(pump, name)
      ok(Inbound.Ended(peer)) -> ended(pump.counts, pump.name, "writer", peer)
      error(_) -> break if pump.mail.closed? and pump.mail.empty?
    end
  end

  ended(pump.counts, pump.name, "pump", "")
  ok()
end

def forget(pump: Pump, name: String) -> Void
  pump.linked.delete(name)
  for group in Registry.names(pump.watchers)
    case Registry.get(pump.watchers, group)
      some(watcher) -> watcher.heard.delete(name)
      none -> nil
    end
  end
end

# A task that ends while the transport is not being stopped is a fault that nobody else would see.
def ended(counts: ATS[String, Int], node: String, task: String, peer: String) -> Void
  if not counts.has_key?(STOPPING)
    Logger.err("raft: a task of the transport ended", {"node": node, "task": task, "peer": peer})
  end
end

def announce(watchers: Registry.Registry[Watcher], name: String) -> Void
  for group in Registry.names(watchers)
    case Registry.get(watchers, group)
      some(watcher) -> hear(watcher, name)
      none -> nil
    end
  end
end

# What a peer does not take, a message that was not written, is lost: Raft sends it again.
def run_writer(writer: Writer) -> Result[Void]
  while true
    case Outbox.take(writer.outbox, POLL_MS)
      ok(bytes) ->
        if not Cluster.send(writer.node, writer.peer, MAILBOX, bytes, SEND_MS).ok?
          _ = writer.counts.add(FAILED, 1)
        end

      error(_) -> break if Outbox.done?(writer.outbox)
    end
  end

  ok()
end
