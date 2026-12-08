## The methods of the `connection`, `channel`, `exchange`, `queue`, `basic` (qos, consume, cancel, deliver, publish,
## return, get, ack, reject and nack) and `confirm` classes as bytes: the payload of a method frame is the class (2
## bytes), the method (2 bytes) and its arguments, in the layout of `amqp0-9-1.xml` and of the RabbitMQ extensions
## (`blocked` and `unblocked`, `basic.nack` and the `confirm` class, from `amqp-rabbitmq-0.9.1.json`). Every function
## is pure. A reader checks each length against the bytes that are left, so a payload from the network gives an
## `amqp.protocol` error and never halts.
##
## Consecutive `bit` fields share an octet, the first in the lowest bit; the padding bits are not read.

import Binary from "std/binary"
import Errors from "../errors"
import Table from "table"
import Types from "../types"
import Wire from "wire"

## The payload of a method frame. A short string over 255 bytes, a number that does not fit its field and a table
## nested too deep are `amqp.argument`.
def encode(method: Types.Method) -> Result[Bytes]
  case method
    Types.Method.ConnectionStart(s) ->
      payload(
        10,
        10,
        [u8(s.version_major), u8(s.version_minor), table(s.properties), long(s.mechanisms), long(s.locales)],
      )
    Types.Method.ConnectionStartOk(s) ->
      payload(10, 11, [table(s.properties), short(s.mechanism), long(s.response), short(s.locale)])
    Types.Method.ConnectionSecure(challenge) -> payload(10, 20, [long(challenge)])
    Types.Method.ConnectionSecureOk(response) -> payload(10, 21, [long(response)])
    Types.Method.ConnectionTune(t) -> payload(10, 30, tune_parts(t))
    Types.Method.ConnectionTuneOk(t) -> payload(10, 31, tune_parts(t))
    Types.Method.ConnectionOpen(vhost) -> payload(10, 40, [short(vhost), short(""), bits([false])])
    Types.Method.ConnectionOpenOk -> payload(10, 41, [short("")])
    Types.Method.ConnectionClose(c) -> payload(10, 50, close_parts(c))
    Types.Method.ConnectionCloseOk -> payload(10, 51, [])
    Types.Method.ConnectionBlocked(reason) -> payload(10, 60, [short(reason)])
    Types.Method.ConnectionUnblocked -> payload(10, 61, [])
    Types.Method.ChannelOpen -> payload(20, 10, [short("")])
    Types.Method.ChannelOpenOk -> payload(20, 11, [long("".bytes)])
    Types.Method.ChannelFlow(active) -> payload(20, 20, [bits([active])])
    Types.Method.ChannelFlowOk(active) -> payload(20, 21, [bits([active])])
    Types.Method.ChannelClose(c) -> payload(20, 40, close_parts(c))
    Types.Method.ChannelCloseOk -> payload(20, 41, [])
    Types.Method.ExchangeDeclare(x) ->
      payload(
        40,
        10,
        [
          u16(0),
          short(x.exchange),
          short(x.kind),
          bits([x.passive, x.durable, x.auto_delete, x.internal, false]),
          table(x.arguments),
        ],
      )
    Types.Method.ExchangeDeclareOk -> payload(40, 11, [])
    Types.Method.ExchangeDelete(x) -> payload(40, 20, [u16(0), short(x.exchange), bits([x.if_unused, false])])
    Types.Method.ExchangeDeleteOk -> payload(40, 21, [])
    Types.Method.QueueDeclare(q) ->
      payload(
        50,
        10,
        [u16(0), short(q.queue), bits([q.passive, q.durable, q.exclusive, q.auto_delete, false]), table(q.arguments)],
      )
    Types.Method.QueueDeclareOk(s) -> payload(50, 11, [short(s.name), u32(s.messages), u32(s.consumers)])
    Types.Method.QueueBind(b) ->
      payload(
        50,
        20,
        [u16(0), short(b.queue), short(b.exchange), short(b.routing_key), bits([false]), table(b.arguments)],
      )
    Types.Method.QueueBindOk -> payload(50, 21, [])
    Types.Method.QueuePurge(queue) -> payload(50, 30, [u16(0), short(queue), bits([false])])
    Types.Method.QueuePurgeOk(messages) -> payload(50, 31, [u32(messages)])
    Types.Method.QueueDelete(q) -> payload(50, 40, [u16(0), short(q.queue), bits([q.if_unused, q.if_empty, false])])
    Types.Method.QueueDeleteOk(messages) -> payload(50, 41, [u32(messages)])
    Types.Method.QueueUnbind(b) ->
      payload(50, 50, [u16(0), short(b.queue), short(b.exchange), short(b.routing_key), table(b.arguments)])
    Types.Method.QueueUnbindOk -> payload(50, 51, [])
    Types.Method.BasicPublish(p) ->
      payload(60, 40, [u16(0), short(p.exchange), short(p.routing_key), bits([p.mandatory, false])])
    Types.Method.BasicReturn(r) ->
      payload(60, 50, [u16(r.code), short(r.text), short(r.exchange), short(r.routing_key)])
    Types.Method.BasicAck(a) -> payload(60, 80, [u64(a.tag), bits([a.multiple])])
    Types.Method.BasicNack(n) -> payload(60, 120, [u64(n.tag), bits([n.multiple, n.requeue])])
    Types.Method.BasicGet(g) -> payload(60, 70, [u16(0), short(g.queue), bits([g.no_ack])])
    Types.Method.BasicGetOk(g) ->
      payload(60, 71, [u64(g.tag), bits([g.redelivered]), short(g.exchange), short(g.routing_key), u32(g.messages)])
    Types.Method.BasicGetEmpty -> payload(60, 72, [short("")])
    Types.Method.BasicQos(q) -> payload(60, 10, [u32(q.prefetch_size), u16(q.prefetch_count), bits([q.global])])
    Types.Method.BasicQosOk -> payload(60, 11, [])
    Types.Method.BasicConsume(c) ->
      payload(
        60,
        20,
        [
          u16(0),
          short(c.queue),
          short(c.consumer_tag),
          bits([c.no_local, c.no_ack, c.exclusive, c.nowait]),
          table(c.arguments),
        ],
      )
    Types.Method.BasicConsumeOk(consumer_tag) -> payload(60, 21, [short(consumer_tag)])
    Types.Method.BasicCancel(c) -> payload(60, 30, [short(c.consumer_tag), bits([c.nowait])])
    Types.Method.BasicCancelOk(consumer_tag) -> payload(60, 31, [short(consumer_tag)])
    Types.Method.BasicDeliver(d) ->
      payload(
        60,
        60,
        [short(d.consumer_tag), u64(d.tag), bits([d.redelivered]), short(d.exchange), short(d.routing_key)],
      )
    Types.Method.BasicReject(r) -> payload(60, 90, [u64(r.tag), bits([r.requeue])])
    Types.Method.ConfirmSelect -> payload(85, 10, [bits([false])])
    Types.Method.ConfirmSelectOk -> payload(85, 11, [])
  end
