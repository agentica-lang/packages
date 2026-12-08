## The owner of a connection: an actor that holds its state and decides what every event means. It does no I/O: it
## puts frames in the channel of the writer and answers its callers. It is the child of the task that opened the
## connection, and the link task (which owns the socket) is its child, so the end of one is the end of the other.
##
## It never waits for the peer: a frame that does not fit in the channel of the writer (the room is a budget of two
## frames for each channel and 64 of its own) means the writer is stuck, and a stuck writer ends the connection by the
## time of its write. The heartbeat and the time of a close are the deadline of the actor, which runs when it comes
## whatever the messages that wait, so a flood of messages with no pause does not hide them.
##
## It also holds the channels (`Channels`, pure rules): a caller of `open_channel`, `call`, `close_channel` or `close`
## sends a request with `Actor.send`, and waits for the answer for its time. The session writes what the rules say and
## answers who they say with `Actor.reply`, which is false for a caller that gave up or ended: a channel that opened
## for such a caller is closed at once, so its id is free again. (A caller that ends in the moment between the answer
## and its read leaves the channel open until the connection ends.) Every caller that waits is answered when the
## connection ends, and the ones that the session could not answer (it was cancelled) find the end by themselves within
## half a second, since the channel of the notices closes in any end.
##
## The inbox of the session holds 1024 messages (the default of `std/actor`), which the callers and the link share. A
## task that calls has one request in it and the session takes them in microseconds, so it fills only when more than a
## thousand tasks call at the same moment and the session does not drain it: a caller that cannot send in its time gets
## `amqp.timeout`, and the link, which waits 5 seconds for room, ends the connection when the session takes nothing for
## that long (`amqp.closed.connection`, "the session does not take frames").
##
## A caller of `close` waits for its own time and then leaves: what one caller gives up never stops the session or the
## others. The session waits for the most patient caller, and it answers all of them when it ends.
##
## How a connection ends (the `Notice.Closed` error, when nobody called `close`):
## - the broker sent `connection.close`: answered with `close-ok`, and the error of its reply code;
## - the broker broke the protocol: told with a `connection.close` of the code, and an `amqp.protocol` error;
## - the socket ended, a write failed or the broker was silent for two heartbeat intervals: `amqp.closed.connection`.

import Actor from "std/actor"
import Channels from "../channels/channels"
import Confirms from "../channels/confirms"
import Content from "../protocol/content"
import Errors from "../errors"
import Failure from "../protocol/failure"
import Handshake from "../connection/handshake"
import Heartbeat from "../connection/heartbeat"
import Link from "link"
import Methods from "../protocol/methods"
import Request from "request"
import Frames from "../protocol/frames"
import Connect from "../connect"
import Wire from "../protocol/wire"

# The most a time given by the caller may be: it is added to a clock.
MAX_TIMEOUT_MS = 3_600_000
## The time that a wait for a confirm takes when the caller gives none: a confirm is not an RPC of the connection, so
## it has a time of its own and not the `rpc_timeout_ms`.
CONFIRM_WAIT_MS = 30_000

## What a connection needs to open: where, how it opens, and the time of the opening and of each write.
struct Start
  host: String
  port: Int
  config: Handshake.Config
  connect_timeout_ms: Int
  write_timeout_ms: Int
  rpc_timeout_ms: Int
  max_body: Int = Content.MAX_BODY
  room_bytes: Int = 8_388_608
  room_items: Int = Link.PUBLISH_ITEMS
end

## An open connection. `notices` is the channel of its notices (`Connect.Notice`), which holds the newest 16: a reader
## that is slow loses the oldest, never the end. Use it from any task; keep the task that opened it alive, since its
## end ends the connection.
struct Connection
  notices: Channel[Connect.Notice]

  private

  callee: Request.Callee[Msg]
  task: Task[Result[Void]]
  frame_max: Int
  rpc_timeout_ms: Int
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

## Who a caller of a channel waits for: the answer is a channel that opened or a method, or the error of a call.
type Who = Actor.Reply[Result[Channels.Reply]]

## A publish for the session to write: the frames of its command (made by the caller; the header frame is made again
## here for a `mandatory` message, which has its number in the properties), the publication and properties that the
## number and the header need, the size in bytes (for the room of the writer) and the time after which nobody waits.
struct Job
  id: Int
  serial: Int
  frames: List[Bytes]
  publication: Frames.Publication
  content: Content.Content
  bytes: Int
  deadline: Int
end

## What a publish got: no room yet or a confirm.select still in flight (`Later`), or it is queued for the writer, with
## its number when the channel is in confirm mode.
enum Sent
  Later
  Queued(Optional[Int])
end

## What the session is told. Internal.
enum Msg
  FromLink(Link.Event)
  LinkDown(TaskDown)
  Close(Actor.Reply[Result[Void]], Int) # the deadline of the caller (monotonic ms)
  OpenChannel(Who)
  Call(Int, Int, Channels.Call[Who]) # the id and the serial of the channel
  CloseChannel(Int, Int, Who)
  # A publish, for the channel that its job names: queued, or not yet.
  Publish(Job, Actor.Reply[Result[Sent]])
  # A caller that waits for every confirm of a channel (its id and serial) until the time (monotonic ms).
  ConfirmAll(Int, Int, Who, Int)
  # A caller that waits for the confirm of a number: the id and the serial of the channel, the number and the time
  # (monotonic ms) until which it waits.
  Confirm(Int, Int, Int, Who, Int)
