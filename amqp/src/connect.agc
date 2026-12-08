## What a connection takes to open (`Options`) and what it tells its owner while it lives (`Notice`).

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
  heartbeat_s: Int = 60
  frame_max: Int = 131_072
  channel_max: Int = 2047
  connect_timeout_ms: Int = 10_000
  write_timeout_ms: Int = 10_000
  rpc_timeout_ms: Int = 30_000
  max_body: Int = 536_870_912
  connection_name: Optional[String] = none
end
