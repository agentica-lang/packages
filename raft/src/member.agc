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

# How many messages the inbox holds. A report of the storage waits for room as long as REPORT_MS and is never
# dropped silently: when it cannot come in the member ends.
INBOX = 4_096
TICK_MS = 5_000
REPORT_MS = 5_000
WATCH_MS = 60_000
SEED_MAX = 2_147_483_647
# The ids of the calls that a member forwards, and of its reads, start at a random number on each start, so that an
# answer that comes late for a call of an earlier start matches none of this one.
ID_MAX = 4_611_686_018_427_387_904
# A forwarded call, or a read that waits for the state to reach its index, is given up after this many election
# timeouts (in ticks) without an answer.
FORWARD_TICKS = 5
BUSY_TEXT = "raft: too many calls wait for an answer"
LOST = "lost"
GONE = ["channel.gone", "channel.closed"]

# `waiting` are the callers of the commands that the leader took, by the index of the entry, and `reads` those of its
# reads, by the id that the core was given. `parked` are the reads that wait for `applied` to reach their index, and
# `outbound` the calls that this follower handed to the leader, by the id that the leader answers with.
struct Held[S]
  machine: Ports.Machine[S]
  transport: Ports.Transport
  storage: Ports.Storage
  ticks: Ticks.Ticks
  group: String
  node: Core.Node
  state: S
  applied: Int
  next_id: Int
  max_pending: Int
  waiting: Map[Int, Caller[Bytes]]
  reads: Map[Int, Asked[S]]
  parked: List[Parked[S]]
  outbound: Map[Int, Outbound[S]]
  lost: ATS[String, Int]
end

# Who waits for an answer: a caller of this member, or a member that forwarded the call of its own caller, by its id.
enum Caller[T]
  Local(Actor.Reply[Result[T]])
  Remote(String, Int)
end

# A read that the core holds, whose caller is given up on at tick `until`.
struct Asked[S]
  caller: Caller[S]
  until: Int
end

struct Parked[S]
  index: Int
  reply: Actor.Reply[Result[S]]
  until: Int
end

enum Call[S]
  Command(Actor.Reply[Result[Bytes]])
  Query(Actor.Reply[Result[S]])
end

# A call that this follower forwarded to the leader `to` in term `term`, which it gives up on at tick `until`.
struct Outbound[S]
  to: String
  term: Int
  until: Int
  call: Call[S]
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
    Msg.Command(bytes, reply) -> command_of(held, bytes, reply)
    Msg.Query(reply) -> query_of(held, reply)
    Msg.State(reply) ->
      _ = Actor.reply(reply, held.state)
      Actor.continue(held)

    Msg.Leader(reply) ->
      _ = Actor.reply(reply, leader_of(held.node))
      Actor.continue(held)

    Msg.Status(reply) ->
      _ = Actor.reply(reply, status_of(held))
      Actor.continue(held)

    Msg.Reached(peer) -> go_on(held, run(held, Core.Input.Reached(peer), none))
  end
end

# The leader that a follower knows, which is not itself.
def follows[S](held: Held[S]) -> Optional[String]
  case held.node.role
    Core.Role.Follower(leader) -> leader
    _ -> none
  end
end

def command_of[S](held: Held[S], bytes: Bytes, reply: Actor.Reply[Result[Bytes]]) -> Actor.Step[Held[S]]
  case follows(held)
    some(leader) -> Actor.continue(forward(held, leader, Rpc.Ask.Command(bytes), Call.Command(reply)))
    none if held.waiting.size >= held.max_pending ->
      _ = Actor.reply(reply, error(BUSY_TEXT, kind: Types.BUSY))
      Actor.continue(held)

    none ->
      case run(held, Core.Input.Propose(bytes), some(Caller.Local(reply)))
        ok(next) -> Actor.continue(next)
        error(e) ->
          _ = Actor.reply(reply, error(e.message, kind: e.kind))
          failed(held, e)
      end
  end
end

