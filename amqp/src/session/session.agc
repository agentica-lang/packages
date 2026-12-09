## The owner of a connection: an actor that holds its state and decides what every event means. It does no I/O: it
## puts frames in the channel of the writer and answers its callers. It is the child of the task that opened the
## connection, and the link task (which owns the socket) is its child, so the end of one is the end of the other.
## The callers' side (`open`, `close`, `call`, `publish` and the rest) is `client.agc`: it sends this actor the
## messages of `Msg` and waits for the answers.
##
## It never waits for the peer: a frame that does not fit in the channel of the writer (the room is a budget of two
## frames for each channel and 64 of its own) means the writer is stuck, and a stuck writer ends the connection by the
## time of its write. The heartbeat and the time of a close are the deadline of the actor, which runs when it comes
## whatever the messages that wait, so a flood of messages with no pause does not hide them.
##
## It also holds the channels (`Channels`, pure rules): a caller of `open_channel`, `call`, `close_channel` or `close`
## (the functions of `client.agc`) sends it a request and waits for the answer for its time. The session writes what
## the rules say and answers who they say with `Actor.reply`, which is false for a caller that gave up or ended: a
## channel that opened for such a caller is closed at once, so its id is free again. (A caller that ends in the moment
## between the answer and its read leaves the channel open until the connection ends.) Every caller that waits is
## answered when the connection ends, and the ones that the session could not answer (it was cancelled) find the end by
## themselves within half a second, since the channel of the notices closes in any end.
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
import Content from "../protocol/content"
import Errors from "../errors"
import Failure from "../protocol/failure"
import Handshake from "../connection/handshake"
import Heartbeat from "../connection/heartbeat"
import Link from "link"
import Methods from "../protocol/methods"
import Messages from "../message"
import Request from "request"
import Rooms from "../channels/room"
import Shutdown from "shutdown"
import Sinks from "sinks"
import Frames from "../protocol/frames"
import Connect from "../connect"
import Wire from "../protocol/wire"

## The messages that a channel lets a consumer have unacked when no `qos` was set before its first `consume`: the
## session sets it (`basic.qos` with this count, for each consumer) so that a forgotten `qos` is not an unbounded queue.
DEFAULT_PREFETCH = 100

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
  Call(Int, Int, Who, Frames.Method, Bytes, Int) # channel id and serial, who asked, request, frame, deadline
  CloseChannel(Int, Int, Who)
  # A publish, for the channel that its job names: queued, or not yet.
  Publish(Job, Actor.Reply[Result[Sent]])
  # A caller that waits for every confirm of a channel (its id and serial) until the time (monotonic ms).
  ConfirmAll(Int, Int, Who, Int)
  # A caller that waits for the confirm of a number: the id and the serial of the channel, the number and the time
  # (monotonic ms) until which it waits.
  Confirm(Int, Int, Int, Who, Int)
  # The prefetch that the consumers of a channel start with, for the caller to size the events of a consumer.
  Prefetch(Int, Int, Actor.Reply[Int])
  # A consumer for a caller: the channel (id and serial), who asked, the request, its events and the time it
  # waits until.
  Consume(Int, Int, Who, Frames.Consume, Channel[Messages.Event], Int)
  # The cancel of a consumer: the channel, who asked, the tag and the time it waits until.
  Cancel(Int, Int, Who, String, Int)
  # An `ack`, `nack` or `reject`: the channel, who asked and the method.
  Settle(Int, Int, Who, Frames.Method)
end

## The state of the actor. Internal: the caller side starts it with `behaviour`.
struct State
  private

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

## The actor of a connection: what `Actor.start` needs. `ready` gets the `Tune` when the connection is open, or the
## error of its opening; `notices` and `ended` are where the end is told.
def behaviour(
  start: Start,
  ready: Channel[Result[Frames.Tune]],
  notices: Channel[Connect.Notice],
  ended: ATS[String, Error],
) -> Actor.Behaviour[State, Msg]
  Actor.Behaviour(
    init: -> { begin(start, ready, notices, ended) },
    handle: &handle,
    terminate: some(&terminate),
    timeout: some(Actor.Timeout(after_ms: &wait_ms, handle: &tick, kind: Actor.TimeoutKind.Deadline)),
  )
