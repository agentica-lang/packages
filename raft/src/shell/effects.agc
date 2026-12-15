## One input to the core, and its effects carried out in order: the vote is durable first, then the entries are handed
## to the storage, the messages to the transport and the committed entries to the state machine, then the reads. What
## the effects mean for the calls that wait is decided by `Calls`; this module does what that says, by token.

import Actor from "std/actor"
import Logger from "std/logger"
import Calls from "../core/calls"
import Core from "../core/core"
import Members from "../core/members"
import Rpc from "../core/rpc"
import Versions from "../core/versions"
import Types from "../types"
import {ENDED, Held, LOST} from "held"
import {GONE, Mailbox, Msg, tell} from "mailbox"

## One input to the core, and its effects carried out in order. `client` is the caller of the command that is the
## input.
def run[S](held: Held[S], input: Core.Input, client: Optional[Calls.Who]) -> Result[Held[S]]
  stepped = Core.step(held.node, input)
  warn_refused(held.node, stepped.node)
  current = held.with(node: stepped.node)
  for effect in stepped.effects
    current = try carry(current, effect, client)
  end

  enact(current, Calls.settle(current.calls, Calls.view(current.node, current.applied)))
end

## The calls after a rule of `Calls`, and its actions done in order.
def enact[S](held: Held[S], step: Calls.Step) -> Result[Held[S]]
  current = held.with(calls: step.calls)
  for action in step.actions
    current = try act(current, action)
  end

  ok(current)
end

## The callers that still wait get `raft.closed`, or the error that ended the member (see `Held.ended`).
def close[S](held: Held[S]) -> Void
  actions = case held.ended.get(ENDED)
    ok(text) -> Calls.closed(held.calls, Types.UNSUPPORTED_VERSION, text)
    error(_) -> Calls.closed(held.calls)
  end

  _ = enact(held, Calls.Step(calls: held.calls, actions: actions))
end

## Whether the count of the messages dropped for their `uid` going from `before` to `after` is logged: the first, and
## then one in each thousand, so a node that keeps talking as a member that it is not does not fill the log.
## `Status.refused` has the count.
def log_refused?(before: Int, after: Int) -> Bool = after != before and (after == 1 or after % REFUSED_LOG_EVERY == 0)

## A machine that supports versions up to `supported` cannot read a snapshot or a `Version` entry above it: it logs
## that and gives the error that ends the member, instead of applying what the others apply under rules that it does
## not have.
def ensure_supported(supported: Int, member: String, version: Int) -> Result[Void]
  case Versions.supports(supported, version)
    ok(_) -> ok()
    error(e) ->
      Logger.err(
        "raft: the machine does not support the version of the group",
        {"member": member, "supported": supported.to_s, "group": version.to_s},
      )

      error(e.message, kind: e.kind)
  end
end

private

REFUSED_LOG_EVERY = 1_000

# A report of the storage waits for room as long as REPORT_MS and is never dropped silently: when it cannot come in
# the member ends.
REPORT_MS = 5_000

def warn_refused(before: Core.Node, node: Core.Node) -> Void
  count = Core.refused(node)
  if log_refused?(Core.refused(before), count)
    Logger.warning(
      "raft: dropped messages whose uid is not the one of their sender",
      {"member": Core.me(node), "count": count.to_s},
    )
  end
end

def carry[S](held: Held[S], effect: Core.Effect, client: Optional[Calls.Who]) -> Result[Held[S]]
  case effect
    Core.Effect.SaveVote(term, vote) ->
      try held.storage.save_vote.call(term, vote)
      ok(held)

    Core.Effect.SaveCommit(index, removed) ->
      held.storage.save_commit.call(index, removed)
      ok(held)

    Core.Effect.Persist(after, entries) -> persist(held, after, entries)
    Core.Effect.Send(to, message) ->
      transmit(held, to, message)
      ok(held)

    Core.Effect.Apply(entries) -> apply_all(held, entries)
    Core.Effect.Snapshot(index, term) -> snapshot_at(held, index, term)
    Core.Effect.SaveSnapshot(snapshot, tail) -> keep(held, snapshot, tail)
    Core.Effect.Restore(snapshot) -> restore(held, snapshot)
    Core.Effect.Accepted(_, _) -> heard(held, effect, client)
    Core.Effect.NotLeader(_) -> heard(held, effect, client)
    Core.Effect.Rejected(_, _) -> heard(held, effect, client)
    Core.Effect.Settled(_) -> heard(held, effect, client)
    Core.Effect.ReadReady(_, _) -> heard(held, effect, client)
    Core.Effect.ReadFailed(_, _) -> heard(held, effect, client)
    Core.Effect.Deposed -> heard(held, effect, client)
  end