end

## The bytes of a method frame on `channel`. What `Wire.encode` refuses for the size of the frame is `amqp.too_large`.
def frame(channel: Int, method: Types.Method, frame_max: Int) -> Result[Bytes]
  payload = try encode(method)
  Wire.encode(Types.Frame(kind: Types.FrameKind.Method, channel: channel, payload: payload), frame_max)
end

## The method in the payload of a method frame. An unknown class or method, a cut argument, a string that is not UTF-8
## and bytes after the last argument are `amqp.protocol`; an unknown class or method has the code 540 (not
## implemented).
def decode(data: Bytes) -> Result[Types.Method]
  class_id = try read_u16(data, 0)
  method_id = try read_u16(data, class_id.next)
  case class_id.value
    10 -> read_connection(method_id.value, data, method_id.next)
    20 -> read_channel(method_id.value, data, method_id.next)
    40 -> read_exchange(method_id.value, data, method_id.next)
    50 -> read_queue(method_id.value, data, method_id.next)
    60 -> read_basic(method_id.value, data, method_id.next)
    85 -> read_confirm(method_id.value, data, method_id.next)
    _ -> unknown(class_id.value, method_id.value)
  end
end

private

NOT_IMPLEMENTED = 540

def payload(class_id: Int, method_id: Int, arguments: List[Result[Bytes]]) -> Result[Bytes]
  parts: List[Bytes] = [Binary.write_u16_be(class_id.to_uint16!), Binary.write_u16_be(method_id.to_uint16!)]
  for argument in arguments
    parts = parts.push(try argument)
  end

  ok(Bytes.concat(parts))