end

private

REPLY_SUCCESS = 200

# What the connection can send and read once it is open.
struct Wires
  tune: Frames.Tune
  outbox: Channel[Bytes]
  beat: Heartbeat.State
  channels: Channels.State[Who]
  room: Rooms.Room
  sinks: Sinks.Sinks
  prefetch: Map[Int, Int]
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
  keeper = Task.spawn_owning(&Shutdown.own, notices)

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

def handle(state: State, msg: Msg) -> Actor.Step[State]
  now = Time.monotonic_ms()
  case msg
    Msg.FromLink(event) -> on_event(state, event, now)
    Msg.LinkDown(down) -> link_down(state, down)
    Msg.Close(reply, deadline) -> on_close(state, reply, deadline, now)
    Msg.OpenChannel(reply) ->
      with_channels(state, reply, ->(channels: Channels.State[Who]) { Channels.open(channels, reply) }, now)
    Msg.Call(id, serial, who, request, frame, deadline) ->
      call = Channels.Call(request: request, frame: frame, reply: some(who), deadline: deadline)
      with_channels(
        noting(state, id, request),
        who,
        ->(channels: Channels.State[Who]) { Channels.call(channels, id, serial, call, now) },
        now,
      )
    Msg.CloseChannel(id, serial, reply) ->
      with_channels(
        state,
        reply,
        ->(channels: Channels.State[Who]) { Channels.close(channels, id, serial, some(reply)) },
        now,
      )
    Msg.Publish(job, reply) -> on_publish(state, job, reply, now)
    Msg.ConfirmAll(id, serial, reply, deadline) ->
      with_channels(
        state,
        reply,
        ->(channels: Channels.State[Who]) { Channels.await_all(channels, id, serial, reply, deadline) },
        now,
      )
    Msg.Confirm(id, serial, number, reply, deadline) ->
      with_channels(
        state,
        reply,
        ->(channels: Channels.State[Who]) { Channels.await(channels, id, serial, number, reply, deadline) },
        now,
      )
    Msg.Prefetch(id, _, reply) -> on_prefetch(state, id, reply)
    Msg.Consume(id, serial, who, request, events, deadline) ->
      on_consume(state, id, serial, who, request, events, deadline, now)
    Msg.Cancel(id, serial, who, tag, deadline) ->
      with_channels(
        state,
        who,
        ->(channels: Channels.State[Who]) { Channels.cancel(channels, id, serial, tag, who, deadline, now) },
        now,
      )
    Msg.Settle(id, serial, who, method) -> on_settle(state, id, serial, who, method, now)
  end
end

# A `basic.qos` of a caller sets the prefetch that the consumers of its channel start with.
def noting(state: State, id: Int, request: Frames.Method) -> State
  case state.phase
    Phase.Open(wires) ->
      case request
        Frames.Method.BasicQos(qos) ->
          state.with(phase: Phase.Open(wires.with(prefetch: wires.prefetch.put(id, qos.prefetch_count))))
        _ -> state
      end

    _ -> state
  end
end

def on_prefetch(state: State, id: Int, reply: Actor.Reply[Int]) -> Actor.Step[State]
  case state.phase
    Phase.Open(wires) -> _ = Actor.reply(reply, wires.prefetch.get(id).unwrap_or(DEFAULT_PREFETCH))
    _ -> _ = Actor.reply(reply, DEFAULT_PREFETCH)
  end

  Actor.continue(state)
end

