## A broker written for the tests: it listens on 127.0.0.1 with a port that the system picks, accepts one connection,
## reads the protocol header, and then plays a script of steps. The frames it reads are recorded, so a test checks what
## the client sent. It sends the frames of an opening as RabbitMQ does (its `connection.start` is the one recorded from
## a real broker).
## The script ends with the task of the broker, which closes the socket.

import Content from "../../src/protocol/content"
import Methods from "../../src/protocol/methods"
import Recorded from "recorded"
import Frames from "../../src/protocol/frames"
import Wire from "../../src/protocol/wire"

SETTLE_MS = 2_000
SETTLE_POLL_MS = 10
READ_MS = 2_000
ACCEPT_MS = 2_000

## What the broker does, one step after the other.
enum Step
  Send(Bytes)
  SendMethod(Frames.Method)
  SendMethodOn(Int, Frames.Method)
  Dribble(Bytes)
  Read(Int)
  ReadBytes(Int)
  Sleep(Int)
  Eof(Int)
  AnswerClose(Int)
  # Reads this many method frames and answers each as a broker that accepts everything would (see `answer_for`).
  Answer(Int)
  Close
end

## A frame the broker read, and the milliseconds after the header that it arrived.
struct Got
  frame: Frames.Frame
  at_ms: Int
end

## What the broker saw: the 8 bytes of the header, the frames it was told to read (`Read`), the bytes it was told to
## read raw (`ReadBytes`), and whether the client ended the connection when `Eof` waited for it.
struct Played
  header: Bytes
  got: List[Got]
  raw: List[Bytes]
  eof: Bool
end

## A broker that plays its steps, with the number of tasks that were pending before it started.
struct Setup
  idle: Int
  peer: Task[Result[Played]]
  url: String
end

## The listener on a free port of 127.0.0.1.
def listen() -> Result[TCP.Listener] = TCP.listen("127.0.0.1", 0)

## The task of a broker: accepts one connection and plays the steps.
def spawn(listener: TCP.Listener, steps: List[Step]) -> Task[Result[Played]]
  Task.spawn(&play, Script(listener: listener, steps: steps))
end

## The connection with the broker at `listener`, as a URL with the user `app` and the vhost `/v`.
def url(listener: TCP.Listener, query: String = "") -> String
  "amqp://app:pw@127.0.0.1:#{TCP.local_port(listener)}/v#{query}"
end

## The frames of an opening: start, then (after the start-ok) tune with the heartbeat in seconds, then (after the
## tune-ok and open) open-ok. With `slow`, each frame is written one byte at a time. The broker offers `frame_max`.
def opening(heartbeat: Int = 60, slow: Bool = false, frame_max: Int = 131_072, nack: Bool = true) -> List[Step]
  tune = Frames.Tune(channel_max: 2047, frame_max: frame_max, heartbeat: heartbeat)
  [
    say(start(nack), slow),
    Step.Read(READ_MS),
    say(Frames.Method.ConnectionTune(tune), slow),
    Step.Read(READ_MS),
    Step.Read(READ_MS),
    say(Frames.Method.ConnectionOpenOk, slow),
  ]
end

## One method frame on channel 0, whole or one byte at a time.
def say(method: Frames.Method, slow: Bool = false) -> Step
  return Step.Dribble(frame_of(method)) if slow

  Step.SendMethod(method)
end

## A method of `channel` with its message, as the frames of one command (in frames of at most `frame_max` bytes).
def command(channel: Int, method: Frames.Method, content: Content.Content, frame_max: Int = 131_072) -> Step
  Step.Send(Bytes.concat(Content.command_frames(channel, method, content, frame_max).unwrap!))
end

## The `connection.start` that RabbitMQ 4.2.9 sent (recorded.agc). Without `nack` its capabilities do not say that the
## broker has `basic.nack`, as a broker that is not RabbitMQ may.
def start(nack: Bool = true) -> Frames.Method
  recorded = Recorded.start()
  return recorded if nack

  case recorded
    Frames.Method.ConnectionStart(found) ->
      case found.properties.get("capabilities")
        some(Frames.Value.Table(table)) ->
          properties = found.properties.put("capabilities", Frames.Value.Table(table.delete("basic.nack")))
          Frames.Method.ConnectionStart(found.with(properties: properties))
        _ -> recorded
      end

    _ -> recorded
  end