end

def u8(n: Int) -> Result[Bytes]
  return Errors.argument("#{n} does not fit in 8 bits") if n < 0 or n > 255

  ok(Binary.write_u8(n.to_uint8!))
end

def u16(n: Int) -> Result[Bytes]
  return Errors.argument("#{n} does not fit in 16 bits") if n < 0 or n > 65_535

  ok(Binary.write_u16_be(n.to_uint16!))
end

def u32(n: Int) -> Result[Bytes]
  return Errors.argument("#{n} does not fit in 32 bits") if n < 0 or n > Types.MAX_FRAME_MAX

  ok(Binary.write_u32_be(n.to_uint32!))
end

def u64(n: Int) -> Result[Bytes]
  return Errors.argument("#{n} is negative, and a tag is an unsigned 64-bit number") if n < 0

  ok(Binary.write_u64_be(n.to_uint64!))
end

def short(text: String) -> Result[Bytes] = Table.encode_short(text)

def long(data: Bytes) -> Result[Bytes] = Table.encode_long(data)

def table(entries: Map[String, Types.Value]) -> Result[Bytes] = Table.encode(entries, Types.MAX_FRAME_MAX)

def bits(flags: List[Bool]) -> Result[Bytes]
  octet = 0
  weight = 1
  for flag in flags
    if flag
      octet = octet + weight
    end

    weight = weight * 2
  end

  u8(octet)
end

def tune_parts(tune: Types.Tune) -> List[Result[Bytes]]
  [u16(tune.channel_max), u32(tune.frame_max), u16(tune.heartbeat)]
end

def close_parts(close: Types.Close) -> List[Result[Bytes]]
  [u16(close.code), short(close.text), u16(close.class_id), u16(close.method_id)]
end

def read_connection(method_id: Int, data: Bytes, at: Int) -> Result[Types.Method]
  case method_id
    10 -> read_start(data, at)
    11 -> read_start_ok(data, at)
    20 -> read_long_method(data, at, ->(challenge: Bytes) { Types.Method.ConnectionSecure(challenge) })
    21 -> read_long_method(data, at, ->(response: Bytes) { Types.Method.ConnectionSecureOk(response) })
    30 -> read_tune(data, at, ->(tune: Types.Tune) { Types.Method.ConnectionTune(tune) })
    31 -> read_tune(data, at, ->(tune: Types.Tune) { Types.Method.ConnectionTuneOk(tune) })
    40 -> read_open(data, at)
    41 -> read_open_ok(data, at)
    50 -> read_close(data, at, ->(close: Types.Close) { Types.Method.ConnectionClose(close) })
    51 -> finish(data, at, Types.Method.ConnectionCloseOk)
    60 -> read_blocked(data, at)
    61 -> finish(data, at, Types.Method.ConnectionUnblocked)
    _ -> unknown(10, method_id)
  end
end