# A consumer starts: the channel sets the default prefetch first when no `qos` was set (a call before the
# `consume`, for
# nobody), the events of the consumer are kept from the `consume`, and they go when its start does not (`untaken`, a
# late `consume-ok`, the end of the channel).
def on_consume(
  state: State,
  id: Int,
  serial: Int,
  who: Who,
  request: Frames.Consume,
  events: Channel[Messages.Event],
  deadline: Int,
  now: Int,
) -> Actor.Step[State]
  case state.phase
    Phase.Open(wires) -> consume_open(state, wires, id, serial, who, request, events, deadline, now)
    _ ->
      refused: Result[Channels.Reply] = Request.ending(state.ended, "the connection is closing")
      _ = Actor.reply(who, refused)
      Actor.continue(state)
  end
end

def consume_open(
  state: State,
  wires: Wires,
  id: Int,
  serial: Int,
  who: Who,
  request: Frames.Consume,
  events: Channel[Messages.Event],
  deadline: Int,
  now: Int,
) -> Actor.Step[State]
  first = default_prefetch(wires, id, serial, deadline, now)
  case Channels.consume(first.state, id, serial, request, who, deadline, now)
    error(e) ->
      _ = Actor.reply(who, error(e))
      apply(state, wires, first, now)
    ok(consuming) ->
      step = consuming.step
      joined = step.with(frames: first.frames + step.frames, answers: first.answers + step.answers)
      sinks = wires.sinks
      if step.answers.empty?
        sinks = Sinks.add(sinks, id, consuming.tag, events)
      end

      prefetch = wires.prefetch
      if not prefetch.has_key?(id)
        prefetch = prefetch.put(id, DEFAULT_PREFETCH)
      end

      apply(state, wires.with(sinks: sinks, prefetch: prefetch), joined, now)
  end
end

# The `basic.qos` that a channel gets before its first consumer when no `qos` was set: a call that nobody waits for.
def default_prefetch(wires: Wires, id: Int, serial: Int, deadline: Int, now: Int) -> Channels.Step[Who]
  nothing = Channels.Step(state: wires.channels, frames: [], answers: [])
  return nothing if wires.prefetch.has_key?(id)

  method = Frames.Method.BasicQos(Frames.Qos(prefetch_size: 0, prefetch_count: DEFAULT_PREFETCH, global: false))
  case Methods.frame(id, method, wires.tune.frame_max)
    ok(bytes) ->
      nobody: Optional[Who] = none
      call = Channels.Call(request: method, frame: bytes, reply: nobody, deadline: deadline)
      Channels.call(wires.channels, id, serial, call, now)
    error(_) -> nothing
  end
end

# `ack`, `nack` or `reject`: the frame is written, unless the tag does not wait for an ack (`amqp.argument`, nothing is
# written), and the caller is told which.
def on_settle(state: State, id: Int, serial: Int, who: Who, method: Frames.Method, now: Int) -> Actor.Step[State]
  case state.phase
    Phase.Open(wires) ->
      case Channels.acknowledge(wires.channels, id, serial, method)
        error(e) ->
          _ = Actor.reply(who, error(e))
          Actor.continue(state)
        ok(step) ->
          _ = Actor.reply(who, ok(Channels.Reply.Answered(method)))
          apply(state, wires, step, now)
      end

    _ ->
      refused: Result[Channels.Reply] = Request.ending(state.ended, "the connection is closing")
      _ = Actor.reply(who, refused)
      Actor.continue(state)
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
    TaskExit.Crashed -> "the link task crashed with #{down.code}: #{Failure.printable(down.message)}"
  end

  cause: Result[Void] = error(how, kind: "task.down")
  case cause
    error(e) -> Errors.closed_by("the link task stopped", e)
    ok(_) -> Errors.closed("the link task stopped")
  end
end

def on_event(state: State, event: Link.Event, now: Int) -> Actor.Step[State]
  case state.phase
    Phase.Opening -> while_opening(state, event, now)
    Phase.Open(wires) -> while_open(state, wires, event, now)
    Phase.Closing(wires, _, closers) -> while_closing(state, wires, closers, event, now)
    Phase.Draining(_, closers) -> while_draining(state, closers, event)
  end
