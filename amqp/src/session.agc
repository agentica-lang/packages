## The owner of a connection: an actor that holds its state and decides what every event means. It does no I/O: it
## puts frames in the channel of the writer and answers its callers. It is the child of the task that opened the
## connection, and the link task (which owns the socket) is its child, so the end of one is the end of the other.
##
## It never waits for the peer: a frame that does not fit in the channel of the writer (the room is a budget of two
## frames for each channel and 64 of its own) means the writer is stuck, and a stuck writer ends the connection by the
## time of its write. The heartbeat and the time of a close are the timeout of the actor, which runs when no message
## waits, and they are also looked at before a message once their time came, so a flood of messages with no pause
## does not hide them.
##
## It also holds the channels (`Channels`, pure rules): a caller of `open_channel`, `call` or `close_channel` casts a
## message with its own reply channel and waits on it for its time; the session writes what the rules say and answers
## who they say. A caller that gives up closes its reply channel, so an answer that nobody takes is known: a channel
## that opened for such a caller is closed at once, and one that a cancelled caller never took is closed when
## `OPEN_TAKEN_MS` passed. Every caller that waits is answered when the connection ends, and the ones that the session
## could not answer (it was cancelled) find the end by themselves, since the channel of the notices closes in any end.
##
## A caller of `close` waits for its own time, on its own channel, and then leaves: what one caller gives up never stops
## the session or the others. The session waits for the most patient caller, and it answers all of them when it ends
## (a caller also watches the session, so one that ends with a `close` still in its inbox leaves the caller no worse).
##
## How a connection ends (the `Notice.Closed` error, when nobody called `close`):
## - the broker sent `connection.close`: answered with `close-ok`, and the error of its reply code;
## - the broker broke the protocol: told with a `connection.close` of the code, and an `amqp.protocol` error;
## - the socket ended, a write failed or the broker was silent for two heartbeat intervals: `amqp.closed.connection`.

import Actor from "std/actor"
import Channels from "channels"
import Errors from "errors"
import Failure from "failure"
import Handshake from "handshake"
import Heartbeat from "heartbeat"
import Link from "link"
import Methods from "methods"
import Types from "types"
import Wire from "wire"

# The most a time given by the caller may be: it is added to a clock.
MAX_TIMEOUT_MS = 3_600_000

## What a connection needs to open: where, how it opens, and the time of the opening and of each write.
struct Start
  host: String
  port: Int
  config: Handshake.Config
  connect_timeout_ms: Int
  write_timeout_ms: Int
  rpc_timeout_ms: Int
end

## An open connection. `notices` is the channel of its notices (`Types.Notice`), which holds the newest 16: a reader
## that is slow loses the oldest, never the end. Use it from any task; keep the task that opened it alive, since its
## end ends the connection.
struct Connection
  notices: Channel[Types.Notice]

  private

  address: Address[Msg]
  task: Task[Result[Void]]
  frame_max: Int
  rpc_timeout_ms: Int
  ended: ATS[String, Error]
end

## A channel of a connection. It is a handle: the state of the channel is the session's, so a channel that the broker
## closed, or that was closed here, answers every call with `amqp.closed.channel`, and the id that it had may belong to
## another channel by then without this handle reaching it.
struct Chan
  private

  connection: Connection
  id: Int
  serial: Int
end

## What the session is told. Internal.
enum Msg
  FromLink(Link.Event)
  LinkDown(TaskDown)
  Close(Channel[Result[Void]], Int) # the answer, and the deadline of the caller (monotonic ms)
  OpenChannel(Channel[Result[Channels.Reply]])
  Call(Int, Int, Channels.Call) # the id and the serial of the channel
  CloseChannel(Int, Int, Channel[Result[Channels.Reply]])
end

## Opens a connection: starts the session, which starts the link, and waits until the connection is open. A failure is
## the error of the opening: the session is stopped before it returns.
def open(start: Start) -> Result[Connection]
  try check_timeout("connect_timeout_ms", start.connect_timeout_ms)
  try check_timeout("write_timeout_ms", start.write_timeout_ms)
  try check_timeout("rpc_timeout_ms", start.rpc_timeout_ms)
  ready: Channel[Result[Types.Tune]] = Channel.new(1)
  notices: Channel[Types.Notice] = Channel.new(NOTICES)
  ended: ATS[String, Error] = ATS.new()
  behaviour: Actor.Behaviour[State, Msg] = Actor.Behaviour(
    init: -> { begin(start, ready, notices, ended) },
    handle: &handle,
    terminate: some(&terminate),
    timeout: some(Actor.Timeout(after_ms: &wait_ms, handle: &tick)),
  )

  session = Actor.start(behaviour)
  Task.monitor(session.task, ready) do |_down|
    error("amqp: the connection stopped while it opened", kind: Errors.CLOSED_CONNECTION)
  end

  opened = ready.recv(start.connect_timeout_ms + OPEN_GRACE_MS)
  case opened
    ok(ok(tune)) ->
      ok(
        Connection(
          notices: notices,
          address: session.address,
          task: session.task,
          frame_max: tune.frame_max,
          rpc_timeout_ms: start.rpc_timeout_ms,
          ended: ended,
        ),
      )
    ok(error(e)) ->
      Task.cancel(session.task)
      error(e)
    error(_) ->
      Task.cancel(session.task)
      Errors.timeout("the connection did not open in time")
  end