def read_channel(method_id: Int, data: Bytes, at: Int) -> Result[Types.Method]
  case method_id
    10 -> read_channel_open(data, at)
    11 -> read_channel_open_ok(data, at)
    20 -> read_flag(data, at, ->(active: Bool) { Types.Method.ChannelFlow(active) })
    21 -> read_flag(data, at, ->(active: Bool) { Types.Method.ChannelFlowOk(active) })
    40 -> read_close(data, at, ->(close: Types.Close) { Types.Method.ChannelClose(close) })
    41 -> finish(data, at, Types.Method.ChannelCloseOk)
    _ -> unknown(20, method_id)
  end
end

def read_exchange(method_id: Int, data: Bytes, at: Int) -> Result[Types.Method]
  case method_id
    10 -> read_exchange_declare(data, at)
    11 -> finish(data, at, Types.Method.ExchangeDeclareOk)
    20 -> read_exchange_delete(data, at)
    21 -> finish(data, at, Types.Method.ExchangeDeleteOk)
    _ -> unknown(40, method_id)
  end
end

def read_queue(method_id: Int, data: Bytes, at: Int) -> Result[Types.Method]
  case method_id
    10 -> read_queue_declare(data, at)
    11 -> read_queue_declare_ok(data, at)
    20 -> read_binding(data, at, true, ->(binding: Types.Binding) { Types.Method.QueueBind(binding) })
    21 -> finish(data, at, Types.Method.QueueBindOk)
    30 -> read_queue_purge(data, at)
    31 -> read_count(data, at, ->(messages: Int) { Types.Method.QueuePurgeOk(messages) })
    40 -> read_queue_delete(data, at)
    41 -> read_count(data, at, ->(messages: Int) { Types.Method.QueueDeleteOk(messages) })
    50 -> read_binding(data, at, false, ->(binding: Types.Binding) { Types.Method.QueueUnbind(binding) })
    51 -> finish(data, at, Types.Method.QueueUnbindOk)
    _ -> unknown(50, method_id)
  end
end

def read_basic(method_id: Int, data: Bytes, at: Int) -> Result[Types.Method]
  case method_id
    40 -> read_publish(data, at)
    50 -> read_return(data, at)
    70 -> read_get(data, at)
    71 -> read_get_ok(data, at)
    72 -> read_get_empty(data, at)
    10 -> read_qos(data, at)
    11 -> finish(data, at, Types.Method.BasicQosOk)
    20 -> read_consume(data, at)
    21 -> read_consumer_tag(data, at, ->(tag: String) { Types.Method.BasicConsumeOk(tag) })
    30 -> read_cancel(data, at)
    31 -> read_consumer_tag(data, at, ->(tag: String) { Types.Method.BasicCancelOk(tag) })
    60 -> read_deliver(data, at)
    90 -> read_reject(data, at)
    80 -> read_ack(data, at)
    120 -> read_nack(data, at)
    _ -> unknown(60, method_id)
  end
end

def read_confirm(method_id: Int, data: Bytes, at: Int) -> Result[Types.Method]
  case method_id
    10 -> read_confirm_select(data, at)
    11 -> finish(data, at, Types.Method.ConfirmSelectOk)
    _ -> unknown(85, method_id)
  end
end

def read_publish(data: Bytes, at: Int) -> Result[Types.Method]
  ticket = try read_u16(data, at)
  exchange = try Table.read_short(data, ticket.next, data.size)
  routing_key = try Table.read_short(data, exchange.next, data.size)
  flags = try read_bits(data, routing_key.next, 2)
  publication = Types.Publication(exchange: exchange.value, routing_key: routing_key.value, mandatory: flags.value[0])

  finish(data, flags.next, Types.Method.BasicPublish(publication))
end

def read_return(data: Bytes, at: Int) -> Result[Types.Method]
  code = try read_u16(data, at)
  text = try read_reply_text(data, code.next)
  exchange = try Table.read_short(data, text.next, data.size)
  routing_key = try Table.read_short(data, exchange.next, data.size)
  returned = Types.Return(code: code.value, text: text.value, exchange: exchange.value, routing_key: routing_key.value)

  finish(data, routing_key.next, Types.Method.BasicReturn(returned))