end

## Opens a connection: starts the session, which starts the link, and waits until the connection is open. A failure is
## the error of the opening: the session is stopped before it returns.
def open(start: Start) -> Result[Connection]
  try check_timeout("connect_timeout_ms", start.connect_timeout_ms)
  try check_timeout("write_timeout_ms", start.write_timeout_ms)
  try check_timeout("rpc_timeout_ms", start.rpc_timeout_ms)
  try check_room("room_bytes", start.room_bytes)
  try check_room("room_items", start.room_items)
  ready: Channel[Result[Frames.Tune]] = Channel.new(1)
  notices: Channel[Connect.Notice] = Channel.new(NOTICES)
  ended: ATS[String, Error] = ATS.new()
  behaviour: Actor.Behaviour[State, Msg] = Actor.Behaviour(
    init: -> { begin(start, ready, notices, ended) },
    handle: &handle,
    terminate: some(&terminate),
    timeout: some(Actor.Timeout(after_ms: &wait_ms, handle: &tick, kind: Actor.TimeoutKind.Deadline)),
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
          callee: Request.Callee(address: session.address, watch: notices, ended: ended),
          task: session.task,
          frame_max: tune.frame_max,
          rpc_timeout_ms: start.rpc_timeout_ms,
        ),
      )
    ok(error(e)) ->
      Task.cancel(session.task)
      await_ended(session.task, start.write_timeout_ms)
      error(e)
    error(_) ->
      Task.cancel(session.task)
      await_ended(session.task, start.write_timeout_ms)
      Errors.timeout("the connection did not open in time")
  end
end

## Closes a connection: sends `connection.close` and waits at most `timeout_ms` for the broker's `close-ok`. A
## connection that is already closed, also one that ends while the call waits, is `ok`. A connection whose socket is
## gone when `close` is called, so that the broker cannot be told, is `amqp.closed.connection`. A broker that does not
## answer in time is `amqp.timeout` for this caller; the session goes on until the most patient caller has had its
## time, and then closes the connection all the same. A session that does not take the message in `timeout_ms` (its
## inbox is full) is `amqp.timeout` too, and nothing was closed.
def close(connection: Connection, timeout_ms: Int) -> Result[Void]
  try check_timeout("timeout_ms", timeout_ms)
  deadline = Time.monotonic_ms() + timeout_ms
  case Request.ask(connection.callee, deadline, ->(reply: Actor.Reply[Result[Void]]) { Msg.Close(reply, deadline) })
    ok(answer) ->
      await_session(connection, deadline)
      answer
    error(e) if e.is_a?(Errors.TIMEOUT) -> error(e)
    error(_) ->
      await_session(connection, deadline)
      ok()
  end
end

## Opens a channel: the lowest free id of the connection. `amqp.limit` when there is none, `amqp.timeout` when the
## broker does not answer in the `rpc_timeout_ms` of the connection, and the error of the end of the connection when it
## ends. A channel that opens as the time is up is returned, not lost.
def open_channel(connection: Connection) -> Result[Chan]
  deadline = Time.monotonic_ms() + connection.rpc_timeout_ms
  case try await(connection, deadline, ->(reply: Who) { Msg.OpenChannel(reply) })
    Channels.Reply.Opened(id, serial) -> ok(Chan(connection: connection, id: id, serial: serial))
    Channels.Reply.Answered(method) -> Errors.protocol("#{method.name} answers a channel.open")
    Channels.Reply.Got(command) -> Errors.protocol("#{command.method.name} answers a channel.open")
    Channels.Reply.Settled(_) -> Errors.protocol("a confirm answers a channel.open")
    Channels.Reply.SettledAll(_, _) -> Errors.protocol("the confirms answer a channel.open")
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
def call(chan: Chan, request: Frames.Method) -> Result[Frames.Method]
  case try call_reply(chan, request)
    Channels.Reply.Answered(method) -> ok(method)
    Channels.Reply.Opened(_, _) -> Errors.protocol("a channel.open-ok answers #{request.name}")
    Channels.Reply.Got(command) -> Errors.protocol("#{command.method.name} answers #{request.name}")
    Channels.Reply.Settled(_) -> Errors.protocol("a confirm answers #{request.name}")
    Channels.Reply.SettledAll(_, _) -> Errors.protocol("the confirms answer #{request.name}")
  end
end

## Puts the channel in confirm mode (`confirm.select`): from then on each publish has a number, and the broker confirms
## it. A channel stays in it until it closes, and a second call changes nothing.
def confirm_select(chan: Chan) -> Result[Void]
  _ = try call(chan, Frames.Method.ConfirmSelect)
  ok()
end