end

## Closes a connection: sends `connection.close` and waits at most `timeout_ms` for the broker's `close-ok`. A
## connection that is already closed, also one that ends while the call waits, is `ok`. A connection whose socket is
## gone when `close` is called, so that the broker cannot be told, is `amqp.closed.connection`. A broker that does not
## answer in time is `amqp.timeout` for this caller; the session goes on until the most patient caller has had its time,
## and then closes the connection all the same. A session that does not take the message in `timeout_ms` (its inbox is
## full) is `amqp.timeout` too, and nothing was closed.
def close(connection: Connection, timeout_ms: Int) -> Result[Void]
  try check_timeout("timeout_ms", timeout_ms)
  reply: Channel[Result[Void]] = Channel.new(2)
  Task.monitor(connection.task, reply) do |_down| ok() end
  deadline = Time.monotonic_ms() + timeout_ms
  case Actor.cast(connection.address, Msg.Close(reply, deadline), timeout_ms)
    ok(_) -> nil
    error(_) if Time.monotonic_ms() >= deadline ->
      return Errors.timeout("the connection did not take the close in time")
    error(_) -> return ok()
  end

  case reply.recv([deadline - Time.monotonic_ms(), 1].max.unwrap!)
    ok(answer) -> answer
    error(_) -> Errors.timeout("the broker did not answer connection.close in time")
  end
end

## Opens a channel: the lowest free id of the connection. `amqp.limit` when there is none, `amqp.timeout` when the
## broker does not answer in the `rpc_timeout_ms` of the connection, and the error of the end of the connection when it
## ends.
def open_channel(connection: Connection) -> Result[Chan]
  reply: Channel[Result[Channels.Reply]] = Channel.new(1)
  deadline = Time.monotonic_ms() + connection.rpc_timeout_ms
  try send(connection, Msg.OpenChannel(reply), deadline)
  case try await(connection, reply, deadline)
    Channels.Reply.Opened(id, serial) -> ok(Chan(connection: connection, id: id, serial: serial))
    Channels.Reply.Answered(method) -> Errors.protocol("#{method.name} answers a channel.open")
  end
end

## One call on a channel: the request is sent when the channel has none in flight (else after the calls before it) and
## the answer of the broker is returned. The frame is made here, so a request that cannot be written is `amqp.argument`
## or `amqp.too_large` with nothing sent. A channel that is closed, or that closes before the answer, fails the call
## with `amqp.closed.channel` (or the kind of the reply code of the broker), a connection that ends with the error of
## its end, and a broker that does not answer in the `rpc_timeout_ms` with `amqp.timeout`: the call then stays in
## flight, so the calls behind it wait for its late answer.
## The caller waits until the `deadline` of the call (one value for both), so a call that the caller left is the one
## that the channel drops when it still waits behind another.
def call(chan: Chan, request: Types.Method) -> Result[Types.Method]
  frame = try Methods.frame(chan.id, request, chan.connection.frame_max)
  reply: Channel[Result[Channels.Reply]] = Channel.new(1)
  deadline = Time.monotonic_ms() + chan.connection.rpc_timeout_ms
  made = Channels.Call(request: request, frame: frame, reply: reply, deadline: deadline)
  try send(chan.connection, Msg.Call(chan.id, chan.serial, made), deadline)
  case try await(chan.connection, reply, deadline)
    Channels.Reply.Answered(method) -> ok(method)
    Channels.Reply.Opened(_, _) -> Errors.protocol("a channel.open-ok answers #{request.name}")
  end
end

## Closes a channel: `channel.close` goes out and the call ends at `close-ok`, when the id is free again. A channel
## that is closed or closing, and a connection that is closed, have nothing to close: `ok`. The calls that wait on the
## channel fail with `amqp.closed.channel`.
def close_channel(chan: Chan) -> Result[Void]
  reply: Channel[Result[Channels.Reply]] = Channel.new(1)
  deadline = Time.monotonic_ms() + chan.connection.rpc_timeout_ms
  case send(chan.connection, Msg.CloseChannel(chan.id, chan.serial, reply), deadline)
    ok(_) -> nil
    error(e) if e.is_a?(Errors.TIMEOUT) -> return error(e)
    error(_) -> return ok()
  end

  case await(chan.connection, reply, deadline)
    ok(_) -> ok()
    error(e) if e.is_a?(Errors.TIMEOUT) -> error(e)
    error(_) -> ok()
  end
