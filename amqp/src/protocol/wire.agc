## The frames of AMQP 0-9-1: a type octet, a channel (2 bytes), a payload size (4 bytes), the payload and the frame-end
## octet 0xCE. Everything here is a pure function on `Bytes` and `Int`. A frame is read in two steps, as a socket gives
## it: the 7 bytes of the head (`rest_size` says how many more to read), then the whole buffer (`decode`). The limit is
## the `frame_max` of the connection, which counts the whole frame, head and frame-end included.

import Binary from "std/binary"
import Errors from "../errors"
import Failure from "failure"
import Frames from "../protocol/frames"

## The bytes of the head of a frame: type, channel and payload size.
HEAD_BYTES = 7
## The bytes of a frame that are not payload: the head and the frame-end octet.
OVERHEAD = 8

## The 8 bytes a client writes first on a connection: `AMQP`, 0, then the version 0-9-1.
def protocol_header() -> Bytes = "AMQP".bytes + Bytes.from_list([0, 0, 9, 1]).unwrap!

## The frame of a heartbeat: channel 0, no payload.
def heartbeat() -> Bytes
  frame = Frames.Frame(kind: Frames.FrameKind.Heartbeat, channel: 0, payload: "".bytes)
  encode(frame, Frames.MIN_FRAME_MAX).unwrap!
end

## The frame as bytes. A payload over `frame_max` minus 8 is `amqp.too_large`; a channel outside 0 to 65535, a
## heartbeat that is not on channel 0 or has a payload, and a `frame_max` that cannot be negotiated are
## `amqp.argument`.
def encode(frame: Frames.Frame, frame_max: Int = Frames.DEFAULT_FRAME_MAX) -> Result[Bytes]
  try check_frame_max(frame_max)
  if frame.channel < 0 or frame.channel > MAX_CHANNEL
    return Errors.argument("the channel #{frame.channel} is not in 0 to #{MAX_CHANNEL}")
  end

  size = frame.payload.size
  return Errors.too_large("a frame", size + OVERHEAD, frame_max) if size > frame_max - OVERHEAD
  if frame.kind == Frames.FrameKind.Heartbeat and (frame.channel != 0 or size != 0)
    return Errors.argument("a heartbeat is on channel 0 and has no payload")
  end

  ok(
    Bytes.concat([
      Binary.write_u8(type_octet(frame.kind).to_uint8!),
      Binary.write_u16_be(frame.channel.to_uint16!),
      Binary.write_u32_be(size.to_uint32!),
      frame.payload,
      Binary.write_u8(FRAME_END.to_uint8!),
    ]),
  )
end

## How many bytes follow the 7 bytes of a head: the payload and the frame-end. An unknown type octet, or a payload that
## would make the frame bigger than `frame_max`, is `amqp.protocol`.
def rest_size(head: Bytes, frame_max: Int) -> Result[Int]
  try check_frame_max(frame_max)
  return Errors.protocol("a frame head has #{HEAD_BYTES} bytes and #{head.size} were read") if head.size < HEAD_BYTES

  try kind_of(head[0])
  size = (try Binary.read_u32_be(head, 3)).to_i
  if size > frame_max - OVERHEAD
    return Errors.protocol("a frame of #{size + OVERHEAD} bytes is over the frame-max of #{frame_max}")
  end

  ok(size + 1)
end

## One whole frame from a buffer that holds exactly that frame. A short buffer, bytes after the frame, a last octet
## that is not 0xCE, a heartbeat with a channel or a payload and everything `rest_size` refuses are `amqp.protocol`.
def decode(buffer: Bytes, frame_max: Int = Frames.DEFAULT_FRAME_MAX) -> Result[Frames.Frame]
  rest = try rest_size(buffer, frame_max)
  total = HEAD_BYTES + rest
  return Errors.protocol("a frame of #{total} bytes was cut after #{buffer.size}") if buffer.size < total
  return Errors.protocol("#{buffer.size - total} bytes follow a frame of #{total} bytes") if buffer.size > total

  last = buffer[total - 1]
  return Errors.protocol("a frame ends with #{Failure.hex(last)}, not #{Failure.hex(FRAME_END)}") if last != FRAME_END

  kind = try kind_of(buffer[0])
  channel = (try Binary.read_u16_be(buffer, 1)).to_i
  payload = buffer.slice(HEAD_BYTES, rest - 1)
  if kind == Frames.FrameKind.Heartbeat and (channel != 0 or not payload.empty?)
    return Errors.protocol("a heartbeat on channel #{channel} with #{payload.size} bytes of payload")
  end

  ok(Frames.Frame(kind: kind, channel: channel, payload: payload))
end

## `ok` for a `frame_max` that a connection can agree on (4096 to 2^32 - 1), else `amqp.argument`.
def check_frame_max(frame_max: Int) -> Result[Void]
  if frame_max < Frames.MIN_FRAME_MAX or frame_max > Frames.MAX_FRAME_MAX
    return Errors.argument("the frame-max #{frame_max} is not in #{Frames.MIN_FRAME_MAX} to #{Frames.MAX_FRAME_MAX}")
  end

  ok()
end

private

FRAME_END = 0xCE
MAX_CHANNEL = 65_535

TYPE_METHOD = 1
TYPE_HEADER = 2
TYPE_BODY = 3
TYPE_HEARTBEAT = 8

def type_octet(kind: Frames.FrameKind) -> Int
  case kind
    Frames.FrameKind.Method -> TYPE_METHOD
    Frames.FrameKind.Header -> TYPE_HEADER
    Frames.FrameKind.Body -> TYPE_BODY
    Frames.FrameKind.Heartbeat -> TYPE_HEARTBEAT
  end
end

def kind_of(octet: Int) -> Result[Frames.FrameKind]
  case octet
    _ if octet == TYPE_METHOD -> ok(Frames.FrameKind.Method)
    _ if octet == TYPE_HEADER -> ok(Frames.FrameKind.Header)
    _ if octet == TYPE_BODY -> ok(Frames.FrameKind.Body)
    _ if octet == TYPE_HEARTBEAT -> ok(Frames.FrameKind.Heartbeat)
    _ -> Errors.protocol("unknown frame type #{Failure.hex(octet)}")
  end
end