end

## The bytes of a method frame on channel 0.
def frame_of(method: Frames.Method) -> Bytes = Methods.frame(0, method, Frames.DEFAULT_FRAME_MAX).unwrap!

## Starts a broker with the steps.
def begin(steps: List[Step]) -> Setup
  idle = Task.pending_count()
  listener = listen().unwrap!
  Setup(idle: idle, peer: spawn(listener, steps), url: url(listener))
end

## What the broker played, once its script is over and no task of the client is left (the harness fails a test that
## leaves one).
def finish(setup: Setup) -> Result[Played]
  played = Task.await(setup.peer)
  deadline = Time.monotonic_ms() + SETTLE_MS
  while Task.pending_count() > setup.idle and Time.monotonic_ms() < deadline
    Task.sleep(SETTLE_POLL_MS)
  end

  try Test.eq(Task.pending_count(), setup.idle)
  played
end

## The frames that the broker read, each as `channel Method`: `1 QueueDeclare`.
def sent(played: Played) -> List[String]
  played.got
    .select { |got| got.frame.kind == Frames.FrameKind.Method }
    .map { |got| "#{got.frame.channel} #{Methods.decode(got.frame.payload).unwrap!.name}" }
end

## The methods of the frames that the broker read, in order.
def methods(played: Played) -> List[Frames.Method]
  played.got
    .select { |got| got.frame.kind == Frames.FrameKind.Method }
    .map { |got| Methods.decode(got.frame.payload).unwrap! }
end

private

struct Script
  listener: TCP.Listener
  steps: List[Step]
end

def play(script: Script) -> Result[Played]
  socket = try TCP.accept(script.listener, ACCEPT_MS)
  started = Time.monotonic_ms()
  played = Played(header: try read_exact(socket, 8, READ_MS), got: [], raw: [], eof: false)
  for step in script.steps
    played = try run(socket, step, played, started)
  end

  ok(played)
end

def run(socket: TCP.Socket, step: Step, played: Played, started: Int) -> Result[Played]
  case step
    Step.Send(bytes) ->
      offset = 0
      while offset < bytes.size
        piece = bytes.slice(offset, [1_048_576, bytes.size - offset].min.unwrap!)
        try TCP.send_bytes(socket, piece, READ_MS)
        offset += piece.size
      end

      ok(played)
    Step.SendMethod(method) -> run(socket, Step.Send(frame_of(method)), played, started)
    Step.SendMethodOn(channel, method) ->
      frame = try Methods.frame(channel, method, Frames.DEFAULT_FRAME_MAX)
      run(socket, Step.Send(frame), played, started)
    Step.Dribble(bytes) ->
      for index in 0...bytes.size
        try TCP.send_bytes(socket, bytes.slice(index, 1), READ_MS)
        Task.sleep(1)
      end

      ok(played)
    Step.Read(wait_ms) ->
      frame = try read_frame(socket, wait_ms)
      ok(played.with(got: played.got.push(Got(frame: frame, at_ms: Time.monotonic_ms() - started))))
    Step.ReadBytes(count) ->
      bytes = try read_exact(socket, count, READ_MS)
      ok(played.with(raw: played.raw.push(bytes)))
    Step.Sleep(ms) ->
      Task.sleep(ms)
      ok(played)
    Step.Eof(wait_ms) -> ok(played.with(eof: ended(socket, wait_ms)))
    Step.AnswerClose(wait_ms) -> answer_close(socket, wait_ms, played, started)
    Step.Answer(count) -> answer_all(socket, count, played, started)
    Step.Close ->
      TCP.close(socket)
      ok(played)
  end
end

# Reads `count` method frames and answers each one on its channel.
def answer_all(socket: TCP.Socket, count: Int, played: Played, started: Int) -> Result[Played]
  for _ in 1..count
    frame = try read_frame(socket, READ_MS)
    played = played.with(got: played.got.push(Got(frame: frame, at_ms: Time.monotonic_ms() - started)))
    case answer_for(try Methods.decode(frame.payload))
      some(method) ->
        try TCP.send_bytes(socket, try Methods.frame(frame.channel, method, Frames.DEFAULT_FRAME_MAX), READ_MS)
      none -> nil
    end
  end

  ok(played)
