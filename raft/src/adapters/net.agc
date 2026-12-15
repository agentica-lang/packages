## The transport of the members of one node over `cluster`: the members of the nodes of a cluster are the names of the
## nodes. A node registers one mailbox, `raft`, for all the groups it holds. Two tasks that the transport owns do all
## its work, so no member ever holds a lock of it: the pump (it gives each delivery to the member of its group, and
## keeps the members, the watchers and the links that are up) and the keeper (it makes and ends the writers and keeps
## their queues). A member only tells one of them and goes on: a `send` is one message to the keeper, which never
## waits, and a `listen`, `watch` or `close` is one to the pump. A member that is cancelled in the middle of any of
## them leaves nothing taken, and the others go on.
##
## Each peer has a queue and a writer task, a child of the keeper: a peer that is slow or gone never holds the actor of
## a member, and a full queue drops its oldest message, which Raft sends again. Delivery is at most once, as in
## `cluster`. The first message that goes to a name makes its writer (a member must answer a name that its own
## configuration does not list yet: a joiner answers its leader, and a member that lags answers a candidate that a later
## entry added), and the message waits in its queue. A writer ends once the peer has had nothing for `idle_ms`, after it
## sent what was queued, so what was queued for a member that left (its farewell) goes out first, a name that no group
## sends to any more leaves no task, and a name that comes back gets a new one. A message for a name whose writer is
## ending waits for it and goes to the next one, so the order of the messages of a name holds across writers. Several
## groups on a node share the writer of a name: it stays while any of them sends to it, and a name that is sent to
## while it is down keeps its writer. The names of `start` are only made at once.
##
## Make a `Net` from the task that stops it, as the pump and the keeper end with the task that started them (the
## writers end with the keeper, and a member's task that sent the first message has nothing to do with it). A `Net` may
## start on a node whose peers are linked already: the watch of `cluster` tells a `NodeUp` for each of them. A node has
## one live `Net`, since `stop` unregisters the mailbox by its name.
##
## The memory that the transport holds is bounded by a count of messages, not by bytes: 1024 deliveries wait for the
## pump, `capacity` messages for each name wait in its queue (and as many while its writer ends), and each can be as
## large as `max_bytes`; the messages that wait for the keeper to look at them are its own work and take no time.

import Cluster from "pkg/cluster/cluster"
import Logger from "std/logger"
import Rpc from "../core/rpc"
import Ports from "../ports"
import Types from "../types"
import Outbox from "outbox"

## The mailbox that a node registers in `cluster`.
MAILBOX = "raft"
## The messages that wait for one peer before the oldest is dropped.
QUEUE = 32
## How long a peer has nothing to send before its task ends.
IDLE_MS = 30_000

## What the transport lost: messages dropped from a full queue or that the transport could not hold (it was being
## stopped), messages that `cluster` refused (the peer is not connected, the link broke), and deliveries that went to
## no member (an unknown group, a message that does not decode or that names another sender, a member whose inbox is
## full).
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
  ops: Channel[Op]
  keeper: Task[Result[Void]]
  watch_id: Int
  linked: ATS[String, Int]
  live: ATS[String, Int]
  counts: ATS[String, Int]
  owners: ATS[String, Int]
end