end

private

# The notices that wait for a reader.
NOTICES = 16
OPEN_GRACE_MS = 2_000
REPLY_SUCCESS = 200
# How often a caller that waits for the session looks whether it is still there.
WATCH_MS = 500
# How long a caller has to take the channel that opened for it: its task is waiting for the answer, so it takes it at
# once, and a channel that is still not taken then belongs to a caller that was cancelled.
OPEN_TAKEN_MS = 500
# The key of the error that ended a connection, in the table that its callers read.
ENDED = "ended"

# What the connection can send and read once it is open.
struct Wires
  tune: Types.Tune
  outbox: Channel[Bytes]
  beat: Heartbeat.State
  channels: Channels.State
  handed: List[Handed]
end

# A channel that was given to a caller, and the reply channel where the caller finds it: the caller takes it at once,
# so one that is still there at `due` was left by a caller that is gone.
struct Handed
  reply: Channel[Result[Channels.Reply]]
  id: Int
  serial: Int
  due: Int
end

# What came of the answers: the channels that nobody could take, and the ones that were given.
struct Given
  unread: List[Channels.Reply]
  handed: List[Handed]
end

# `Draining` is the end of a connection whose last frame (`connection.close` or its answer) is queued: the writer sends
# it and closes the socket, which ends the link (it tells its end once, so the link returning is the end of the drain
# when the end was told before). The time is the deadline of the last frame. A caller of `close` that comes while the
# connection drains has nothing to wait for: it is answered at once.
enum Phase
  Opening
  Open(Wires)
  # The time is the latest that a caller of `close` waits until.
  Closing(Wires, Int, List[Channel[Result[Void]]])
  Draining(Int, List[Channel[Result[Void]]])
end

struct State
  phase: Phase
  ready: Channel[Result[Types.Tune]]
  notices: Channel[Types.Notice]
  ended: ATS[String, Error]
  link: Task[Void]
  keeper: Task[Void]
  seen: ATS[String, Int]
  flush_ms: Int
  due_ms: Int
end

def check_timeout(name: String, value: Int) -> Result[Void]
  return ok() if value > 0 and value <= MAX_TIMEOUT_MS

  Errors.argument("#{name} #{value} is not in 1 to #{MAX_TIMEOUT_MS}")
end

def begin(
  start: Start,
  ready: Channel[Result[Types.Tune]],
  notices: Channel[Types.Notice],
  ended: ATS[String, Error],
) -> State
  inbox: Channel[Msg] = Actor.inbox
  address = inbox.address
  seen = Link.new_seen()
  dial = Link.Dial(
    host: start.host,
    port: start.port,
    config: start.config,
    connect_timeout_ms: start.connect_timeout_ms,
    write_timeout_ms: start.write_timeout_ms,
    seen: seen,
    report: ->(event) { Actor.cast(address, Msg.FromLink(event)) },
  )

  link = Task.spawn(&Link.run, dial)
  Task.monitor(link, inbox) do |down| Msg.LinkDown(down) end
  keeper = Task.spawn_owning(&own, notices)

  State(
    phase: Phase.Opening,
    ready: ready,
    notices: notices,
    ended: ended,
    link: link,
    keeper: keeper,
    seen: seen,
    flush_ms: start.write_timeout_ms,
    due_ms: 0,
  )
end

# The channel of the notices belongs to this task, a child of the session, so that it closes when the session ends in
# any way (a cancel, a crash or its own end), and the reader of the notices is never left waiting.
def own(notices: Channel[Types.Notice]) -> Void
  while true
    Task.sleep(MAX_TIMEOUT_MS)
  end
end

# The heartbeat, the time of a close and the channels that nobody took are looked at before a message when their time
# came, since the timeout of the actor runs only when no message waits.
def handle(state: State, msg: Msg) -> Actor.Step[State]
  return dispatch(state, msg) if Time.monotonic_ms() < state.due_ms

  case watched(state)
    ok(next) -> dispatch(next, msg)
    error(e) -> lost(state, e)
  end
end

def dispatch(state: State, msg: Msg) -> Actor.Step[State]
  case msg
    Msg.FromLink(event) -> on_event(state, event)
    Msg.LinkDown(down) -> link_down(state, down)
    Msg.Close(reply, deadline) -> on_close(state, reply, deadline)
    Msg.OpenChannel(reply) ->
      with_channels(state, reply, ->(channels: Channels.State) { Channels.open(channels, reply) })
    Msg.Call(id, serial, call) ->
      with_channels(
        state,
        call.reply,
        ->(channels: Channels.State) { Channels.call(channels, id, serial, call, Time.monotonic_ms()) },
      )
    Msg.CloseChannel(id, serial, reply) ->
      with_channels(state, reply, ->(channels: Channels.State) { Channels.close(channels, id, serial, some(reply)) })
  end
