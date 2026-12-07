## The owner of a connection: an actor that holds its state and decides what every event means. It does no I/O: it
## puts frames in the channel of the writer and answers its callers. It is the child of the task that opened the
## connection, and the link task (which owns the socket) is its child, so the end of one is the end of the other.
##
## It never waits for the peer: a frame that does not fit in the channel of the writer, which holds 64, means the
## writer is stuck, and a stuck writer ends the connection by the time of its write. The heartbeat is the timeout of
## the actor: it runs when no message waits, so a session that is never idle (a flood of messages with no pause) sees
## its heartbeat and the time of a close late, which is a session that is the bottleneck of the connection anyway.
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
end

## An open connection. `notices` is the channel of its notices (`Types.Notice`), which holds the newest 16: a reader
## that is slow loses the oldest, never the end. Use it from any task; keep the task that opened it alive, since its
## end ends the connection.
struct Connection
  notices: Channel[Types.Notice]

  private

  address: Address[Msg]
  task: Task[Result[Void]]
end

## What the session is told. Internal.
enum Msg
  FromLink(Link.Event)
  LinkDown(TaskDown)
  Close(Channel[Result[Void]], Int) # the answer, and the deadline of the caller (monotonic ms)
end

## Opens a connection: starts the session, which starts the link, and waits until the connection is open. A failure is
## the error of the opening: the session is stopped before it returns.
def open(start: Start) -> Result[Connection]
  try check_timeout("connect_timeout_ms", start.connect_timeout_ms)
  try check_timeout("write_timeout_ms", start.write_timeout_ms)
  ready: Channel[Result[Void]] = Channel.new(1)
  notices: Channel[Types.Notice] = Channel.new(NOTICES)
  behaviour: Actor.Behaviour[State, Msg] = Actor.Behaviour(
    init: -> { begin(start, ready, notices) },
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
    ok(ok(_)) -> ok(Connection(notices: notices, address: session.address, task: session.task))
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
## and then closes the connection all the same.
def close(connection: Connection, timeout_ms: Int) -> Result[Void]
  try check_timeout("timeout_ms", timeout_ms)
  reply: Channel[Result[Void]] = Channel.new(2)
  Task.monitor(connection.task, reply) do |_down| ok() end
  deadline = Time.monotonic_ms() + timeout_ms
  case Actor.cast(connection.address, Msg.Close(reply, deadline))
    ok(_) -> nil
    error(_) -> return ok()
  end

  case reply.recv(timeout_ms)
    ok(answer) -> answer
    error(_) -> Errors.timeout("the broker did not answer connection.close in time")
  end
end

private

# The notices that wait for a reader.
NOTICES = 16
OPEN_GRACE_MS = 2_000
REPLY_SUCCESS = 200
COMMAND_INVALID = 503
UNEXPECTED_FRAME = 505
CHANNEL_ERROR = 504

# What the connection can send and read once it is open.
struct Wires
  tune: Types.Tune
  outbox: Channel[Bytes]
  beat: Heartbeat.State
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
  ready: Channel[Result[Void]]
  notices: Channel[Types.Notice]
  link: Task[Void]
  keeper: Task[Void]
  seen: ATS[String, Int]
  flush_ms: Int
end

def check_timeout(name: String, value: Int) -> Result[Void]
  return ok() if value > 0 and value <= MAX_TIMEOUT_MS

  Errors.argument("#{name} #{value} is not in 1 to #{MAX_TIMEOUT_MS}")
end

def begin(start: Start, ready: Channel[Result[Void]], notices: Channel[Types.Notice]) -> State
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
    link: link,
    keeper: keeper,
    seen: seen,
    flush_ms: start.write_timeout_ms,
  )
end

# The channel of the notices belongs to this task, a child of the session, so that it closes when the session ends in
# any way (a cancel, a crash or its own end), and the reader of the notices is never left waiting.
def own(notices: Channel[Types.Notice]) -> Void
  while true
    Task.sleep(MAX_TIMEOUT_MS)
  end
end

def handle(state: State, msg: Msg) -> Actor.Step[State]
  case msg
    Msg.FromLink(event) -> on_event(state, event)
    Msg.LinkDown(down) -> link_down(state, down)
    Msg.Close(reply, deadline) -> on_close(state, reply, deadline)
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
      _ = state.ready.send(ok(), 0)
      Actor.continue(state.with(phase: Phase.Open(Wires(tune: tune, outbox: outbox, beat: beat))))
    Link.Event.Failed(e) -> lost(state, e)
    Link.Event.Ended(e) -> lost(state, e)
    Link.Event.Command(_) -> Actor.continue(state)
    Link.Event.Other(_) -> Actor.continue(state)
  end
end

def while_open(state: State, wires: Wires, event: Link.Event) -> Actor.Step[State]
  case event
    Link.Event.Command(method) -> on_method(state, wires, method)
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
    _ -> told_why(state, wires, COMMAND_INVALID, "#{method.name} is not expected on an open connection")
  end
end

# No channel is open yet, so any frame of a channel is a channel error, and a header or a body on channel 0 is not
# expected.
def unexpected(state: State, wires: Wires, frame: Types.Frame) -> Actor.Step[State]
  if frame.channel == 0
    return told_why(state, wires, UNEXPECTED_FRAME, "a #{frame.kind.name} frame arrives on channel 0")
  end

  told_why(state, wires, CHANNEL_ERROR, "a frame arrives on channel #{frame.channel}, which is not open")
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
  goodbye = Types.Close(code: REPLY_SUCCESS, text: "Goodbye", class_id: 0, method_id: 0)
  case queue(wires, Types.Method.ConnectionClose(goodbye))
    ok(written) -> Actor.continue(state.with(phase: Phase.Closing(written, deadline, [reply])))
    error(e) -> closed_with(state, [reply], error(e))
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
  Actor.continue(state.with(phase: Phase.Draining(Time.monotonic_ms() + state.flush_ms, closers)))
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
    Phase.Open(_) -> notify(state.notices, Types.Notice.Closed(e))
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
  case Heartbeat.step(beat, now)
    Heartbeat.Action.Dead ->
      Errors.closed("the broker sent nothing for #{Heartbeat.MISSED_TIMEOUTS} heartbeat intervals")
    Heartbeat.Action.Send -> heartbeat(state, wires.with(beat: beat), now)
    Heartbeat.Action.Wait(_) -> ok(state.with(phase: Phase.Open(wires.with(beat: beat))))
    Heartbeat.Action.Off -> ok(state)
  end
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
    Phase.Open(wires) -> beat_wait(Heartbeat.step(refreshed(wires.beat, state.seen), now))
    Phase.Closing(_, deadline, _) -> some([deadline - now, 0].max.unwrap!)
    Phase.Draining(deadline, _) -> some([deadline - now, 0].max.unwrap!)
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
  case watch(state)
    ok(watched) -> Actor.continue(watched)
    error(e) -> lost(state, e)
  end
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