## Publishes a message: `basic.publish`, the content header and the body frames go out as one block, so the frames of
## another command of the connection never come between them, and the call returns when they are queued for the
## writer (the broker has not answered anything: its confirm is `await_confirm`). It returns the number of the
## publish when the channel is in confirm mode, and none when it is not. The frames are made here, so a message that
## cannot be written (a header over `frame_max`) is `amqp.too_large` or `amqp.argument` with nothing sent. A channel
## that is closed is `amqp.closed.channel`; a `mandatory` message on a channel that is not in confirm mode is
## `amqp.argument` (a return could not be told from the publish that it is for); 10 000 publishes of a channel that
## wait for the broker (the confirm limit) are `amqp.limit`. The writer holds at most `room_bytes` of commands that
## it has not written and `room_items` of them (a command of any size goes when nothing waits): a call that finds no
## room waits for it, asking again after 5, 10, 20, 40 and then every 50 ms, and so does one on a channel whose
## `confirm.select` has no answer yet. It is `amqp.timeout` when the `timeout_ms` of the call (the `rpc_timeout_ms`
## of the connection when none) runs out, and that means that nothing was queued and no number was used: the session
## writes a message only for a caller that still waits for its answer, so the call can be made again. Once the call
## has its number the number is registered: a write that fails then ends the connection, and the confirm of the
## number is the error of its end (`amqp.closed.connection`). A writer that has ended is seen before the number is
## given, and the call is the error of the end.
def publish(
  chan: Chan,
  publication: Frames.Publication,
  content: Content.Content,
  timeout_ms: Optional[Int] = none,
) -> Result[Optional[Int]]
  method = Frames.Method.BasicPublish(publication)
  frames = try Content.command_frames(chan.id, method, content, chan.connection.frame_max)
  deadline = Time.monotonic_ms() + timeout_ms.unwrap_or(chan.connection.rpc_timeout_ms)
  size = frames.map { |frame| frame.size }.sum
  job = Job(
    id: chan.id,
    serial: chan.serial,
    frames: frames,
    publication: publication,
    content: content,
    bytes: size,
    deadline: deadline,
  )

  pause = ROOM_WAIT_MS
  while true
    case try queued(chan, job)
      Sent.Queued(number) -> return ok(number)
      Sent.Later -> nil
    end

    return Errors.timeout("the connection did not write the message in time") if Time.monotonic_ms() >= deadline

    Task.sleep([pause, deadline - Time.monotonic_ms()].min.unwrap!)
    pause = [pause * 2, ROOM_WAIT_MAX_MS].min.unwrap!
  end

  ok(none)
end

## The outcomes of every publish of the channel that has one to wait for or to read, by number (lowest first), waiting
## at most `timeout_ms` for all of them together (30 s when none). It is all or nothing, and decided by the session in
## one step: the call waits until every one of those numbers is settled, without reading any, and then reads them all
## at once. A timeout or a close of the call reads nothing, so a later call gets them all, and so does a caller that
## gave up just as it was answered (the session gives the outcomes back); a caller task that is cancelled from outside
## is still told, and can lose what it was about to read. A number that another task reads before the last one settles
## is left out of the map, and is no error. A channel that is not in confirm mode is `amqp.argument`, and one with
## nothing to wait for gives an empty map. Outcomes that were dropped unread (more publishes than the confirm limit
## came after them) are a loss that the map would not show: the call is `amqp.limit` and reads nothing, once, and the
## next call gives the kept ones.
def await_confirms(chan: Chan, timeout_ms: Int = CONFIRM_WAIT_MS) -> Result[Map[Int, Confirms.Outcome]]
  try check_timeout("timeout_ms", timeout_ms)
  deadline = Time.monotonic_ms() + timeout_ms
  make = ->(reply: Who) { Msg.ConfirmAll(chan.id, chan.serial, reply, deadline) }
  case try await(chan.connection, deadline, make)
    Channels.Reply.SettledAll(_, found) -> ok(found)
    Channels.Reply.Settled(_) -> Errors.protocol("a confirm answers a wait for all the confirms")
    Channels.Reply.Answered(method) -> Errors.protocol("#{method.name} answers a wait for all the confirms")
    Channels.Reply.Got(command) -> Errors.protocol("#{command.method.name} answers a wait for all the confirms")
    Channels.Reply.Opened(_, _) -> Errors.protocol("a channel.open-ok answers a wait for all the confirms")
  end
end