end

# The link returns after it told its end (once) and the writer is done, so for a connection that is draining it is the
# end of the last frame going out.
def link_down(state: State, down: TaskDown) -> Actor.Step[State]
  case state.phase
    Phase.Draining(_, closers) -> closed_clean(state, closers)
    _ -> lost_by(state, link_lost(down))
  end
end

def link_lost(down: TaskDown) -> Result[Void]
  how = case down.reason
    TaskExit.Ok -> "the link task returned"
    TaskExit.Cancelled -> "the link task was cancelled"
    TaskExit.Crashed -> "the link task crashed with #{down.code}: #{Errors.printable(down.message)}"
  end

  cause: Result[Void] = error(how, kind: "task.down")
  case cause
    error(e) -> Errors.closed_by("the link task stopped", e)
    ok(_) -> Errors.closed("the link task stopped")
  end
end

def on_event(state: State, event: Link.Event) -> Actor.Step[State]
  case state.phase
    Phase.Opening -> while_opening(state, event)
    Phase.Open(wires) -> while_open(state, wires, event)
    Phase.Closing(wires, _, closers) -> while_closing(state, wires, closers, event)
    Phase.Draining(_, closers) -> while_draining(state, closers, event)
  end
end

def while_opening(state: State, event: Link.Event) -> Actor.Step[State]
  case event
    Link.Event.Opened(tune, outbox) ->
      beat = Heartbeat.start(tune.heartbeat, Time.monotonic_ms())
      _ = state.ready.send(ok(tune), 0)
      channels = Channels.new(Link.channel_limit(tune), tune.frame_max)
      wires = Wires(tune: tune, outbox: outbox, beat: beat, channels: channels, handed: [])
      Actor.continue(state.with(phase: Phase.Open(wires), due_ms: 0))
    Link.Event.Failed(e) -> lost(state, e)
    Link.Event.Ended(e) -> lost(state, e)
    Link.Event.Command(_) -> Actor.continue(state)
    Link.Event.ChannelMethod(_, _) -> Actor.continue(state)
    Link.Event.Other(_) -> Actor.continue(state)
  end
end

def while_open(state: State, wires: Wires, event: Link.Event) -> Actor.Step[State]
  case event
    Link.Event.Command(method) -> on_method(state, wires, method)
    Link.Event.ChannelMethod(id, method) -> on_channel_method(state, wires, id, method)
    Link.Event.Other(frame) -> unexpected(state, wires, frame)
    Link.Event.Ended(e) -> told_if_protocol(state, wires, e)
    Link.Event.Opened(_, _) -> Actor.continue(state)
    Link.Event.Failed(_) -> Actor.continue(state)
  end
end

# Once `connection.close` is sent, everything but its answer, and the close of the broker that crosses it, is ignored.
def while_closing(
  state: State,
  wires: Wires,
  closers: List[Channel[Result[Void]]],
  event: Link.Event,
) -> Actor.Step[State]
  case event
    Link.Event.Command(Types.Method.ConnectionCloseOk) -> closed_clean(state, closers)
    Link.Event.Command(Types.Method.ConnectionClose(_)) ->
      _ = queue(wires, Types.Method.ConnectionCloseOk)
      drain(state, wires, closers)
    Link.Event.Ended(_) -> closed_clean(state, closers)
    Link.Event.Command(_) -> Actor.continue(state)
    Link.Event.ChannelMethod(_, _) -> Actor.continue(state)
    Link.Event.Other(_) -> Actor.continue(state)
    Link.Event.Opened(_, _) -> Actor.continue(state)
    Link.Event.Failed(_) -> Actor.continue(state)
  end
end

# The last frame is queued: nothing more is written, and the connection ends when the socket does (`Ended`, if the link
# has not told it yet) or when the link returns (`LinkDown`).
def while_draining(state: State, closers: List[Channel[Result[Void]]], event: Link.Event) -> Actor.Step[State]
  case event
    Link.Event.Ended(_) -> closed_clean(state, closers)
    Link.Event.Command(_) -> Actor.continue(state)
    Link.Event.ChannelMethod(_, _) -> Actor.continue(state)
    Link.Event.Other(_) -> Actor.continue(state)
    Link.Event.Opened(_, _) -> Actor.continue(state)
    Link.Event.Failed(_) -> Actor.continue(state)
  end
end

