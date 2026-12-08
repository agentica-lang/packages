## The content of a message, as bytes and as frames: the content header of the `basic` class, the split of a body into
## body frames, and the assembly of a method, a header and the bodies that follow it into one command. Everything here
## is pure. A reader checks each length against the bytes that are left, so a header from the network gives an
## `amqp.protocol` error and never halts, and the assembly keeps only the bytes it was sent, so a header that lies about
## the size of its body costs nothing until the bytes come.
##
## The flags of the properties are one 16-bit word, the first property in the highest bit (the order of
## `amqp0-9-1.xml`). The lowest bit says that another word follows and the next one is unassigned: neither is read.

import Binary from "std/binary"
import Errors from "../errors"
import Methods from "methods"
import Table from "table"
import Frames from "../protocol/frames"
import Messages from "../message"
import Wire from "wire"

BASIC_CLASS = 60
## The most bytes of a body that a header may announce: the cap that RabbitMQ puts on a message.
MAX_BODY = 536_870_912
PROPERTY_COUNT = 14
## The most milliseconds of an `expiration` that RabbitMQ 4.2.9 takes: 315360000000, ten years of 365 days (found with
## the broker in it/publish_test.agc). Above it the broker closes the channel with 406. An older RabbitMQ stopped at
## 2^32 - 1.
MAX_EXPIRATION_MS = 315_360_000_000
## The most empty body frames that follow one header: a body frame with no bytes adds nothing, so a peer could send them
## for ever. No client sends one, and RabbitMQ does not.
MAX_EMPTY_BODIES = 16
## What a body frame costs in memory whatever its payload (a list item and its bytes, about 100 bytes), so a bound on
## memory that counts `max(payload, PART_COST)` for each frame also bounds the number of frames, and a peer cannot
## hold tens of gigabytes in one-byte frames.
PART_COST = 64

## The properties of a message. A property that is `none` is not written, so what is read can be written again as it
## came: an empty `headers` table is not the same as none. `delivery_mode` is 1 (transient) or 2 (persistent) for
## RabbitMQ and is kept as the octet it is, like `priority`. `timestamp` is seconds since the epoch, and `kind` is the
## property that the specification calls `type`.
struct Properties
  content_type: Optional[String] = none
  content_encoding: Optional[String] = none
  headers: Optional[Map[String, Frames.Value]] = none
  delivery_mode: Optional[Int] = none
  priority: Optional[Int] = none
  correlation_id: Optional[String] = none
  reply_to: Optional[String] = none
  expiration: Optional[String] = none
  message_id: Optional[String] = none
  timestamp: Optional[Int] = none
  kind: Optional[String] = none
  user_id: Optional[String] = none
  app_id: Optional[String] = none
  cluster_id: Optional[String] = none
end

## What a content header says: how many bytes of body follow, and the properties.
struct Header
  body_size: Int
  properties: Properties
end

## A message: its body and its properties.
struct Content
  body: Bytes
  properties: Properties
end

## A method that carries a message, with the message.
struct Command
  method: Frames.Method
  content: Content
end

## A method that waits for its header and its bodies, with what came of them so far.
struct Pending
  method: Frames.Method
  header: Optional[Header]
  parts: List[Bytes]
  have: Int
  cost: Int
  empties: Int
end

## What a frame did to a `Pending`: it waits for more, or the command is whole.
enum Progress
  Waiting(Pending)
  Complete(Command)
end

