## The calls that wait in a member, and what becomes of them: the commands whose entry is not applied yet, the reads
## that the core holds or that wait for the state to reach their index, and the calls that a follower handed to the
## leader. Each is answered once, or failed when the member is deposed, the term moves on or time runs out.

import Actor from "std/actor"
import Core from "core"
import Rpc from "rpc"
import Types from "types"
import Wire from "wire"
import {Asked, BUSY_TEXT, Call, Caller, FORWARD_TICKS, Held, Outbound, Parked} from "held"

# A read that was confirmed (or answered with an index) and waits to be applied in `parked` still counts, so the
# reads of a member are bounded by `max_pending` from the ask to the answer.
def full?[S](held: Held[S], asked: Int) -> Bool = asked + held.parked.size >= held.max_pending

def fail_read[S](held: Held[S], caller: Caller[S], kind: String, message: String) -> Void
  case caller
    Caller.Local(reply) -> _ = Actor.reply(reply, error(message, kind: kind))
    Caller.Remote(from, remote) ->
      failure = Rpc.Answer.Failed(kind)
      _ = Wire.post(held, from, Rpc.Message.Forwarded(Rpc.Forwarded(id: remote, answer: failure)))
  end
end

# The call goes to the leader as a message, and its caller waits in `outbound`. A message that did not go leaves
# nothing to wait for, and nothing was done: the caller can ask again.
def forward[S](held: Held[S], leader: String, ask: Rpc.Ask, call: Call[S]) -> Held[S]
  id = held.next_id
  node = held.node
  if full?(held, held.outbound.size)
    refuse_call(call, Types.BUSY, BUSY_TEXT)
    return held
  end

  case Wire.post(held, leader, Rpc.Message.Forward(Rpc.Forward(id: id, ask: ask)))
    ok(_) ->
      out = Outbound(to: leader, term: Core.term(node), until: Core.expiry(node, FORWARD_TICKS), call: call)
      held.with(next_id: id + 1, outbound: held.outbound.put(id, out))

    error(e) ->
      refuse_call(call, unsent_kind(e), "raft: the call did not reach #{leader}")
      held
  end
end

def refuse_call[S](call: Call[S], kind: String, message: String) -> Void
  case call
    Call.Command(reply) -> _ = Actor.reply(reply, error(message, kind: kind))
    Call.Query(reply) -> _ = Actor.reply(reply, error(message, kind: kind))
  end
end

# A read that a majority has confirmed: the leader gives the index to the member that asked, or answers its own caller
# once it has applied up to it (`released`).
def ready[S](held: Held[S], id: Int, index: Int) -> Held[S]
  case held.reads.get(id)
    some(asked) ->
      case asked.caller
        Caller.Local(reply) ->
          parked = Parked(index: index, reply: reply, until: Core.expiry(held.node, FORWARD_TICKS))
          held.with(reads: held.reads.delete(id), parked: held.parked.push(parked))

        Caller.Remote(from, remote) ->
          _ = Wire.post(held, from, Rpc.Message.Forwarded(Rpc.Forwarded(id: remote, answer: Rpc.Answer.Index(index))))
          held.with(reads: held.reads.delete(id))
      end

    none -> held
  end
end

def unread[S](held: Held[S], id: Int, message: String) -> Held[S]
  case held.reads.get(id)
    some(asked) -> fail_read(held, asked.caller, Types.NOT_LEADER, message)
    none -> nil
  end

  held.with(reads: held.reads.delete(id))
end

# The reads whose index the state has reached are answered with the state, and the calls that cannot be answered any
# more are failed.
def settled[S](held: Held[S]) -> Held[S]
  if held.parked.empty? and held.outbound.empty? and held.reads.empty?
    held
  else
    expired(released(held))
  end
end

def accepted[S](held: Held[S], index: Int, client: Optional[Caller[Bytes]]) -> Held[S]
  case client
    some(caller) -> held.with(waiting: held.waiting.put(index, caller))
    none -> held
  end
end

def answered[S](held: Held[S], index: Int, reply: Bytes) -> Held[S]
  case held.waiting.get(index)
    some(caller) ->
      Wire.reply_command(held, caller, ok(reply))
      held.with(waiting: held.waiting.delete(index))

    none -> held
  end
end

