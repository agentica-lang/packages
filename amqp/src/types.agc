## The records of the codec: the values of a field table and the frames of a connection.

# The frame-max of the first frames of a connection is 4096 (AMQP 0-9-1 4.2.3): no peer may offer less.
MIN_FRAME_MAX = 4_096
# The size of a frame is a 32-bit field, so it cannot be offered more.
MAX_FRAME_MAX = 4_294_967_295
DEFAULT_FRAME_MAX = 131_072

## A value of a field table or an array, with the type letters of RabbitMQ (the errata of the specification): `Flag`
## t, `Int8` b, `UInt8` B, `Int16` s, `UInt16` u, `Int32` I, `UInt32` i, `Int64` l, `Float32` f, `Float64` d,
## `Decimal` D, `Text` S, `RawText` S, `Binary` x, `Timestamp` T, `List` A, `Table` F and `Void` V.
##
## A long string `S` holds bytes (RabbitMQ and pika send bytes as `S`): it reads as `Text` when the bytes are valid
## UTF-8 and as `RawText` when they are not, and both are written as `S`, so the bytes of a table that is read and
## written again do not change. A NaN is written as the canonical NaN, not with the bits it had.
##
## `Decimal(scale, value)` is `value` shifted `scale` places, 0 to 255: `Decimal(2, 1234)` is 12.34. `Timestamp` is
## seconds since the epoch and is never negative.
enum Value
  Flag(Bool)
  Int8(Int8)
  UInt8(UInt8)
  Int16(Int16)
  UInt16(UInt16)
  Int32(Int32)
  UInt32(UInt32)
  Int64(Int)
  Float32(Float32)
  Float64(Float)
  Decimal(Int, Int)
  Text(String)
  RawText(Bytes)
  Binary(Bytes)
  Timestamp(Int)
  List(List[Value])
  Table(Map[String, Value])
  Void
end

## The kind of a frame: the octet that opens it on the wire (1 method, 2 content header, 3 content body, 8 heartbeat).
enum FrameKind
  Method
  Header
  Body
  Heartbeat
end

## One frame: its kind, the channel it belongs to (0 for the connection) and its payload. A heartbeat has channel 0
## and no payload.
struct Frame
  kind: FrameKind
  channel: Int
  payload: Bytes
end

## What a reader took from a buffer: the value, and the offset of the first byte after it.
struct Read[T]
  value: T
  next: Int
end