## The outcome of the publish with `number`: acked, nacked, or returned (`mandatory`, with what the broker said). It
## waits for the broker at most `timeout_ms` (30 s when none; a confirm is not an RPC, so it is not the
## `rpc_timeout_ms`), and `amqp.timeout` leaves the number as it was: the confirm that comes later is kept for another
## wait. A channel that closes, or a connection that ends, fails the wait with the error of its end, once. A channel
## that is not in confirm mode, a number that was never published and one whose outcome was read just now are
## `amqp.argument`; a number that was published and whose outcome is gone (it was read, or dropped because 10 000 more
## publishes came after it, the confirm limit) is `amqp.limit`: read the outcomes as you go. A number that still waits
## can be awaited however old it is.
def await_confirm(chan: Chan, number: Int, timeout_ms: Int = CONFIRM_WAIT_MS) -> Result[Confirms.Outcome]
  try check_timeout("timeout_ms", timeout_ms)
  deadline = Time.monotonic_ms() + timeout_ms
  make = ->(reply: Who) { Msg.Confirm(chan.id, chan.serial, number, reply, deadline) }
  case try await(chan.connection, deadline, make)
    Channels.Reply.Settled(outcome) -> ok(outcome)
    Channels.Reply.Answered(method) -> Errors.protocol("#{method.name} answers a wait for a confirm")
    Channels.Reply.Got(command) -> Errors.protocol("#{command.method.name} answers a wait for a confirm")
    Channels.Reply.Opened(_, _) -> Errors.protocol("a channel.open-ok answers a wait for a confirm")
    Channels.Reply.SettledAll(_, _) -> Errors.protocol("the confirms answer a wait for a confirm")
  end
end

## One message of a queue, or none when it is empty (`basic.get`). The properties come without the header that
## `Confirms.publish` puts in a message. With `no_ack` false the broker keeps the message as unacknowledged until the
## channel closes: there is no `ack` yet. The call is a call of the channel, so it waits behind the one in flight and
## has the `rpc_timeout_ms`; a message that comes after the caller gave up is lost to it.
def get(chan: Chan, queue: String, no_ack: Bool = true) -> Result[Optional[Content.Command]]
  case try call_reply(chan, Frames.Method.BasicGet(Frames.Get(queue: queue, no_ack: no_ack)))
    Channels.Reply.Got(command) -> ok(some(stripped(command)))
    Channels.Reply.Answered(Frames.Method.BasicGetEmpty) -> ok(none)
    Channels.Reply.Answered(method) -> Errors.protocol("#{method.name} answers a basic.get")
    Channels.Reply.Opened(_, _) -> Errors.protocol("a channel.open-ok answers a basic.get")
    Channels.Reply.Settled(_) -> Errors.protocol("a confirm answers a basic.get")
    Channels.Reply.SettledAll(_, _) -> Errors.protocol("the confirms answer a basic.get")
  end
end

## Closes a channel: `channel.close` goes out and the call ends at `close-ok`, when the id is free again. A channel
## that is closed or closing, and a connection that is closed, have nothing to close: `ok`. The calls that wait on the
## channel fail with `amqp.closed.channel`.
def close_channel(chan: Chan) -> Result[Void]
  deadline = Time.monotonic_ms() + chan.connection.rpc_timeout_ms
  case await(chan.connection, deadline, ->(reply: Who) { Msg.CloseChannel(chan.id, chan.serial, reply) })
    ok(_) -> ok()
    error(e) if e.is_a?(Errors.TIMEOUT) -> error(e)
    error(_) -> ok()
  end
end

private

# The notices that wait for a reader.
NOTICES = 16
# The time between two looks for room in the writer: it doubles from the first to the last.
ROOM_WAIT_MS = 5
ROOM_WAIT_MAX_MS = 50
OPEN_GRACE_MS = 2_000
REPLY_SUCCESS = 200

# What the connection can send and read once it is open.
struct Wires
  tune: Frames.Tune
  outbox: Channel[Bytes]
  beat: Heartbeat.State
  channels: Channels.State[Who]
  queued: Int
  items: Int
end

# `Draining` is the end of a connection whose last frame (`connection.close` or its answer) is queued: the writer sends
# it and closes the socket, which ends the link (it tells its end once, so the link returning is the end of the drain
# when the end was told before). The time is the deadline of the last frame. A caller of `close` that comes while the
# connection drains has nothing to wait for: it is answered at once.
enum Phase
  Opening
  Open(Wires)
  # The time is the latest that a caller of `close` waits until.
  Closing(Wires, Int, List[Actor.Reply[Result[Void]]])
  Draining(Int, List[Actor.Reply[Result[Void]]])
end

struct State
  phase: Phase
  ready: Channel[Result[Frames.Tune]]
  notices: Channel[Connect.Notice]
  ended: ATS[String, Error]
  link: Task[Void]
  keeper: Task[Void]
  seen: ATS[String, Int]
  flush_ms: Int
  room_bytes: Int
  room_items: Int
end

def check_room(name: String, value: Int) -> Result[Void]
  return ok() if value >= 1

  Errors.argument("#{name} #{value} is not 1 or more")
end

def check_timeout(name: String, value: Int) -> Result[Void]
  return ok() if value > 0 and value <= MAX_TIMEOUT_MS

  Errors.argument("#{name} #{value} is not in 1 to #{MAX_TIMEOUT_MS}")
end

def begin(
  start: Start,
  ready: Channel[Result[Frames.Tune]],
  notices: Channel[Connect.Notice],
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
    max_body: start.max_body,
    publish_items: start.room_items,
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
    room_bytes: start.room_bytes,
    room_items: start.room_items,
  )
end