end

def heard[S](held: Held[S], effect: Core.Effect, client: Optional[Calls.Who]) -> Result[Held[S]]
  enact(held, Calls.hear(held.calls, Calls.view(held.node, held.applied), effect, client))
end

def act[S](held: Held[S], action: Calls.Action) -> Result[Held[S]]
  case action
    Calls.Action.Done(token, reply) -> ok(answer(held, token, reply))
    Calls.Action.Fail(call, token, kind, text) -> ok(refuse(held, call, token, kind, text))
    Calls.Action.Serve(token) -> ok(serve(held, token))
    Calls.Action.Tell(to, id, reply) ->
      answer_member(held, to, id, reply)
      ok(held)

    Calls.Action.Hand(leader, forward) -> hand(held, leader, forward)
    Calls.Action.Abandon(ids) -> ok(held.with(node: Core.step(held.node, Core.Input.Abandon(ids)).node))
    Calls.Action.Confirm(id) -> run(held, Core.Input.Read(id), none)
  end
end

# A token that no table holds was answered before: the rules of `Calls` answer each once, so it is a bug to be seen.
def lost(token: Int, held_by: String) -> Void
  Logger.err("raft: a call to answer is not held", {"token": token.to_s, "answer": held_by})
end

def answer[S](held: Held[S], token: Int, reply: Bytes) -> Held[S]
  case held.commands.get(token)
    some(caller) ->
      _ = Actor.reply(caller, ok(reply))
      held.with(commands: held.commands.delete(token))

    none ->
      lost(token, "done")
      held
  end
end

def serve[S](held: Held[S], token: Int) -> Held[S]
  case held.queries.get(token)
    some(caller) ->
      _ = Actor.reply(caller, ok(held.state))
      held.with(queries: held.queries.delete(token))

    none ->
      lost(token, "serve")
      held
  end
end

def refuse[S](held: Held[S], call: Calls.Kind, token: Int, kind: String, text: String) -> Held[S]
  case call
    Calls.Kind.Command -> refuse_command(held, token, kind, text)
    Calls.Kind.Change -> refuse_command(held, token, kind, text)

    Calls.Kind.Read ->
      case held.queries.get(token)
        some(caller) ->
          _ = Actor.reply(caller, error(text, kind: kind))
          held.with(queries: held.queries.delete(token))

        none ->
          lost(token, kind)
          held
      end
  end
end

def refuse_command[S](held: Held[S], token: Int, kind: String, text: String) -> Held[S]
  case held.commands.get(token)
    some(caller) ->
      _ = Actor.reply(caller, error(text, kind: kind))
      held.with(commands: held.commands.delete(token))

    none ->
      lost(token, kind)
      held
  end
end

# The answer to a member that forwarded a call. A reply that no message can carry is `raft.unknown` for that member:
# the command was applied, and the answer is lost.
def answer_member[S](held: Held[S], to: String, id: Int, reply: Rpc.Answer) -> Void
  sent = post(held, to, Rpc.Message.Forwarded(Rpc.Forwarded(id: id, answer: reply)))
  case reply
    Rpc.Answer.Reply(_) if not sent.ok? ->
      _ = post(held, to, Rpc.Message.Forwarded(Rpc.Forwarded(id: id, answer: Rpc.Answer.Failed(Types.UNKNOWN))))

    _ -> nil
  end
end

def hand[S](held: Held[S], leader: String, forward: Rpc.Forward) -> Result[Held[S]]
  case post(held, leader, Rpc.Message.Forward(forward))
    ok(_) -> ok(held)
    error(e) -> enact(held, Calls.unsent(held.calls, forward.id, e.kind))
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

# The state at `index`, which the machine has applied up to, goes back to the core, which cuts its log and tells the
# storage (`SaveSnapshot`).
def snapshot_at[S](held: Held[S], index: Int, term: Int) -> Result[Held[S]]
  if held.applied != index
    # `Apply` comes before `Snapshot` in a step, so this is a bug; a snapshot of another state would be worse.
    Logger.err(
      "raft: no snapshot, the machine is not at the index",
      {"index": index.to_s, "applied": held.applied.to_s},
    )

    return ok(held)
  end

  snapshot = Types.Snapshot(
    index: index,
    term: term,
    members: Core.members_at(held.node, index),
    bytes: held.machine.snapshot.call(held.state, held.version),
    machine_version: held.version,
  )

  run(held, Core.Input.Snapshotted(snapshot), none)
end