end

def while_opening(state: State, event: Link.Event, now: Int) -> Actor.Step[State]
  case event
    Link.Event.Opened(tune, outbox) ->
      beat = Heartbeat.start(tune.heartbeat, now)
      _ = state.ready.send(ok(tune), 0)
      made: Result[Channels.State[Who]] = Channels.new(Channels.limit_of(tune), tune.frame_max)
      case made
        ok(channels) ->
          wires = Wires(
            tune: tune,
            outbox: outbox,
            beat: beat,
            channels: channels,
            room: Rooms.new(state.room_bytes, state.room_items),
            sinks: Sinks.new(),
            prefetch: {},
          )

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

def while_open(state: State, wires: Wires, event: Link.Event, now: Int) -> Actor.Step[State]
  case event
    Link.Event.Command(method) -> on_method(state, wires, method, now)
    Link.Event.ChannelMethod(id, method) -> on_channel_method(state, wires, id, method, now)
    Link.Event.ChannelCommand(id, command) -> on_channel_command(state, wires, id, command, now)
    Link.Event.Other(frame) -> unexpected(state, wires, frame, now)
    Link.Event.Ended(e) -> told_if_protocol(state, wires, e, now)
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
  now: Int,
) -> Actor.Step[State]
  case event
    Link.Event.Command(Frames.Method.ConnectionCloseOk) -> closed_clean(state, closers)
    Link.Event.Command(Frames.Method.ConnectionClose(_)) ->
      _ = queue(wires, Frames.Method.ConnectionCloseOk, now)
      drain(state, wires, closers, now)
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

def on_method(state: State, wires: Wires, method: Frames.Method, now: Int) -> Actor.Step[State]
  case method
    Frames.Method.ConnectionClose(close) -> closed_by_broker(state, wires, close, now)
    Frames.Method.ConnectionBlocked(reason) ->
      notify(state.notices, Connect.Notice.Blocked(Failure.printable(reason)))
      Actor.continue(state)
    Frames.Method.ConnectionUnblocked ->
      notify(state.notices, Connect.Notice.Unblocked)
      Actor.continue(state)
    _ -> told_why(state, wires, Failure.COMMAND_INVALID, "#{method.name} is not expected on an open connection", now)
  end
end

# A header or a body with no method before it: it is out of turn on any channel, and on one that is not open it is also
# a channel that does not exist.
def unexpected(state: State, wires: Wires, frame: Frames.Frame, now: Int) -> Actor.Step[State]
  if frame.channel == 0 or Channels.open?(wires.channels, frame.channel)
    return told_why(
      state,
      wires,
      Failure.UNEXPECTED_FRAME,
      "a #{frame.kind.name} frame arrives on channel #{frame.channel}, where none is expected",
      now,
    )
  end

  told_why(state, wires, Failure.CHANNEL_ERROR, "a frame arrives on channel #{frame.channel}, which is not open", now)
end

def on_channel_method(state: State, wires: Wires, id: Int, method: Frames.Method, now: Int) -> Actor.Step[State]
  case Channels.on_method(wires.channels, id, method, now)
    ok(step) -> apply(state, wires, step, now)
    error(e) -> told_if_protocol(state, wires, e, now)
  end
end

def on_channel_command(state: State, wires: Wires, id: Int, command: Content.Command, now: Int) -> Actor.Step[State]
  case Channels.on_command(wires.channels, id, command, now)
    ok(step) -> apply(state, wires, step, now)
    error(e) -> told_if_protocol(state, wires, e, now)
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
def on_publish(state: State, job: Job, reply: Actor.Reply[Result[Sent]], now: Int) -> Actor.Step[State]
  case state.phase
    Phase.Open(wires) -> publish_open(state, wires, job, reply, now)
    _ ->
      refused: Result[Sent] = Request.ending(state.ended, "the connection is closing")
      _ = Actor.reply(reply, refused)
      Actor.continue(state)
  end