# The channel of the notices belongs to this task, a child of the session, so that it closes when the session ends in
# any way (a cancel, a crash or its own end), and the reader of the notices is never left waiting.
def own(notices: Channel[Connect.Notice]) -> Void
  while true
    Task.sleep(MAX_TIMEOUT_MS)
  end
end

def handle(state: State, msg: Msg) -> Actor.Step[State]
  case msg
    Msg.FromLink(event) -> on_event(state, event)
    Msg.LinkDown(down) -> link_down(state, down)
    Msg.Close(reply, deadline) -> on_close(state, reply, deadline)
    Msg.OpenChannel(reply) ->
      with_channels(state, reply, ->(channels: Channels.State[Who]) { Channels.open(channels, reply) })
    Msg.Call(id, serial, call) ->
      with_channels(
        state,
        call.reply,
        ->(channels: Channels.State[Who]) { Channels.call(channels, id, serial, call, Time.monotonic_ms()) },
      )
    Msg.CloseChannel(id, serial, reply) ->
      with_channels(
        state,
        reply,
        ->(channels: Channels.State[Who]) { Channels.close(channels, id, serial, some(reply)) },
      )
    Msg.Publish(job, reply) -> on_publish(state, job, reply)
    Msg.ConfirmAll(id, serial, reply, deadline) ->
      with_channels(
        state,
        reply,
        ->(channels: Channels.State[Who]) { Channels.await_all(channels, id, serial, reply, deadline) },
      )
    Msg.Confirm(id, serial, number, reply, deadline) ->
      with_channels(
        state,
        reply,
        ->(channels: Channels.State[Who]) { Channels.await(channels, id, serial, number, reply, deadline) },
      )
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
      made: Result[Channels.State[Who]] = Channels.new(Link.channel_limit(tune), tune.frame_max)
      case made
        ok(channels) ->
          wires = Wires(tune: tune, outbox: outbox, beat: beat, channels: channels, queued: 0, items: 0)
          Actor.continue(state.with(phase: Phase.Open(wires)))
        error(e) -> lost(state, e)
      end

    Link.Event.Failed(e) -> lost(state, e)
    Link.Event.Ended(e) -> lost(state, e)
    Link.Event.Command(_) -> Actor.continue(state)
    Link.Event.ChannelMethod(_, _) -> Actor.continue(state)
    Link.Event.ChannelCommand(_, _) -> Actor.continue(state)
    Link.Event.Other(_) -> Actor.continue(state)
  end
end

def while_open(state: State, wires: Wires, event: Link.Event) -> Actor.Step[State]
  case event
    Link.Event.Command(method) -> on_method(state, wires, method)
    Link.Event.ChannelMethod(id, method) -> on_channel_method(state, wires, id, method)
    Link.Event.ChannelCommand(id, command) -> on_channel_command(state, wires, id, command)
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
  closers: List[Actor.Reply[Result[Void]]],
  event: Link.Event,
) -> Actor.Step[State]
  case event
    Link.Event.Command(Frames.Method.ConnectionCloseOk) -> closed_clean(state, closers)
    Link.Event.Command(Frames.Method.ConnectionClose(_)) ->
      _ = queue(wires, Frames.Method.ConnectionCloseOk)
      drain(state, wires, closers)
    Link.Event.Ended(_) -> closed_clean(state, closers)
    Link.Event.Command(_) -> Actor.continue(state)
    Link.Event.ChannelMethod(_, _) -> Actor.continue(state)
    Link.Event.ChannelCommand(_, _) -> Actor.continue(state)
    Link.Event.Other(_) -> Actor.continue(state)
    Link.Event.Opened(_, _) -> Actor.continue(state)
    Link.Event.Failed(_) -> Actor.continue(state)
  end
end

# The last frame is queued: nothing more is written, and the connection ends when the socket does (`Ended`, if the link
# has not told it yet) or when the link returns (`LinkDown`).
def while_draining(state: State, closers: List[Actor.Reply[Result[Void]]], event: Link.Event) -> Actor.Step[State]
  case event
    Link.Event.Ended(_) -> closed_clean(state, closers)
    Link.Event.Command(_) -> Actor.continue(state)
    Link.Event.ChannelMethod(_, _) -> Actor.continue(state)
    Link.Event.ChannelCommand(_, _) -> Actor.continue(state)
    Link.Event.Other(_) -> Actor.continue(state)
    Link.Event.Opened(_, _) -> Actor.continue(state)
    Link.Event.Failed(_) -> Actor.continue(state)
  end
end

def on_method(state: State, wires: Wires, method: Frames.Method) -> Actor.Step[State]
  case method
    Frames.Method.ConnectionClose(close) -> closed_by_broker(state, wires, close)
    Frames.Method.ConnectionBlocked(reason) ->
      notify(state.notices, Connect.Notice.Blocked(Errors.printable(reason)))
      Actor.continue(state)
    Frames.Method.ConnectionUnblocked ->
      notify(state.notices, Connect.Notice.Unblocked)
      Actor.continue(state)
    _ -> told_why(state, wires, Errors.COMMAND_INVALID, "#{method.name} is not expected on an open connection")
  end
end