## Starts the transport on `node`, with a writer at once for each of the names `peers`. An error when `capacity` or
## `idle_ms` is under 1 or the node is stopped.
def start(node: Cluster.Node, peers: List[String], capacity: Int = QUEUE, idle_ms: Int = IDLE_MS) -> Result[Net]
  if capacity < 1 or idle_ms < 1
    return error(
      "raft: an outbox holds at least 1 message and a task waits at least 1 ms, not #{capacity} and #{idle_ms}",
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
  linked: ATS[String, Int] = ATS.new()
  live: ATS[String, Int] = ATS.new()
  ops: Channel[Op] = Channel.new()
  ready: Channel[Bool] = Channel.new(1)
  keeper = Task.spawn(
    &run_keeper,
    Keeper(
      node: node,
      capacity: capacity,
      idle_ms: idle_ms,
      ops: ops,
      live: live,
      counts: counts,
      peers: peers.uniq.select(->(peer: String) { peer != node.name }),
      ready: ready,
    ),
  )

  pump = Task.spawn(&run_pump, Pump(mail: mail, linked: linked, counts: counts, name: node.name))
  net = Net(
    node: node,
    max_bytes: node.max_frame_bytes - Cluster.frame_overhead(MAILBOX),
    mail: mail,
    pump: pump,
    ops: ops,
    keeper: keeper,
    watch_id: watch_id,
    linked: linked,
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

## The names of the peers that have a writer now, one that is ending included.
def writers(net: Net) -> List[String] = net.live.keys.sort

## What the transport lost so far.
def stats(net: Net) -> Stats
  Stats(
    dropped: net.counts.get(DROPPED).unwrap_or(0),
    failed: net.counts.get(FAILED).unwrap_or(0),
    lost: net.counts.get(LOST).unwrap_or(0),
  )
end

## Stops the tasks of the transport and refuses what the members send after it: when it returns the pump, the keeper
## and every writer have ended, none starts again, and `writers` is empty. What was queued and not written is dropped
## and counted. The node is not stopped: its mailbox and its watch are gone, so what comes to the mailbox is dropped and
## counted by `Cluster.dropped`, and a `Net` that starts again on the node hears each event once. Stopping twice does
## nothing.
def stop(net: Net) -> Void
  if net.counts.add(STOPPING, 1) == 1
    _ = Cluster.unwatch(net.node, net.watch_id)
    _ = Cluster.unregister(net.node, MAILBOX)
  end

  net.mail.close
  Task.cancel(net.pump)
  _ = Task.await(net.pump)
  _ = net.ops.send(Op.Stop, 0)
  case Task.await(net.keeper, STOP_MS)
    Await.Done(_) -> nil
    Await.TimedOut ->
      Task.cancel(net.keeper)
      _ = Task.await(net.keeper)
  end

  net.live.clear
end

private

MAIL = 1_024
FAILED = "failed"
LOST = "lost"
DROPPED = "dropped"
STOPPING = "stopping"
POLL_MS = 1_000
# The wait of a member for the pump to take a call, or to answer it, and of `start` for the keeper to make its first
# writers: a few steps of a task that never waits for anything else.
OPEN_MS = 5_000
CALL_MS = 5_000
# The time that the keeper has to end its writers when it stops, which a cancel does at once.
STOP_MS = 10_000
# A write that takes longer than this closes the link in `cluster`: the peer is down.
SEND_MS = 2_000

# What the pump is told: the deliveries and the events of the node, and the calls of the members.
enum Inbound
  Mail(Cluster.Delivery)
  Event(Cluster.Event)
  Claim(String, Inbox, Channel[Result[Void]])
  Release(String, Int)
  Watch(String, Watcher)
end

# What the keeper is told: a message to send, the end of the idle time of a writer, the end of a writer (the monitor of
# its task tells it) and the end of the transport.
enum Op
  Send(String, Bytes)
  Retire(String, Int)
  Ended(String, Int)
  Stop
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

struct Keeper
  node: Cluster.Node
  capacity: Int
  idle_ms: Int
  ops: Channel[Op]
  live: ATS[String, Int]
  counts: ATS[String, Int]
  peers: List[String]
  ready: Channel[Bool]
end

# A writer of the keeper. `retired` is a writer that was told to end: its queue is closed, and it sends what is in it.
struct Box
  id: Int
  outbox: Outbox.Outbox
  task: Task[Result[Void]]
  retired: Bool
end

# What the keeper holds: a box for each name, the messages that wait for the box of a name to end, and the next id.
struct Held
  boxes: Map[String, Box]
  parked: Map[String, List[Bytes]]
  next: Int
end

struct Writer
  node: Cluster.Node
  peer: String
  id: Int
  outbox: Outbox.Outbox
  ops: Channel[Op]
  counts: ATS[String, Int]
  idle_ms: Int
end

# One message to the keeper, which never makes the sender wait: a member that is cancelled in the middle of it
# leaves no
# lock taken, and a name that has no writer gets one from the keeper.
def push(net: Net, to: String, bytes: Bytes) -> Result[Void]
  if bytes.size > net.max_bytes
    return error("raft: #{bytes.size} bytes are over the limit of #{net.max_bytes}", kind: Types.TOO_LARGE)
  end

  return error("raft: #{to} is this node", kind: Types.CLOSED) if to == net.node.name

  if net.counts.has_key?(STOPPING) or not net.keeper.alive?
    return error("raft: the transport is stopped", kind: Types.CLOSED)
  end

  if net.ops.send(Op.Send(to, bytes), 0).ok?
    ok()
  else
    error("raft: the transport is stopped", kind: Types.CLOSED)
  end
end

def claim(net: Net, group: String, inbox: Inbox) -> Result[Void]
  reply: Channel[Result[Void]] = Channel.new(1)
  try call(net, Inbound.Claim(group, inbox, reply))
  case reply.recv(CALL_MS)
    ok(answer) -> answer
    error(_) -> error("raft: the transport is busy", kind: Types.BUSY)
  end
end

def call(net: Net, message: Inbound) -> Result[Void]
  if net.mail.send(message, CALL_MS).ok?
    ok()
  elsif net.mail.closed?
    error("raft: the transport is stopped", kind: Types.CLOSED)
  else
    error("raft: the transport is busy", kind: Types.BUSY)
  end
end

def watch(net: Net, group: String, watcher: Watcher) -> Void
  _ = call(net, Inbound.Watch(group, watcher))
end

def release(net: Net, group: String, owner: Int) -> Void
  _ = call(net, Inbound.Release(group, owner))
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

      error(_) -> break if pump.mail.closed? and pump.mail.empty?
    end
  end

  ended(pump.counts, pump.name, "pump", "")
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

# A task that ends while the transport is not being stopped is a fault that nobody else would see.
def ended(counts: ATS[String, Int], node: String, task: String, peer: String) -> Void
  if not counts.has_key?(STOPPING)
    Logger.err("raft: a task of the transport ended", {"node": node, "task": task, "peer": peer})
  end
end

# The one task that makes writers and that holds their queues, so that a name has one writer at a time and a writer
# that is cancelled or crashes is seen by the monitor. Its writers are its children: the task of a member that sent
# the first message is not.
def run_keeper(keeper: Keeper) -> Result[Void]
  held = Held(boxes: {}, parked: {}, next: 1)
  for peer in keeper.peers
    held = begin(keeper, held, peer, [])
  end

  _ = keeper.ready.send(true, 0)
  while true
    case keeper.ops.recv(POLL_MS)
      ok(Op.Send(to, bytes)) -> held = sent(keeper, held, to, bytes)
      ok(Op.Retire(to, id)) -> held = retired(held, to, id)
      ok(Op.Ended(to, id)) -> held = ended_writer(keeper, held, to, id)
      ok(Op.Stop) -> break
      error(_) -> nil
    end
  end

  for name in held.boxes.keys
    box = held.boxes[name]
    Task.cancel(box.task)
    _ = Task.await(box.task)
    leftover(box.outbox)
  end

  keeper.live.clear
  ok()
end

def sent(keeper: Keeper, held: Held, to: String, bytes: Bytes) -> Held
  case held.boxes.get(to)
    some(box) if not box.retired ->
      _ = Outbox.push(box.outbox, bytes)
      held

    some(_) ->
      waiting = held.parked.get(to, []).push(bytes)
      extra = [waiting.size - keeper.capacity, 0].max.unwrap!
      _ = keeper.counts.add(DROPPED, extra)
      held.with(parked: held.parked.put(to, waiting.drop(extra)))

    none -> begin(keeper, held, to, [bytes])
  end
end

def begin(keeper: Keeper, held: Held, to: String, first: List[Bytes]) -> Held
  id = held.next
  outbox = Outbox.new(keeper.capacity, keeper.counts)
  for bytes in first
    _ = Outbox.push(outbox, bytes)
  end

  task = Task.spawn(
    &run_writer,
    Writer(
      node: keeper.node,
      peer: to,
      id: id,
      outbox: outbox,
      ops: keeper.ops,
      counts: keeper.counts,
      idle_ms: keeper.idle_ms,
    ),
  )

  Task.monitor(task, keeper.ops) do |_down| Op.Ended(to, id) end
  keeper.live.put(to, id)
  held.with(boxes: held.boxes.put(to, Box(id: id, outbox: outbox, task: task, retired: false)), next: id + 1)
end

# The writer had nothing for `idle_ms`: its queue takes no more messages, and the ones that come wait for it to end.
def retired(held: Held, to: String, id: Int) -> Held
  case held.boxes.get(to)
    some(box) if box.id == id and not box.retired ->
      Outbox.close(box.outbox)
      held.with(boxes: held.boxes.put(to, box.with(retired: true)))

    _ -> held
  end
end

def ended_writer(keeper: Keeper, held: Held, to: String, id: Int) -> Held
  case held.boxes.get(to)
    some(box) if box.id == id ->
      leftover(box.outbox)
      if not box.retired
        ended(keeper.counts, keeper.node.name, "writer", to)
      end

      keeper.live.delete(to)
      waiting = held.parked.get(to, [])
      cleared = held.with(boxes: held.boxes.delete(to), parked: held.parked.delete(to))
      if waiting.empty?
        cleared
      else
        begin(keeper, cleared, to, waiting)
      end

    _ -> held
  end
end

# What a writer that ended did not write is lost.
def leftover(outbox: Outbox.Outbox) -> Void
  Outbox.close(outbox)
  while Outbox.take(outbox, 0).ok?
    _ = Outbox.count_dropped(outbox)
  end
end

# What a peer does not take, a message that was not written, is lost: Raft sends it again. A writer that has taken
# nothing for `idle_ms` asks the keeper to close its queue, and ends when it has sent what was in it.
def run_writer(writer: Writer) -> Result[Void]
  last = Time.monotonic_ms()
  asked = false
  while true
    case Outbox.take(writer.outbox, [POLL_MS, writer.idle_ms].min.unwrap!)
      ok(bytes) ->
        if not Cluster.send(writer.node, writer.peer, MAILBOX, bytes, SEND_MS).ok?
          _ = writer.counts.add(FAILED, 1)
        end

        last = Time.monotonic_ms()

      error(_) ->
        break if Outbox.done?(writer.outbox)

        if not asked and Time.monotonic_ms() - last >= writer.idle_ms
          _ = writer.ops.send(Op.Retire(writer.peer, writer.id), 0)
          asked = true
        end
    end
  end

  ok()
end
