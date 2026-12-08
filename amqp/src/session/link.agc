## The socket of a connection, in tasks. The link task opens the socket, so it owns it, runs the opening with the pure
## rules of `Handshake`, and then reads frames and tells the session what they are. The writer task, which the link
## starts, is the only task that writes after the opening: it takes finished frames from a bounded channel and writes
## them in order, so the frames of two commands never mix. The link decides nothing about the connection (that is the
## session's work): it reads, decodes and reports.
##
## Frames are read with no time limit once the connection is open, because a read that times out closes the socket:
## whoever owns the link has to watch the time and stop it when the peer is silent: the session does it with the
## heartbeat, and with the heartbeat off nothing watches, so a broker that goes silent is not noticed. The link stamps
## every chunk that arrives in the `seen` table, which the session reads, so a big frame that comes slowly counts as a
## sign of life.
##
## The reader is the only one that tells the end of the link. A failed write closes the channel of the writer and
## nothing else, so the reader goes on to the end of what the broker sent (a `connection.close` that crossed the
## failed write is not lost) and tells the end once, with the write failure as its cause.

import Content from "../protocol/content"
import Errors from "../errors"
import Handshake from "../connection/handshake"
import Methods from "../protocol/methods"
import Frames from "../protocol/frames"
import Wire from "../protocol/wire"

# The most channels that a connection uses, whatever `channel_max` it agreed (the size of the outbox follows it).
MAX_CHANNELS = 4_096
## The publishes that may wait for the writer at once (`Session.Start` sets the room of a connection).
PUBLISH_ITEMS = 256
# The frames that the opening reads may be this big: the broker has not told its frame-max yet (a `connection.start` of
# RabbitMQ has about 600 bytes). The frames that it writes are at most `Frames.MIN_FRAME_MAX`, since the specification
# makes a peer read that much until the tune (RabbitMQ reads more); `Handshake.begin` keeps the login small enough.
OPENING_FRAME_MAX = 131_072
# The reply codes that the session sends when the broker breaks the protocol. A class or a method that is not known has
# its own, 540 (`Methods.decode`).
FRAME_ERROR = 501
SYNTAX_ERROR = 502

## What the link tells the session, in order: the opening ended (`Opened` with the limits and the channel that the
## writer reads) or failed (`Failed`), then each method of the connection (channel 0), each method of a channel
## (`ChannelMethod`), each method of a channel that comes with a message once the message is whole (`ChannelCommand`:
## the link assembles it, one frame at a time, and a heartbeat in the middle is not part of it) and each other frame that the broker sent (a header or a body with no method before it), then, once, the end of the link
## (`Ended`) with the error that says why. A frame or a method that breaks the protocol ends the link with an
## `amqp.protocol` error that has the reply code to tell the broker. A write that failed is the cause of an end that is
## a lost socket.
##
## The writer goes on after `Ended`, so that a frame queued in answer (a `connection.close`) goes out: whoever heard
## `Ended` closes the channel of the writer when it has nothing more to queue, and the writer then closes the socket.
## The link waits `write_timeout_ms` for that; then it stops the writer, which closes the channel of the writer and the
## socket. So the channel is always closed when the link has ended, also when it was cancelled. `write_timeout_ms` is
## also the time of each send of at most 1 MiB, not of a whole frame.
enum Event
  Opened(Frames.Tune, Channel[Bytes])
  Failed(Error)
  Command(Frames.Method)
  ChannelMethod(Int, Frames.Method)
  ChannelCommand(Int, Content.Command)
  Other(Frames.Frame)
  Ended(Error)
end

## What the link and the writer need: where to connect, how the connection opens, the time they have, the table of the
## time of the last read, and how to tell the session (`report` gives an error when the session is gone or does not
## take messages).
struct Dial
  host: String
  port: Int
  config: Handshake.Config
  connect_timeout_ms: Int
  write_timeout_ms: Int
  max_body: Int = Content.MAX_BODY
  publish_items: Int = PUBLISH_ITEMS
  seen: ATS[String, Int]
  report: Fn[Event, Result[Void]]