# A header or a body with no method before it: it is out of turn on any channel, and on one that is not open it is also
# a channel that does not exist.
def unexpected(state: State, wires: Wires, frame: Frames.Frame) -> Actor.Step[State]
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

def on_channel_method(state: State, wires: Wires, id: Int, method: Frames.Method) -> Actor.Step[State]
  case Channels.on_method(wires.channels, id, method, Time.monotonic_ms())
    ok(step) -> apply(state, wires, step)
    error(e) -> told_if_protocol(state, wires, e)
  end
end

def on_channel_command(state: State, wires: Wires, id: Int, command: Content.Command) -> Actor.Step[State]
  case Channels.on_command(wires.channels, id, command, Time.monotonic_ms())
    ok(step) -> apply(state, wires, step)
    error(e) -> told_if_protocol(state, wires, e)
  end
end

# A publish is written when the channel is open, the writer has room, the channel gives it a number and its caller
# still waits: the frames of the command are one item of the outbox, so nothing comes between them. The number is
# given and the block queued in this one step. A header that no longer fits `frame_max` with its number in it, and a
# caller that gave up, leave the state as it was, so no number is used by a message that nobody was told about. Once
# the caller has been answered with its number, a write that fails keeps the numbered state and ends the connection,
# which fails the confirm of that number (a writer that has ended is seen before the number is given, and the call is
# the error of the end). The caller is told before the write, and a caller that gave up (`Actor.reply` is false) or
# whose time is over has nothing written and no number used, so an `amqp.timeout` of the call means that nothing was
# queued. The room is for publishes only: the session's own frames are never held back, and the outbox has the items
# for them besides `room_items`.
def on_publish(state: State, job: Job, reply: Actor.Reply[Result[Sent]]) -> Actor.Step[State]
  case state.phase
    Phase.Open(wires) -> publish_open(state, wires, job, reply)
    _ ->
      refused: Result[Sent] = Request.ending(state.ended, "the connection is closing")
      _ = Actor.reply(reply, refused)
      Actor.continue(state)
  end
end

def publish_open(state: State, wires: Wires, job: Job, reply: Actor.Reply[Result[Sent]]) -> Actor.Step[State]
  case Channels.writable(wires.channels, job.id, job.serial)
    error(e) ->
      _ = Actor.reply(reply, error(e))
      Actor.continue(state)
    ok(_) ->
      if wires.outbox.closed?
        refused: Result[Sent] = Request.ending(state.ended, "the connection cannot be written")
        _ = Actor.reply(reply, refused)
        return Actor.continue(state)
      end

      if Time.monotonic_ms() >= job.deadline or not room_for(state, wires, job.bytes)
        _ = Actor.reply(reply, ok(Sent.Later))
        return Actor.continue(state)
      end

      publish_numbered(state, wires, job, reply)
  end
end

def publish_numbered(state: State, wires: Wires, job: Job, reply: Actor.Reply[Result[Sent]]) -> Actor.Step[State]
  case Channels.publish(wires.channels, job.id, job.serial, job.publication, job.content.properties)
    error(e) ->
      _ = Actor.reply(reply, error(e))
      Actor.continue(state)
    ok(none) ->
      _ = Actor.reply(reply, ok(Sent.Later))
      Actor.continue(state)
    ok(some(numbered)) ->
      case publish_block(wires, job, numbered)
        error(e) ->
          _ = Actor.reply(reply, error(e))
          Actor.continue(state)
        ok(block) -> publish_write(state, wires, numbered, block, reply)
      end
  end
end

# The state with the new number is kept when the caller has been told: a caller that gave up has no number, so
# the state
# stays as it was. A write that fails after that (the writer ended) keeps the numbered state and ends the connection,
# which fails the confirm of the number that the caller holds.
def publish_write(
  state: State,
  wires: Wires,
  numbered: Channels.Numbered[Who],
  block: Bytes,
  reply: Actor.Reply[Result[Sent]],
) -> Actor.Step[State]
  return Actor.continue(state) if not Actor.reply(reply, ok(Sent.Queued(numbered.number)))

  case write(wires.with(channels: numbered.state), block)
    ok(written) -> Actor.continue(state.with(phase: Phase.Open(written)))
    error(e) -> lost_if_open(state.with(phase: Phase.Open(wires.with(channels: numbered.state))), wires, e)
  end
end

# The command as one block. A `mandatory` message has its number in the header, so its content header frame is made
# again with the properties that the number is in.
def publish_block(wires: Wires, job: Job, numbered: Channels.Numbered[Who]) -> Result[Bytes]
  return ok(Bytes.concat(job.frames)) if not job.publication.mandatory

  header = try Content.header_frame(job.id, job.content.body.size, numbered.properties, wires.tune.frame_max)
  ok(Bytes.concat([job.frames[0], header] + job.frames.drop(2)))
end

# Room for a publish: nothing waits, or what waits and the block are within both budgets.
def room_for(state: State, wires: Wires, size: Int) -> Bool
  items = wires.items - Link.written_items(state.seen)
  return false if items >= state.room_items

  bytes = wires.queued - Link.written(state.seen)
  bytes == 0 or bytes + size <= state.room_bytes