end

def read_get(data: Bytes, at: Int) -> Result[Types.Method]
  ticket = try read_u16(data, at)
  queue = try Table.read_short(data, ticket.next, data.size)
  flags = try read_bits(data, queue.next, 1)
  finish(data, flags.next, Types.Method.BasicGet(Types.Get(queue: queue.value, no_ack: flags.value[0])))
end

def read_get_ok(data: Bytes, at: Int) -> Result[Types.Method]
  tag = try read_tag(data, at)
  flags = try read_bits(data, tag.next, 1)
  exchange = try Table.read_short(data, flags.next, data.size)
  routing_key = try Table.read_short(data, exchange.next, data.size)
  messages = try read_u32(data, routing_key.next)
  get_ok = Types.GetOk(
    tag: tag.value,
    redelivered: flags.value[0],
    exchange: exchange.value,
    routing_key: routing_key.value,
    messages: messages.value,
  )

  finish(data, messages.next, Types.Method.BasicGetOk(get_ok))
end

def read_get_empty(data: Bytes, at: Int) -> Result[Types.Method]
  cluster_id = try Table.read_short(data, at, data.size)
  finish(data, cluster_id.next, Types.Method.BasicGetEmpty)
end

def read_qos(data: Bytes, at: Int) -> Result[Types.Method]
  size = try read_u32(data, at)
  count = try read_u16(data, size.next)
  flags = try read_bits(data, count.next, 1)
  qos = Types.Qos(prefetch_size: size.value, prefetch_count: count.value, global: flags.value[0])
  finish(data, flags.next, Types.Method.BasicQos(qos))
end

def read_consume(data: Bytes, at: Int) -> Result[Types.Method]
  ticket = try read_u16(data, at)
  queue = try Table.read_short(data, ticket.next, data.size)
  consumer_tag = try Table.read_short(data, queue.next, data.size)
  flags = try read_bits(data, consumer_tag.next, 4)
  arguments = try Table.read_table(data, flags.next, data.size, data.size)
  consume = Types.Consume(
    queue: queue.value,
    consumer_tag: consumer_tag.value,
    no_local: flags.value[0],
    no_ack: flags.value[1],
    exclusive: flags.value[2],
    nowait: flags.value[3],
    arguments: arguments.value,
  )

  finish(data, arguments.next, Types.Method.BasicConsume(consume))
end

def read_consumer_tag(data: Bytes, at: Int, make: Fn[String, Types.Method]) -> Result[Types.Method]
  consumer_tag = try Table.read_short(data, at, data.size)
  finish(data, consumer_tag.next, make.call(consumer_tag.value))
end

def read_cancel(data: Bytes, at: Int) -> Result[Types.Method]
  consumer_tag = try Table.read_short(data, at, data.size)
  flags = try read_bits(data, consumer_tag.next, 1)
  finish(
    data,
    flags.next,
    Types.Method.BasicCancel(Types.Cancel(consumer_tag: consumer_tag.value, nowait: flags.value[0])),
  )
end

def read_deliver(data: Bytes, at: Int) -> Result[Types.Method]
  consumer_tag = try Table.read_short(data, at, data.size)
  tag = try read_tag(data, consumer_tag.next)
  flags = try read_bits(data, tag.next, 1)
  exchange = try Table.read_short(data, flags.next, data.size)
  routing_key = try Table.read_short(data, exchange.next, data.size)
  deliver = Types.Deliver(
    consumer_tag: consumer_tag.value,
    tag: tag.value,
    redelivered: flags.value[0],
    exchange: exchange.value,
    routing_key: routing_key.value,
  )

  finish(data, routing_key.next, Types.Method.BasicDeliver(deliver))
end