## The content of a message to publish: `persistent` is `delivery_mode` 2 (a message that is not persistent has none,
## as the broker takes it as transient), a `headers` table with no entries is none, and `expiration_ms` is the property
## `expiration` as digits. A negative `expiration_ms`, and one over `MAX_EXPIRATION_MS`, is `amqp.argument`.
def of_message(message: Messages.Message) -> Result[Content]
  expiration: Optional[String] = none
  case message.expiration_ms
    some(ms) ->
      return Errors.argument("the expiration of a message is #{ms} ms, and it must not be negative") if ms < 0

      if ms > MAX_EXPIRATION_MS
        return Errors.argument("the expiration of a message is #{ms} ms, and it is at most #{MAX_EXPIRATION_MS}")
      end

      expiration = some("#{ms}")
    none -> nil
  end

  headers: Optional[Map[String, Frames.Value]] = none
  if message.headers.size > 0
    headers = some(message.headers)
  end

  delivery_mode: Optional[Int] = none
  if message.persistent
    delivery_mode = some(2)
  end

  properties = Properties(
    content_type: message.content_type,
    headers: headers,
    delivery_mode: delivery_mode,
    correlation_id: message.correlation_id,
    reply_to: message.reply_to,
    expiration: expiration,
    message_id: message.message_id,
  )

  ok(Content(body: message.body, properties: properties))
end

## The message of a content: the inverse of `of_message` for what a `Message` has. A `delivery_mode` of 2 is persistent
## and anything else is not; the properties that a `Message` does not have are dropped. An `expiration` that is not
## digits that fit an `Int` (another client may send any text) is none.
def message_of(content: Content) -> Messages.Message
  properties = content.properties
  Messages.Message(
    body: content.body,
    content_type: properties.content_type,
    persistent: properties.delivery_mode == some(2),
    headers: properties.headers.unwrap_or({}),
    correlation_id: properties.correlation_id,
    reply_to: properties.reply_to,
    message_id: properties.message_id,
    expiration_ms: milliseconds(properties.expiration),
  )
end

## The payload of a content header frame. A size or a priority that does not fit its field, a short string over 255
## bytes and a table nested too deep are `amqp.argument`.
def encode_header(header: Header) -> Result[Bytes]
  return Errors.argument("a body size of #{header.body_size} is not an unsigned 63-bit number") if header.body_size < 0

  properties = try encode_properties(header.properties)
  ok(
    Bytes.concat([
      Binary.write_u16_be(BASIC_CLASS.to_uint16!),
      Binary.write_u16_be(0),
      Binary.write_u64_be(header.body_size.to_uint64!),
      properties,
    ]),
  )
end

## The content header in a payload. Another class, a weight that is not 0, a body size that is not an `Int`, the flag
## that says that another flags word follows, a flag that no property has, a cut property and bytes after the last one
## are `amqp.protocol`. A text property that is not UTF-8 reads with replacement characters, as the text of a close:
## RabbitMQ does not check it, so a message from another publisher must not fail its delivery. Writing is strict.
def decode_header(data: Bytes) -> Result[Header]
  class_id = try read_u16(data, 0)
  return Errors.protocol("a content header of the class #{class_id.value}, not #{BASIC_CLASS}") if class_id.value != 60

  weight = try read_u16(data, class_id.next)
  return Errors.protocol("a content header with the weight #{weight.value}, not 0") if weight.value != 0

  size = try read_size(data, weight.next)
  flags = try read_u16(data, size.next)
  properties = try read_properties(data, flags.next, flags.value)
  return Errors.protocol("#{data.size - properties.next} bytes follow the properties") if properties.next != data.size

  ok(Header(body_size: size.value, properties: properties.value))
end

## The frames of a body on `channel`, each with at most `frame_max - 8` bytes of it, in order. A body of 0 bytes has no
## frame. A `frame_max` that cannot be negotiated, or a channel outside 0 to 65535, is `amqp.argument`.
def body_frames(channel: Int, body: Bytes, frame_max: Int) -> Result[List[Bytes]]
  try Wire.check_frame_max(frame_max)
  room = frame_max - Wire.OVERHEAD
  frames: List[Bytes] = []
  at = 0
  while at < body.size
    size = lower(room, body.size - at)
    frames = frames.push(
      try Wire.encode(
        Frames.Frame(kind: Frames.FrameKind.Body, channel: channel, payload: body.slice(at, size)),
        frame_max,
      ),
    )

    at = at + size
  end

  ok(frames)
end