def on_method(state: State, wires: Wires, method: Types.Method) -> Actor.Step[State]
  case method
    Types.Method.ConnectionClose(close) -> closed_by_broker(state, wires, close)
    Types.Method.ConnectionBlocked(reason) ->
      notify(state.notices, Types.Notice.Blocked(Errors.printable(reason)))
      Actor.continue(state)
    Types.Method.ConnectionUnblocked ->
      notify(state.notices, Types.Notice.Unblocked)
      Actor.continue(state)
    _ -> told_why(state, wires, Errors.COMMAND_INVALID, "#{method.name} is not expected on an open connection")
  end
end

# A header or a body is content, which no call of this version waits for: it is out of turn on any channel, and on one
# that is not open it is also a channel that does not exist.
def unexpected(state: State, wires: Wires, frame: Types.Frame) -> Actor.Step[State]
  if frame.channel == 0 or Channels.open?(wires.channels, frame.channel)
    return told_why(
      state,
      wires,
      Errors.UNEXPECTED_FRAME,
      "a #{frame.kind.name} frame arrives on channel #{frame.channel}, where none is expected",
    )
  end

  told_why(state, wires, Errors.CHANNEL_ERROR, "a frame arrives on channel #{frame.channel}, which is not open")
end

def on_channel_method(state: State, wires: Wires, id: Int, method: Types.Method) -> Actor.Step[State]
  case Channels.on_method(wires.channels, id, method, Time.monotonic_ms())
    ok(step) -> apply(state, wires, step)
    error(e) -> told_if_protocol(state, wires, e)
  end
end

# What the rules of the channels decided for a message of a caller: the frames are written and the callers answered. A
# connection that is not open refuses it.
def with_channels(
  state: State,
  reply: Channel[Result[Channels.Reply]],
  decide: Fn[Channels.State, Channels.Step],
) -> Actor.Step[State]
  case state.phase
    Phase.Open(wires) -> apply(state, wires, decide.call(wires.channels))
    _ ->
      refused: Result[Channels.Reply] = ending(state.ended, "the connection is closing")
      _ = Actor.reply(reply, refused)
      Actor.continue(state)
  end
end

# A channel that a caller opened and gave up on before `open-ok` is closed at once, or its id would be lost. A write
# that fails because the writer ended is not the end yet: the link tells it when it has read what the broker said.
def apply(state: State, wires: Wires, step: Channels.Step) -> Actor.Step[State]
  channels = step.state
  frames = step.frames
  given = give(step.answers)
  for unread in given.unread
    case unread
      Channels.Reply.Opened(id, serial) ->
        abandoned = Channels.close(channels, id, serial, none)
        channels = abandoned.state
        frames = frames + abandoned.frames
      Channels.Reply.Answered(_) -> nil
    end
  end

  wired = wires.with(channels: channels, handed: wires.handed + given.handed)
  case flush(state, wired, frames)
    ok(next) -> Actor.continue(next)
    error(e) -> lost(state.with(phase: Phase.Open(wired)), e)
  end
end

# The frames are written. A queue that is closed is a writer that ended: the state is kept, as for a heartbeat, and the
# end comes from the link with what the broker said before it closed.
def flush(state: State, wired: Wires, frames: List[Bytes]) -> Result[State]
  case write_frames(wired, frames)
    ok(written) -> ok(state.with(phase: Phase.Open(written)))
    error(e) ->
      return error(e) if not wired.outbox.closed?

      ok(state.with(phase: Phase.Open(wired)))
  end
end

# The answers go to their callers. A channel that opened and that nobody takes (the caller gave up) is returned to be
# closed; one that a caller takes is kept until `OPEN_TAKEN_MS` has passed, to know that the caller did take it.
def give(answers: List[Channels.Answer]) -> Given
  unread: List[Channels.Reply] = []
  handed: List[Handed] = []
  due = Time.monotonic_ms() + OPEN_TAKEN_MS
  for answer in answers
    taken = Actor.reply(answer.to, answer.outcome)
    case answer.outcome
      ok(Channels.Reply.Opened(id, serial)) if taken ->
        handed = handed.push(Handed(reply: answer.to, id: id, serial: serial, due: due))
      ok(Channels.Reply.Opened(id, serial)) -> unread = unread.push(Channels.Reply.Opened(id, serial))
      _ -> nil
    end
  end

  Given(unread: unread, handed: handed)
end

def fail_channels(wires: Wires, e: Error) -> Void
  _ = give(Channels.fail_all(wires.channels, e).answers)
end

def write_frames(wires: Wires, frames: List[Bytes]) -> Result[Wires]
  written = wires
  for frame in frames
    written = try write(written, frame)
  end

  ok(written)
end

# The broker closed: `close-ok`, the error of its reply code as the notice, and the writer sends what is queued.
def closed_by_broker(state: State, wires: Wires, close: Types.Close) -> Actor.Step[State]
  why: Result[Void] = Failure.of_close(close, Failure.Scope.Connection)
  answered = queue(wires, Types.Method.ConnectionCloseOk)
  case why
    error(e) -> ended_flushed(state, wires, e)
    ok(_) -> Actor.continue(written(state, answered))
  end