end

# A write that fails because the writer ended is not the end yet: the link tells it when it has read what the broker
# said.
def lost_if_open(state: State, wires: Wires, e: Error) -> Actor.Step[State]
  return Actor.continue(state) if wires.outbox.closed?

  lost(state, e)
end

# What the rules of the channels decided for a message of a caller: the frames are written and the callers answered. A
# connection that is not open refuses it.
def with_channels(state: State, reply: Who, decide: Fn[Channels.State[Who], Channels.Step[Who]]) -> Actor.Step[State]
  case state.phase
    Phase.Open(wires) -> apply(state, wires, decide.call(wires.channels))
    _ ->
      refused: Result[Channels.Reply] = Request.ending(state.ended, "the connection is closing")
      _ = Actor.reply(reply, refused)
      Actor.continue(state)
  end
end

# A channel that a caller opened and gave up on before `open-ok` is closed at once, or its id would be lost. A write
# that fails because the writer ended is not the end yet: the link tells it when it has read what the broker said.
def apply(state: State, wires: Wires, step: Channels.Step[Who]) -> Actor.Step[State]
  channels = step.state
  frames = step.frames
  for answer in step.answers
    taken = Actor.reply(answer.to, answer.outcome)
    case answer.outcome
      ok(Channels.Reply.Opened(id, serial)) if not taken ->
        abandoned = Channels.close(channels, id, serial, none)
        channels = abandoned.state
        frames = frames + abandoned.frames
      ok(Channels.Reply.SettledAll(id, found)) if not taken -> channels = Channels.give_back(channels, id, found)
      _ -> nil
    end
  end

  case flush(state, wires.with(channels: channels), frames)
    ok(next) -> Actor.continue(next)
    error(e) -> lost(state.with(phase: Phase.Open(wires.with(channels: channels))), e)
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

def fail_channels(wires: Wires, e: Error) -> Void
  for answer in Channels.fail_all(wires.channels, e).answers
    _ = Actor.reply(answer.to, answer.outcome)
  end
end

def write_frames(wires: Wires, frames: List[Bytes]) -> Result[Wires]
  written = wires
  for frame in frames
    written = try write(written, frame)
  end

  ok(written)
end

# The broker closed: `close-ok`, the error of its reply code as the notice, and the writer sends what is queued.
def closed_by_broker(state: State, wires: Wires, close: Frames.Close) -> Actor.Step[State]
  why: Result[Void] = Failure.of_close(close, Failure.Scope.Connection)
  answered = queue(wires, Frames.Method.ConnectionCloseOk)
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
  _ = queue(wires, Frames.Method.ConnectionClose(Frames.Close(code: code, text: shown, class_id: 0, method_id: 0)))
  ended_flushed(state, wires, e)
end

def on_close(state: State, reply: Actor.Reply[Result[Void]], deadline: Int) -> Actor.Step[State]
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

def begin_close(state: State, wires: Wires, reply: Actor.Reply[Result[Void]], deadline: Int) -> Actor.Step[State]
  fail_closing(wires)
  goodbye = Frames.Close(code: REPLY_SUCCESS, text: "Goodbye", class_id: 0, method_id: 0)
  case queue(wires, Frames.Method.ConnectionClose(goodbye))
    ok(written) -> Actor.continue(state.with(phase: Phase.Closing(written, deadline, [reply])))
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
def closed_clean(state: State, closers: List[Actor.Reply[Result[Void]]]) -> Actor.Step[State]
  closed_with(state, closers, ok())
end

# The same, with the answer for the callers of `close`: an error when the broker could not be told.
def closed_with(state: State, closers: List[Actor.Reply[Result[Void]]], outcome: Result[Void]) -> Actor.Step[State]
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

def drain(state: State, wires: Wires, closers: List[Actor.Reply[Result[Void]]]) -> Actor.Step[State]
  wires.outbox.close
  Actor.continue(state.with(phase: Phase.Draining(Time.monotonic_ms() + state.flush_ms, closers)))
end

def stop_tasks(state: State) -> Void
  Task.cancel(state.link)
  Task.cancel(state.keeper)
  await_ended(state.link, state.flush_ms)
  await_ended(state.keeper, state.flush_ms)
end

# The session task ends after its answer to `close`, and with it its link and keeper: `close` is over when they are.
def await_session(connection: Connection, deadline: Int) -> Void
  _ = Task.await(connection.task, [deadline - Time.monotonic_ms(), 1].max.unwrap!)
end

# A task that was cancelled ends a moment later: the connection is not over until its tasks are, or a test that
# closes it sees them still running. Awaiting a cancelled task would crash the waiter, so this polls.
def await_ended[T](task: Task[T], timeout_ms: Int) -> Void
  deadline = Time.monotonic_ms() + timeout_ms
  while Task.alive?(task) and Time.monotonic_ms() < deadline
    Task.sleep(1)
  end
end

