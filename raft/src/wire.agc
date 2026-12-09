## What a member says to others: a message to a peer, and the answer to the caller of a command.

import Actor from "std/actor"
import Logger from "std/logger"
import Core from "core"
import Rpc from "rpc"
import Types from "types"
import {Caller, Held} from "held"

# The answer to the caller of a command: its own, or the member that forwarded it. A reply that no message can carry
# is `raft.unknown` for that member: the command was applied, and the answer is lost.
def reply_command[S](held: Held[S], caller: Caller[Bytes], result: Result[Bytes]) -> Void
  case caller
    Caller.Local(reply) -> _ = Actor.reply(reply, result)
    Caller.Remote(from, id) ->
      answer = case result
        ok(bytes) -> Rpc.Answer.Reply(bytes)
        error(e) -> Rpc.Answer.Failed(e.kind)
      end

      if post(held, from, Rpc.Message.Forwarded(Rpc.Forwarded(id: id, answer: answer))).ok?
        nil
      else
        _ = post(held, from, Rpc.Message.Forwarded(Rpc.Forwarded(id: id, answer: Rpc.Answer.Failed(Types.UNKNOWN))))
      end
  end
end

# A message that is not an AppendEntries, in one frame.
def post[S](held: Held[S], to: String, message: Rpc.Message) -> Result[Void]
  me = Core.me(held.node)
  case Rpc.encode(Rpc.Envelope(group: held.group, from: me, message: message))
    ok(bytes) -> held.transport.send.call(to, bytes)
    error(e) ->
      Logger.warning("raft: a message does not encode", {"member": me, "kind": e.kind})
      error(e.message, kind: e.kind)
  end
end
