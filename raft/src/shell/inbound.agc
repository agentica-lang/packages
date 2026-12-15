## What comes to a member: a message from the network is decoded and taken as an input of the core, or as a call that
## another member forwarded, and a call of a caller of its own is given to `Calls`.

import Logger from "std/logger"
import Calls from "../core/calls"
import Core from "../core/core"
import Rpc from "../core/rpc"
import Effects from "effects"
import {Held} from "held"

def receive[S](held: Held[S], bytes: Bytes) -> Result[Held[S]]
  case Rpc.decode(bytes)
    ok(envelope) ->
      if envelope.group == held.group
        relay(held, envelope.from, envelope.message)
      else
        ok(held)
      end

    error(_) ->
      Logger.warning("raft: dropped a message that does not decode", {"member": Core.me(held.node)})
      ok(held)
  end
end

## A call comes to this member: of a caller of its own (by its token) or forwarded by another member.
def call[S](held: Held[S], who: Calls.Who, ask: Rpc.Ask) -> Result[Held[S]]
  case Calls.arrive(held.calls, Calls.view(held.node, held.applied), who, ask)
    Calls.Arrival.Settled(step) -> Effects.enact(held, step)
    Calls.Arrival.Propose(bytes, caller) -> Effects.run(held, Core.Input.Propose(bytes), some(caller))
    Calls.Arrival.Edit(edit, caller) -> Effects.run(held, Core.Input.Edit(edit), some(caller))
    Calls.Arrival.Ask(calls, id) -> Effects.run(held.with(calls: calls), Core.Input.Read(id), none)
  end
end

private

def relay[S](held: Held[S], from: String, message: Rpc.Message) -> Result[Held[S]]
  case message
    Rpc.Message.Forward(forward) -> forwarded(held, from, forward)
    Rpc.Message.Forwarded(reply) ->
      Effects.enact(held, Calls.answered(held.calls, Calls.view(held.node, held.applied), from, reply))

    Rpc.Message.Request(_) -> Effects.run(held, Core.Input.Received(from, message), none)
    Rpc.Message.Voted(_) -> Effects.run(held, Core.Input.Received(from, message), none)
    Rpc.Message.Append(_) -> Effects.run(held, Core.Input.Received(from, message), none)
    Rpc.Message.Appended(_) -> Effects.run(held, Core.Input.Received(from, message), none)
    Rpc.Message.Install(_) -> Effects.run(held, Core.Input.Received(from, message), none)
    Rpc.Message.Installed(_) -> Effects.run(held, Core.Input.Received(from, message), none)
  end
end

# A call that a member handed to this one: it is taken as a call of its own, so a node that does not lead refuses it
# with `NotLeader`, and the call never goes further.
def forwarded[S](held: Held[S], from: String, forward: Rpc.Forward) -> Result[Held[S]]
  if Core.knows?(held.node, from)
    call(held, Calls.Who.Remote(from, forward.id), forward.ask)
  else
    ok(held)
  end
end
