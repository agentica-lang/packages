## The socket of a connection, in tasks. The link task opens the socket, so it owns it, runs the opening with the pure
## rules of `Handshake`, and then reads frames and tells the session what they are. The writer task, which the link
## starts, is the only task that writes after the opening: it takes finished frames from a bounded channel and writes
## them in order, so the frames of two commands never mix. The link decides nothing about the connection (that is the
## session's work): it reads, decodes and reports.
##
## Frames are read with no time limit once the connection is open, because a read that times out closes the socket:
## the session watches the time (the heartbeat) and stops the link when the peer is silent. The link stamps every
## chunk that arrives in the `seen` table, so a big frame that comes slowly counts as a sign of life.

import Errors from "errors"
import Handshake from "handshake"
import Methods from "methods"
import Types from "types"
import Wire from "wire"

# A frame waits here for the writer: a session that finds it full has a writer that is stuck.
OUTBOX_FRAMES = 64
# The frames of the opening may be this big: the broker has not told its frame-max yet (a `connection.start` of
# RabbitMQ has about 600 bytes).
OPENING_FRAME_MAX = 131_072
# The reply codes that the session sends when the broker breaks the protocol.
FRAME_ERROR = 501
SYNTAX_ERROR = 502

## What the link tells the session, in order: the opening ended (`Opened` with the limits and the channel that the
## writer reads) or failed (`Failed`), then each method of the connection (channel 0) and each other frame that the
## broker sent, then the end of the link (`Ended`) with the error that says why. A frame or a method that breaks the
## protocol ends the link with an `amqp.protocol` error that has the reply code to tell the broker. The writer goes on
## after `Ended`, so that a frame queued in answer (a `connection.close`) goes out: whoever heard `Ended` closes the
## channel of the writer when it has nothing more to queue, and the writer then closes the socket.
enum Event
  Opened(Types.Tune, Channel[Bytes])
  Failed(Error)
  Command(Types.Method)
  Other(Types.Frame)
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
  seen: ATS[String, Int]
  report: Fn[Event, Result[Void]]
end

## A table for `Dial.seen`.
def new_seen() -> ATS[String, Int] = ATS.new()

## The monotonic time of the last chunk that arrived, in milliseconds, or `default` before the first.
def last_read(seen: ATS[String, Int], default: Int) -> Int = seen.get(SEEN).unwrap_or(default)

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
# TCP.send_bytes and TCP.recv_bytes take at most 1 MiB.
IO_PIECE = 1_048_576
IDLE_MS = 1_000

struct Open
  socket: TCP.Socket
  tune: Types.Tune
end

# Where to read from and until when (`none`: with no limit).
struct Reader
  socket: TCP.Socket
  seen: ATS[String, Int]
  deadline: Optional[Int]
end

struct Writer
  socket: TCP.Socket
  outbox: Channel[Bytes]
  timeout_ms: Int
  report: Fn[Event, Result[Void]]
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

def handshake(reader: Reader, config: Handshake.Config, deadline: Int) -> Result[Types.Tune]
  state = try Handshake.begin(config)
  try send(reader.socket, Wire.protocol_header(), deadline)
  agreed: Optional[Types.Tune] = none
  while agreed.none?
    method = try read_method(reader, state)
    step = try Handshake.step(state, method)
    for reply in step.send
      try send(reader.socket, try Methods.frame(0, reply, OPENING_FRAME_MAX), deadline)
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

# The next method of the broker in the opening. A broker that closes the socket right after `start-ok` is refusing the
# login (RabbitMQ without `authentication_failure_close` does it), so that is `amqp.auth` and not a lost connection.
def read_method(reader: Reader, state: Handshake.State) -> Result[Types.Method]
  case read_frame(reader, OPENING_FRAME_MAX)
    ok(frame) -> method_of(frame)
    error(e) if e.is_a?(Errors.CLOSED_CONNECTION) and refused_after(state) ->
      error("amqp: the broker closed the connection after the login", kind: Errors.AUTH, cause: e)
    error(e) -> error(e)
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

def method_of(frame: Types.Frame) -> Result[Types.Method]
  if frame.kind != Types.FrameKind.Method or frame.channel != 0
    return Errors.protocol("the broker sent a frame that is not a method of the connection while it opened")
  end

  Methods.decode(frame.payload)
end