end

# What a broker that accepts everything says to a method. A queue that has no name gets one.
def answer_for(method: Frames.Method) -> Optional[Frames.Method]
  case method
    Frames.Method.ChannelOpen -> some(Frames.Method.ChannelOpenOk)
    Frames.Method.ChannelClose(_) -> some(Frames.Method.ChannelCloseOk)
    Frames.Method.ExchangeDeclare(_) -> some(Frames.Method.ExchangeDeclareOk)
    Frames.Method.ExchangeDelete(_) -> some(Frames.Method.ExchangeDeleteOk)
    Frames.Method.QueueDeclare(spec) -> some(Frames.Method.QueueDeclareOk(queue_state(spec)))
    Frames.Method.QueueBind(_) -> some(Frames.Method.QueueBindOk)
    Frames.Method.QueueUnbind(_) -> some(Frames.Method.QueueUnbindOk)
    Frames.Method.QueuePurge(_) -> some(Frames.Method.QueuePurgeOk(3))
    Frames.Method.QueueDelete(_) -> some(Frames.Method.QueueDeleteOk(2))
    Frames.Method.ConfirmSelect -> some(Frames.Method.ConfirmSelectOk)
    Frames.Method.BasicQos(_) -> some(Frames.Method.BasicQosOk)
    Frames.Method.BasicConsume(consume) -> some(Frames.Method.BasicConsumeOk(consume.consumer_tag))
    Frames.Method.BasicCancel(cancel) -> some(Frames.Method.BasicCancelOk(cancel.consumer_tag))
    _ -> none
  end
end

def queue_state(spec: Frames.QueueSpec) -> Frames.QueueState
  name = spec.queue
  if name.empty?
    name = "amq.gen-test"
  end

  Frames.QueueState(name: name, messages: 5, consumers: 1)
end

# Reads and records frames until `connection.close` and answers it with `close-ok`.
def answer_close(socket: TCP.Socket, wait_ms: Int, played: Played, started: Int) -> Result[Played]
  deadline = Time.monotonic_ms() + wait_ms
  while Time.monotonic_ms() < deadline
    frame = try read_frame(socket, deadline - Time.monotonic_ms())
    played = played.with(got: played.got.push(Got(frame: frame, at_ms: Time.monotonic_ms() - started)))
    if frame.kind == Frames.FrameKind.Method and closes?(frame)
      try TCP.send_bytes(socket, frame_of(Frames.Method.ConnectionCloseOk), READ_MS)
      return ok(played)
    end
  end

  error("the client did not close the connection")
end

def closes?(frame: Frames.Frame) -> Bool
  case Methods.decode(frame.payload)
    ok(Frames.Method.ConnectionClose(_)) -> true
    _ -> false
  end
end

# True when the client closed the connection within the time: a read gives no byte or an error. Bytes that arrive first
# are dropped.
def ended(socket: TCP.Socket, wait_ms: Int) -> Bool
  deadline = Time.monotonic_ms() + wait_ms
  while Time.monotonic_ms() < deadline
    case TCP.recv_bytes(socket, 65_536, deadline - Time.monotonic_ms())
      ok(bytes) -> return true if bytes.empty?
      error(_) -> return true
    end
  end

  false
end

def read_frame(socket: TCP.Socket, wait_ms: Int) -> Result[Frames.Frame]
  head = try read_exact(socket, Wire.HEAD_BYTES, wait_ms)
  rest = try Wire.rest_size(head, Frames.MAX_FRAME_MAX)
  Wire.decode(head + try read_exact(socket, rest, READ_MS), Frames.MAX_FRAME_MAX)
end

def read_exact(socket: TCP.Socket, count: Int, wait_ms: Int) -> Result[Bytes]
  parts: List[Bytes] = []
  have = 0
  deadline = Time.monotonic_ms() + wait_ms
  while have < count
    got = try TCP.recv_bytes(
      socket,
      [count - have, 1_048_576].min.unwrap!,
      [deadline - Time.monotonic_ms(), 1].max.unwrap!,
    )

    return error("the client closed the connection after #{have} of #{count} bytes") if got.empty?

    parts = parts.push(got)
    have += got.size
  end

  ok(Bytes.concat(parts))
end
