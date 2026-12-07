## An AMQP 0-9-1 client for RabbitMQ, built in parts. This release connects (`connect`) and closes (`close`), with the
## heartbeat, and tells the owner what the broker says about the connection; channels, publishing and consuming come
## next. It also has the codec of the wire: the frames, the field tables and the parser of `amqp://` URLs. Every call
## returns a `Result`, and bytes from the network that break the format give an `amqp.protocol` error, so they never
## halt a program.
##
## The errors have a kind, which a caller tests with `e.is_a?("amqp.closed")` and never by the message: `amqp.argument`
## for a value or a URL that cannot be used, `amqp.connect` (the socket could not be opened), `amqp.timeout` (the
## connection did not open, or a close was not answered, in time), `amqp.auth` (the login was refused), `amqp.protocol`
## (the peer broke the format), `amqp.too_large` (a frame or a table over its limit, found before it is written) and,
## under `amqp.closed`, the end of a connection by the broker or by a lost socket.

import Errors from "errors"
import Handshake from "handshake"
import Session from "session"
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
export Types.Notice
export Types.Options
export Session.Connection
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

## Connects to the broker of an `amqp://` URL and opens the connection (the login, the limits and the heartbeat, which
## the session then keeps: it sends one when nothing was written for half of the interval and ends the connection when
## the broker is silent for two). The session that owns the connection is a child of the task that calls `connect`, so
## call it from `main` or from a task that lives as long as the connection: when that task ends, the connection ends.
## A URL for `amqps://` is `amqp.argument` until TLS (phase 8), which `connect` will choose from the URL. The login,
## the vhost and the options that cannot be sent are `amqp.argument` too, found before the socket is opened. A socket
## that cannot be opened is `amqp.connect`, a broker that does not answer in `connect_timeout_ms` is `amqp.timeout`,
## and a refused login is `amqp.auth`.
def connect(url: String, options: Types.Options = Types.Options()) -> Result[Session.Connection]
  parsed = try Uri.parse(url)
  return Errors.argument("amqps:// needs TLS, which this version does not have") if parsed.tls

  config = Handshake.Config(
    user: parsed.user,
    password: parsed.password,
    vhost: parsed.vhost,
    heartbeat_s: parsed.heartbeat_s.unwrap_or(options.heartbeat_s),
    frame_max: parsed.frame_max.unwrap_or(options.frame_max),
    channel_max: parsed.channel_max.unwrap_or(options.channel_max),
    connection_name: options.connection_name,
  )

  _ = try Handshake.begin(config)
  Session.open(
    Session.Start(
      host: parsed.host,
      port: parsed.port,
      config: config,
      connect_timeout_ms: parsed.connect_timeout_ms.unwrap_or(options.connect_timeout_ms),
      write_timeout_ms: options.write_timeout_ms,
    ),
  )
end

## Closes the connection: sends `connection.close` and waits at most `timeout_ms` for the broker to answer. A connection
## that is already closed, also one that ends while the call waits, is `ok`; one whose socket is gone when the call is made, so that the broker cannot be told, is `amqp.closed.connection`. A broker that does not answer in time is
## `amqp.timeout` for the call, and the connection is closed all the same: when several tasks call `close`, each waits
## for its own time, and the connection waits for the longest of them. The tasks of the connection are stopped right
## after the answer, without waiting for anything. A `timeout_ms` outside 1 to 3600000 is `amqp.argument`.
def close(connection: Session.Connection, timeout_ms: Int = 5_000) -> Result[Void]
  Session.close(connection, timeout_ms)
end