## The content header frame of a message of `body_size` bytes with `properties`: one over `frame_max` is `amqp.too_large`.
def header_frame(channel: Int, body_size: Int, properties: Properties, frame_max: Int) -> Result[Bytes]
  header = try encode_header(Header(body_size: body_size, properties: properties))
  Wire.encode(Frames.Frame(kind: Frames.FrameKind.Header, channel: channel, payload: header), frame_max)
end

## The frames of a command on `channel`, in the order they are written: the method, the content header and the
## bodies. The frame of the method and the one of the header cannot be split, so one over `frame_max` is
## `amqp.too_large`.
def command_frames(channel: Int, method: Frames.Method, content: Content, frame_max: Int) -> Result[List[Bytes]]
  first = try Methods.frame(channel, method, frame_max)
  second = try header_frame(channel, content.body.size, content.properties, frame_max)
  bodies = try body_frames(channel, content.body, frame_max)
  ok([first, second] + bodies)
end

## The first state of a command: the method has come, and the header is next.
def begin(method: Frames.Method) -> Pending
  Pending(method: method, header: none, parts: [], have: 0, cost: 0, empties: 0)
end

## The memory that a body frame holds while its message is put together: its payload, and at least `PART_COST`. A frame
## with no bytes holds nothing (it is not kept).
def part_cost(payload: Bytes) -> Int
  return 0 if payload.empty?

  [payload.size, PART_COST].max.unwrap!
end

## True for the methods that a content header and bodies follow: `publish`, `return`, `get-ok` and `deliver`.
def carries?(method: Frames.Method) -> Bool
  case method
    Frames.Method.BasicPublish(_) -> true
    Frames.Method.BasicReturn(_) -> true
    Frames.Method.BasicGetOk(_) -> true
    Frames.Method.BasicDeliver(_) -> true
    _ -> false
  end
end

## What the next frame of the channel does to a command that waits. A header that has a body size of 0 makes the
## command whole at once, else it is whole with the last byte of the body. A header or a body out of turn (a second
## header, a body before the header, more body than the header said, more than `MAX_EMPTY_BODIES` bodies with no bytes)
## and a method in the middle are `amqp.protocol` with the reply code 505, which a connection tells the broker. A header
## over `max_body` is `amqp.protocol` with no code.
##
## A heartbeat is never given to `feed` by a caller that reads a connection: it is a frame of channel 0, which the link
## skips before it looks for a command that waits (a heartbeat between the frames of a message is legal), and `Wire`
## refuses a heartbeat on another channel. A heartbeat that does reach `feed` is out of turn too, so a caller that
## forgets to skip it fails loudly.
def feed(pending: Pending, frame: Frames.Frame, max_body: Int = MAX_BODY) -> Result[Progress]
  case frame.kind
    Frames.FrameKind.Header -> take_header(pending, frame.payload, max_body)
    Frames.FrameKind.Body -> take_body(pending, frame.payload)
    Frames.FrameKind.Method -> out_of_turn("a method arrives while the content of #{pending.method.name} waits")
    Frames.FrameKind.Heartbeat ->
      out_of_turn("a heartbeat arrives on a channel while the content of #{pending.method.name} waits")
  end
end

private

DIGITS = "0123456789"

# The milliseconds of an `expiration`: digits only (no sign, no space), and a number that fits an `Int`.
def milliseconds(expiration: Optional[String]) -> Optional[Int]
  case expiration
    some(text) if not text.empty? and text.chars.all? { |letter| DIGITS.include?(letter) } ->
      case text.to_i
        ok(ms) -> some(ms)
        error(_) -> none
      end

    _ -> none
  end
end

def out_of_turn[T](message: String) -> Result[T] = Errors.breach(message, Errors.UNEXPECTED_FRAME)

def lower(a: Int, b: Int) -> Int
  return a if a < b

  b
end

