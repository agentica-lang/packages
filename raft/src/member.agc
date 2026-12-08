## One member of a group: an actor that owns a node of the core (`Core.step`) and carries out what each step asks
## for. The core says what to do and the member does it, in the order of the effects: the vote is durable before
## anything that follows, entries go to the storage and come back as `Persisted` reports in the order of the writes,
## messages go through the transport, and committed entries are applied to the state machine of the user, in order,
## answering the caller whose command each one was. Nothing waits for the disk or for a peer: a step ends when its
## effects have been handed over, and the next input is whatever comes to the inbox.
##
## A command waits in the actor until its entry is applied, so a caller of `command` waits in its own task and the
## member goes on. If the leader is deposed before that, the answer is `raft.unknown` (the entry may still be
## committed by the next leader: only the caller can know whether to try again). A caller that gave up is not
## answered, and its command is still applied.
##
## A crash of `apply` ends the member: it cannot skip an entry that the others applied, and a state machine that
## crashes does so on every member. The crash is the one of any actor, printed when it happens and reported by
## `stop`; the callers that wait get `raft.timeout`. A member that ends by itself (its storage failed, a report of
## the storage was lost) ends the same way: the commands still in its inbox are lost, and their callers get
## `raft.timeout`.
##
## However a member ends, a task that watches it frees its address and its ticks when it is gone, and `stop` waits
## for that, so a member can start again on the same address as soon as `stop` returns.
##
## The actor is a child of the task that calls `start`: start the members from `main`.

import Actor from "std/actor"
import Logger from "std/logger"
import Core from "core"
import Log from "log"
import Ports from "ports"
import Rpc from "rpc"
import Ticks from "ticks"
import Types from "types"

## A member: its actor, and the task that frees what the actor held when it ends.
struct Ref[S]
  actor: Actor.Ref[Held[S], Msg[S]]
  watcher: Task[Void]
end

## Starts a member with what the storage holds, as a follower. An error when the options do not hold
## (`raft.argument`), what the storage holds cannot be (`raft.corrupt`) or the address is taken (`raft.argument`).
def start[S](
  config: Ports.Config,
  machine: Ports.Machine[S],
  transport: Ports.Transport,
  storage: Ports.Storage,
  ticks: Ticks.Ticks,
) -> Result[Ref[S]]
  saved = try storage.load.call()
  overhead = try Rpc.append_overhead(config.group, transport.me)
  if overhead >= transport.max_bytes
    return error(
      "raft: a message of #{transport.max_bytes} bytes cannot hold a frame of the group #{config.group}",
      kind: Types.ARGUMENT,
    )
  end

  # Fresh entropy on each start, as `Core.recover` asks, so that members that restart together do not tie again.
  core = Core.Config(
    me: transport.me,
    members: config.members,
    election_min: config.election_min,
    election_max: config.election_max,
    heartbeat: config.heartbeat,
    seed: config.seed.unwrap_or(Random.int(0, SEED_MAX)),
    max_bytes: transport.max_bytes - overhead,
  )

  node = try Core.recover(core, 0, saved)
  held = Held(
    machine: machine,
    transport: transport,
    storage: storage,
    ticks: ticks,
    group: config.group,
    node: node,
    state: machine.init.call(),
    waiting: {},
    lost: ATS.new(),
  )

  behaviour: Actor.Behaviour[Held[S], Msg[S]] = Actor.Behaviour(
    init: -> { held },
    handle: &handle,
    terminate: some(&terminate),
    timeout: timer(ticks),
  )

  actor = Actor.start(behaviour, Actor.Options(capacity: INBOX))
  case join(actor, transport, ticks)
    ok(_) -> nil
    error(e) ->
      # Not `stop`: the address is another member's, and the watcher would free it.
      Task.cancel(actor.task)
      _ = Task.await(actor.task)
      return error(e)
  end

  down: Channel[TaskDown] = Channel.new(1)
  Task.monitor(actor.task, down) do |notice| notice end
  watcher = Task.spawn(&watch, Watch(down: down, transport: transport, ticks: ticks))
  ok(Ref(actor: actor, watcher: watcher))