end

## A table for `Dial.seen`.
def new_seen() -> ATS[String, Int] = ATS.new()

## The monotonic time of the last chunk that arrived, in milliseconds, or `default` before the first.
def last_read(seen: ATS[String, Int], default: Int) -> Int = seen.get(SEEN).unwrap_or(default)

## The bytes that the writer has written since the connection opened, in the `seen` table: the session counts what it
## queued, and the difference is what waits. The count is for one connection, since the table is made for each session.
def written(seen: ATS[String, Int]) -> Int = seen.get(WRITTEN).unwrap_or(0)

## The items (frames or blocks of frames) that the writer has written, counted in the same way.
def written_items(seen: ATS[String, Int]) -> Int = seen.get(ITEMS).unwrap_or(0)

## The channels that the connection uses: the `channel_max` that was agreed, and at most `MAX_CHANNELS`.
def channel_limit(tune: Frames.Tune) -> Int = [tune.channel_max, MAX_CHANNELS].min.unwrap!

## The task of the link: connects, opens the connection (`connect_timeout_ms` for both), and reads until the socket
## ends, and the writer sends what is queued. It closes the socket when it returns.
def run(dial: Dial) -> Void
  deadline = Time.monotonic_ms() + dial.connect_timeout_ms
  stamp(dial.seen)
  case open(dial, deadline)
    ok(opened) -> serve(dial, opened)
    error(e) -> _ = dial.report(Event.Failed(e))
  end
end

private

SEEN = "seen"
WRITTEN = "written"
ITEMS = "items"
# The items that wait for the writer, as a budget: two for each channel that can be open (a call, and its close) and
# 64 for the session's own (a heartbeat, a close, an answer to `channel.flow`), which the session never holds back, and
# `Dial.publish_items` for the publishes, which wait for room before they are queued. So a producer cannot fill the
# queue that the session needs, and a session that finds the outbox full has a writer that is stuck.
FRAMES_PER_CHANNEL = 2
SESSION_FRAMES = 64
# TCP.send_bytes and TCP.recv_bytes take at most 1 MiB.
IO_PIECE = 1_048_576
IDLE_MS = 1_000
JOIN_READS = 1_024

struct Open
  socket: TCP.Socket
  tune: Frames.Tune
end

# Where to read from and until when (`none`: with no limit).
struct Reader
  socket: TCP.Socket
  seen: ATS[String, Int]
  deadline: Optional[Int]
end

# The writer task owns the socket and its three channels, so when it ends, also when it is cancelled with the link, the
# socket and the channel of frames close. `failed` holds the error of the write that failed, for the reader to use as
# the cause of the end; `ended` is closed by the link when the reader has ended.
struct Writer
  socket: TCP.Socket
  seen: ATS[String, Int]
  outbox: Channel[Bytes]
  failed: Channel[Error]
  ended: Channel[Bool]
  timeout_ms: Int
end

# The messages of the broker that are being put together: the methods that wait for their message by channel, and the
# memory of their body frames that they hold together (`Pending.cost`). A message is bounded by `max_body`, and so are
# all of them at once.
struct Holding
  pending: Map[Int, Content.Pending]
  held: Int
end

# What the content of the broker may take: `max_body` bytes at a time in all, and the channels that can be open.
struct Bounds
  max_body: Int
  channels: Int
end

# What a frame came to: the event that it makes, if any, and what is held for the messages that wait.
struct Heard
  event: Optional[Event]
  holding: Holding
end

def stamp(seen: ATS[String, Int]) -> Void
  seen.put(SEEN, Time.monotonic_ms())
end

def open(dial: Dial, deadline: Int) -> Result[Open]
  socket = try connect(dial, deadline)
  reader = Reader(socket: socket, seen: dial.seen, deadline: some(deadline))
  case handshake(reader, dial.config, deadline)
    ok(tune) -> ok(Open(socket: socket, tune: tune))
    error(e) ->
      TCP.close(socket)
      error(e)
  end
