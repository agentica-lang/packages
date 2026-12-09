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
## A read of `query` is the read-index read of the thesis (6.4): the leader's core says when a majority has confirmed
## that it still leads (`ReadReady` with the read index), and the member answers with its state once it has applied
## up to that index. The caller gets the state, and runs its function on it in its own task.
##
## A follower that knows the leader forwards a `command` or a `query` to it, once: the leader takes the command as its
## own and answers with the reply of `apply`, or gives the read index of the read, which the follower waits for in its
## own state (thesis 6.4.1). A node that gets a forwarded call and does not lead refuses it, and never passes it on.
## The follower fails a forwarded call whose leader is no longer the one it asked (the term changed), as the leader
## does for what it holds when it is deposed, and one that gets no answer in `FORWARD_TICKS` election timeouts: a
## command with `raft.unknown` when the term changed (it may be applied) and a read with `raft.not_leader` (it
## has no effect, so it can be asked again), `raft.timeout` when time ran out.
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
import Calls from "calls"
import Core from "core"
import Effects from "effects"
import Inbound from "inbound"
import Mailbox from "mailbox"
import Ports from "ports"
import Rpc from "rpc"
import Ticks from "ticks"
import Types from "types"
import {BUSY_TEXT, Call, Caller, Held, LOST} from "held"
import {Msg, Watch} from "mailbox"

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
    applied: 0,
    next_id: Random.int(0, ID_MAX),
    max_pending: config.max_pending,
    waiting: {},
    reads: {},
    parked: [],
    outbound: {},
    lost: ATS.new(),
  )

  behaviour: Actor.Behaviour[Held[S], Msg[S]] = Actor.Behaviour(
    init: -> { held },
    handle: &handle,
    terminate: some(&terminate),
    timeout: timer(ticks),
  )

  actor = Actor.start(behaviour, Actor.Options(capacity: INBOX))
  case Mailbox.join(actor, transport, ticks)
    ok(_) -> nil
    error(e) ->
      # Not `stop`: the address is another member's, and the watcher would free it.
      Task.cancel(actor.task)
      _ = Task.await(actor.task)
      return error(e)
  end

  down: Channel[TaskDown] = Channel.new(1)
  Task.monitor(actor.task, down) do |notice| notice end
  watcher = Task.spawn(&Mailbox.watch, Watch(down: down, transport: transport, ticks: ticks))
  ok(Ref(actor: actor, watcher: watcher))
end

## The bytes that the state machine answered for the command, once it is applied by the group. A follower that knows
## the leader forwards the command to it. `raft.not_leader` when the member is not the leader and no leader is known
## (or the one it forwarded to was not the leader), `raft.too_large` when the entry could not be sent in a frame,
## `raft.unknown` when the leader was deposed first, `raft.timeout` when it took more than `timeout_ms`, and
## `raft.closed` when the member ended.
def command[S](member: Ref[S], bytes: Bytes, timeout_ms: Int = 5_000) -> Result[Bytes]
  answer = try asked(Actor.call(member.actor.address, timeout_ms) do |reply| Msg.Command(bytes, reply) end)
  answer
end

## A linearizable read: `read` applied to the state of the group as of the moment of the call or later, so that it
## shows every command that was answered before. The leader confirms with a majority that it still leads, and the
## member waits until it has applied what the leader had committed. A follower that knows the leader asks it for the
## read index. The errors are those of `command` (a read has no effect, so `raft.not_leader` is the answer when the
## leader changed, and the caller may ask again).
def query[S, T](member: Ref[S], read: Fn[S, T], timeout_ms: Int = 5_000) -> Result[T]
  answer = try asked(
    Actor.call(member.actor.address, timeout_ms) do |reply: Actor.Reply[Result[S]]| Msg.Query(reply) end,
  )

  state = try answer
  ok(read.call(state))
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

## The role, term, leader and indexes of the member now.
def status[S](member: Ref[S], timeout_ms: Int = 5_000) -> Result[Types.Status]
  asked(Actor.call(member.actor.address, timeout_ms) do |reply| Msg.Status(reply) end)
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

# How many messages the inbox holds.
INBOX = 4_096
SEED_MAX = 2_147_483_647
# The ids of the calls that a member forwards, and of its reads, start at a random number on each start, so that an
# answer that comes late for a call of an earlier start matches none of this one.
ID_MAX = 4_611_686_018_427_387_904

def timer[S](ticks: Ticks.Ticks) -> Optional[Actor.Timeout[Held[S]]]
  case ticks
    Ticks.Ticks.Every(ms) ->
      some(Actor.Timeout(after_ms: ->(_held: Held[S]) { some(ms) }, handle: &beat, kind: Actor.TimeoutKind.Deadline))

    Ticks.Ticks.Manual(_) -> none
  end
end

