## A broker written for the tests: it listens on 127.0.0.1 with a port that the system picks, accepts one connection,
## reads the protocol header, and then plays a script of steps. The frames it reads are recorded, so a test checks what
## the client sent. It sends the frames of an opening as RabbitMQ does (the `connection.start` has the properties and
## capabilities of RabbitMQ 4.2, written by hand: a frame recorded from a real broker comes with the Docker tests).
## The script ends with the task of the broker, which closes the socket.

import Methods from "../src/methods"
import Types from "../src/types"
import Wire from "../src/wire"

READ_MS = 2_000
ACCEPT_MS = 2_000

## What the broker does, one step after the other.
enum Step
  Send(Bytes)
  SendMethod(Types.Method)
  SendMethodOn(Int, Types.Method)
  Dribble(Bytes)
  Read(Int)
  ReadBytes(Int)
  Sleep(Int)
  Eof(Int)
  AnswerClose(Int)
  Close
end

## A frame the broker read, and the milliseconds after the header that it arrived.
struct Got
  frame: Types.Frame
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
def opening(heartbeat: Int = 60, slow: Bool = false, frame_max: Int = 131_072) -> List[Step]
  tune = Types.Tune(channel_max: 2047, frame_max: frame_max, heartbeat: heartbeat)
  [
    say(start(), slow),
    Step.Read(READ_MS),
    say(Types.Method.ConnectionTune(tune), slow),
    Step.Read(READ_MS),
    Step.Read(READ_MS),
    say(Types.Method.ConnectionOpenOk, slow),
  ]
end

## One method frame on channel 0, whole or one byte at a time.
def say(method: Types.Method, slow: Bool = false) -> Step
  return Step.Dribble(frame_of(method)) if slow

  Step.SendMethod(method)
end

## The `connection.start` of RabbitMQ 4.2.
def start() -> Types.Method
  capabilities = {
    "publisher_confirms": Types.Value.Flag(true),
    "exchange_exchange_bindings": Types.Value.Flag(true),
    "basic.nack": Types.Value.Flag(true),
    "consumer_cancel_notify": Types.Value.Flag(true),
    "connection.blocked": Types.Value.Flag(true),
    "consumer_priorities": Types.Value.Flag(true),
    "authentication_failure_close": Types.Value.Flag(true),
    "per_consumer_qos": Types.Value.Flag(true),
    "direct_reply_to": Types.Value.Flag(true),
  }

  properties = {
    "capabilities": Types.Value.Table(capabilities),
    "cluster_name": Types.Value.Text("rabbit@broker"),
    "copyright": Types.Value.Text("Copyright (c) 2007-2025 Broadcom Inc and/or its subsidiaries"),
    "information": Types.Value.Text("Licensed under the MPL 2.0. Website: https://rabbitmq.com"),
    "platform": Types.Value.Text("Erlang/OTP 27.3"),
    "product": Types.Value.Text("RabbitMQ"),
    "version": Types.Value.Text("4.2.9"),
  }

  Types.Method.ConnectionStart(
    Types.Start(
      version_major: 0,
      version_minor: 9,
      properties: properties,
      mechanisms: "PLAIN AMQPLAIN".bytes,
      locales: "en_US".bytes,
    ),
  )
end

## The bytes of a method frame on channel 0.
def frame_of(method: Types.Method) -> Bytes = Methods.frame(0, method, Types.DEFAULT_FRAME_MAX).unwrap!

## The methods of the frames that the broker read, in order.
def methods(played: Played) -> List[Types.Method]
  played.got
    .select { |got| got.frame.kind == Types.FrameKind.Method }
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
      frame = try Methods.frame(channel, method, Types.DEFAULT_FRAME_MAX)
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
    Step.Close ->
      TCP.close(socket)
      ok(played)
  end
end

# Reads and records frames until `connection.close` and answers it with `close-ok`.
def answer_close(socket: TCP.Socket, wait_ms: Int, played: Played, started: Int) -> Result[Played]
  deadline = Time.monotonic_ms() + wait_ms
  while Time.monotonic_ms() < deadline
    frame = try read_frame(socket, deadline - Time.monotonic_ms())
    played = played.with(got: played.got.push(Got(frame: frame, at_ms: Time.monotonic_ms() - started)))
    if frame.kind == Types.FrameKind.Method and closes?(frame)
      try TCP.send_bytes(socket, frame_of(Types.Method.ConnectionCloseOk), READ_MS)
      return ok(played)
    end
  end

  error("the client did not close the connection")
end

def closes?(frame: Types.Frame) -> Bool
  case Methods.decode(frame.payload)
    ok(Types.Method.ConnectionClose(_)) -> true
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

def read_frame(socket: TCP.Socket, wait_ms: Int) -> Result[Types.Frame]
  head = try read_exact(socket, Wire.HEAD_BYTES, wait_ms)
  rest = try Wire.rest_size(head, Types.MAX_FRAME_MAX)
  Wire.decode(head + try read_exact(socket, rest, READ_MS), Types.MAX_FRAME_MAX)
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
