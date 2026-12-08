## What a connection takes to open (`Options`, and the check of them) and what it tells its owner while it lives
## (`Notice`).

import Content from "protocol/content"
import Errors from "errors"
import Uri from "connection/uri"

## The defaults of `Options` that `Handshake.Config` shares.
HEARTBEAT_S = 60
FRAME_MAX = 131_072
CHANNEL_MAX = 2047
## The most a time given by the caller may be (an option or the `timeout_ms` of a call): it is added to a clock.
MAX_TIMEOUT_MS = 3_600_000

## What a connection tells its owner on `Connection.notices`: the broker blocked the connection (`Blocked`, with its
## reason as printable ASCII cut at 100 bytes: a memory or disk alarm) or lifted the block, or the connection ended without a call to `close`, with the
## error that says why. After the last notice the channel closes, also when the connection ends because the task that opened it ended.
enum Notice
  Blocked(String)
  Unblocked
  Closed(Error)
end

## What a connection needs besides its URL. A `heartbeat`, `channel_max`, `frame_max` or `connection_timeout` in the
## query of the URL replaces the same field here. For `channel_max` and `frame_max`, 0 means "no limit" (the broker's
## number is taken); for `heartbeat_s`, 0 takes the broker's value (off when it offers 0 too). `connect_timeout_ms`
## is the time for the socket and the opening together, `write_timeout_ms` is the time of each write, and
## `rpc_timeout_ms` is the time that a call on a channel waits for the broker (a channel to open, a declare, a bind), and
## `max_body` the most memory of message content that the client puts together from the broker, in all channels (a
## content header that says more, or messages that together hold more, end the connection); the default is 512 MiB, the
## most that RabbitMQ allows.
struct Options
  heartbeat_s: Int = HEARTBEAT_S
  frame_max: Int = FRAME_MAX
  channel_max: Int = CHANNEL_MAX
  connect_timeout_ms: Int = 10_000
  write_timeout_ms: Int = 10_000
  rpc_timeout_ms: Int = 30_000
  max_body: Int = 536_870_912
  connection_name: Optional[String] = none
end

## The options with those of the query of a URL (`heartbeat`, `channel_max`, `frame_max`, `connection_timeout`), which
## replace the same fields. Check the result with `validate`.
def with_url(options: Options, url: Uri.Url) -> Options
  options.with(
    heartbeat_s: url.heartbeat_s.unwrap_or(options.heartbeat_s),
    channel_max: url.channel_max.unwrap_or(options.channel_max),
    frame_max: url.frame_max.unwrap_or(options.frame_max),
    connect_timeout_ms: url.connect_timeout_ms.unwrap_or(options.connect_timeout_ms),
  )
end

## The options that cannot be used are `amqp.argument`: a time outside 1 to `MAX_TIMEOUT_MS`, and a `max_body` outside
## 1 to `Content.MAX_BODY`. What goes to the broker is checked by `Handshake.begin`.
def validate(options: Options) -> Result[Void]
  try check_timeout("connect_timeout_ms", options.connect_timeout_ms)
  try check_timeout("write_timeout_ms", options.write_timeout_ms)
  try check_timeout("rpc_timeout_ms", options.rpc_timeout_ms)
  if options.max_body < 1 or options.max_body > Content.MAX_BODY
    return Errors.argument("max_body #{options.max_body} is not in 1 to #{Content.MAX_BODY}")
  end

  ok()
end

## A time of `name` outside 1 to `MAX_TIMEOUT_MS` is `amqp.argument`.
def check_timeout(name: String, value: Int) -> Result[Void]
  return ok() if value > 0 and value <= MAX_TIMEOUT_MS

  Errors.argument("#{name} #{value} is not in 1 to #{MAX_TIMEOUT_MS}")
end
