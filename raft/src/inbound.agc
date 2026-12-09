## What comes to a member from the network: a message is decoded and taken as an input of the core, or as a call that
## another member forwarded, and a read is asked of the core.

import Logger from "std/logger"
import Calls from "calls"
import Core from "core"
import Effects from "effects"
import Rpc from "rpc"
import Types from "types"
import Wire from "wire"
import {Asked, BUSY_TEXT, Caller, FORWARD_TICKS, Held} from "held"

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

# The core takes the read under a number of its own, which maps to who waits for it.
def read[S](held: Held[S], caller: Caller[S]) -> Result[Held[S]]
  if Calls.full?(held, held.reads.size)
    Calls.fail_read(held, caller, Types.BUSY, BUSY_TEXT)
    return ok(held)
  end

  id = held.next_id
  asked = Asked(caller: caller, until: Core.expiry(held.node, FORWARD_TICKS))
  Effects.run(held.with(next_id: id + 1, reads: held.reads.put(id, asked)), Core.Input.Read(id), none)
end

private

def relay[S](held: Held[S], from: String, message: Rpc.Message) -> Result[Held[S]]
  case message
    Rpc.Message.Forward(call) -> forwarded(held, from, call)
    Rpc.Message.Forwarded(reply) -> Calls.answered_call(held, from, reply)
    Rpc.Message.Request(_) -> Effects.run(held, Core.Input.Received(from, message), none)
    Rpc.Message.Voted(_) -> Effects.run(held, Core.Input.Received(from, message), none)
    Rpc.Message.Append(_) -> Effects.run(held, Core.Input.Received(from, message), none)
    Rpc.Message.Appended(_) -> Effects.run(held, Core.Input.Received(from, message), none)
  end
end

# A call that a member handed to this one: it is taken as a call of its own, so a node that does not lead refuses it
# with `NotLeader`, and the call never goes further.
def forwarded[S](held: Held[S], from: String, call: Rpc.Forward) -> Result[Held[S]]
  return ok(held) if not Core.knows?(held.node, from)

  case call.ask
    Rpc.Ask.Command(bytes) ->
      caller: Caller[Bytes] = Caller.Remote(from, call.id)
      if held.waiting.size >= held.max_pending
        Wire.reply_command(held, caller, error(BUSY_TEXT, kind: Types.BUSY))
        ok(held)
      else
        Effects.run(held, Core.Input.Propose(bytes), some(caller))
      end

    Rpc.Ask.Read ->
      caller: Caller[S] = Caller.Remote(from, call.id)
      read(held, caller)
  end
end