end

# The broker broke the protocol: it is told with the reply code (`connection.close`), then the writer sends what is
# queued and the socket closes.
def told_why(state: State, wires: Wires, code: Int, text: String) -> Actor.Step[State]
  why: Result[Void] = error("amqp: #{text}", kind: Errors.PROTOCOL, code: code)
  case why
    error(e) -> told(state, wires, e, code, text)
    ok(_) -> Actor.continue(state)
  end
end

def told_if_protocol(state: State, wires: Wires, e: Error) -> Actor.Step[State]
  case e.code
    some(code) if e.is_a?(Errors.PROTOCOL) -> told(state, wires, e, code, e.message)
    _ -> lost(state, e)
  end
end

def told(state: State, wires: Wires, e: Error, code: Int, text: String) -> Actor.Step[State]
  shown = Errors.reply_text(text)
  _ = queue(wires, Types.Method.ConnectionClose(Types.Close(code: code, text: shown, class_id: 0, method_id: 0)))
  ended_flushed(state, wires, e)
end

def on_close(state: State, reply: Channel[Result[Void]], deadline: Int) -> Actor.Step[State]
  case state.phase
    Phase.Opening ->
      _ = Actor.reply(reply, ok())
      Actor.continue(state)
    Phase.Open(wires) -> begin_close(state, wires, reply, deadline)
    Phase.Closing(wires, current, closers) ->
      later = [current, deadline].max.unwrap!
      Actor.continue(state.with(phase: Phase.Closing(wires, later, closers.push(reply))))
    Phase.Draining(_, _) ->
      _ = Actor.reply(reply, ok())
      Actor.continue(state)
  end
end

def begin_close(state: State, wires: Wires, reply: Channel[Result[Void]], deadline: Int) -> Actor.Step[State]
  fail_closing(wires)
  goodbye = Types.Close(code: REPLY_SUCCESS, text: "Goodbye", class_id: 0, method_id: 0)
  case queue(wires, Types.Method.ConnectionClose(goodbye))
    ok(written) -> Actor.continue(state.with(phase: Phase.Closing(written, deadline, [reply]), due_ms: 0))
    error(e) -> closed_with(state, [reply], error(e))
  end
end

def fail_closing(wires: Wires) -> Void
  closing: Result[Void] = Errors.closed("the connection is closing")
  case closing
    error(e) -> fail_channels(wires, e)
    ok(_) -> nil
  end
end

# The close that the caller asked for is over, and the link is stopped.
def closed_clean(state: State, closers: List[Channel[Result[Void]]]) -> Actor.Step[State]
  closed_with(state, closers, ok())
end

# The same, with the answer for the callers of `close`: an error when the broker could not be told.
def closed_with(state: State, closers: List[Channel[Result[Void]]], outcome: Result[Void]) -> Actor.Step[State]
  answer(closers, outcome)
  stop_tasks(state)
  Actor.done(state)
end

# The connection ended without a call to `close`: the link is stopped (the socket is closed).
def lost(state: State, e: Error) -> Actor.Step[State]
  conclude(state, e)
  stop_tasks(state)
  Actor.done(state)
end

def lost_by(state: State, why: Result[Void]) -> Actor.Step[State]
  case why
    error(e) -> lost(state, e)
    ok(_) -> Actor.continue(state)
  end
end

# The same, when the last frame is queued and must go out first: the writer closes the socket once it has written it.
def ended_flushed(state: State, wires: Wires, e: Error) -> Actor.Step[State]
  conclude(state, e)
  drain(state, wires, [])
end

def drain(state: State, wires: Wires, closers: List[Channel[Result[Void]]]) -> Actor.Step[State]
  wires.outbox.close
  draining = Phase.Draining(Time.monotonic_ms() + state.flush_ms, closers)
  Actor.continue(state.with(phase: draining, due_ms: 0))
end

def stop_tasks(state: State) -> Void
  Task.cancel(state.link)
  Task.cancel(state.keeper)
end

# Tells who is waiting what came of it: the call to `connect` (an error), the owner (`Notice.Closed`), or the callers
# of `close`, who asked for the end and get an error only when the broker did not answer in time.
def conclude(state: State, e: Error) -> Void
  case state.phase
    Phase.Opening -> _ = state.ready.send(error(e), 0)
    Phase.Open(wires) ->
      state.ended.put(ENDED, e)
      notify(state.notices, Types.Notice.Closed(e))
      fail_channels(wires, e)
    Phase.Closing(_, _, closers) -> answer(closers, closing_outcome(e))
    Phase.Draining(_, closers) -> answer(closers, ok())
  end