def query_of[S](held: Held[S], reply: Actor.Reply[Result[S]]) -> Actor.Step[Held[S]]
  case follows(held)
    some(leader) -> Actor.continue(forward(held, leader, Rpc.Ask.Read, Call.Query(reply)))
    none ->
      case read(held, Caller.Local(reply))
        ok(next) -> Actor.continue(next)
        error(e) ->
          _ = Actor.reply(reply, error(e.message, kind: e.kind))
          failed(held, e)
      end
  end
end

# The core takes the read under a number of its own, which maps to who waits for it.
def read[S](held: Held[S], caller: Caller[S]) -> Result[Held[S]]
  if full?(held, held.reads.size)
    fail_read(held, caller, Types.BUSY, BUSY_TEXT)
    return ok(held)
  end

  id = held.next_id
  asked = Asked(caller: caller, until: lifetime(held.node))
  run(held.with(next_id: id + 1, reads: held.reads.put(id, asked)), Core.Input.Read(id), none)
end

# A read that was confirmed (or answered with an index) and waits to be applied in `parked` still counts, so the
# reads of a member are bounded by `max_pending` from the ask to the answer.
def full?[S](held: Held[S], asked: Int) -> Bool = asked + held.parked.size >= held.max_pending

def fail_read[S](held: Held[S], caller: Caller[S], kind: String, message: String) -> Void
  case caller
    Caller.Local(reply) -> _ = Actor.reply(reply, error(message, kind: kind))
    Caller.Remote(from, remote) ->
      failure = Rpc.Answer.Failed(kind)
      _ = post(held, from, Rpc.Message.Forwarded(Rpc.Forwarded(id: remote, answer: failure)))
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

  case post(held, leader, Rpc.Message.Forward(Rpc.Forward(id: id, ask: ask)))
    ok(_) ->
      out = Outbound(to: leader, term: node.term, until: lifetime(node), call: call)
      held.with(next_id: id + 1, outbound: held.outbound.put(id, out))

    error(e) ->
      refuse_call(call, unsent_kind(e), "raft: the call did not reach #{leader}")
      held
  end
end

def unsent_kind(e: Error) -> String
  if e.kind == Types.TOO_LARGE
    Types.TOO_LARGE
  else
    Types.NOT_LEADER
  end
end

def lifetime(node: Core.Node) -> Int = node.now + FORWARD_TICKS * node.config.election_max

def refuse_call[S](call: Call[S], kind: String, message: String) -> Void
  case call
    Call.Command(reply) -> _ = Actor.reply(reply, error(message, kind: kind))
    Call.Query(reply) -> _ = Actor.reply(reply, error(message, kind: kind))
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
    refuse_call(held.outbound[id].call, Types.CLOSED, closed)
  end
end

def status_of[S](held: Held[S]) -> Types.Status
  role = case held.node.role
    Core.Role.Follower(_) -> Types.Role.Follower
    Core.Role.Candidate(_) -> Types.Role.Candidate
    Core.Role.Leader -> Types.Role.Leader
  end

  Types.Status(
    role: role,
    term: held.node.term,
    leader: leader_of(held.node),
    commit: held.node.commit_index,
    applied: held.applied,
  )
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
        relay(held, envelope.from, envelope.message)
      else
        ok(held)
      end

    error(_) ->
      Logger.warning("raft: dropped a message that does not decode", {"member": held.node.config.me})
      ok(held)
  end
end

def relay[S](held: Held[S], from: String, message: Rpc.Message) -> Result[Held[S]]
  case message
    Rpc.Message.Forward(call) -> forwarded(held, from, call)
    Rpc.Message.Forwarded(reply) -> answered_call(held, from, reply)
    _ -> run(held, Core.Input.Received(from, message), none)
  end
end

# A call that a member handed to this one: it is taken as a call of its own, so a node that does not lead refuses it
# with `NotLeader`, and the call never goes further.
def forwarded[S](held: Held[S], from: String, call: Rpc.Forward) -> Result[Held[S]]
  return ok(held) if not held.node.peers.include?(from)

  case call.ask
    Rpc.Ask.Command(bytes) ->
      caller: Caller[Bytes] = Caller.Remote(from, call.id)
      if held.waiting.size >= held.max_pending
        reply_command(held, caller, error(BUSY_TEXT, kind: Types.BUSY))
        ok(held)
      else
        run(held, Core.Input.Propose(bytes), some(caller))
      end

    Rpc.Ask.Read ->
      caller: Caller[S] = Caller.Remote(from, call.id)
      read(held, caller)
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

