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
## A member whose machine does not support the version of its group (`Machine.version`) ends too, with
## `raft.unsupported_version`: its callers that wait get that kind and `stop` returns it, as it cannot apply what the
## others apply.
##
## However a member ends, a task that watches it frees its address, its ticks and its storage when it is gone, and
## `stop` waits for that, so a member can start again on the same address as soon as `stop` returns.
##
## The actor is a child of the task that calls `start`: start the members from `main`.

import Actor from "std/actor"
import Logger from "std/logger"
import Calls from "../core/calls"
import Core from "../core/core"
import Log from "../core/log"
import Rpc from "../core/rpc"
import Versions from "../core/versions"
import Ports from "../ports"
import Types from "../types"
import Effects from "effects"
import Inbound from "inbound"
import Mailbox from "mailbox"
import {ENDED, Held, LOST} from "held"
import {Msg, Watch} from "mailbox"

## A member: its actor, and the task that frees what the actor held when it ends.
struct Ref[S]
  actor: Actor.Ref[Held[S], Msg[S]]
  watcher: Task[Void]
  ended: ATS[String, String]
  uid: String
end

## The uid of the data of this member: what its storage keeps, "" for one that keeps none.
def uid[S](member: Ref[S]) -> String = member.uid

## Starts a member with what the storage holds, as a follower. An error when the options do not hold
## (`raft.argument`), what the storage holds cannot be (`raft.corrupt`), the group removed this member
## (`raft.removed`), the group lists its name as other data than its storage holds (`raft.identity`) or the address is
## taken (`raft.argument`). The member is removed when the node that `Core.recover`
## makes of the storage says so: it kept the flag, or its snapshot is newer than its commit index and lacks it, unless
## that snapshot lists it again. Nothing of its own is written, as the storage made its folder and lock when it opened
## and cleaned its `.tmp` files, and it never starts on that storage, also when the group lists its name again: it
## needs an empty directory. On an error the caller still owns the storage and closes it; after an ok the member
## closes it when it is gone. A member whose storage does not know yet that it was removed (the commit of the change
## was not kept: a kill in the last second, or a storage that keeps none) starts and asks for votes as a member that a
## change that is not committed removed, until its leader tells it the commit. The entries up to the commit index that
## the storage kept go to the machine with the first message or tick that the member handles, not before `start`
## returns, so `Status.commit` is above `applied` until then.
def start[S](
  config: Ports.Config,
  machine: Ports.Machine[S],
  transport: Ports.Transport,
  storage: Ports.Storage,
  clock: Ports.Clock,
) -> Result[Ref[S]]
  if not config.join and not config.members.include?(transport.me)
    return error("raft: #{transport.me} is not one of the members #{config.members}", kind: Types.ARGUMENT)
  end

  saved = try storage.load.call()
  if config.join and saved.uid.empty?
    return error("raft: #{transport.me} is to join a group, and its storage keeps no uid", kind: Types.ARGUMENT)
  end

  if not Types.uid?(saved.uid)
    return error(
      "raft: the uid of the storage of #{transport.me} is over #{Types.UID_BYTES} bytes or has a character that is not a letter, a digit, - _ or .",
      kind: Types.ARGUMENT,
    )
  end

  overhead = max(
    try Rpc.append_overhead(config.group, transport.me),
    try Rpc.install_overhead(config.group, transport.me, Types.voters(config.members)),
  )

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
    snapshot_every: config.snapshot_every,
    version: machine.version,
    group: config.group,
    frame_bytes: transport.max_bytes,
    joining: config.join,
    uid: saved.uid,
  )

  node = try Core.recover(core, 0, saved)
  if Core.removed?(node)
    return error(
      "raft: #{transport.me} was removed from the group #{config.group}, and its storage says so",
      kind: Types.REMOVED,
    )
  end

  if Core.foreign?(node) and not config.join
    return error(
      "raft: #{config.group} lists #{transport.me} with other data than its storage holds (uid #{saved.uid})",
      kind: Types.IDENTITY,
    )
  end

  # A first member that has `join` by mistake and a replacement under an old name look the same here.
  unheld = config.members.include?(transport.me) and not Core.voting?(node) and not Core.non_voting?(node)
  if config.join and (Core.foreign?(node) or unheld)
    Logger.warning(
      "raft: this member has `join` and no list of its storage holds it as its own data, so it never campaigns: a first member of a group starts without `join`, and one that is added waits to be added",
      {"member": transport.me, "uid": saved.uid},
    )
  end

  try Effects.ensure_supported(machine.version, transport.me, Versions.of_snapshot(saved.snapshot))
  state = try started_state(machine, saved)
  ended: ATS[String, String] = ATS.new()
  held = Held(
    machine: machine,
    transport: transport,
    storage: storage,
    clock: clock,
    group: config.group,
    node: node,
    state: state,
    applied: Log.base_index(saved.log),
    version: Versions.of_snapshot(saved.snapshot),
    calls: Calls.start(Random.int(0, ID_MAX), config.max_pending),
    commands: {},
    queries: {},
    lost: ATS.new(),
    ended: ended,
  )

  behaviour: Actor.Behaviour[Held[S], Msg[S]] = Actor.Behaviour(
    init: -> { held },
    handle: &handle,
    terminate: some(&Effects.close),
    timeout: timer(clock),
  )

  actor = Actor.start(behaviour, Actor.Options(capacity: INBOX))
  case Mailbox.join(actor, transport, clock)
    ok(_) -> nil
    error(e) ->
      # Not `stop`: the address is another member's, and the watcher would free it.
      Task.cancel(actor.task)
      _ = Task.await(actor.task)
      return error(e)
  end

  down: Channel[TaskDown] = Channel.new(1)
  Task.monitor(actor.task, down) do |notice| notice end
  watcher = Task.spawn(&Mailbox.watch, Watch(down: down, transport: transport, storage: storage, clock: clock))
  ok(Ref(actor: actor, watcher: watcher, ended: ended, uid: saved.uid))