def read_reject(data: Bytes, at: Int) -> Result[Types.Method]
  tag = try read_tag(data, at)
  flags = try read_bits(data, tag.next, 1)
  finish(data, flags.next, Types.Method.BasicReject(Types.Reject(tag: tag.value, requeue: flags.value[0])))
end

def read_ack(data: Bytes, at: Int) -> Result[Types.Method]
  tag = try read_tag(data, at)
  flags = try read_bits(data, tag.next, 1)
  finish(data, flags.next, Types.Method.BasicAck(Types.Ack(tag: tag.value, multiple: flags.value[0])))
end

def read_nack(data: Bytes, at: Int) -> Result[Types.Method]
  tag = try read_tag(data, at)
  flags = try read_bits(data, tag.next, 2)
  nack = Types.Nack(tag: tag.value, multiple: flags.value[0], requeue: flags.value[1])
  finish(data, flags.next, Types.Method.BasicNack(nack))
end

def read_confirm_select(data: Bytes, at: Int) -> Result[Types.Method]
  flags = try read_bits(data, at, 1)
  finish(data, flags.next, Types.Method.ConfirmSelect)
end

def read_start(data: Bytes, at: Int) -> Result[Types.Method]
  major = try read_u8(data, at)
  minor = try read_u8(data, major.next)
  properties = try Table.read_table(data, minor.next, data.size, data.size)
  mechanisms = try Table.read_long(data, properties.next, data.size)
  locales = try Table.read_long(data, mechanisms.next, data.size)
  start = Types.Start(
    version_major: major.value,
    version_minor: minor.value,
    properties: properties.value,
    mechanisms: mechanisms.value,
    locales: locales.value,
  )

  finish(data, locales.next, Types.Method.ConnectionStart(start))
end

def read_start_ok(data: Bytes, at: Int) -> Result[Types.Method]
  properties = try Table.read_table(data, at, data.size, data.size)
  mechanism = try Table.read_short(data, properties.next, data.size)
  response = try Table.read_long(data, mechanism.next, data.size)
  locale = try Table.read_short(data, response.next, data.size)
  start_ok = Types.StartOk(
    properties: properties.value,
    mechanism: mechanism.value,
    response: response.value,
    locale: locale.value,
  )

  finish(data, locale.next, Types.Method.ConnectionStartOk(start_ok))
end

def read_long_method(data: Bytes, at: Int, make: Fn[Bytes, Types.Method]) -> Result[Types.Method]
  found = try Table.read_long(data, at, data.size)
  finish(data, found.next, make.call(found.value))
end

def read_tune(data: Bytes, at: Int, make: Fn[Types.Tune, Types.Method]) -> Result[Types.Method]
  channel_max = try read_u16(data, at)
  frame_max = try read_u32(data, channel_max.next)
  heartbeat = try read_u16(data, frame_max.next)
  tune = Types.Tune(channel_max: channel_max.value, frame_max: frame_max.value, heartbeat: heartbeat.value)
  finish(data, heartbeat.next, make.call(tune))
end

def read_open(data: Bytes, at: Int) -> Result[Types.Method]
  vhost = try Table.read_short(data, at, data.size)
  reserved = try Table.read_short(data, vhost.next, data.size)
  insist = try read_bits(data, reserved.next, 1)
  finish(data, insist.next, Types.Method.ConnectionOpen(vhost.value))
end

def read_open_ok(data: Bytes, at: Int) -> Result[Types.Method]
  known_hosts = try Table.read_short(data, at, data.size)
  finish(data, known_hosts.next, Types.Method.ConnectionOpenOk)
end

def read_close(data: Bytes, at: Int, make: Fn[Types.Close, Types.Method]) -> Result[Types.Method]
  code = try read_u16(data, at)
  text = try read_reply_text(data, code.next)
  class_id = try read_u16(data, text.next)
  method_id = try read_u16(data, class_id.next)
  close = Types.Close(code: code.value, text: text.value, class_id: class_id.value, method_id: method_id.value)
  finish(data, method_id.next, make.call(close))