end

def connect(dial: Dial, deadline: Int) -> Result[TCP.Socket]
  case TCP.connect(dial.host, dial.port, try left(deadline))
    ok(socket) -> ok(socket)
    error(e) if e.is_a?("net.timeout") -> Errors.timeout("the connection did not open in time")
    error(e) -> Errors.connect_failed("cannot connect to #{dial.host}:#{dial.port}", e)
  end
end

# The time left until the deadline, in milliseconds.
def left(deadline: Int) -> Result[Int]
  remaining = deadline - Time.monotonic_ms()
  return Errors.timeout("the connection did not open in time") if remaining <= 0

  ok(remaining)
end

def handshake(reader: Reader, config: Handshake.Config, deadline: Int) -> Result[Frames.Tune]
  state = try Handshake.begin(config)
  try send(reader.socket, Wire.protocol_header(), deadline)
  agreed: Optional[Frames.Tune] = none
  while agreed.none?
    method = try read_method(reader, state)
    step = try Handshake.step(state, method)
    for reply in step.send
      try send(reader.socket, try Methods.frame(0, reply, Frames.MIN_FRAME_MAX), deadline)
    end

    state = step.state
    agreed = Handshake.ready(state)
  end

  ok(agreed.unwrap!)
end

def send(socket: TCP.Socket, bytes: Bytes, deadline: Int) -> Result[Void]
  case write_all(socket, bytes, try left(deadline))
    ok(_) -> ok()
    error(e) if e.is_a?("net.timeout") -> Errors.timeout("the connection did not open in time")
    error(e) -> Errors.closed_by("the connection ended while it opened", e)
  end
end

# The next method of the broker in the opening. A broker that closes the socket cleanly right after `start-ok`, between
# two frames, is refusing the login (RabbitMQ without `authentication_failure_close` does it), so that is `amqp.auth`.
# A reset, or a close in the middle of a frame, is a lost connection. Once the tune is agreed the broker may send
# heartbeats, which are skipped (their chunk was stamped).
def read_method(reader: Reader, state: Handshake.State) -> Result[Frames.Method]
  while true
    case try read_frame(reader, OPENING_FRAME_MAX)
      some(frame) -> return method_of(frame) if not (frame.kind == Frames.FrameKind.Heartbeat and tuned(state))
      none ->
        if refused_after(state)
          return error("amqp: the broker closed the connection after the login", kind: Errors.AUTH)
        end

        return Errors.closed("the broker closed the connection while it opened")
    end
  end

  Errors.closed("the broker closed the connection while it opened")
end

def tuned(state: Handshake.State) -> Bool
  case state
    Handshake.State.AwaitOpenOk(_) -> true
    Handshake.State.Ready(_) -> true
    Handshake.State.AwaitStart(_) -> false
    Handshake.State.AwaitTune(_) -> false
  end
end

def refused_after(state: Handshake.State) -> Bool
  case state
    Handshake.State.AwaitTune(_) -> true
    Handshake.State.AwaitStart(_) -> false
    Handshake.State.AwaitOpenOk(_) -> false
    Handshake.State.Ready(_) -> false
  end
end

def method_of(frame: Frames.Frame) -> Result[Frames.Method]
  if frame.kind != Frames.FrameKind.Method or frame.channel != 0
    return Errors.protocol("the broker sent a frame that is not a method of the connection while it opened")
  end

  Methods.decode(frame.payload)
end

# One frame, or none when the broker closed the connection cleanly between two frames. The head is read first and its
# size is checked against `frame_max` before the rest is read. A broker that answers the protocol header with its own
# (`AMQP` and a version) does not speak this version.
def read_frame(reader: Reader, frame_max: Int) -> Result[Optional[Frames.Frame]]
  first = try read_some(reader, Wire.HEAD_BYTES)
  return ok(none) if first.empty?

  stamp(reader.seen)
  head = try read_more(reader, first, Wire.HEAD_BYTES)
  if head.slice(0, 4) == "AMQP".bytes
    return Errors.protocol("the broker does not speak AMQP 0-9-1 and answered with its own protocol header")
  end

  rest = try Wire.rest_size(head, frame_max)
  tail = try read_more(reader, "".bytes, rest)
  ok(some(try Wire.decode(head + tail, frame_max)))