# One frame. The head is read first and its size is checked against `frame_max` before the rest is read. A broker that
# answers the protocol header with its own (`AMQP` and a version) does not speak this version.
def read_frame(reader: Reader, frame_max: Int) -> Result[Types.Frame]
  head = try read_exact(reader, Wire.HEAD_BYTES, false)
  if head.slice(0, 4) == "AMQP".bytes
    return Errors.protocol("the broker does not speak AMQP 0-9-1 and answered with its own protocol header")
  end

  rest = try Wire.rest_size(head, frame_max)
  tail = try read_exact(reader, rest, true)
  Wire.decode(head + tail, frame_max)
end

# `count` bytes, from as many reads as it takes (a read may give fewer). A close with no byte read, outside a frame, is
# the end of the connection; any other close cuts a frame.
def read_exact(reader: Reader, count: Int, in_frame: Bool) -> Result[Bytes]
  parts: List[Bytes] = []
  have = 0
  while have < count
    got = try read_some(reader, [count - have, IO_PIECE].min.unwrap!)
    if got.empty?
      return Errors.closed("the broker closed the connection in the middle of a frame") if in_frame or have > 0

      return Errors.closed("the broker closed the connection")
    end

    stamp(reader.seen)
    parts = parts.push(got)
    have += got.size
  end

  ok(Bytes.concat(parts))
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

# The connection is open: the writer starts, the session is told, and the frames are read until the socket ends.
def serve(dial: Dial, open: Open) -> Void
  outbox: Channel[Bytes] = Channel.new(OUTBOX_FRAMES)
  writer = Task.spawn(
    &write_frames,
    Writer(socket: open.socket, outbox: outbox, timeout_ms: dial.write_timeout_ms, report: dial.report),
  )

  heard = dial.report(Event.Opened(open.tune, outbox)).ok?
  if heard
    reader = Reader(socket: open.socket, seen: dial.seen, deadline: none)
    heard = tell_end(dial.report, read_until_end(dial, reader, open.tune.frame_max))
  end

  # A session that heard the end closes the channel when it has queued its last frame (a `connection.close`, say); one
  # that is gone cannot. The writer sends what is queued and closes the socket, and a write that does not move ends by
  # its time.
  if not heard
    outbox.close
  end

  case Task.await(writer, dial.write_timeout_ms)
    Await.Done(_) -> nil
    Await.TimedOut -> Task.cancel(writer)
  end

  TCP.close(open.socket)
end

# Whether the session heard of the end.
def tell_end(report: Fn[Event, Result[Void]], result: Result[Void]) -> Bool
  case result
    error(e) -> report.call(Event.Ended(e)).ok?
    ok(_) -> false
  end
end

# Reads and reports frames until one cannot be read or the session does not take it: always an error, the reason.
def read_until_end(dial: Dial, reader: Reader, frame_max: Int) -> Result[Void]
  result = ok()
  while result.ok?
    result = read_one(dial, reader, frame_max)
  end

  result
end

def read_one(dial: Dial, reader: Reader, frame_max: Int) -> Result[Void]
  case try read_event(reader, frame_max)
    some(event) ->
      case dial.report(event)
        ok(_) -> ok()
        error(e) -> Errors.closed_by("the session does not take frames", e)
      end

    none -> ok()
  end
end

# A heartbeat is no event: its chunk was stamped. What breaks the protocol carries the code to tell the broker.
def read_event(reader: Reader, frame_max: Int) -> Result[Optional[Event]]
  frame = try with_code(read_frame(reader, frame_max), FRAME_ERROR)
  case frame.kind
    Types.FrameKind.Heartbeat -> ok(none)
    Types.FrameKind.Method if frame.channel == 0 ->
      ok(some(Event.Command(try with_code(Methods.decode(frame.payload), SYNTAX_ERROR))))
    _ -> ok(some(Event.Other(frame)))
  end
end

def with_code[T](result: Result[T], code: Int) -> Result[T]
  case result
    ok(value) -> ok(value)
    error(e) if e.is_a?(Errors.PROTOCOL) -> error(e.message, kind: e.kind, code: code)
    error(e) -> error(e)
  end
end

# Writes each frame of the outbox, in order, until it is closed and empty (every frame that was queued is out, and then
# the socket closes) or a write fails or times out, which ends the connection.
def write_frames(writer: Writer) -> Void
  while true
    case writer.outbox.recv(IDLE_MS)
      ok(bytes) ->
        case write_all(writer.socket, bytes, writer.timeout_ms)
          ok(_) -> nil
          error(e) ->
            writer.outbox.close
            TCP.close(writer.socket)
            _ = tell_end(writer.report, Errors.closed_by("a write failed", e))
            return
        end

      error(_) -> break if writer.outbox.closed? and writer.outbox.empty?
    end
  end

  TCP.close(writer.socket)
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