# Tells who is waiting what came of it: the call to `connect` (an error), the owner (`Notice.Closed`), or the callers
# of `close`, who asked for the end and get an error only when the broker did not answer in time.
def conclude(state: State, e: Error) -> Void
  case state.phase
    Phase.Opening -> _ = state.ready.send(error(e), 0)
    Phase.Open(wires) ->
      Request.record_end(state.ended, e)
      notify(state.notices, Connect.Notice.Closed(e))
      fail_channels(wires, e)
    Phase.Closing(_, _, closers) -> answer(closers, closing_outcome(e))
    Phase.Draining(_, closers) -> answer(closers, ok())
  end
end

def closing_outcome(e: Error) -> Result[Void]
  return error(e) if e.is_a?(Errors.TIMEOUT)

  ok()
end

def answer(closers: List[Actor.Reply[Result[Void]]], outcome: Result[Void]) -> Void
  for reply in closers
    _ = Actor.reply(reply, outcome)
  end
end

# A notice that does not fit pushes out the oldest, so the end is never lost to a reader that is slow.
def notify(notices: Channel[Connect.Notice], notice: Connect.Notice) -> Void
  return if notices.send(notice, 0).ok?

  _ = notices.recv(0)
  _ = notices.send(notice, 0)
end

# A frame that is queued waits for the writer. A queue that is full or closed says the writer is gone or stuck.
# Any frame
# counts for the heartbeat, so the wires that come back have the time of this write.
def queue(wires: Wires, method: Frames.Method) -> Result[Wires]
  write(wires, try Methods.frame(0, method, wires.tune.frame_max))
end

def write(wires: Wires, frame: Bytes) -> Result[Wires]
  case wires.outbox.send(frame, 0)
    ok(_) ->
      ok(
        wires.with(
          beat: Heartbeat.sent(wires.beat, Time.monotonic_ms()),
          queued: wires.queued + frame.size,
          items: wires.items + 1,
        ),
      )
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
  Wire.encode(
    Frames.Frame(kind: Frames.FrameKind.Heartbeat, channel: 0, payload: "".bytes),
    Frames.MIN_FRAME_MAX,
  ).unwrap!
end

# The deadline of the actor, from now: no limit while the connection opens (the link has its deadline), the heartbeat
# while it is open, and the time left to answer while it closes. It is a deadline and not an idle wait, so the messages
# that keep coming do not move it.
def wait_ms(state: State) -> Optional[Int]
  now = Time.monotonic_ms()
  case state.phase
    Phase.Opening -> none
    Phase.Open(wires) ->
      sooner(beat_wait(Heartbeat.step(refreshed(wires.beat, state.seen), now)), confirm_wait(wires, now))
    Phase.Closing(_, deadline, _) -> some([deadline - now, 0].max.unwrap!)
    Phase.Draining(deadline, _) -> some([deadline - now, 0].max.unwrap!)
  end
end

# The time until the first caller that waits for a confirm is to be answered with a timeout.
def confirm_wait(wires: Wires, now: Int) -> Optional[Int]
  Channels.next_deadline(wires.channels).map { |deadline| [deadline - now, 0].max.unwrap! }
end

def sooner(first: Optional[Int], second: Optional[Int]) -> Optional[Int]
  case first
    some(a) -> some([a, second.unwrap_or(a)].min.unwrap!)
    none -> second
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
  case watch(expired(state))
    ok(watched) -> Actor.continue(watched)
    error(e) -> lost(state, e)
  end
end

# The callers of a confirm whose time is over are answered with `amqp.timeout`.
def expired(state: State) -> State
  case state.phase
    Phase.Open(wires) ->
      step = Channels.expire(wires.channels, Time.monotonic_ms())
      for answer in step.answers
        _ = Actor.reply(answer.to, answer.outcome)
      end

      state.with(phase: Phase.Open(wires.with(channels: step.state)))
    _ -> state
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

def call_message(chan: Chan, reply: Who, request: Frames.Method, frame: Bytes, deadline: Int) -> Msg
  Msg.Call(chan.id, chan.serial, Channels.Call(request: request, frame: frame, reply: reply, deadline: deadline))
end

# The answer of a call on the session, flattened: the error of the call, or the error of the wait.
def await(connection: Connection, deadline: Int, make: Fn[Who, Msg]) -> Result[Channels.Reply]
  outcome = try Request.ask(connection.callee, deadline, make)
  outcome
end

# The call of a channel and what answered it.
def call_reply(chan: Chan, request: Frames.Method) -> Result[Channels.Reply]
  frame = try Methods.frame(chan.id, request, chan.connection.frame_max)
  deadline = Time.monotonic_ms() + chan.connection.rpc_timeout_ms
  make = ->(reply: Who) { call_message(chan, reply, request, frame, deadline) }
  await(chan.connection, deadline, make)
end

# Whether the session queued the message (it may have no room yet).
def queued(chan: Chan, job: Job) -> Result[Sent]
  make = ->(reply: Actor.Reply[Result[Sent]]) { Msg.Publish(job, reply) }
  outcome = try Request.ask(chan.connection.callee, job.deadline, make)
  outcome
end

def stripped(command: Content.Command) -> Content.Command
  content = command.content
  command.with(content: content.with(properties: Confirms.without_number(content.properties)))
end