end

# The bytes up to `count`, from as many reads as it takes (a read may give fewer); `have` is what was read already. A
# close before the end cuts a frame. A peer that sends one byte at a time makes a read for each byte, and a list item
# costs about 100 bytes, so the reads are joined every `JOIN_READS` of them: the memory is the frame plus that many
# small items, not an item for each byte.
def read_more(reader: Reader, have: Bytes, count: Int) -> Result[Bytes]
  joined: List[Bytes] = []
  recent = [have]
  size = have.size
  while size < count
    got = try read_some(reader, [count - size, IO_PIECE].min.unwrap!)
    return Errors.closed("the broker closed the connection in the middle of a frame") if got.empty?

    stamp(reader.seen)
    recent = recent.push(got)
    size += got.size
    if recent.size >= JOIN_READS
      joined = joined.push(Bytes.concat(recent))
      recent = []
    end
  end

  ok(Bytes.concat(joined.push(Bytes.concat(recent))))
end

def read_some(reader: Reader, count: Int) -> Result[Bytes]
  case reader.deadline
    some(deadline) -> read_before(reader, count, deadline)
    none ->
      case TCP.recv_bytes(reader.socket, count)
        ok(bytes) -> ok(bytes)
        error(e) -> Errors.closed_by("the connection ended", e)
      end
  end
end

def read_before(reader: Reader, count: Int, deadline: Int) -> Result[Bytes]
  case TCP.recv_bytes(reader.socket, count, try left(deadline))
    ok(bytes) -> ok(bytes)
    error(e) if e.is_a?("net.timeout") -> Errors.timeout("the connection did not open in time")
    error(e) -> Errors.closed_by("the connection ended while it opened", e)
  end
end

# The connection is open: the writer starts (and owns the socket and its channel), the session is told, and the frames
# are read until the socket ends. The end is told once.
def serve(dial: Dial, open: Open) -> Void
  outbox: Channel[Bytes] = Channel.new(
    FRAMES_PER_CHANNEL * channel_limit(open.tune) + SESSION_FRAMES + dial.publish_items,
  )

  failed: Channel[Error] = Channel.new(1)
  ended: Channel[Bool] = Channel.new(1)
  writer = Task.spawn_owning(
    &write_frames,
    Writer(
      socket: open.socket,
      seen: dial.seen,
      outbox: outbox,
      failed: failed,
      ended: ended,
      timeout_ms: dial.write_timeout_ms,
    ),
  )

  heard = dial.report(Event.Opened(open.tune, outbox)).ok?
  if heard
    reader = Reader(socket: open.socket, seen: dial.seen, deadline: none)
    heard = tell_end(dial, failed, read_until_end(dial, reader, open.tune))
  end

  # A session that is gone cannot close the channel, and there is nothing more to queue.
  if not heard
    outbox.close
  end

  ended.close
  await_writer(dial, writer)
  outbox.close
end

# The end of the link, with the failed write as its cause when the end is a lost socket (a timed out write closes the
# socket, so the read may end first: then the cause is the read's own). Whether the session heard it.
def tell_end(dial: Dial, failed: Channel[Error], result: Result[Void]) -> Bool
  Task.sleep(0)
  case result
    error(e) ->
      case failed.recv(0)
        ok(cause) if e.is_a?(Errors.CLOSED_CONNECTION) -> tell_failure(dial, Errors.closed_by("a write failed", cause))
        _ -> tell_failure(dial, error(e))
      end

    ok(_) -> false
  end
end

def tell_failure(dial: Dial, failure: Result[Void]) -> Bool
  case failure
    error(e) -> dial.report(Event.Ended(e)).ok?
    ok(_) -> false
  end
