## One input to the core, and its effects carried out in order: the vote is durable first, then the entries are handed
## to the storage, the messages to the transport and the committed entries to the state machine, then the reads.

import Actor from "std/actor"
import Logger from "std/logger"
import Calls from "calls"
import Core from "core"
import Rpc from "rpc"
import Types from "types"
import Wire from "wire"
import {Caller, Held, LOST} from "held"
import {GONE, Mailbox, Msg, tell} from "mailbox"

# One input to the core, and its effects carried out in order. `client` is the caller of the command that is the
# input.
def run[S](held: Held[S], input: Core.Input, client: Optional[Caller[Bytes]]) -> Result[Held[S]]
  stepped = Core.step(held.node, input)
  current = held.with(node: stepped.node)
  for effect in stepped.effects
    current = try carry(current, effect, client)
  end

  ok(Calls.settled(Calls.deposed(current)))
end

private

# A report of the storage waits for room as long as REPORT_MS and is never dropped silently: when it cannot come in
# the member ends.
REPORT_MS = 5_000

def carry[S](held: Held[S], effect: Core.Effect, client: Optional[Caller[Bytes]]) -> Result[Held[S]]
  case effect
    Core.Effect.SaveVote(term, vote) ->
      try held.storage.save_vote.call(term, vote)
      ok(held)

    Core.Effect.Persist(after, entries) -> persist(held, after, entries)
    Core.Effect.Send(to, message) ->
      transmit(held, to, message)
      ok(held)

    Core.Effect.Apply(entries) -> ok(apply_all(held, entries))
    Core.Effect.Accepted(index, _term) -> ok(Calls.accepted(held, index, client))
    Core.Effect.NotLeader(leader) ->
      refuse(held, client, not_leader(leader), Types.NOT_LEADER)
      ok(held)

    Core.Effect.Rejected(kind) ->
      refuse(held, client, "raft: the command is too large for a frame", kind)
      ok(held)

    Core.Effect.ReadReady(id, index) -> ok(Calls.ready(held, id, index))
    Core.Effect.ReadFailed(id, leader) -> ok(Calls.unread(held, id, not_leader(leader)))
  end
end

def refuse[S](held: Held[S], client: Optional[Caller[Bytes]], message: String, kind: String) -> Void
  case client
    some(caller) -> Wire.reply_command(held, caller, error(message, kind: kind))
    none -> nil
  end
end

def not_leader(leader: Optional[String]) -> String
  case leader
    some(name) -> "raft: not the leader, which is #{name}"
    none -> "raft: not the leader, and no leader is known"
  end
end

# The write is handed to the storage, which calls `done` when it is durable.
def persist[S](held: Held[S], after: Optional[Int], entries: List[Types.Entry]) -> Result[Held[S]]
  return ok(held) if entries.empty?

  last = entries[entries.size - 1]
  inbox: Channel[Msg[S]] = Actor.inbox
  box = Mailbox(address: inbox.address, ticks: held.ticks, name: Core.me(held.node))
  lost = held.lost
  done = -> { report(box, lost, last) }
  try held.storage.write.call(after, entries, done)
  ok(held)
end

# A report that cannot come in (the inbox stayed full) leaves a follower stalled on it, so the member ends at its
# next message; one that comes after the member ended is only noted.
def report[S](box: Mailbox[S], lost: ATS[String, Int], last: Types.Entry) -> Void
  case tell(box, Msg.Persisted(last.index, last.term), REPORT_MS)
    ok(_) -> nil
    error(e) ->
      if GONE.include?(e.kind)
        Logger.info("raft: a report of the storage came after the member ended", {"member": box.name})
      else
        lost.put(LOST, 1)
        Logger.err("raft: a report of the storage was lost", {"member": box.name, "index": last.index.to_s})
      end
  end
end

def transmit[S](held: Held[S], to: String, message: Rpc.Message) -> Void
  me = Core.me(held.node)
  case message
    Rpc.Message.Append(append) ->
      case Rpc.append_frames(held.group, me, append, held.transport.max_bytes)
        ok(frames) -> frames.each(->(frame) { _ = held.transport.send.call(to, frame) })
        error(e) -> Logger.warning("raft: an append does not fit a frame", {"member": me, "kind": e.kind})
      end

    Rpc.Message.Request(_) -> _ = Wire.post(held, to, message)
    Rpc.Message.Voted(_) -> _ = Wire.post(held, to, message)
    Rpc.Message.Appended(_) -> _ = Wire.post(held, to, message)
    Rpc.Message.Forward(_) -> _ = Wire.post(held, to, message)
    Rpc.Message.Forwarded(_) -> _ = Wire.post(held, to, message)
  end
end

def apply_all[S](held: Held[S], entries: List[Types.Entry]) -> Held[S]
  current = held
  for entry in entries
    current = apply_entry(current, entry).with(applied: entry.index)
  end

  current
end

# A command goes to the state machine; the other entries only move the index. The caller that waits for an entry
# gets its reply: a leader keeps its log and `deposed` drops the callers of a member that is not the leader, so the
# entry at an index that someone waits for is the command that it gave.
def apply_entry[S](held: Held[S], entry: Types.Entry) -> Held[S]
  case entry.kind
    Types.EntryKind.Command ->
      applied = held.machine.apply.call(held.state, entry.data)
      Calls.answered(held.with(state: applied.state), entry.index, applied.reply)

    _ -> held
  end
end