end

def closing_outcome(e: Error) -> Result[Void]
  return error(e) if e.is_a?(Errors.TIMEOUT)

  ok()
end

def answer(closers: List[Channel[Result[Void]]], outcome: Result[Void]) -> Void
  for reply in closers
    _ = Actor.reply(reply, outcome)
  end
end

# A notice that does not fit pushes out the oldest, so the end is never lost to a reader that is slow.
def notify(notices: Channel[Types.Notice], notice: Types.Notice) -> Void
  return if notices.send(notice, 0).ok?

  _ = notices.recv(0)
  _ = notices.send(notice, 0)
end

# A frame that is queued waits for the writer. A queue that is full or closed says the writer is gone or stuck.
# Any frame
# counts for the heartbeat, so the wires that come back have the time of this write.
def queue(wires: Wires, method: Types.Method) -> Result[Wires]
  write(wires, try Methods.frame(0, method, wires.tune.frame_max))
end

def write(wires: Wires, frame: Bytes) -> Result[Wires]
  case wires.outbox.send(frame, 0)
    ok(_) -> ok(wires.with(beat: Heartbeat.sent(wires.beat, Time.monotonic_ms())))
    error(e) -> Errors.closed_by("the connection cannot be written", e)
  end
end

# The state after a frame that was queued while the connection is open: the time of the write is kept.
def written(state: State, queued: Result[Wires]) -> State
  case state.phase
    Phase.Open(_) ->
      case queued
        ok(wires) -> state.with(phase: Phase.Open(wires))
        error(_) -> state
      end

    _ -> state
  end
end

# The heartbeat: a frame when nothing was written for half of the timeout. A broker that was silent for two timeouts is
# an error. Every chunk that the link read counts, so the state is refreshed first.
def watch(state: State) -> Result[State]
  case state.phase
    Phase.Open(wires) -> watch_open(state, wires)
    Phase.Closing(_, deadline, _) ->
      return Errors.timeout("the broker did not answer connection.close in time") if Time.monotonic_ms() >= deadline

      ok(state)
    Phase.Draining(deadline, _) ->
      return Errors.timeout("the last frame was not written in time") if Time.monotonic_ms() >= deadline

      ok(state)
    Phase.Opening -> ok(state)
  end
end

def watch_open(state: State, wires: Wires) -> Result[State]
  now = Time.monotonic_ms()
  beat = refreshed(wires.beat, state.seen)
  beating = try beat_step(state, wires.with(beat: beat), now)
  release_untaken(beating, now)
end

def beat_step(state: State, wires: Wires, now: Int) -> Result[State]
  case Heartbeat.step(wires.beat, now)
    Heartbeat.Action.Dead ->
      Errors.closed("the broker sent nothing for #{Heartbeat.MISSED_TIMEOUTS} heartbeat intervals")
    Heartbeat.Action.Send -> heartbeat(state, wires, now)
    Heartbeat.Action.Wait(_) -> ok(state.with(phase: Phase.Open(wires)))
    Heartbeat.Action.Off -> ok(state)
  end
end

# A channel that opened for a caller and was not taken when its time came belongs to a caller that was cancelled: it is
# closed, so its id is free again.
def release_untaken(state: State, now: Int) -> Result[State]
  case state.phase
    Phase.Open(wires) -> release_handed(state, wires, now)
    _ -> ok(state)
  end
end

def release_handed(state: State, wires: Wires, now: Int) -> Result[State]
  channels = wires.channels
  frames: List[Bytes] = []
  for handed in wires.handed.select { |each| each.due <= now and not each.reply.empty? }
    left = Channels.close(channels, handed.id, handed.serial, none)
    channels = left.state
    frames = frames + left.frames
  end

  kept = wires.handed.select { |each| each.due > now }
  flush(state, wires.with(channels: channels, handed: kept), frames)
end

# A heartbeat that does not fit is a writer that is stuck: the connection ends. One that cannot be queued because the
# channel of the writer is closed is a writer that ended: the link tells the end when it has read the socket to
# its end,
# so what the broker said just before it closed (a `connection.close`) is not lost to this error. The time of the
# try is
# kept, so that it is not tried again at once.
def heartbeat(state: State, wires: Wires, now: Int) -> Result[State]
  case write(wires, heartbeat_frame())
    ok(written) -> ok(state.with(phase: Phase.Open(written)))
    error(e) ->
      return error(e) if not wires.outbox.closed?

      tried = Heartbeat.sent(wires.beat, now)
      ok(state.with(phase: Phase.Open(wires.with(beat: tried))))
  end
end

def refreshed(beat: Heartbeat.State, seen: ATS[String, Int]) -> Heartbeat.State
  last = Link.last_read(seen, beat.last_received_ms)
  return beat if last <= beat.last_received_ms

  Heartbeat.received(beat, last)