end

# After the end, the session has `write_timeout_ms` to close the channel of the writer and the writer has the same to
# send what is queued, and then close the socket. Then the writer is stopped, whatever is left: a connection that ended
# does not wait for a backlog, and a write that is stuck times out by itself in that time too.
def await_writer(dial: Dial, writer: Task[Void]) -> Void
  case Task.await(writer, dial.write_timeout_ms)
    Await.Done(_) -> nil
    Await.TimedOut -> Task.cancel(writer)
  end
end

# Reads and reports frames until one cannot be read or the session does not take it: always an error, the reason. The
# methods that wait for their message are kept by channel until it is whole.
def read_until_end(dial: Dial, reader: Reader, tune: Frames.Tune) -> Result[Void]
  bounds = Bounds(max_body: dial.max_body, channels: channel_limit(tune))
  holding: Result[Holding] = ok(Holding(pending: {}, held: 0))
  while holding.ok?
    holding = read_one(dial, reader, tune.frame_max, bounds, holding.unwrap!)
  end

  case holding
    error(e) -> error(e)
    ok(_) -> ok()
  end
end

def read_one(dial: Dial, reader: Reader, frame_max: Int, bounds: Bounds, holding: Holding) -> Result[Holding]
  heard = try read_event(reader, frame_max, bounds, holding)
  case heard.event
    some(event) ->
      case dial.report(event)
        ok(_) -> ok(heard.holding)
        error(e) -> Errors.closed_by("the session does not take frames", e)
      end

    none -> ok(heard.holding)
  end
end

# A heartbeat is no event: its chunk was stamped. What breaks the protocol carries the code to tell the broker. The
# broker that closes the socket between two frames ends the link.
def read_event(reader: Reader, frame_max: Int, bounds: Bounds, holding: Holding) -> Result[Heard]
  case try with_code(read_frame(reader, frame_max), FRAME_ERROR)
    some(frame) -> frame_event(frame, bounds, holding)
    none -> Errors.closed("the broker closed the connection")
  end
end

# The frames of channel 0 are never content: a heartbeat between the frames of a message is legal. On another channel,
# the frames after a method that carries a message are its header and bodies; a method there is out of turn.
def frame_event(frame: Frames.Frame, bounds: Bounds, holding: Holding) -> Result[Heard]
  return ok(Heard(event: none, holding: holding)) if frame.kind == Frames.FrameKind.Heartbeat

  if frame.channel != 0 and holding.pending.has_key?(frame.channel)
    return continued(frame, holding.pending.get(frame.channel).unwrap!, bounds, holding)
  end

  case frame.kind
    Frames.FrameKind.Method if frame.channel == 0 ->
      ok(
        Heard(
          event: some(Event.Command(try with_code(Methods.decode(frame.payload), SYNTAX_ERROR))),
          holding: holding,
        ),
      )
    Frames.FrameKind.Method ->
      begun(frame, try with_code(Methods.decode(frame.payload), SYNTAX_ERROR), bounds, holding)
    _ -> ok(Heard(event: some(Event.Other(frame)), holding: holding))
  end
end

# A method on a channel: it waits for its message, or it is the event. A message is accepted only where the session
# would take it, before any of its bytes are held: `basic.publish` is not for a client, and a channel above the limit
# cannot be open.
def begun(frame: Frames.Frame, method: Frames.Method, bounds: Bounds, holding: Holding) -> Result[Heard]
  if not Content.carries?(method)
    return ok(Heard(event: some(Event.ChannelMethod(frame.channel, method)), holding: holding))
  end

  case method
    Frames.Method.BasicPublish(_) ->
      return Errors.breach("the broker sent a basic.publish, which only a client sends", Errors.COMMAND_INVALID)
    _ -> nil
  end

  if frame.channel > bounds.channels
    return Errors.breach("a message arrives on channel #{frame.channel}, which cannot be open", Errors.CHANNEL_ERROR)
  end

  waiting = holding.pending.put(frame.channel, Content.begin(method))
  ok(Heard(event: none, holding: holding.with(pending: waiting)))