end

## The bytes that the state machine answered for the command, once it is applied by the group. `raft.not_leader`
## when the member is not the leader (the error names who it follows, if it knows), `raft.too_large` when the entry
## could not be sent in a frame, `raft.unknown` when the leader was deposed first, `raft.timeout` when it took more
## than
## `timeout_ms`, and `raft.closed` when the member ended.
def command[S](member: Ref[S], bytes: Bytes, timeout_ms: Int = 5_000) -> Result[Bytes]
  answer = try asked(Actor.call(member.actor.address, timeout_ms) do |reply| Msg.Command(bytes, reply) end)
  answer
end

## The state of the member now, with `read` applied to it. The member may be behind the leader: this is a read of
## the state that it has applied, not a linearizable one.
def local_query[S, T](member: Ref[S], read: Fn[S, T], timeout_ms: Int = 5_000) -> Result[T]
  state = try asked(Actor.call(member.actor.address, timeout_ms) do |reply: Actor.Reply[S]| Msg.State(reply) end)
  ok(read.call(state))
end

## The leader that the member knows: itself when it leads, none when it follows nobody (an election is on).
def leader[S](member: Ref[S], timeout_ms: Int = 5_000) -> Result[Optional[String]]
  asked(Actor.call(member.actor.address, timeout_ms) do |reply| Msg.Leader(reply) end)
end

## Ends the member after it handled what its inbox held, and waits until its address and its ticks are free. The
## callers that wait get `raft.closed`. An error is how the member ended if it did not stop (the crash of `apply`,
## kind
## `task.crashed`), or `raft.timeout`.
def stop[S](member: Ref[S], timeout_ms: Int = 5_000) -> Result[Void]
  stopped = asked(Actor.stop(member.actor, timeout_ms))
  Task.await(member.watcher)
  stopped
end

private

# How many messages the inbox holds. A report of the storage waits for room as long as REPORT_MS and is never
# dropped silently: when it cannot come in the member ends.
INBOX = 4_096
TICK_MS = 5_000
REPORT_MS = 5_000
WATCH_MS = 60_000
SEED_MAX = 2_147_483_647
LOST = "lost"
GONE = ["channel.gone", "channel.closed"]

struct Held[S]
  machine: Ports.Machine[S]
  transport: Ports.Transport
  storage: Ports.Storage
  ticks: Ticks.Ticks
  group: String
  node: Core.Node
  state: S
  waiting: Map[Int, Actor.Reply[Result[Bytes]]]
  lost: ATS[String, Int]
end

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
# has handled them.
enum Msg[S]
  Rpc(Bytes)
  Persisted(Int, Int)
  Tick
  Command(Bytes, Actor.Reply[Result[Bytes]])
  State(Actor.Reply[S])
  Leader(Actor.Reply[Optional[String]])
end

def timer[S](ticks: Ticks.Ticks) -> Optional[Actor.Timeout[Held[S]]]
  case ticks
    Ticks.Ticks.Every(ms) ->
      some(Actor.Timeout(after_ms: ->(_held: Held[S]) { some(ms) }, handle: &beat, kind: Actor.TimeoutKind.Deadline))

    Ticks.Ticks.Manual(_) -> none
  end
end

def join[S](actor: Actor.Ref[Held[S], Msg[S]], transport: Ports.Transport, ticks: Ticks.Ticks) -> Result[Void]
  box = Mailbox(address: actor.address, ticks: ticks, name: transport.me)
  try transport.listen.call(->(bytes: Bytes) { tell(box, Msg.Rpc(bytes), 0) })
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

def asked[T](result: Result[T]) -> Result[T]
  case result
    ok(_) -> result
    error(e) ->
      if e.kind == "channel.timeout" or e.kind == "task.timeout"
        error("raft: no answer in time", kind: Types.TIMEOUT)
      elsif GONE.include?(e.kind)
        error("raft: the member ended", kind: Types.CLOSED)
      else
        result
      end
  end