end

def heartbeat_frame() -> Bytes
  Wire.encode(Types.Frame(kind: Types.FrameKind.Heartbeat, channel: 0, payload: "".bytes), Types.MIN_FRAME_MAX).unwrap!
end

# The timeout of the actor: no limit while the connection opens (the link has its deadline), the heartbeat while it is
# open, and the time left to answer while it closes.
def wait_ms(state: State) -> Optional[Int]
  now = Time.monotonic_ms()
  case state.phase
    Phase.Opening -> none
    Phase.Open(wires) ->
      sooner(beat_wait(Heartbeat.step(refreshed(wires.beat, state.seen), now)), handed_wait(wires, now))
    Phase.Closing(_, deadline, _) -> some([deadline - now, 0].max.unwrap!)
    Phase.Draining(deadline, _) -> some([deadline - now, 0].max.unwrap!)
  end
end

# The time left until the earliest of the channels that were given to a caller is looked at.
def handed_wait(wires: Wires, now: Int) -> Optional[Int]
  earliest = wires.handed.map { |handed| handed.due }.min
  earliest.map { |due| [due - now, 0].max.unwrap! }
end

def sooner(a: Optional[Int], b: Optional[Int]) -> Optional[Int]
  case a
    some(x) -> some(b.map { |y| [x, y].min.unwrap! }.unwrap_or(x))
    none -> b
  end
end

def beat_wait(action: Heartbeat.Action) -> Optional[Int]
  case action
    Heartbeat.Action.Wait(ms) -> some(ms)
    Heartbeat.Action.Off -> none
    Heartbeat.Action.Send -> some(0)
    Heartbeat.Action.Dead -> some(0)
  end
end

def tick(state: State) -> Actor.Step[State]
  case watched(state)
    ok(next) -> Actor.continue(next)
    error(e) -> lost(state, e)
  end
end

# The watch, and the time for the next one: a message looks at it before it is handled.
def watched(state: State) -> Result[State]
  next = try watch(state)
  later = case wait_ms(next)
    some(ms) -> Time.monotonic_ms() + ms
    none -> Time.monotonic_ms() + MAX_TIMEOUT_MS
  end

  ok(next.with(due_ms: later))
end

def terminate(state: State) -> Void
  state.notices.close
  case state.phase
    Phase.Open(wires) -> wires.outbox.close
    Phase.Closing(wires, _, _) -> wires.outbox.close
    Phase.Draining(_, _) -> nil
    Phase.Opening -> nil
  end
end

def send(connection: Connection, msg: Msg, deadline: Int) -> Result[Void]
  left = deadline - Time.monotonic_ms()
  return Errors.timeout("the call did not start in time") if left <= 0

  case Actor.cast(connection.address, msg, left)
    ok(_) -> ok()
    error(_) if Time.monotonic_ms() >= deadline -> Errors.timeout("the connection did not take the call in time")
    error(_) -> gone(connection)
  end
end

# The answer of the session. The session answers every caller that waits when it ends in a way that it can, and the
# channel of the notices closes when it ends in any way, so a caller looks at that channel between the slices of its
# wait: a monitor of the session for each call cannot be taken away and would stay for the life of the connection. A
# caller that gives up closes its channel, so the session knows that nobody reads the answer.
def await(connection: Connection, reply: Channel[Result[Channels.Reply]], deadline: Int) -> Result[Channels.Reply]
  while true
    left = deadline - Time.monotonic_ms()
    return at_deadline(reply) if left <= 0

    case reply.recv([left, WATCH_MS].min.unwrap!)
      ok(outcome) -> return outcome
      error(_) if connection.notices.closed? or reply.closed? ->
        # An answer may have come together with the end.
        case reply.recv(0)
          ok(outcome) -> return outcome
          error(_) ->
            reply.close
            return gone(connection)
        end

      error(_) -> nil
    end
  end

  Errors.timeout("the broker did not answer in time")
end

# The time is up. An answer that came together with it is returned (a channel that opened is not left to nobody), and
# the reply channel is closed first, so the session knows that a later answer is not taken.
def at_deadline(reply: Channel[Result[Channels.Reply]]) -> Result[Channels.Reply]
  reply.close
  case reply.recv(0)
    ok(outcome) -> outcome
    error(_) -> Errors.timeout("the broker did not answer in time")
  end
end

# The connection ended: with the error that ended it (its reply code is the code), or with none when the caller
# closed it.
def gone[T](connection: Connection) -> Result[T] = ending(connection.ended, "the connection is closed")

def ending[T](ended: ATS[String, Error], message: String) -> Result[T]
  case ended.get(ENDED)
    ok(e) -> Errors.ended(e)
    error(_) -> Errors.closed(message)
  end
end