# What the leader answered a call of this follower: its caller gets the answer, or a read waits for the index.
def answered_call[S](held: Held[S], from: String, reply: Rpc.Forwarded) -> Result[Held[S]]
  case held.outbound.get(reply.id)
    some(out) if out.to == from ->
      waiting = held.with(outbound: held.outbound.delete(reply.id))
      ok(released(finish(waiting, out, reply.answer)))

    _ -> ok(held)
  end
end

# A member that is not the leader holds no caller's command: the one that it took may be committed by its successor,
# or lost, and nobody here will learn which.
def deposed[S](held: Held[S]) -> Held[S]
  if Core.role(held.node) == Types.Role.Leader or held.waiting.empty?
    held
  else
    for index in held.waiting.keys
      Wire.reply_command(
        held,
        held.waiting[index],
        error("raft: the leader was deposed before the command was applied", kind: Types.UNKNOWN),
      )
    end

    held.with(waiting: {})
  end
end

private

def unsent_kind(e: Error) -> String
  if e.kind == Types.TOO_LARGE
    Types.TOO_LARGE
  else
    Types.NOT_LEADER
  end
end

def finish[S](held: Held[S], out: Outbound[S], answer: Rpc.Answer) -> Held[S]
  case out.call
    Call.Command(client) ->
      _ = Actor.reply(client, command_answer(answer))
      held

    Call.Query(client) ->
      case answer
        Rpc.Answer.Index(index) ->
          held.with(
            parked: held.parked.push(
              Parked(index: index, reply: client, until: Core.expiry(held.node, FORWARD_TICKS)),
            ),
          )

        Rpc.Answer.Failed(kind) ->
          _ = Actor.reply(client, error("raft: the leader refused the read", kind: kind))
          held

        Rpc.Answer.Reply(_) ->
          _ = Actor.reply(client, error("raft: the leader gave a reply to a read", kind: Types.CORRUPT))
          held
      end
  end
end

def command_answer(answer: Rpc.Answer) -> Result[Bytes]
  case answer
    Rpc.Answer.Reply(bytes) -> ok(bytes)
    Rpc.Answer.Failed(kind) -> error("raft: the leader refused the command", kind: kind)
    Rpc.Answer.Index(_) -> error("raft: the leader gave a read index to a command", kind: Types.CORRUPT)
  end
end

def released[S](held: Held[S]) -> Held[S]
  due = held.parked.select(->(read) { read.index <= held.applied })
  for read in due
    _ = Actor.reply(read.reply, ok(held.state))
  end

  held.with(parked: held.parked.select(->(read) { read.index > held.applied }))
end

# A call whose leader is not the one it was given to (the term moved on) may have been done, if it is a command: its
# caller is told so, as for a command that the leader was deposed with. A read is told to ask again. A call that is
# too old is a timeout.
def expired[S](held: Held[S]) -> Held[S]
  now = Core.now(held.node)
  kept = held.outbound
  for id in held.outbound.keys
    out = held.outbound[id]
    if Core.term(held.node) != out.term or Core.forward_to(held.node) != some(out.to)
      refuse_call(out.call, moved_kind(out.call), "raft: the leader changed before it answered")
      kept = kept.delete(id)
    elsif now >= out.until
      refuse_call(out.call, Types.TIMEOUT, "raft: the leader did not answer in time")
      kept = kept.delete(id)
    end
  end

  for read in held.parked.select(->(read) { now >= read.until })
    _ = Actor.reply(read.reply, error("raft: the state did not reach the read index in time", kind: Types.TIMEOUT))
  end

  abandoned = held.reads.keys.select(->(id) { now >= held.reads[id].until })
  for id in abandoned
    fail_read(held, held.reads[id].caller, Types.TIMEOUT, "raft: the read was not confirmed in time")
  end

  # The core drops what it holds for them: a cut-off leader would otherwise keep every read that was asked of it.
  held.with(
    node: Core.step(held.node, Core.Input.Abandon(abandoned)).node,
    reads: abandoned.reduce(held.reads, ->(table, id) { table.delete(id) }),
    outbound: kept,
    parked: held.parked.select(->(read) { now < read.until }),
  )
end

def moved_kind[S](call: Call[S]) -> String
  case call
    Call.Command(_) -> Types.UNKNOWN
    Call.Query(_) -> Types.NOT_LEADER
  end
end