def take_header(pending: Pending, payload: Bytes, max_body: Int) -> Result[Progress]
  return out_of_turn("a second content header arrives for #{pending.method.name}") if pending.header.some?

  header = try decode_header(payload)
  if header.body_size > max_body
    return Errors.protocol("a body of #{header.body_size} bytes is over the limit of #{max_body}")
  end

  waiting = pending.with(header: some(header))
  return ok(Progress.Complete(whole(waiting))) if header.body_size == 0

  ok(Progress.Waiting(waiting))
end

def take_body(pending: Pending, payload: Bytes) -> Result[Progress]
  case pending.header
    none -> out_of_turn("a body arrives before the content header of #{pending.method.name}")
    some(header) -> add_body(pending, header, payload)
  end
end

def add_body(pending: Pending, header: Header, payload: Bytes) -> Result[Progress]
  have = pending.have + payload.size
  if have > header.body_size
    return out_of_turn("a body of #{have} bytes arrives where the header said #{header.body_size}")
  end

  parts = pending.parts
  empties = pending.empties
  if payload.size > 0
    parts = parts.push(payload)
  else
    empties += 1
  end

  if empties > MAX_EMPTY_BODIES
    return out_of_turn("more than #{MAX_EMPTY_BODIES} bodies with no bytes arrive for #{pending.method.name}")
  end

  next = pending.with(parts: parts, have: have, cost: pending.cost + part_cost(payload), empties: empties)
  return ok(Progress.Complete(whole(next))) if have == header.body_size

  ok(Progress.Waiting(next))
end

# The command of a header and the bodies that it asked for, which have all come.
def whole(pending: Pending) -> Command
  properties = pending.header.map { |header| header.properties }.unwrap_or(Properties())
  Command(method: pending.method, content: Content(body: Bytes.concat(pending.parts), properties: properties))
end

def encode_properties(p: Properties) -> Result[Bytes]
  slots = [
    text(p.content_type),
    text(p.content_encoding),
    p.headers.map { |table| Table.encode(table, Frames.MAX_FRAME_MAX) },
    octet(p.delivery_mode, "a delivery mode"),
    octet(p.priority, "a priority"),
    text(p.correlation_id),
    text(p.reply_to),
    text(p.expiration),
    text(p.message_id),
    p.timestamp.map { |seconds| stamp(seconds) },
    text(p.kind),
    text(p.user_id),
    text(p.app_id),
    text(p.cluster_id),
  ]

  flags = 0
  parts: List[Bytes] = []
  for index in 0...PROPERTY_COUNT
    slot = slots[index]
    if slot.some?
      flags = flags + 1.shift_left(15 - index)
      parts = parts.push(try slot.unwrap!)
    end
  end

  ok(Binary.write_u16_be(flags.to_uint16!) + Bytes.concat(parts))
end

def text(value: Optional[String]) -> Optional[Result[Bytes]] = value.map { |found| Table.encode_short(found) }

def octet(value: Optional[Int], what: String) -> Optional[Result[Bytes]] = value.map { |n| octet_of(n, what) }

def octet_of(n: Int, what: String) -> Result[Bytes]
  return Errors.argument("#{what} of #{n} does not fit in 8 bits") if n < 0 or n > 255

  ok(Binary.write_u8(n.to_uint8!))
end

def stamp(seconds: Int) -> Result[Bytes]
  return Errors.argument("a timestamp of #{seconds} seconds is negative") if seconds < 0

  ok(Binary.write_u64_be(seconds.to_uint64!))
end