# The snapshot is handed to the storage, which calls `done` when it is durable and the entries below it are gone.
def keep[S](held: Held[S], snapshot: Types.Snapshot, tail: Types.Tail) -> Result[Held[S]]
  inbox: Channel[Msg[S]] = Actor.inbox
  box = Mailbox(address: inbox.address, clock: held.clock, name: Core.me(held.node))
  lost = held.lost
  done = -> { report(box, lost, snapshot.index, snapshot.term) }
  try held.storage.save_snapshot.call(snapshot, tail, done)
  ok(held)
end

# A snapshot of the leader replaces the state machine and what it applied.
def restore[S](held: Held[S], snapshot: Types.Snapshot) -> Result[Held[S]]
  try ensure_supported(held.machine.version, Core.me(held.node), snapshot.machine_version)
  state = try held.machine.restore.call(snapshot.bytes, snapshot.machine_version)
  ok(held.with(state: state, applied: snapshot.index, version: snapshot.machine_version))
end

# The write is handed to the storage, which calls `done` when it is durable.
def persist[S](held: Held[S], after: Optional[Int], entries: List[Types.Entry]) -> Result[Held[S]]
  return ok(held) if entries.empty?

  last = entries[entries.size - 1]
  inbox: Channel[Msg[S]] = Actor.inbox
  box = Mailbox(address: inbox.address, clock: held.clock, name: Core.me(held.node))
  lost = held.lost
  done = -> { report(box, lost, last.index, last.term) }
  try held.storage.write.call(after, entries, done)
  ok(held)
end

# A report that cannot come in (the inbox stayed full) leaves a follower stalled on it, so the member ends at its
# next message; one that comes after the member ended is only noted.
def report[S](box: Mailbox[S], lost: ATS[String, Int], index: Int, term: Int) -> Void
  case tell(box, Msg.Persisted(index, term), REPORT_MS)
    ok(_) -> nil
    error(e) ->
      if GONE.include?(e.kind)
        Logger.info("raft: a report of the storage came after the member ended", {"member": box.name})
      else
        lost.put(LOST, 1)
        Logger.err("raft: a report of the storage was lost", {"member": box.name, "index": index.to_s})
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

    Rpc.Message.Install(install) -> send_install(held, to, install)
    Rpc.Message.Request(_) -> _ = post(held, to, message)
    Rpc.Message.Voted(_) -> _ = post(held, to, message)
    Rpc.Message.Appended(_) -> _ = post(held, to, message)
    Rpc.Message.Installed(_) -> _ = post(held, to, message)
    Rpc.Message.Forward(_) -> _ = post(held, to, message)
    Rpc.Message.Forwarded(_) -> _ = post(held, to, message)
  end
end

# A chunk is sized to fit a frame; one that does not (the members are more than the frame was sized for) is not sent.
def send_install[S](held: Held[S], to: String, install: Rpc.InstallSnapshot) -> Void
  me = Core.me(held.node)
  case Rpc.encode(Rpc.Envelope(group: held.group, from: me, message: Rpc.Message.Install(install)))
    ok(frame) if frame.size <= held.transport.max_bytes -> _ = held.transport.send.call(to, frame)
    _ -> Logger.warning("raft: a chunk of a snapshot does not fit a frame", {"member": me})
  end
end

def apply_all[S](held: Held[S], entries: List[Types.Entry]) -> Result[Held[S]]
  current = held
  for entry in entries
    current = try apply_entry(current, entry)
    current = current.with(applied: entry.index)
  end

  ok(current)
end

# A command goes to the state machine under the version of the group at its index, and a `Version` entry changes it
# for the entries after it; the others only move the index. The caller that waits for an entry gets its reply: a leader
# keeps its log and `Deposed`, which comes before the entries of its successor are applied, drops the callers of a
# member that stopped leading, so the entry at an index that someone waits for is the command that it gave.
def apply_entry[S](held: Held[S], entry: Types.Entry) -> Result[Held[S]]
  case entry.kind
    Types.EntryKind.Command ->
      applied = held.machine.apply.call(held.state, entry.data, held.version)
      enact(held.with(state: applied.state), Calls.applied(held.calls, entry.index, applied.reply))

    Types.EntryKind.Version ->
      version = try Versions.read(entry)
      try ensure_supported(held.machine.version, Core.me(held.node), version)
      if version < held.version
        return error(
          "raft: the version entry at #{entry.index} lowers the version #{held.version}",
          kind: Types.CORRUPT,
        )
      end

      ok(held.with(version: version))

    Types.EntryKind.Noop -> ok(held)
    Types.EntryKind.Config ->
      _ = try Members.read(entry)
      enact(held, Calls.applied_change(held.calls, entry.index))
  end
end
