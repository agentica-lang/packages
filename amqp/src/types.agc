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

## The arguments of `connection.start`: the version of the protocol, the properties of the server, and the mechanisms
## and locales it offers (each a space-separated list, as bytes since the wire does not say they are text).
struct Start
  version_major: Int
  version_minor: Int
  properties: Map[String, Value]
  mechanisms: Bytes
  locales: Bytes
end

## The arguments of `connection.start-ok`: the properties of the client, the chosen mechanism with its response, and
## the chosen locale.
struct StartOk
  properties: Map[String, Value]
  mechanism: String
  response: Bytes
  locale: String
end

## The arguments of `connection.tune` and `connection.tune-ok`: the most channels, the most bytes of a frame and the
## seconds of the heartbeat. In an offer 0 means "no limit" (for the heartbeat, "off").
struct Tune
  channel_max: Int
  frame_max: Int
  heartbeat: Int
end

## The arguments of `connection.close` and `channel.close`: a reply code, its text, and the class and method that
## caused it (0 and 0 when none did). The text is read leniently: bytes that are not UTF-8 become replacement
## characters.
struct Close
  code: Int
  text: String
  class_id: Int
  method_id: Int
end

## The arguments of `exchange.declare`. `kind` is the type of the exchange (`direct`, `fanout`, `topic`, `headers`).
struct ExchangeSpec
  exchange: String
  kind: String
  passive: Bool
  durable: Bool
  auto_delete: Bool
  internal: Bool
  arguments: Map[String, Value]
end

## The arguments of `exchange.delete`.
struct ExchangeRemoval
  exchange: String
  if_unused: Bool
end

## The arguments of `queue.declare`.
struct QueueSpec
  queue: String
  passive: Bool
  durable: Bool
  exclusive: Bool
  auto_delete: Bool
  arguments: Map[String, Value]
end

## The arguments of `queue.delete`.
struct QueueRemoval
  queue: String
  if_unused: Bool
  if_empty: Bool
end

## The arguments of `queue.bind` and `queue.unbind`.
struct Binding
  queue: String
  exchange: String
  routing_key: String
  arguments: Map[String, Value]
end

## What `queue.declare-ok` says about a queue: its name (the broker's, when the declare gave none), the messages ready
## in it and its consumers.
struct QueueState
  name: String
  messages: Int
  consumers: Int
end

## The arguments of `basic.publish`. The `immediate` bit is not kept: RabbitMQ does not support it, and it is written as
## 0.
struct Publication
  exchange: String
  routing_key: String
  mandatory: Bool
end

## A message to publish. `persistent` asks the broker to keep it on disk when the queue is durable (the property
## `delivery_mode` 2), and a `headers` table with no entries is not sent. `expiration_ms` is the time to live of the
## message in milliseconds (the property `expiration`, sent as digits): a negative one, or one over 315360000000 (ten
## years, the most that RabbitMQ 4.2.9 takes), is `amqp.argument` at `publish`, since RabbitMQ closes the channel for
## such a value and fails every confirm that waits on it. The other
## properties of the specification are not here yet.
struct Message
  body: Bytes
  content_type: Optional[String] = none
  persistent: Bool = false
  headers: Map[String, Value] = {}
  correlation_id: Optional[String] = none
  reply_to: Optional[String] = none
  message_id: Optional[String] = none
  expiration_ms: Optional[Int] = none
end

## The arguments of `basic.return`: a message that `mandatory` could not route, with the reason of the broker and where
## the publisher sent it. The message itself follows in a content header and bodies.
struct Return
  code: Int
  text: String
  exchange: String
  routing_key: String
end

## The arguments of `basic.ack`: the delivery tag (a publish number, when a broker confirms) and whether it says all up
## to that tag. The tag is unsigned 64 bits on the wire and an `Int` here, so a tag over 2^63 - 1 is not read.
struct Ack
  tag: Int
  multiple: Bool
end

## The arguments of `basic.nack`: as `Ack`, and whether the broker should put the message back (a client's nack; a
## broker's nack of a publish says nothing by it).
struct Nack
  tag: Int
  multiple: Bool
  requeue: Bool
end

## The arguments of `basic.get`.
struct Get
  queue: String
  no_ack: Bool
end

## The arguments of `basic.get-ok`: the delivery tag, whether the message was delivered before, where it was published
## and how many messages are left in the queue. The message follows in a content header and bodies.
struct GetOk
  tag: Int
  redelivered: Bool
  exchange: String
  routing_key: String
  messages: Int
end

## The arguments of `basic.qos`: the prefetch window of the consumers (`prefetch_size` in bytes, `prefetch_count` in
## messages; 0 is no limit), and whether it is for the whole channel (`global`) or for each consumer started after it.
struct Qos
  prefetch_size: Int
  prefetch_count: Int
  global: Bool
end

## The arguments of `basic.consume`: the queue, the tag that names the consumer (empty: the broker makes one), and the
## flags. `nowait` asks the broker not to answer with `consume-ok`.
struct Consume
  queue: String
  consumer_tag: String
  no_local: Bool
  no_ack: Bool
  exclusive: Bool
  nowait: Bool
  arguments: Map[String, Value]
end

## The arguments of `basic.cancel`, in both directions: the broker cancels a consumer (its queue was deleted) as a
## client does.
struct Cancel
  consumer_tag: String
  nowait: Bool
end

## The arguments of `basic.deliver`: the consumer, the delivery tag (per channel), whether the message was delivered
## before, and where it was published. The message follows in a content header and bodies.
struct Deliver
  consumer_tag: String
  tag: Int
  redelivered: Bool
  exchange: String
  routing_key: String
end

## The arguments of `basic.reject`: the delivery tag, and whether the message goes back to its queue.
struct Reject
  tag: Int
  requeue: Bool
end

## A method of the `connection`, `channel`, `exchange`, `queue`, `basic` or `confirm` class, in both directions. The
## reserved fields of the specification are not kept: they are written as empty and read and dropped.
enum Method
  ConnectionStart(Start)
  ConnectionStartOk(StartOk)
  ConnectionSecure(Bytes)
  ConnectionSecureOk(Bytes)
  ConnectionTune(Tune)
  ConnectionTuneOk(Tune)
  ConnectionOpen(String)
  ConnectionOpenOk
  ConnectionClose(Close)
  ConnectionCloseOk
  ConnectionBlocked(String)
  ConnectionUnblocked
  ChannelOpen
  ChannelOpenOk
  ChannelFlow(Bool)
  ChannelFlowOk(Bool)
  ChannelClose(Close)
  ChannelCloseOk
  ExchangeDeclare(ExchangeSpec)
  ExchangeDeclareOk
  ExchangeDelete(ExchangeRemoval)
  ExchangeDeleteOk
  QueueDeclare(QueueSpec)
  QueueDeclareOk(QueueState)
  QueueBind(Binding)
  QueueBindOk
  QueueUnbind(Binding)
  QueueUnbindOk
  QueuePurge(String)
  QueuePurgeOk(Int)
  QueueDelete(QueueRemoval)
  QueueDeleteOk(Int)
  BasicPublish(Publication)
  BasicReturn(Return)
  BasicAck(Ack)
  BasicNack(Nack)
  BasicGet(Get)
  BasicGetOk(GetOk)
  BasicGetEmpty
  BasicQos(Qos)
  BasicQosOk
  BasicConsume(Consume)
  BasicConsumeOk(String)
  BasicCancel(Cancel)
  BasicCancelOk(String)
  BasicDeliver(Deliver)
  BasicReject(Reject)
  ConfirmSelect
  ConfirmSelectOk
end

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