end

def publish_open(state: State, wires: Wires, job: Job, reply: Actor.Reply[Result[Sent]], now: Int) -> Actor.Step[State]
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

      fresh = wires.with(room: written_room(state, wires))
      stored = state.with(phase: Phase.Open(fresh))
      if now >= job.deadline or not Rooms.fits?(fresh.room, job.bytes)
        _ = Actor.reply(reply, ok(Sent.Later))
        return Actor.continue(stored)
      end

      publish_numbered(stored, fresh, job, reply, now)
  end
end

def publish_numbered(
  state: State,
  wires: Wires,
  job: Job,
  reply: Actor.Reply[Result[Sent]],
  now: Int,
) -> Actor.Step[State]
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
        ok(block) -> publish_write(state, wires, numbered, block, reply, now)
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
  now: Int,
) -> Actor.Step[State]
  return Actor.continue(state) if not Actor.reply(reply, ok(Sent.Queued(numbered.number)))

  case write(wires.with(channels: numbered.state), block, now)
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

# The room of the wires with what the writer has written so far (read from the link when it is asked).
def written_room(state: State, wires: Wires) -> Rooms.Room
  Rooms.written(wires.room, Link.written(state.seen), Link.written_items(state.seen))
end

# A write that fails because the writer ended is not the end yet: the link tells it when it has read what the broker
# said.
def lost_if_open(state: State, wires: Wires, e: Error) -> Actor.Step[State]
  return Actor.continue(state) if wires.outbox.closed?

  lost(state, e)
end

# What the rules of the channels decided for a message of a caller: the frames are written and the callers answered. A
# connection that is not open refuses it.
def with_channels(
  state: State,
  reply: Who,
  decide: Fn[Channels.State[Who], Channels.Step[Who]],
  now: Int,
) -> Actor.Step[State]
  case state.phase
    Phase.Open(wires) -> apply(state, wires, decide.call(wires.channels), now)
    _ ->
      refused: Result[Channels.Reply] = Request.ending(state.ended, "the connection is closing")
      _ = Actor.reply(reply, refused)
      Actor.continue(state)
  end
end

# An answer that its caller did not take is left to `Channels.untaken`. A write that fails because the writer ended is
# not the end yet: the link tells it when it has read what the broker said.
def apply(state: State, wires: Wires, step: Channels.Step[Who], now: Int) -> Actor.Step[State]
  channels = step.state
  frames = step.frames
  dropped = step.dropped
  for answer in step.answers
    if not Actor.reply(answer.to, answer.outcome)
      left = Channels.untaken(channels, answer)
      channels = left.state
      frames = frames + left.frames
      dropped = dropped + left.dropped
    end
  end

  sinks = wires.sinks
  for delivered in step.deliveries
    if not Sinks.deliver(sinks, delivered)
      unread = Channels.unread(channels, delivered.id, delivered, now)
      channels = unread.state
      frames = frames + unread.frames
      sinks = Sinks.overflow(sinks, delivered.id, delivered.deliver.consumer_tag)
    end
  end

  for ended in step.ended + dropped
    sinks = Sinks.finish(sinks, ended)
  end

  moved = wires.with(
    channels: channels,
    sinks: closed_sinks(channels, sinks),
    prefetch: open_prefetch(channels, wires.prefetch),
  )

  case flush(state, moved, frames, now)
    ok(next) -> Actor.continue(next)
    error(e) -> lost(state.with(phase: Phase.Open(moved)), e)
  end
end

# The consumers of a channel that is not open any more (the ones that were started have their end told already) end
# with `amqp.closed.channel`: one that did not start has no end of its own.
def closed_sinks(channels: Channels.State[Who], sinks: Sinks.Sinks) -> Sinks.Sinks
  left = sinks
  for id in Sinks.ids(sinks)
    if not Channels.open?(channels, id)
      gone: Result[Void] = Errors.closed_channel("the channel is closed", none)
      case gone
        error(e) -> left = Sinks.release(left, id, e)
        ok(_) -> nil
      end
    end
  end

  left
