## The ways in and out of the inbox of a member: its messages, the address that the transport and the ticks cast to,
## and the task that frees the address when the member is gone.

import Actor from "std/actor"
import Ticks from "../adapters/ticks"
import Ports from "../ports"
import Types from "../types"
import {Held} from "held"

GONE = ["channel.gone", "channel.closed"]

# What the watcher of a member needs to free its address and its ticks.
struct Watch
  down: Channel[TaskDown]
  transport: Ports.Transport
  ticks: Ticks.Ticks
end

# Where to send a message to the member of this name, and what a manual source counts about it.
struct Mailbox[S]
  address: Address[Msg[S]]
  ticks: Ticks.Ticks
  name: String
end

# `Rpc` is a message of the network, `Persisted` a report of the storage (with the index and term of the last entry
# written) and `Tick` one tick of the group: the three that a manual source counts, from the cast until the member
# has handled them. `Reached` is the way to a member that came up, which the source does not count.
enum Msg[S]
  Rpc(Bytes)
  Persisted(Int, Int)
  Tick
  Command(Bytes, Actor.Reply[Result[Bytes]])
  State(Actor.Reply[S])
  Query(Actor.Reply[Result[S]])
  Leader(Actor.Reply[Optional[String]])
  Status(Actor.Reply[Types.Status])
  Reached(String)
end

def join[S](actor: Actor.Ref[Held[S], Msg[S]], transport: Ports.Transport, ticks: Ticks.Ticks) -> Result[Void]
  box = Mailbox(address: actor.address, ticks: ticks, name: transport.me)
  try transport.listen.call(->(bytes: Bytes) { tell(box, Msg.Rpc(bytes), 0) })
  transport.watch.call(->(peer: String) { _ = Actor.cast(box.address, Msg.Reached(peer), 0) })
  Ticks.join(ticks, transport.me, -> { tell(box, Msg.Tick, TICK_MS) })
  ok()
end

# The member is gone, however it ended: its address and its ticks are free, and what was on its way to it is not.
def watch(job: Watch) -> Void
  waiting = true
  while waiting
    waiting = not job.down.recv(WATCH_MS).ok?
  end

  job.transport.close.call()
  Ticks.leave(job.ticks, job.transport.me)
  Ticks.forget(job.ticks, job.transport.me)
end

# Sends a message that a manual source counts until the member has handled it.
def tell[S](box: Mailbox[S], message: Msg[S], wait_ms: Int) -> Result[Void]
  Ticks.began(box.ticks, box.name)
  sent = Actor.cast(box.address, message, wait_ms)
  if not sent.ok?
    Ticks.ended(box.ticks, box.name)
  end

  sent
end

private

TICK_MS = 5_000
WATCH_MS = 60_000
