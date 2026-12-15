## The ways in and out of the inbox of a member: its messages, the address that the transport and the clock cast to,
## and the task that frees the address when the member is gone.

import Actor from "std/actor"
import Ports from "../ports"
import Types from "../types"
import {Held} from "held"

GONE = ["channel.gone", "channel.closed"]

# What the watcher of a member needs to free its address, its ticks and its storage.
struct Watch
  down: Channel[TaskDown]
  transport: Ports.Transport
  storage: Ports.Storage
  clock: Ports.Clock
end

# Where to send a message to the member of this name, and what a manual source counts about it.
struct Mailbox[S]
  address: Address[Msg[S]]
  clock: Ports.Clock
  name: String
end

# `Rpc` is a message of the network, `Persisted` a report of the storage (with the index and term of the last entry
# written) and `Tick` one tick of the group; the others come from the callers of the member or say that a way came up.
enum Msg[S]
  Rpc(Bytes)
  Persisted(Int, Int)
  Tick
  Command(Bytes, Actor.Reply[Result[Bytes]])
  Edit(Types.Edit, Actor.Reply[Result[Bytes]])
  State(Actor.Reply[S])
  Query(Actor.Reply[Result[S]])
  Leader(Actor.Reply[Optional[String]])
  Status(Actor.Reply[Types.Status])
  Reached(String)
end

# A message that a manual clock counts, from the cast until the member has handled it. Every variant is named, so a
# new message must say whether it counts: one that counts and is not handled would leave a test waiting.
def counted?[S](message: Msg[S]) -> Bool
  case message
    Msg.Rpc(_) -> true
    Msg.Persisted(_, _) -> true
    Msg.Tick -> true
    Msg.Command(_, _) -> false
    Msg.Edit(_, _) -> false
    Msg.State(_) -> false
    Msg.Query(_) -> false
    Msg.Leader(_) -> false
    Msg.Status(_) -> false
    Msg.Reached(_) -> false
  end
end

def join[S](actor: Actor.Ref[Held[S], Msg[S]], transport: Ports.Transport, clock: Ports.Clock) -> Result[Void]
  box = Mailbox(address: actor.address, clock: clock, name: transport.me)
  try transport.listen.call(->(bytes: Bytes) { tell(box, Msg.Rpc(bytes), 0) })
  transport.watch.call(->(peer: String) { _ = tell(box, Msg.Reached(peer), 0) })
  clock.join.call(transport.me, -> { tell(box, Msg.Tick, TICK_MS) })
  ok()
end

# The member is gone, however it ended: its address, its ticks and its storage are free, and what was on its way to it
# is not.
def watch(job: Watch) -> Void
  waiting = true
  while waiting
    waiting = not job.down.recv(WATCH_MS).ok?
  end

  job.transport.close.call()
  job.clock.leave.call(job.transport.me)
  job.storage.close.call()
end

# Sends a message, which a manual clock counts when `counted?` until the member has handled it.
def tell[S](box: Mailbox[S], message: Msg[S], wait_ms: Int) -> Result[Void]
  counted = counted?(message)
  if counted
    box.clock.began.call(box.name)
  end

  sent = Actor.cast(box.address, message, wait_ms)
  if counted and not sent.ok?
    box.clock.ended.call(box.name)
  end

  sent
end

private

TICK_MS = 5_000
WATCH_MS = 60_000