end

## Gives a command, bytes that `apply` reads, to the group and waits until it is applied; the answer is what `apply`
## replied. On a follower that knows the leader the command goes to the leader (one hop) and the answer comes back;
## with no leader known it is `raft.not_leader` (also when the one it forwarded to was not the leader),
## `raft.too_large` when the entry could not be sent in a frame, `raft.unknown` when the leader was deposed first,
## `raft.timeout` when it took more than `timeout_ms` and `raft.closed` when the member ended. A command that timed
## out may still be applied later, and one that the caller repeats may be applied twice.
def command[S](member: Ref[S], bytes: Bytes, timeout_ms: Int = 5_000) -> Result[Bytes]
  answer = try asked(Actor.call(member.actor.address, timeout_ms) do |reply| Msg.Command(bytes, reply) end)
  answer
end

## Adds the member `name`, whose storage has the uid `uid` (`Raft.uid` of that member), to the group: the leader
## takes it as a `Promotable` that gets the log and is made a voter when it has caught up (`Status.members` shows it),
## and the call is answered when the change is committed and applied by this member. From any member: a follower that
## knows the leader forwards it, one hop. The member must be started with `join` and the uid of its storage. A name or
## uid that is not valid, or no uid, is `raft.argument`, and the name of a member of the group with another uid is
## `raft.already_member`. The same call again, as after a timeout, is ok when the record is there with this uid,
## once its entry is committed. `raft.change_not_permitted` when another change is not committed yet or the leader has
## not committed an entry of its term, and `raft.not_leader` with no leader known: nothing was done, ask again.
## `raft.unknown`, `raft.timeout`, `raft.closed` and `raft.unsupported_version` say that the change may have been
## done: ask again or read `Status.members`. `raft.too_large` is for an addition whose entry or snapshot does not fit a
## frame (nothing was done). An addition of a record that is there is answered as a read is (a majority confirms that
## the leader still leads), so a leader that was replaced and does not know it never says ok.
def add_member[S](member: Ref[S], name: String, uid: String, timeout_ms: Int = 5_000) -> Result[Void]
  edited(member, Types.Edit.Add(name, uid), timeout_ms)
end

## Removes the member `name` from the group, on the same terms as `add_member`. A name that the group has not is ok,
## so that the call again after a timeout does not look like a failure. The last voter cannot be removed
## (`raft.argument`). The leader may be removed, by itself or by another: it leads until the change is committed. The
## group needs a majority of the members that stay: a removal while another member is down can leave one that no
## change can commit, and the call times out.
def remove_member[S](member: Ref[S], name: String, timeout_ms: Int = 5_000) -> Result[Void]
  edited(member, Types.Edit.Remove(name), timeout_ms)
end

## A linearizable read: `read` applied to a state that has every command that was answered before the call. The
## leader confirms with a round of heartbeats that it still leads, and a follower asks the leader for the point to wait
## for in its own state. `raft.not_leader` when there is no leader or it changed on the way: ask again, a read has no
## effect.
def query[S, T](member: Ref[S], read: Fn[S, T], timeout_ms: Int = 5_000) -> Result[T]
  answer = try asked(
    Actor.call(member.actor.address, timeout_ms) do |reply: Actor.Reply[Result[S]]| Msg.Query(reply) end,
  )

  state = try answer
  ok(read.call(state))
end

## Reads the state of this member with `read`, whatever the member is: the state may be behind the group, so this is
## not a linearizable read.
def local_query[S, T](member: Ref[S], read: Fn[S, T], timeout_ms: Int = 5_000) -> Result[T]
  state = try asked(Actor.call(member.actor.address, timeout_ms) do |reply: Actor.Reply[S]| Msg.State(reply) end)
  ok(read.call(state))