end

def handle[S](held: Held[S], message: Msg[S]) -> Actor.Step[Held[S]]
  step = serve_or_end(held, message)
  case message
    Msg.Rpc(_) -> Ticks.ended(held.ticks, held.node.config.me)
    Msg.Persisted(_, _) -> Ticks.ended(held.ticks, held.node.config.me)
    Msg.Tick -> Ticks.ended(held.ticks, held.node.config.me)
    _ -> nil
  end

  step
end

def serve_or_end[S](held: Held[S], message: Msg[S]) -> Actor.Step[Held[S]]
  if held.lost.has_key?(LOST)
    Logger.err("raft: the member ends, a report of its storage was lost", {"member": held.node.config.me})
    Actor.done(held)
  else
    serve(held, message)
  end
end

def serve[S](held: Held[S], message: Msg[S]) -> Actor.Step[Held[S]]
  case message
    Msg.Rpc(bytes) -> go_on(held, receive(held, bytes))
    Msg.Persisted(index, term) -> go_on(held, run(held, Core.Input.Persisted(index, term), none))
    Msg.Tick -> beat(held)
    Msg.Command(bytes, reply) ->
      case run(held, Core.Input.Propose(bytes), some(reply))
        ok(next) -> Actor.continue(next)
        error(e) ->
          _ = Actor.reply(reply, error(e.message, kind: e.kind))
          failed(held, e)
      end

    Msg.State(reply) ->
      _ = Actor.reply(reply, held.state)
      Actor.continue(held)

    Msg.Leader(reply) ->
      _ = Actor.reply(reply, leader_of(held.node))
      Actor.continue(held)
  end
end

def beat[S](held: Held[S]) -> Actor.Step[Held[S]] = go_on(held, run(held, Core.Input.Tick(held.node.now + 1), none))

def go_on[S](held: Held[S], next: Result[Held[S]]) -> Actor.Step[Held[S]]
  case next
    ok(current) -> Actor.continue(current)
    error(e) -> failed(held, e)
  end
end

# What the member cannot go on after (its storage failed, or its log has no entry that it was told to apply): it
# ends, as a member that went on could break what it promised.
def failed[S](held: Held[S], e: Error) -> Actor.Step[Held[S]]
  Logger.err("raft: the member ends", {"member": held.node.config.me, "kind": e.kind})
  Actor.done(held)
end

# The callers that wait get their answer; the address and the ticks are the watcher's.
def terminate[S](held: Held[S]) -> Void
  for index in held.waiting.keys
    _ = Actor.reply(held.waiting[index], error("raft: the member ended", kind: Types.CLOSED))
  end
end

def leader_of(node: Core.Node) -> Optional[String]
  case node.role
    Core.Role.Leader -> some(node.config.me)
    Core.Role.Follower(leader) -> leader
    Core.Role.Candidate(_) -> none
  end
end

def receive[S](held: Held[S], bytes: Bytes) -> Result[Held[S]]
  case Rpc.decode(bytes)
    ok(envelope) ->
      if envelope.group == held.group
        run(held, Core.Input.Received(envelope.from, envelope.message), none)
      else
        ok(held)
      end

    error(_) ->
      Logger.warning("raft: dropped a message that does not decode", {"member": held.node.config.me})
      ok(held)
  end
end

# One input to the core, and its effects carried out in order. `client` is the caller of the command that is the
# input.
def run[S](held: Held[S], input: Core.Input, client: Optional[Actor.Reply[Result[Bytes]]]) -> Result[Held[S]]
  stepped = Core.step(held.node, input)
  current = held.with(node: stepped.node)
  for effect in stepped.effects
    current = try carry(current, effect, client)
  end

  ok(deposed(current))
end