end

# A frame of the message of its channel. The memory held in all channels never passes `max_body`: it is counted as the
# cost of the body frames that wait (`Content.part_cost`, at least `PART_COST` for each, so tiny frames count too).
# What this message holds is replaced by what it holds now, and a message that is whole leaves what is held. The frame
# that completes a message costs its payload only, since the parts are joined at once and given back: a message within
# `max_body` is not refused for the shape of its last frame.
def continued(frame: Frames.Frame, pending: Content.Pending, bounds: Bounds, holding: Holding) -> Result[Heard]
  case try with_code(Content.feed(pending, frame, bounds.max_body), SYNTAX_ERROR)
    Content.Progress.Waiting(next) -> held(frame, next.cost, some(next), none, bounds, holding)
    Content.Progress.Complete(command) ->
      event = Event.ChannelCommand(frame.channel, command)
      held(frame, pending.cost + last_cost(frame), none, some(event), bounds, holding)
  end
end

def last_cost(frame: Frames.Frame) -> Int
  return 0 if frame.kind != Frames.FrameKind.Body

  frame.payload.size
end

def held(
  frame: Frames.Frame,
  size: Int,
  next: Optional[Content.Pending],
  event: Optional[Event],
  bounds: Bounds,
  holding: Holding,
) -> Result[Heard]
  before = holding.pending.get(frame.channel).map { |pending| pending.cost }.unwrap_or(0)
  total = holding.held - before + size
  if total > bounds.max_body
    return Errors.breach(
      "the messages of the broker hold #{total} bytes, over the limit of #{bounds.max_body}",
      SYNTAX_ERROR,
    )
  end

  case next
    some(pending) ->
      ok(Heard(event: none, holding: Holding(pending: holding.pending.put(frame.channel, pending), held: total)))
    none ->
      ok(
        Heard(
          event: event,
          holding: Holding(pending: holding.pending.delete(frame.channel), held: holding.held - before),
        ),
      )
  end
end

def with_code[T](result: Result[T], code: Int) -> Result[T]
  case result
    ok(value) -> ok(value)
    error(e) if e.is_a?(Errors.PROTOCOL) -> error(e.message, kind: e.kind, code: e.code.unwrap_or(code))
    error(e) -> error(e)
  end
end

# Writes each frame of the outbox, in order, until it is closed and empty (every frame that was queued is out, and then
# the socket closes) or a write fails or times out. A failed write closes the channel and keeps the socket open until
# the reader has ended, so that the reader gets to the end of what the broker sent. A write that times out closes the
# socket by itself (the runtime does it), so what is still unread in the socket is lost then.
def write_frames(writer: Writer) -> Void
  total = 0
  items = 0
  while true
    case writer.outbox.recv(IDLE_MS)
      ok(bytes) ->
        case write_all(writer.socket, bytes, writer.timeout_ms)
          ok(_) ->
            total += bytes.size
            items += 1
            writer.seen.put(WRITTEN, total)
            writer.seen.put(ITEMS, items)
          error(e) ->
            _ = writer.failed.send(e, 0)
            writer.outbox.close
            wait_for_end(writer)
            return
        end

      error(_) -> break if writer.outbox.closed? and writer.outbox.empty?
    end
  end

  TCP.close(writer.socket)
end

# The socket stays open until the reader has ended, to be read to its end.
def wait_for_end(writer: Writer) -> Void
  while not writer.ended.closed?
    _ = writer.ended.recv(IDLE_MS)
  end
end

# Every piece has the time: a frame may be bigger than what one send takes.
def write_all(socket: TCP.Socket, bytes: Bytes, timeout_ms: Int) -> Result[Void]
  offset = 0
  while offset < bytes.size
    piece = bytes.slice(offset, [IO_PIECE, bytes.size - offset].min.unwrap!)
    try TCP.send_bytes(socket, piece, timeout_ms)
    offset += piece.size
  end

  ok()
end