def asked[T](result: Result[T]) -> Result[T]
  case result
    ok(_) -> result
    error(e) ->
      if e.kind == "channel.timeout" or e.kind == "task.timeout"
        error("raft: no answer in time", kind: Types.TIMEOUT)
      elsif Mailbox.GONE.include?(e.kind)
        error("raft: the member ended", kind: Types.CLOSED)
      else
        result
      end
  end
end

def handle[S](held: Held[S], message: Msg[S]) -> Actor.Step[Held[S]]
  step = serve_or_end(held, message)
  case message
    Msg.Rpc(_) -> Ticks.ended(held.ticks, Core.me(held.node))
    Msg.Persisted(_, _) -> Ticks.ended(held.ticks, Core.me(held.node))
    Msg.Tick -> Ticks.ended(held.ticks, Core.me(held.node))
    _ -> nil
  end

  step
end

def serve_or_end[S](held: Held[S], message: Msg[S]) -> Actor.Step[Held[S]]
  if held.lost.has_key?(LOST)
    Logger.err("raft: the member ends, a report of its storage was lost", {"member": Core.me(held.node)})
    Actor.done(held)
  else
    serve(held, message)
  end
end

def serve[S](held: Held[S], message: Msg[S]) -> Actor.Step[Held[S]]
  case message
    Msg.Rpc(bytes) -> go_on(held, Inbound.receive(held, bytes))
    Msg.Persisted(index, term) -> go_on(held, Effects.run(held, Core.Input.Persisted(index, term), none))
    Msg.Tick -> beat(held)
    Msg.Command(bytes, reply) -> command_of(held, bytes, reply)
    Msg.Query(reply) -> query_of(held, reply)
    Msg.State(reply) ->
      _ = Actor.reply(reply, held.state)
      Actor.continue(held)

    Msg.Leader(reply) ->
      _ = Actor.reply(reply, Core.leader(held.node))
      Actor.continue(held)

    Msg.Status(reply) ->
      _ = Actor.reply(reply, status_of(held))
      Actor.continue(held)

    Msg.Reached(peer) -> go_on(held, Effects.run(held, Core.Input.Reached(peer), none))
  end
end

def command_of[S](held: Held[S], bytes: Bytes, reply: Actor.Reply[Result[Bytes]]) -> Actor.Step[Held[S]]
  case Core.forward_to(held.node)
    some(leader) -> Actor.continue(Calls.forward(held, leader, Rpc.Ask.Command(bytes), Call.Command(reply)))
    none if held.waiting.size >= held.max_pending ->
      _ = Actor.reply(reply, error(BUSY_TEXT, kind: Types.BUSY))
      Actor.continue(held)

    none ->
      case Effects.run(held, Core.Input.Propose(bytes), some(Caller.Local(reply)))
        ok(next) -> Actor.continue(next)
        error(e) ->
          _ = Actor.reply(reply, error(e.message, kind: e.kind))
          failed(held, e)
      end
  end
end

def query_of[S](held: Held[S], reply: Actor.Reply[Result[S]]) -> Actor.Step[Held[S]]
  case Core.forward_to(held.node)
    some(leader) -> Actor.continue(Calls.forward(held, leader, Rpc.Ask.Read, Call.Query(reply)))
    none ->
      case Inbound.read(held, Caller.Local(reply))
        ok(next) -> Actor.continue(next)
        error(e) ->
          _ = Actor.reply(reply, error(e.message, kind: e.kind))
          failed(held, e)
      end
  end
end

def beat[S](held: Held[S]) -> Actor.Step[Held[S]]
  go_on(held, Effects.run(held, Core.Input.Tick(Core.now(held.node) + 1), none))
end

def go_on[S](held: Held[S], next: Result[Held[S]]) -> Actor.Step[Held[S]]
  case next
    ok(current) -> Actor.continue(current)
    error(e) -> failed(held, e)
  end
end

# What the member cannot go on after (its storage failed): it ends, as a member that went on could break what it
# promised.
def failed[S](held: Held[S], e: Error) -> Actor.Step[Held[S]]
  Logger.err("raft: the member ends", {"member": Core.me(held.node), "kind": e.kind})
  Actor.done(held)
end

# The callers that wait get their answer; the address and the ticks are the watcher's.
def terminate[S](held: Held[S]) -> Void
  closed = "raft: the member ended"
  for index in held.waiting.keys
    case held.waiting[index]
      Caller.Local(reply) -> _ = Actor.reply(reply, error(closed, kind: Types.CLOSED))
      Caller.Remote(_, _) -> nil
    end
  end

  for id in held.reads.keys
    case held.reads[id].caller
      Caller.Local(reply) -> _ = Actor.reply(reply, error(closed, kind: Types.CLOSED))
      Caller.Remote(_, _) -> nil
    end
  end

  for read in held.parked
    _ = Actor.reply(read.reply, error(closed, kind: Types.CLOSED))
  end

  for id in held.outbound.keys
    Calls.refuse_call(held.outbound[id].call, Types.CLOSED, closed)
  end
end

def status_of[S](held: Held[S]) -> Types.Status = Core.status(held.node, held.applied)