def carry[S](held: Held[S], effect: Core.Effect, client: Optional[Actor.Reply[Result[Bytes]]]) -> Result[Held[S]]
  case effect
    Core.Effect.SaveVote(term, vote) ->
      try held.storage.save_vote.call(term, vote)
      ok(held)

    Core.Effect.Persist(after, entries) -> persist(held, after, entries)
    Core.Effect.Send(to, message) ->
      transmit(held, to, message)
      ok(held)

    Core.Effect.Apply(first, last) -> apply_range(held, first, last)
    Core.Effect.Accepted(index, _term) -> ok(accepted(held, index, client))
    Core.Effect.NotLeader(leader) ->
      refuse(client, not_leader(leader), Types.NOT_LEADER)
      ok(held)

    Core.Effect.Rejected(kind) ->
      refuse(client, "raft: the command is too large for a frame", kind)
      ok(held)
  end
end

def refuse(client: Optional[Actor.Reply[Result[Bytes]]], message: String, kind: String) -> Void
  case client
    some(reply) -> _ = Actor.reply(reply, error(message, kind: kind))
    none -> nil
  end
end

def not_leader(leader: Optional[String]) -> String
  case leader
    some(name) -> "raft: not the leader, which is #{name}"
    none -> "raft: not the leader, and no leader is known"
  end
end

def accepted[S](held: Held[S], index: Int, client: Optional[Actor.Reply[Result[Bytes]]]) -> Held[S]
  case client
    some(reply) -> held.with(waiting: held.waiting.put(index, reply))
    none -> held
  end
end

# The write is handed to the storage, which calls `done` when it is durable.
def persist[S](held: Held[S], after: Optional[Int], entries: List[Types.Entry]) -> Result[Held[S]]
  return ok(held) if entries.empty?

  last = entries[entries.size - 1]
  inbox: Channel[Msg[S]] = Actor.inbox
  box = Mailbox(address: inbox.address, ticks: held.ticks, name: held.node.config.me)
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
  me = held.node.config.me
  case message
    Rpc.Message.Append(append) ->
      case Rpc.append_frames(held.group, me, append, held.transport.max_bytes)
        ok(frames) -> frames.each(->(frame) { _ = held.transport.send.call(to, frame) })
        error(e) -> Logger.warning("raft: an append does not fit a frame", {"member": me, "kind": e.kind})
      end

    _ ->
      case Rpc.encode(Rpc.Envelope(group: held.group, from: me, message: message))
        ok(bytes) -> _ = held.transport.send.call(to, bytes)
        error(e) -> Logger.warning("raft: a message does not encode", {"member": me, "kind": e.kind})
      end
  end
end

def apply_range[S](held: Held[S], first: Int, last: Int) -> Result[Held[S]]
  current = held
  for index in first..last
    case Log.entry_at(held.node.log, index)
      some(entry) -> current = apply_entry(current, entry)
      none -> return error("raft: no entry at #{index} to apply", kind: Types.CORRUPT)
    end
  end

  ok(current)
end

# A command goes to the state machine; the other entries only move the index. The caller that waits for an entry
# gets its reply: a leader keeps its log and `deposed` drops the callers of a member that is not the leader, so the
# entry at an index that someone waits for is the command that it gave.
def apply_entry[S](held: Held[S], entry: Types.Entry) -> Held[S]
  case entry.kind
    Types.EntryKind.Command ->
      applied = held.machine.apply.call(held.state, entry.data)
      answered(held.with(state: applied.state), entry.index, applied.reply)

    _ -> held
  end
end

def answered[S](held: Held[S], index: Int, reply: Bytes) -> Held[S]
  case held.waiting.get(index)
    some(caller) ->
      _ = Actor.reply(caller, ok(reply))
      held.with(waiting: held.waiting.delete(index))

    none -> held
  end
end

# A member that is not the leader holds no caller's command: the one that it took may be committed by its successor,
# or lost, and nobody here will learn which.
def deposed[S](held: Held[S]) -> Held[S]
  if held.node.role == Core.Role.Leader or held.waiting.empty?
    held
  else
    for index in held.waiting.keys
      _ = Actor.reply(
        held.waiting[index],
        error("raft: the leader was deposed before the command was applied", kind: Types.UNKNOWN),
      )
    end

    held.with(waiting: {})
  end
end