end

# The prefetch of the channels that are open: the id of a channel that closed may be given to another.
def open_prefetch(channels: Channels.State[Who], prefetch: Map[Int, Int]) -> Map[Int, Int]
  kept = prefetch
  for id in prefetch.keys
    if not Channels.open?(channels, id)
      kept = kept.delete(id)
    end
  end

  kept
end

# The frames are written. A queue that is closed is a writer that ended: the state is kept, as for a heartbeat, and the
# end comes from the link with what the broker said before it closed.
def flush(state: State, wired: Wires, frames: List[Bytes], now: Int) -> Result[State]
  case write_frames(wired, frames, now)
    ok(written) -> ok(state.with(phase: Phase.Open(written)))
    error(e) ->
      return error(e) if not wired.outbox.closed?

      ok(state.with(phase: Phase.Open(wired)))
  end
end

def fail_channels(wires: Wires, e: Error) -> Void
  step = Channels.fail_all(wires.channels, e)
  for answer in step.answers
    _ = Actor.reply(answer.to, answer.outcome)
  end

  sinks = wires.sinks
  for ended in step.ended
    sinks = Sinks.finish(sinks, ended)
  end

  Sinks.release_all(sinks, e)
end

def write_frames(wires: Wires, frames: List[Bytes], now: Int) -> Result[Wires]
  written = wires
  for frame in frames
    written = try write(written, frame, now)
  end

  ok(written)
end

# The broker closed: `close-ok`, the error of its reply code as the notice, and the writer sends what is queued.
def closed_by_broker(state: State, wires: Wires, close: Frames.Close, now: Int) -> Actor.Step[State]
  why: Result[Void] = Failure.of_close(close, Failure.Scope.Connection)
  answered = queue(wires, Frames.Method.ConnectionCloseOk, now)
  case why
    error(e) -> ended_flushed(state, wires, e, now)
    ok(_) -> Actor.continue(written(state, answered))
  end
end

# The broker broke the protocol: it is told with the reply code (`connection.close`), then the writer sends what is
# queued and the socket closes.
def told_why(state: State, wires: Wires, code: Int, text: String, now: Int) -> Actor.Step[State]
  why: Result[Void] = error("amqp: #{text}", kind: Errors.PROTOCOL, code: code)
  case why
    error(e) -> told(state, wires, e, code, text, now)
    ok(_) -> Actor.continue(state)
  end
end

def told_if_protocol(state: State, wires: Wires, e: Error, now: Int) -> Actor.Step[State]
  case e.code
    some(code) if e.is_a?(Errors.PROTOCOL) -> told(state, wires, e, code, e.message, now)
    _ -> lost(state, e)
  end
end

def told(state: State, wires: Wires, e: Error, code: Int, text: String, now: Int) -> Actor.Step[State]
  shown = Failure.reply_text(text)
  _ = queue(
    wires,
    Frames.Method.ConnectionClose(Frames.Close(code: code, text: shown, class_id: 0, method_id: 0)),
    now,
  )

  ended_flushed(state, wires, e, now)
end

def on_close(state: State, reply: Actor.Reply[Result[Void]], deadline: Int, now: Int) -> Actor.Step[State]
  case state.phase
    Phase.Opening ->
      _ = Actor.reply(reply, ok())
      Actor.continue(state)
    Phase.Open(wires) -> begin_close(state, wires, reply, deadline, now)
    Phase.Closing(wires, current, closers) ->
      later = [current, deadline].max.unwrap!
      Actor.continue(state.with(phase: Phase.Closing(wires, later, closers.push(reply))))
    Phase.Draining(_, _) ->
      _ = Actor.reply(reply, ok())
      Actor.continue(state)
  end
end