end

# The reply text is for people and a broker may send any bytes in it: a text that is not UTF-8 reads with replacement
# characters, so the reply code and its kind are not lost to a strict decoder.
def read_reply_text(data: Bytes, at: Int) -> Result[Types.Read[String]]
  size = try read_u8(data, at)
  try need(data, size.next, size.value, "a reply text")
  ok(Types.Read(value: data.slice(size.next, size.value).scrub(), next: size.next + size.value))
end

def read_blocked(data: Bytes, at: Int) -> Result[Types.Method]
  reason = try Table.read_short(data, at, data.size)
  finish(data, reason.next, Types.Method.ConnectionBlocked(reason.value))
end

def read_channel_open(data: Bytes, at: Int) -> Result[Types.Method]
  reserved = try Table.read_short(data, at, data.size)
  finish(data, reserved.next, Types.Method.ChannelOpen)
end

def read_channel_open_ok(data: Bytes, at: Int) -> Result[Types.Method]
  reserved = try Table.read_long(data, at, data.size)
  finish(data, reserved.next, Types.Method.ChannelOpenOk)
end

def read_flag(data: Bytes, at: Int, make: Fn[Bool, Types.Method]) -> Result[Types.Method]
  flags = try read_bits(data, at, 1)
  finish(data, flags.next, make.call(flags.value[0]))
end

def read_exchange_declare(data: Bytes, at: Int) -> Result[Types.Method]
  ticket = try read_u16(data, at)
  exchange = try Table.read_short(data, ticket.next, data.size)
  kind = try Table.read_short(data, exchange.next, data.size)
  flags = try read_bits(data, kind.next, 5)
  arguments = try Table.read_table(data, flags.next, data.size, data.size)
  spec = Types.ExchangeSpec(
    exchange: exchange.value,
    kind: kind.value,
    passive: flags.value[0],
    durable: flags.value[1],
    auto_delete: flags.value[2],
    internal: flags.value[3],
    arguments: arguments.value,
  )

  finish(data, arguments.next, Types.Method.ExchangeDeclare(spec))
end

def read_exchange_delete(data: Bytes, at: Int) -> Result[Types.Method]
  ticket = try read_u16(data, at)
  exchange = try Table.read_short(data, ticket.next, data.size)
  flags = try read_bits(data, exchange.next, 2)
  removal = Types.ExchangeRemoval(exchange: exchange.value, if_unused: flags.value[0])
  finish(data, flags.next, Types.Method.ExchangeDelete(removal))
end

def read_queue_declare(data: Bytes, at: Int) -> Result[Types.Method]
  ticket = try read_u16(data, at)
  queue = try Table.read_short(data, ticket.next, data.size)
  flags = try read_bits(data, queue.next, 5)
  arguments = try Table.read_table(data, flags.next, data.size, data.size)
  spec = Types.QueueSpec(
    queue: queue.value,
    passive: flags.value[0],
    durable: flags.value[1],
    exclusive: flags.value[2],
    auto_delete: flags.value[3],
    arguments: arguments.value,
  )

  finish(data, arguments.next, Types.Method.QueueDeclare(spec))
end

def read_queue_declare_ok(data: Bytes, at: Int) -> Result[Types.Method]
  name = try Table.read_short(data, at, data.size)
  messages = try read_u32(data, name.next)
  consumers = try read_u32(data, messages.next)
  state = Types.QueueState(name: name.value, messages: messages.value, consumers: consumers.value)
  finish(data, consumers.next, Types.Method.QueueDeclareOk(state))
end

