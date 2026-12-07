## An AMQP 0-9-1 client for RabbitMQ. This release has no socket yet: it has the frames of a connection, the field
## tables that methods and message headers carry, and the parser of `amqp://` URLs. Every function is pure and returns
## a `Result`. Bytes from the network that break the format give an `amqp.protocol` error, so they never halt a
## program.
##
## The errors have a kind, which a caller tests with `e.is_a?("amqp.protocol")` and never by the message:
## `amqp.protocol` for bytes that break the format, `amqp.too_large` for a frame or a table over its limit, found
## before it is written, and `amqp.argument` for a value or a URL that cannot be used. The kinds of a close from the
## broker, `amqp.auth` and `amqp.closed.*`, are made by code that is not public yet and reach a caller with the socket
## part.

import Table from "table"
import Types from "types"
import Uri from "uri"
import Wire from "wire"

export Types.Value
export Types.Frame
export Types.FrameKind
export Types.MIN_FRAME_MAX
export Types.MAX_FRAME_MAX
export Types.DEFAULT_FRAME_MAX
export Uri.Url

## The bytes of a frame. A payload over `frame_max - 8` is `amqp.too_large`.
def encode_frame(frame: Types.Frame, frame_max: Int = Types.DEFAULT_FRAME_MAX) -> Result[Bytes]
  Wire.encode(frame, frame_max)
end

## The frame that fills `buffer` exactly, and nothing else. A `frame_max` outside `MIN_FRAME_MAX` to `MAX_FRAME_MAX` is
## `amqp.argument`. A frame over `frame_max`, a short buffer, bytes after the frame, an unknown type octet and a last
## octet that is not 0xCE are `amqp.protocol`.
def decode_frame(buffer: Bytes, frame_max: Int = Types.DEFAULT_FRAME_MAX) -> Result[Types.Frame]
  Wire.decode(buffer, frame_max)
end

## The bytes of a field table: its size and its entries, in the order of the map. `max_bytes` limits the entries, not
## the 4 bytes of the size.
def encode_table(table: Map[String, Types.Value], max_bytes: Int = Types.DEFAULT_FRAME_MAX) -> Result[Bytes]
  Table.encode(table, max_bytes)
end

## The field table that fills `data`, in the order of the wire. `max_bytes` is the bound on the memory and the time of
## the read, so it is the `frame_max` of the connection and not a large number. A size over `max_bytes`, a key that
## is not UTF-8 and a length that does not fit the bytes are `amqp.protocol`; a repeated key keeps its first value.
def decode_table(data: Bytes, max_bytes: Int = Types.DEFAULT_FRAME_MAX) -> Result[Map[String, Types.Value]]
  Table.decode(data, max_bytes)
end

## The parts of an `amqp://` or `amqps://` URL (`Url`), so an app can check one early. A bad URL is `amqp.argument`,
## and its message never holds the password. An empty path (`amqp://host/`) is the vhost `/`.
def parse_url(text: String) -> Result[Uri.Url] = Uri.parse(text)
