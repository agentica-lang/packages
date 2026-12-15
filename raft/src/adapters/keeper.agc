## The keeper of a `Net`: the one task that makes the writers of its peers and holds their queues, so that a name has
## one writer at a time and a writer that is cancelled or crashes is seen by its monitor. The writers are its children,
## and a member's task that sent the first message of a name has nothing to do with them. A member tells it with one
## message on a channel of `WAITING` places, and never waits (see `Net.push`); the keeper itself never waits for
## anything, which is why a writer may wait for room in that channel to tell it that it is idle.

import Cluster from "pkg/cluster/cluster"
import Logger from "std/logger"
import Outbox from "outbox"

## The messages that wait for the keeper, from the members and the writers of the whole node. What a member sends over
## it when it is full is dropped and counted; the notice of the monitor of a writer goes in past it (the VM never
## drops one).
WAITING = 1_024
## The counters of a `Net`, in one table shared by all its tasks.
DROPPED = Outbox.DROPPED
FAILED = "failed"
STOPPING = "stopping"
## A write that takes longer than this closes the link in `cluster`: the peer is down.
SEND_MS = 2_000
## How long a writer waits to tell the keeper that it is idle: the keeper takes a message in a few steps.
TELL_MS = 5_000

enum Op
  Send(String, Bytes)
  Retire(String, Int)
  Ended(String, Int)
  Down(String)
  Stop
end

struct Keeper
  node: Cluster.Node
  mailbox: String
  capacity: Int
  idle_ms: Int
  ops: Channel[Op]
  live: ATS[String, Int]
  taken: ATS[String, Int]
  counts: ATS[String, Int]
  peers: List[String]
  ready: Channel[Bool]
end

# A writer of the keeper. `retired` is one that was told to end: its queue is closed, and it sends what is in it.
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
  mailbox: String
  peer: String
  id: Int
  outbox: Outbox.Outbox
  ops: Channel[Op]
  taken: ATS[String, Int]
  counts: ATS[String, Int]
  idle_ms: Int
end

def empty() -> Held = Held(boxes: {}, parked: {}, next: 1)

## A task that ends while the transport is not being stopped is a fault that nobody else would see.
def ended(counts: ATS[String, Int], node: String, task: String, peer: String) -> Void
  if not counts.has_key?(STOPPING)
    Logger.err("raft: a task of the transport ended", {"node": node, "task": task, "peer": peer})
  end
end

## The task of the keeper: its writers for the names of `peers` first, and then the messages, until `Stop` or until the
## transport is stopped.
def run(keeper: Keeper) -> Result[Void]
  held = empty()
  for peer in keeper.peers
    held = begin(keeper, held, peer, [])
  end

  _ = keeper.ready.send(true, 0)
  while not keeper.counts.has_key?(STOPPING)
    case keeper.ops.recv(POLL_MS)
      ok(Op.Send(to, bytes)) -> held = sent(keeper, held, to, bytes)
      ok(Op.Retire(to, id)) -> held = retired(held, to, id)
      ok(Op.Ended(to, id)) -> held = ended_writer(keeper, held, to, id)
      ok(Op.Down(name)) -> ended(keeper.counts, keeper.node.name, name, "")
      ok(Op.Stop) -> break
      error(_) -> nil
    end
  end

  finish(keeper, held)
  ok()
end

## A message for `to`: into the queue of its writer, which is made if there is none, or parked while the writer of the
## name ends (the next one starts when it has ended, so the order of a name holds and a name never has two).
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

## The writer had nothing for `idle_ms`: its queue takes no more messages, and the ones that come wait for it to end.
def retired(held: Held, to: String, id: Int) -> Held
  case held.boxes.get(to)
    some(box) if box.id == id and not box.retired ->
      Outbox.close(box.outbox)
      held.with(boxes: held.boxes.put(to, box.with(retired: true)))

    _ -> held
  end
end

## The writer of `to` ended, as the monitor of its task says: what it did not write is lost, and the messages that
## waited for it go to a new one. One that ended without being told to is logged, and its name gets another with the
## next message.
def ended_writer(keeper: Keeper, held: Held, to: String, id: Int) -> Held
  case held.boxes.get(to)
    some(box) if box.id == id ->
      leftover(keeper, box)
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

private

POLL_MS = 1_000

def begin(keeper: Keeper, held: Held, to: String, first: List[Bytes]) -> Held
  id = held.next
  outbox = Outbox.new(keeper.capacity, keeper.counts)
  for bytes in first
    _ = Outbox.push(outbox, bytes)
  end

  task = Task.spawn(
    &write,
    Writer(
      node: keeper.node,
      mailbox: keeper.mailbox,
      peer: to,
      id: id,
      outbox: outbox,
      ops: keeper.ops,
      taken: keeper.taken,
      counts: keeper.counts,
      idle_ms: keeper.idle_ms,
    ),
  )

  Task.monitor(task, keeper.ops) do |_down| Op.Ended(to, id) end
  keeper.live.put(to, id)
  held.with(boxes: held.boxes.put(to, Box(id: id, outbox: outbox, task: task, retired: false)), next: id + 1)
end

# What a writer that ended did not write is lost, and so is the message that it had taken when it ended.
def leftover(keeper: Keeper, box: Box) -> Void
  Outbox.close(box.outbox)
  while Outbox.take(box.outbox, 0).ok?
    _ = keeper.counts.add(DROPPED, 1)
  end

  key = "#{box.id}"
  if keeper.taken.has_key?(key)
    keeper.taken.delete(key)
    _ = keeper.counts.add(DROPPED, 1)
  end
end

# The end of the keeper: the writers are cancelled, and every message that it held is counted as dropped.
def finish(keeper: Keeper, held: Held) -> Void
  for name in held.boxes.keys
    box = held.boxes[name]
    Task.cancel(box.task)
    _ = Task.await(box.task)
    leftover(keeper, box)
  end

  for name in held.parked.keys
    _ = keeper.counts.add(DROPPED, held.parked[name].size)
  end

  keeper.live.clear
end

# What a peer does not take, a message that was not written, is lost: Raft sends it again. A writer that has taken
# nothing for `idle_ms` asks the keeper to close its queue, and ends when it has sent what was in it.
def write(writer: Writer) -> Result[Void]
  key = "#{writer.id}"
  last = Time.monotonic_ms()
  asked = false
  while true
    case Outbox.take(writer.outbox, [POLL_MS, writer.idle_ms].min.unwrap!)
      ok(bytes) ->
        writer.taken.put(key, 1)
        if not Cluster.send(writer.node, writer.peer, writer.mailbox, bytes, SEND_MS).ok?
          _ = writer.counts.add(FAILED, 1)
        end

        writer.taken.delete(key)
        last = Time.monotonic_ms()

      error(_) ->
        break if Outbox.done?(writer.outbox)

        if not asked and Time.monotonic_ms() - last >= writer.idle_ms
          asked = writer.ops.send(Op.Retire(writer.peer, writer.id), TELL_MS).ok?
        end
    end
  end

  ok()
end