# `queue.bind` has a no-wait bit that `queue.unbind` has not.
def read_binding(
  data: Bytes,
  at: Int,
  with_no_wait: Bool,
  make: Fn[Types.Binding, Types.Method],
) -> Result[Types.Method]
  ticket = try read_u16(data, at)
  queue = try Table.read_short(data, ticket.next, data.size)
  exchange = try Table.read_short(data, queue.next, data.size)
  routing_key = try Table.read_short(data, exchange.next, data.size)
  next = routing_key.next
  if with_no_wait
    next = (try read_bits(data, next, 1)).next
  end

  arguments = try Table.read_table(data, next, data.size, data.size)
  binding = Types.Binding(
    queue: queue.value,
    exchange: exchange.value,
    routing_key: routing_key.value,
    arguments: arguments.value,
  )

  finish(data, arguments.next, make.call(binding))
end

def read_queue_purge(data: Bytes, at: Int) -> Result[Types.Method]
  ticket = try read_u16(data, at)
  queue = try Table.read_short(data, ticket.next, data.size)
  flags = try read_bits(data, queue.next, 1)
  finish(data, flags.next, Types.Method.QueuePurge(queue.value))
end

def read_queue_delete(data: Bytes, at: Int) -> Result[Types.Method]
  ticket = try read_u16(data, at)
  queue = try Table.read_short(data, ticket.next, data.size)
  flags = try read_bits(data, queue.next, 3)
  removal = Types.QueueRemoval(queue: queue.value, if_unused: flags.value[0], if_empty: flags.value[1])
  finish(data, flags.next, Types.Method.QueueDelete(removal))
end

def read_count(data: Bytes, at: Int, make: Fn[Int, Types.Method]) -> Result[Types.Method]
  count = try read_u32(data, at)
  finish(data, count.next, make.call(count.value))
end

def finish(data: Bytes, next: Int, method: Types.Method) -> Result[Types.Method]
  return Errors.protocol("#{data.size - next} bytes follow the arguments of #{method.name}") if next != data.size

  ok(method)
end

# The reply code for a class or a method that this client does not know (the specification says 540, not 502).
def unknown(class_id: Int, method_id: Int) -> Result[Types.Method]
  error(
    "amqp: the method #{method_id} of the class #{class_id} is not known",
    kind: Errors.PROTOCOL,
    code: NOT_IMPLEMENTED,
  )
end

def need(data: Bytes, at: Int, count: Int, what: String) -> Result[Void]
  if count > data.size - at
    return Errors.protocol("#{what} needs #{count} bytes at #{at} and #{data.size - at} are left")
  end

  ok()
end

def read_u8(data: Bytes, at: Int) -> Result[Types.Read[Int]]
  try need(data, at, 1, "an octet")
  ok(Types.Read(value: (try Binary.read_u8(data, at)).to_i, next: at + 1))
end

def read_u16(data: Bytes, at: Int) -> Result[Types.Read[Int]]
  try need(data, at, 2, "a short")
  ok(Types.Read(value: (try Binary.read_u16_be(data, at)).to_i, next: at + 2))
end

def read_u32(data: Bytes, at: Int) -> Result[Types.Read[Int]]
  try need(data, at, 4, "a long")
  ok(Types.Read(value: (try Binary.read_u32_be(data, at)).to_i, next: at + 4))
end

# A delivery tag is 64 bits unsigned: one that does not fit an `Int` is not read.
def read_tag(data: Bytes, at: Int) -> Result[Types.Read[Int]]
  try need(data, at, 8, "a delivery tag")
  tag = try Binary.read_u64_be(data, at)
  case tag.to_i
    ok(n) -> ok(Types.Read(value: n, next: at + 8))
    error(_) -> Errors.protocol("a delivery tag of #{tag} does not fit an Int")
  end
end

def read_bits(data: Bytes, at: Int, count: Int) -> Result[Types.Read[List[Bool]]]
  octet = try read_u8(data, at)
  flags = (0...count).map { |i| octet.value.shift_right(i).bit_and(1) == 1 }
  ok(Types.Read(value: flags, next: octet.next))
end