def read_properties(data: Bytes, at: Int, flags: Int) -> Result[Frames.Read[Properties]]
  return Errors.protocol("the flags of the properties say that another word of flags follows") if flags.bit_and(1) == 1

  return Errors.protocol("the flags of the properties set a bit that no property has") if flags.bit_and(2) == 2

  content_type = try read_text(data, at, flags, 15)
  content_encoding = try read_text(data, content_type.next, flags, 14)
  headers = try read_headers(data, content_encoding.next, flags)
  delivery_mode = try read_octet(data, headers.next, flags, 12)
  priority = try read_octet(data, delivery_mode.next, flags, 11)
  correlation_id = try read_text(data, priority.next, flags, 10)
  reply_to = try read_text(data, correlation_id.next, flags, 9)
  expiration = try read_text(data, reply_to.next, flags, 8)
  message_id = try read_text(data, expiration.next, flags, 7)
  timestamp = try read_stamp(data, message_id.next, flags)
  kind = try read_text(data, timestamp.next, flags, 5)
  user_id = try read_text(data, kind.next, flags, 4)
  app_id = try read_text(data, user_id.next, flags, 3)
  cluster_id = try read_text(data, app_id.next, flags, 2)
  properties = Properties(
    content_type: content_type.value,
    content_encoding: content_encoding.value,
    headers: headers.value,
    delivery_mode: delivery_mode.value,
    priority: priority.value,
    correlation_id: correlation_id.value,
    reply_to: reply_to.value,
    expiration: expiration.value,
    message_id: message_id.value,
    timestamp: timestamp.value,
    kind: kind.value,
    user_id: user_id.value,
    app_id: app_id.value,
    cluster_id: cluster_id.value,
  )

  ok(Frames.Read(value: properties, next: cluster_id.next))
end

def present?(flags: Int, bit: Int) -> Bool = flags.shift_right(bit).bit_and(1) == 1

def absent[T](at: Int) -> Result[Frames.Read[Optional[T]]] = ok(Frames.Read(value: none, next: at))

def read_text(data: Bytes, at: Int, flags: Int, bit: Int) -> Result[Frames.Read[Optional[String]]]
  return absent(at) if not present?(flags, bit)

  size = try read_u8(data, at)
  try need(data, size.next, size.value, "a text property")
  ok(Frames.Read(value: some(data.slice(size.next, size.value).scrub()), next: size.next + size.value))
end

def read_headers(data: Bytes, at: Int, flags: Int) -> Result[Frames.Read[Optional[Map[String, Frames.Value]]]]
  return absent(at) if not present?(flags, 13)

  found = try Table.read_table(data, at, data.size, data.size)
  ok(Frames.Read(value: some(found.value), next: found.next))
end

def read_octet(data: Bytes, at: Int, flags: Int, bit: Int) -> Result[Frames.Read[Optional[Int]]]
  return absent(at) if not present?(flags, bit)

  found = try read_u8(data, at)
  ok(Frames.Read(value: some(found.value), next: found.next))
end

def read_stamp(data: Bytes, at: Int, flags: Int) -> Result[Frames.Read[Optional[Int]]]
  return absent(at) if not present?(flags, 6)

  found = try read_u64(data, at, "a timestamp")
  ok(Frames.Read(value: some(found.value), next: found.next))
end

def read_size(data: Bytes, at: Int) -> Result[Frames.Read[Int]] = read_u64(data, at, "a body size")

def need(data: Bytes, at: Int, count: Int, what: String) -> Result[Void]
  if count > data.size - at
    return Errors.protocol("#{what} needs #{count} bytes at #{at} and #{data.size - at} are left")
  end

  ok()
end

def read_u8(data: Bytes, at: Int) -> Result[Frames.Read[Int]]
  try need(data, at, 1, "an octet")
  ok(Frames.Read(value: (try Binary.read_u8(data, at)).to_i, next: at + 1))
end

def read_u16(data: Bytes, at: Int) -> Result[Frames.Read[Int]]
  try need(data, at, 2, "a short")
  ok(Frames.Read(value: (try Binary.read_u16_be(data, at)).to_i, next: at + 2))
end

def read_u64(data: Bytes, at: Int, what: String) -> Result[Frames.Read[Int]]
  try need(data, at, 8, what)
  number = try Binary.read_u64_be(data, at)
  case number.to_i
    ok(n) -> ok(Frames.Read(value: n, next: at + 8))
    error(_) -> Errors.protocol("#{what} of #{number} does not fit an Int")
  end
end