def begin_close(
  state: State,
  wires: Wires,
  reply: Actor.Reply[Result[Void]],
  deadline: Int,
  now: Int,
) -> Actor.Step[State]
  fail_closing(wires)
  goodbye = Frames.Close(code: REPLY_SUCCESS, text: "Goodbye", class_id: 0, method_id: 0)
  case queue(wires, Frames.Method.ConnectionClose(goodbye), now)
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
  Shutdown.stop_tasks(state.link, state.keeper, state.flush_ms)
  Actor.done(state)
end

# The connection ended without a call to `close`: the link is stopped (the socket is closed).
def lost(state: State, e: Error) -> Actor.Step[State]
  conclude(state, e)
  Shutdown.stop_tasks(state.link, state.keeper, state.flush_ms)
  Actor.done(state)
end

def lost_by(state: State, why: Result[Void]) -> Actor.Step[State]
  case why
    error(e) -> lost(state, e)
    ok(_) -> Actor.continue(state)
  end
end

# The same, when the last frame is queued and must go out first: the writer closes the socket once it has written it.
def ended_flushed(state: State, wires: Wires, e: Error, now: Int) -> Actor.Step[State]
  conclude(state, e)
  drain(state, wires, [], now)
end

def drain(state: State, wires: Wires, closers: List[Actor.Reply[Result[Void]]], now: Int) -> Actor.Step[State]
  wires.outbox.close
  Actor.continue(state.with(phase: Phase.Draining(now + state.flush_ms, closers)))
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
def queue(wires: Wires, method: Frames.Method, now: Int) -> Result[Wires]
  write(wires, try Methods.frame(0, method, wires.tune.frame_max), now)
end

def write(wires: Wires, frame: Bytes, now: Int) -> Result[Wires]
  case wires.outbox.send(frame, 0)
    ok(_) -> ok(wires.with(beat: Heartbeat.sent(wires.beat, now), room: Rooms.queue(wires.room, frame.size)))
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
def watch(state: State, now: Int) -> Result[State]
  case state.phase
    Phase.Open(wires) -> watch_open(state, wires, now)
    Phase.Closing(_, deadline, _) ->
      return Errors.timeout("the broker did not answer connection.close in time") if now >= deadline

      ok(state)
    Phase.Draining(deadline, _) ->
      return Errors.timeout("the last frame was not written in time") if now >= deadline

      ok(state)
    Phase.Opening -> ok(state)
  end
end

def watch_open(state: State, wires: Wires, now: Int) -> Result[State]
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
  case write(wires, Wire.heartbeat(), now)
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
  now = Time.monotonic_ms()
  case watch(expired(state, now), now)
    ok(watched) -> Actor.continue(watched)
    error(e) -> lost(state, e)
  end
end

# The callers of a confirm whose time is over are answered with `amqp.timeout`.
def expired(state: State, now: Int) -> State
  case state.phase
    Phase.Open(wires) ->
      step = Channels.expire(wires.channels, now)
      for answer in step.answers
        _ = Actor.reply(answer.to, answer.outcome)
      end

      state.with(phase: Phase.Open(wires.with(channels: step.state)))
    _ -> state
  end
end

def terminate(state: State) -> Void
  case state.phase
    Phase.Open(wires) ->
      release_sinks(wires)
      Shutdown.release(state.notices, some(wires.outbox))
    Phase.Closing(wires, _, _) ->
      release_sinks(wires)
      Shutdown.release(state.notices, some(wires.outbox))
    Phase.Draining(_, _) -> Shutdown.release(state.notices, none)
    Phase.Opening -> Shutdown.release(state.notices, none)
  end
end

# The session ends in any way (also a crash or a cancel): the consumers that still read are told, and not left to wait.
def release_sinks(wires: Wires) -> Void
  ending: Result[Void] = Errors.closed("the connection ended")
  case ending
    error(e) -> Sinks.release_all(wires.sinks, e)
    ok(_) -> nil
  end
end
