## The transport of the members of one node over `cluster`: the members of the nodes of a cluster are the names of the
## nodes. A node registers one mailbox, `raft`, for all the groups it holds, and a task gives each delivery to the member
## of its group. Each peer has an outbox and a task that writes it: a member only puts its message in the outbox and goes
## on, so a peer that is slow or gone never holds the actor of a member, and a full outbox drops its oldest message,
## which Raft sends again. Delivery is at most once, as in `cluster`.
##
## Make a `Net` from the task that stops it, as its tasks end with the task that started them, after the node is made
## (`Cluster.start`, or `Cluster.new` and `listen` after this, so that no `NodeUp` is missed).

import Cluster from "pkg/cluster/cluster"
import Outbox from "outbox"
import Ports from "ports"
import Registry from "registry"
import Rpc from "rpc"
import Types from "types"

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

struct Net
  node: Cluster.Node
  max_bytes: Int
  groups: Registry.Registry[Fn[Bytes, Result[Void]]]
  watchers: Registry.Registry[Fn[String, Void]]
  peers: Map[String, Peer]
  mail: Channel[Inbound]
  pump: Task[Result[Void]]
  counts: ATS[String, Int]
end

## Starts the transport on `node` for the members `peers`, the names of the other nodes of the groups. An error when
## `capacity` is under 1 or the node is stopped.
def start(node: Cluster.Node, peers: List[String], capacity: Int = QUEUE) -> Result[Net]
  if capacity < 1
    return error("raft: the outbox of a peer holds at least 1 message, not #{capacity}", kind: Types.ARGUMENT)
  end

  mail: Channel[Inbound] = Channel.new(MAIL)
  try Cluster.register(node, MAILBOX, mail.address, ->(delivery: Cluster.Delivery) { Inbound.Mail(delivery) })
  try Cluster.watch(node, mail.address, ->(event: Cluster.Event) { Inbound.Event(event) })
  counts: ATS[String, Int] = ATS.new()
  groups: Registry.Registry[Fn[Bytes, Result[Void]]] = Registry.new()
  watchers: Registry.Registry[Fn[String, Void]] = Registry.new()
  pump = Task.spawn(&run_pump, Pump(mail: mail, groups: groups, watchers: watchers, counts: counts))
  writers: Map[String, Peer] = {}
  for peer in peers.uniq
    next if peer == node.name

    outbox = Outbox.new(capacity)
    task = Task.spawn(&run_writer, Writer(node: node, peer: peer, outbox: outbox, counts: counts))
    writers = writers.put(peer, Peer(outbox: outbox, task: task))
  end

  ok(
    Net(
      node: node,
      max_bytes: node.max_frame_bytes - FRAME_MARGIN,
      groups: groups,
      watchers: watchers,
      peers: writers,
      mail: mail,
      pump: pump,
      counts: counts,
    ),
  )
end

## The transport of the member of `group` on this node: `me` is the name of the node, and a message of the group goes to
## the member that listens for it. Two members of one group on a node would share a name, so a node has one.
def transport(net: Net, group: String) -> Ports.Transport
  Ports.Transport(
    me: net.node.name,
    max_bytes: net.max_bytes,
    send: ->(to: String, bytes: Bytes) { push(net, to, bytes) },
    listen: ->(inbox: Fn[Bytes, Result[Void]]) { claim(net, group, inbox) },
    watch: ->(up: Fn[String, Void]) { _ = Registry.put_new(net.watchers, group, up) },
    close: -> { release(net, group) },
  )
end

## Gives the bytes of a delivery to the member of its group. An error says why they went no further: they do not decode
## (`raft.corrupt`), they name another sender than the node that sent them (`raft.argument`), no member of the group
## listens here (`raft.closed`), or the member took none (its error).
def route(groups: Registry.Registry[Fn[Bytes, Result[Void]]], delivery: Cluster.Delivery) -> Result[Void]
  envelope = try Rpc.decode(delivery.body)
  if envelope.from != delivery.from
    return error("raft: #{delivery.from} sent a message from #{envelope.from}", kind: Types.ARGUMENT)
  end

  case Registry.get(groups, envelope.group)
    some(inbox) -> inbox.call(delivery.body)
    none -> error("raft: no member of the group #{envelope.group} listens here", kind: Types.CLOSED)
  end
end

## What the transport lost so far.
def stats(net: Net) -> Stats
  dropped = net.peers.values.map(->(peer: Peer) { Outbox.dropped(peer.outbox) }).sum
  Stats(dropped: dropped, failed: net.counts.get(FAILED).unwrap_or(0), lost: net.counts.get(LOST).unwrap_or(0))
end

## Stops the tasks of the transport and refuses what the members send after it. The node is not stopped, and its
## mailbox stays registered: what comes to it is dropped, and counted by `Cluster.dropped`. Stopping twice does nothing.
def stop(net: Net) -> Void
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
POLL_MS = 1_000
# A write that takes longer than this closes the link in `cluster`: the peer is down.
SEND_MS = 2_000
# What `cluster` adds to the bytes of a message in its frame (the kind, the name of the mailbox, the lengths),
# with room.
FRAME_MARGIN = 64

enum Inbound
  Mail(Cluster.Delivery)
  Event(Cluster.Event)
end

struct Peer
  outbox: Outbox.Outbox
  task: Task[Result[Void]]
end

struct Pump
  mail: Channel[Inbound]
  groups: Registry.Registry[Fn[Bytes, Result[Void]]]
  watchers: Registry.Registry[Fn[String, Void]]
  counts: ATS[String, Int]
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

def claim(net: Net, group: String, inbox: Fn[Bytes, Result[Void]]) -> Result[Void]
  return error("raft: the transport is stopped", kind: Types.CLOSED) if net.mail.closed?

  if Registry.put_new(net.groups, group, inbox)
    ok()
  else
    error("raft: the group #{group} has a member here already", kind: Types.ARGUMENT)
  end
end

def release(net: Net, group: String) -> Void
  Registry.delete(net.groups, group)
  Registry.delete(net.watchers, group)
end

# The deliveries and the events of the node, one at a time and in order.
def run_pump(pump: Pump) -> Result[Void]
  while true
    case pump.mail.recv(POLL_MS)
      ok(Inbound.Mail(delivery)) ->
        if not route(pump.groups, delivery).ok?
          _ = pump.counts.add(LOST, 1)
        end

      ok(Inbound.Event(Cluster.Event.NodeUp(name))) -> announce(pump.watchers, name)
      ok(Inbound.Event(Cluster.Event.NodeDown(_))) -> nil
      ok(Inbound.Event(Cluster.Event.NodeLeft(_))) -> nil
      error(_) -> break if pump.mail.closed? and pump.mail.empty?
    end
  end

  ok()
end

def announce(watchers: Registry.Registry[Fn[String, Void]], name: String) -> Void
  for group in Registry.names(watchers)
    case Registry.get(watchers, group)
      some(up) -> up.call(name)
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