def finish[S](held: Held[S], out: Outbound[S], answer: Rpc.Answer) -> Held[S]
  case out.call
    Call.Command(client) ->
      _ = Actor.reply(client, command_answer(answer))
      held

    Call.Query(client) ->
      case answer
        Rpc.Answer.Index(index) ->
          held.with(parked: held.parked.push(Parked(index: index, reply: client, until: lifetime(held.node))))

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

# One input to the core, and its effects carried out in order. `client` is the caller of the command that is the
# input.
def run[S](held: Held[S], input: Core.Input, client: Optional[Caller[Bytes]]) -> Result[Held[S]]
  stepped = Core.step(held.node, input)
  current = held.with(node: stepped.node)
  for effect in stepped.effects
    current = try carry(current, effect, client)
  end

  ok(settled(deposed(current)))
end

def carry[S](held: Held[S], effect: Core.Effect, client: Optional[Caller[Bytes]]) -> Result[Held[S]]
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
      refuse(held, client, not_leader(leader), Types.NOT_LEADER)
      ok(held)

    Core.Effect.Rejected(kind) ->
      refuse(held, client, "raft: the command is too large for a frame", kind)
      ok(held)

    Core.Effect.ReadReady(id, index) -> ok(ready(held, id, index))
    Core.Effect.ReadFailed(id, leader) -> ok(unread(held, id, not_leader(leader)))
  end
end

def refuse[S](held: Held[S], client: Optional[Caller[Bytes]], message: String, kind: String) -> Void
  case client
    some(caller) -> reply_command(held, caller, error(message, kind: kind))
    none -> nil
  end
end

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

# A read that a majority has confirmed: the leader gives the index to the member that asked, or answers its own caller
# once it has applied up to it (`released`).
def ready[S](held: Held[S], id: Int, index: Int) -> Held[S]
  case held.reads.get(id)
    some(asked) ->
      case asked.caller
        Caller.Local(reply) ->
          parked = Parked(index: index, reply: reply, until: lifetime(held.node))
          held.with(reads: held.reads.delete(id), parked: held.parked.push(parked))

        Caller.Remote(from, remote) ->
          _ = post(held, from, Rpc.Message.Forwarded(Rpc.Forwarded(id: remote, answer: Rpc.Answer.Index(index))))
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
  now = held.node.now
  kept = held.outbound
  for id in held.outbound.keys
    out = held.outbound[id]
    if held.node.term != out.term or follows(held) != some(out.to)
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

def not_leader(leader: Optional[String]) -> String
  case leader
    some(name) -> "raft: not the leader, which is #{name}"
    none -> "raft: not the leader, and no leader is known"
  end
end

def accepted[S](held: Held[S], index: Int, client: Optional[Caller[Bytes]]) -> Held[S]
  case client
    some(caller) -> held.with(waiting: held.waiting.put(index, caller))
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

    _ -> _ = post(held, to, message)
  end
end

# A message that is not an AppendEntries, in one frame.
def post[S](held: Held[S], to: String, message: Rpc.Message) -> Result[Void]
  me = held.node.config.me
  case Rpc.encode(Rpc.Envelope(group: held.group, from: me, message: message))
    ok(bytes) -> held.transport.send.call(to, bytes)
    error(e) ->
      Logger.warning("raft: a message does not encode", {"member": me, "kind": e.kind})
      error(e.message, kind: e.kind)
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

  ok(current.with(applied: last))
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
      reply_command(held, caller, ok(reply))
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
      reply_command(
        held,
        held.waiting[index],
        error("raft: the leader was deposed before the command was applied", kind: Types.UNKNOWN),
      )
    end

    held.with(waiting: {})
  end
end