end

## The leader that this member knows, itself included, or none while there is no one (an election is on).
def leader[S](member: Ref[S], timeout_ms: Int = 5_000) -> Result[Optional[String]]
  asked(Actor.call(member.actor.address, timeout_ms) do |reply| Msg.Leader(reply) end)
end

## The role, term, leader, commit index and applied index of this member now, whatever the member is.
def status[S](member: Ref[S], timeout_ms: Int = 5_000) -> Result[Types.Status]
  asked(Actor.call(member.actor.address, timeout_ms) do |reply| Msg.Status(reply) end)
end

## Ends the member after it handled what its inbox held, and waits until its address, its ticks and its storage are
## free. The callers that wait get `raft.closed`. An error is how the member ended if it did not stop (the crash of
## `apply`, kind `task.crashed`; or `raft.unsupported_version`), or `raft.timeout`.
def stop[S](member: Ref[S], timeout_ms: Int = 5_000) -> Result[Void]
  stopped = asked(Actor.stop(member.actor, timeout_ms))
  Task.await(member.watcher)
  case member.ended.get(ENDED)
    ok(text) -> error(text, kind: Types.UNSUPPORTED_VERSION)
    error(_) -> stopped
  end
end

private

# How many messages the inbox holds.
INBOX = 4_096
SEED_MAX = 2_147_483_647
# The ids of the calls that a member forwards, and of its reads, start at a random number on each start, so that an
# answer that comes late for a call of an earlier start matches none of this one.
ID_MAX = 4_611_686_018_427_387_904

def timer[S](clock: Ports.Clock) -> Optional[Actor.Timeout[Held[S]]]
  case clock.every_ms
    some(ms) ->
      some(Actor.Timeout(after_ms: ->(_held: Held[S]) { some(ms) }, handle: &beat, kind: Actor.TimeoutKind.Deadline))

    none -> none
  end
end

# The state machine starts from the snapshot that the storage holds, and the entries after it are applied as they are
# committed.
def started_state[S](machine: Ports.Machine[S], saved: Ports.Saved) -> Result[S]
  case saved.snapshot
    some(snapshot) -> machine.restore.call(snapshot.bytes, snapshot.machine_version)
    none -> ok(machine.init.call())
  end
end

def max(a: Int, b: Int) -> Int
  if a > b
    a
  else
    b
  end
end

def edited[S](member: Ref[S], edit: Types.Edit, timeout_ms: Int) -> Result[Void]
  try Types.check_edit(edit)
  answer = try asked(Actor.call(member.actor.address, timeout_ms) do |reply| Msg.Edit(edit, reply) end)
  _ = try answer
  ok()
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
  if Mailbox.counted?(message)
    held.clock.ended.call(Core.me(held.node))
  end

  step
end

def serve_or_end[S](held: Held[S], message: Msg[S]) -> Actor.Step[Held[S]]
  if held.lost.has_key?(LOST)
    Logger.err("raft: the member ends, a report of its storage was lost", {"member": Core.me(held.node)})
    Actor.done(held)
  elsif held.storage.failed.call()
    Logger.err("raft: the member ends, its storage failed", {"member": Core.me(held.node)})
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
    Msg.Command(bytes, reply) -> call_of(held, Rpc.Ask.Command(bytes), reply)
    Msg.Edit(edit, reply) -> call_of(held, Rpc.Ask.Edit(edit), reply)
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

# A command, or an edit of the members, whose caller waits in the table of the commands.
def call_of[S](held: Held[S], ask: Rpc.Ask, reply: Actor.Reply[Result[Bytes]]) -> Actor.Step[Held[S]]
  issued = Calls.issue(held.calls)
  waiting = held.with(calls: issued.calls, commands: held.commands.put(issued.id, reply))
  case Inbound.call(waiting, Calls.Who.Local(issued.id), ask)
    ok(next) -> Actor.continue(next)
    error(e) ->
      _ = Actor.reply(reply, error(e.message, kind: e.kind))
      failed(held, e)
  end
end

def query_of[S](held: Held[S], reply: Actor.Reply[Result[S]]) -> Actor.Step[Held[S]]
  issued = Calls.issue(held.calls)
  waiting = held.with(calls: issued.calls, queries: held.queries.put(issued.id, reply))
  case Inbound.call(waiting, Calls.Who.Local(issued.id), Rpc.Ask.Read)
    ok(next) -> Actor.continue(next)
    error(e) ->
      _ = Actor.reply(reply, error(e.message, kind: e.kind))
      failed(held, e)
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
  if e.kind == Types.UNSUPPORTED_VERSION
    held.ended.put(ENDED, e.message)
  end

  Actor.done(held)
end

def status_of[S](held: Held[S]) -> Types.Status = Core.status(held.node, held.applied, held.version)
