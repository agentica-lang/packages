import Hex from "hex"
import Methods from "../src/protocol/methods"
import Types from "../src/types"

# The expected bytes are worked out from amqp0-9-1.xml (classes connection 10, channel 20, exchange 40, queue 50 and
# basic 60, the fields of each method, and the domains: shortstr is a size octet and the text, longstr a 4 byte size
# and the bytes, a bit is the lowest bit of an octet) and, for blocked and unblocked and for the confirm class (85) and
# basic.nack, from amqp-rabbitmq-0.9.1.json (connection 60 and 61). Each line is the class, the method, then the
# arguments.
struct Vector
  method: Types.Method
  wire: String
end

private

CONNECTION_START_TABLE = (
  "00000027 07 70726f64756374 53 00000008 5261626269744d51 07 76657273696f6e 53 00000005 342e322e39"
)
CAPABILITIES = "46 00000015 12 7075626c69736865725f636f6e6669726d73 74 01"
START_OK_TABLE = "00000035 07 70726f64756374 53 00000001 78 0c 6361706162696c6974696573 #{CAPABILITIES}"

def product_table() -> Map[String, Types.Value]
  {"product": Types.Value.Text("RabbitMQ"), "version": Types.Value.Text("4.2.9")}
end

def start_ok_properties() -> Map[String, Types.Value]
  {"product": Types.Value.Text("x"), "capabilities": Types.Value.Table({"publisher_confirms": Types.Value.Flag(true)})}
end

def vectors() -> List[Vector]
  [
    Vector(
      method: Types.Method.ConnectionStart(
        Types.Start(
          version_major: 0,
          version_minor: 9,
          properties: product_table(),
          mechanisms: "PLAIN AMQPLAIN".bytes,
          locales: "en_US".bytes,
        ),
      ),
      wire: "000a 000a 00 09 #{CONNECTION_START_TABLE} 0000000e 504c41494e20414d51504c41494e 00000005 656e5f5553",
    ),
    Vector(
      method: Types.Method.ConnectionStartOk(
        Types.StartOk(
          properties: start_ok_properties(),
          mechanism: "PLAIN",
          response: Hex.bytes_of("00 6775657374 00 6775657374"),
          locale: "en_US",
        ),
      ),
      wire: "000a 000b #{START_OK_TABLE} 05 504c41494e 0000000c 006775657374 00 6775657374 05 656e5f5553",
    ),
    Vector(method: Types.Method.ConnectionSecure("abc".bytes), wire: "000a 0014 00000003 616263"),
    Vector(method: Types.Method.ConnectionSecureOk("xyz".bytes), wire: "000a 0015 00000003 78797a"),
    Vector(
      method: Types.Method.ConnectionTune(Types.Tune(channel_max: 2047, frame_max: 131072, heartbeat: 60)),
      wire: "000a 001e 07ff 00020000 003c",
    ),
    Vector(
      method: Types.Method.ConnectionTuneOk(Types.Tune(channel_max: 2047, frame_max: 131072, heartbeat: 30)),
      wire: "000a 001f 07ff 00020000 001e",
    ),
    Vector(method: Types.Method.ConnectionOpen("/"), wire: "000a 0028 01 2f 00 00"),
    Vector(method: Types.Method.ConnectionOpenOk, wire: "000a 0029 00"),
    Vector(
      method: Types.Method.ConnectionClose(
        Types.Close(code: 320, text: "CONNECTION_FORCED", class_id: 0, method_id: 0),
      ),
      wire: "000a 0032 0140 11 434f4e4e454354494f4e5f464f52434544 0000 0000",
    ),
    Vector(
      method: Types.Method.ConnectionClose(
        Types.Close(code: 403, text: "ACCESS_REFUSED", class_id: 10, method_id: 40),
      ),
      wire: "000a 0032 0193 0e 4143434553535f52454655534544 000a 0028",
    ),
    Vector(method: Types.Method.ConnectionCloseOk, wire: "000a 0033"),
    Vector(method: Types.Method.ConnectionBlocked("low on memory"), wire: "000a 003c 0d 6c6f77206f6e206d656d6f7279"),
    Vector(method: Types.Method.ConnectionUnblocked, wire: "000a 003d"),
    Vector(method: Types.Method.ChannelOpen, wire: "0014 000a 00"),
    Vector(method: Types.Method.ChannelOpenOk, wire: "0014 000b 00000000"),
    Vector(method: Types.Method.ChannelFlow(true), wire: "0014 0014 01"),
    Vector(method: Types.Method.ChannelFlowOk(false), wire: "0014 0015 00"),
    Vector(
      method: Types.Method.ChannelClose(Types.Close(code: 404, text: "NOT_FOUND", class_id: 50, method_id: 10)),
      wire: "0014 0028 0194 09 4e4f545f464f554e44 0032 000a",
    ),
    Vector(method: Types.Method.ChannelCloseOk, wire: "0014 0029"),
    Vector(
      method: Types.Method.ExchangeDeclare(
        Types.ExchangeSpec(
          exchange: "ex",
          kind: "topic",
          passive: false,
          durable: true,
          auto_delete: false,
          internal: false,
          arguments: {},
        ),
      ),
      wire: "0028 000a 0000 02 6578 05 746f706963 02 00000000",
    ),
    Vector(
      method: Types.Method.ExchangeDeclare(
        Types.ExchangeSpec(
          exchange: "ex",
          kind: "fanout",
          passive: true,
          durable: false,
          auto_delete: true,
          internal: true,
          arguments: {"x-max-length": Types.Value.Int32(5)},
        ),
      ),
      wire: "0028 000a 0000 02 6578 06 66616e6f7574 0d 00000012 0c 782d6d61782d6c656e677468 49 00000005",
    ),
    Vector(method: Types.Method.ExchangeDeclareOk, wire: "0028 000b"),
    Vector(
      method: Types.Method.ExchangeDelete(Types.ExchangeRemoval(exchange: "ex", if_unused: true)),
      wire: "0028 0014 0000 02 6578 01",
    ),
    Vector(method: Types.Method.ExchangeDeleteOk, wire: "0028 0015"),
    Vector(
      method: Types.Method.QueueDeclare(
        Types.QueueSpec(
          queue: "tasks",
          passive: false,
          durable: true,
          exclusive: false,
          auto_delete: false,
          arguments: {},
        ),
      ),
      wire: "0032 000a 0000 05 7461736b73 02 00000000",
    ),
    Vector(
      method: Types.Method.QueueDeclare(
        Types.QueueSpec(queue: "", passive: true, durable: false, exclusive: true, auto_delete: true, arguments: {}),
      ),
      wire: "0032 000a 0000 00 0d 00000000",
    ),
    Vector(
      method: Types.Method.QueueDeclareOk(Types.QueueState(name: "tasks", messages: 3, consumers: 1)),
      wire: "0032 000b 05 7461736b73 00000003 00000001",
    ),
    Vector(
      method: Types.Method.QueueBind(Types.Binding(queue: "q", exchange: "ex", routing_key: "k.*", arguments: {})),
      wire: "0032 0014 0000 01 71 02 6578 03 6b2e2a 00 00000000",
    ),
    Vector(method: Types.Method.QueueBindOk, wire: "0032 0015"),
    Vector(method: Types.Method.QueuePurge("q"), wire: "0032 001e 0000 01 71 00"),
    Vector(method: Types.Method.QueuePurgeOk(7), wire: "0032 001f 00000007"),
    Vector(
      method: Types.Method.QueueDelete(Types.QueueRemoval(queue: "q", if_unused: true, if_empty: true)),
      wire: "0032 0028 0000 01 71 03",
    ),
    Vector(
      method: Types.Method.QueueDelete(Types.QueueRemoval(queue: "q", if_unused: false, if_empty: true)),
      wire: "0032 0028 0000 01 71 02",
    ),
    Vector(method: Types.Method.QueueDeleteOk(4_294_967_295), wire: "0032 0029 ffffffff"),
    Vector(
      method: Types.Method.QueueUnbind(Types.Binding(queue: "q", exchange: "ex", routing_key: "k.*", arguments: {})),
      wire: "0032 0032 0000 01 71 02 6578 03 6b2e2a 00000000",
    ),
    Vector(method: Types.Method.QueueUnbindOk, wire: "0032 0033"),
    Vector(
      method: Types.Method.BasicPublish(Types.Publication(exchange: "ex", routing_key: "k", mandatory: true)),
      wire: "003c 0028 0000 02 6578 01 6b 01",
    ),
    Vector(
      method: Types.Method.BasicPublish(Types.Publication(exchange: "", routing_key: "q", mandatory: false)),
      wire: "003c 0028 0000 00 01 71 00",
    ),
    Vector(
      method: Types.Method.BasicReturn(Types.Return(code: 312, text: "NO_ROUTE", exchange: "ex", routing_key: "k")),
      wire: "003c 0032 0138 08 4e4f5f524f555445 02 6578 01 6b",
    ),
    Vector(method: Types.Method.BasicAck(Types.Ack(tag: 1, multiple: false)), wire: "003c 0050 0000000000000001 00"),
    Vector(
      method: Types.Method.BasicAck(Types.Ack(tag: 9_223_372_036_854_775_807, multiple: true)),
      wire: "003c 0050 7fffffffffffffff 01",
    ),
    Vector(
      method: Types.Method.BasicNack(Types.Nack(tag: 5, multiple: true, requeue: false)),
      wire: "003c 0078 0000000000000005 01",
    ),
    Vector(
      method: Types.Method.BasicNack(Types.Nack(tag: 5, multiple: false, requeue: true)),
      wire: "003c 0078 0000000000000005 02",
    ),
    Vector(
      method: Types.Method.BasicNack(Types.Nack(tag: 9_223_372_036_854_775_807, multiple: true, requeue: true)),
      wire: "003c 0078 7fffffffffffffff 03",
    ),
    Vector(method: Types.Method.BasicGet(Types.Get(queue: "q", no_ack: true)), wire: "003c 0046 0000 01 71 01"),
    Vector(
      method: Types.Method.BasicGetOk(
        Types.GetOk(tag: 7, redelivered: true, exchange: "ex", routing_key: "k", messages: 3),
      ),
      wire: "003c 0047 0000000000000007 01 02 6578 01 6b 00000003",
    ),
    Vector(
      method: Types.Method.BasicGetOk(
        Types.GetOk(tag: 9_223_372_036_854_775_807, redelivered: false, exchange: "", routing_key: "", messages: 0),
      ),
      wire: "003c 0047 7fffffffffffffff 00 00 00 00000000",
    ),
    Vector(method: Types.Method.BasicGetEmpty, wire: "003c 0048 00"),
    Vector(
      method: Types.Method.BasicQos(Types.Qos(prefetch_size: 0, prefetch_count: 10, global: false)),
      wire: "003c 000a 00000000 000a 00",
    ),
    Vector(
      method: Types.Method.BasicQos(Types.Qos(prefetch_size: 4096, prefetch_count: 65_535, global: true)),
      wire: "003c 000a 00001000 ffff 01",
    ),
    Vector(method: Types.Method.BasicQosOk, wire: "003c 000b"),
    Vector(
      method: Types.Method.BasicConsume(
        Types.Consume(
          queue: "q",
          consumer_tag: "c1",
          no_local: false,
          no_ack: true,
          exclusive: false,
          nowait: false,
          arguments: {},
        ),
      ),
      wire: "003c 0014 0000 01 71 02 6331 02 00000000",
    ),
    Vector(
      method: Types.Method.BasicConsume(
        Types.Consume(
          queue: "",
          consumer_tag: "",
          no_local: true,
          no_ack: true,
          exclusive: true,
          nowait: true,
          arguments: {"k": Types.Value.Text("v")},
        ),
      ),
      wire: "003c 0014 0000 00 00 0f 00000008 01 6b 53 00000001 76",
    ),
    Vector(method: Types.Method.BasicConsumeOk("c1"), wire: "003c 0015 02 6331"),
    Vector(
      method: Types.Method.BasicCancel(Types.Cancel(consumer_tag: "c1", nowait: false)),
      wire: "003c 001e 02 6331 00",
    ),
    Vector(
      method: Types.Method.BasicCancel(Types.Cancel(consumer_tag: "c1", nowait: true)),
      wire: "003c 001e 02 6331 01",
    ),
    Vector(method: Types.Method.BasicCancelOk("c1"), wire: "003c 001f 02 6331"),
    Vector(
      method: Types.Method.BasicDeliver(
        Types.Deliver(consumer_tag: "c1", tag: 7, redelivered: true, exchange: "ex", routing_key: "k"),
      ),
      wire: "003c 003c 02 6331 0000000000000007 01 02 6578 01 6b",
    ),
    Vector(
      method: Types.Method.BasicDeliver(
        Types.Deliver(
          consumer_tag: "",
          tag: 9_223_372_036_854_775_807,
          redelivered: false,
          exchange: "",
          routing_key: "",
        ),
      ),
      wire: "003c 003c 00 7fffffffffffffff 00 00 00",
    ),
    Vector(
      method: Types.Method.BasicReject(Types.Reject(tag: 5, requeue: true)),
      wire: "003c 005a 0000000000000005 01",
    ),
    Vector(
      method: Types.Method.BasicReject(Types.Reject(tag: 5, requeue: false)),
      wire: "003c 005a 0000000000000005 00",
    ),
    Vector(method: Types.Method.ConfirmSelect, wire: "0055 000a 00"),
    Vector(method: Types.Method.ConfirmSelectOk, wire: "0055 000b"),
  ]
end

def deep(levels: Int) -> Map[String, Types.Value]
  table: Map[String, Types.Value] = {}
  for _ in 1..levels
    table = {"k": Types.Value.Table(table)}
  end

  table
end

def kind_of_decode(wire: String) -> String = Hex.outcome(Methods.decode(Hex.bytes_of(wire)))

def test_each_method_has_its_exact_bytes_both_ways() -> Result[Void]
  for vector in vectors()
    try Test.eq(Hex.of(Methods.encode(vector.method).unwrap!), Hex.of(Hex.bytes_of(vector.wire)))
    try Test.eq(Methods.decode(Hex.bytes_of(vector.wire)), ok(vector.method))
  end

  ok()
end

# connection.open is the vhost, the reserved capabilities string and the reserved insist bit; flow is one bit, and the
# 7 bits of padding after it are not read.
def test_bits_share_an_octet_and_the_reserved_fields_are_dropped() -> Result[Void]
  try Test.eq(Methods.decode(Hex.bytes_of("000a 0028 02 7678 03 616263 01")), ok(Types.Method.ConnectionOpen("vx")))
  try Test.eq(Methods.decode(Hex.bytes_of("0014 0014 03")), ok(Types.Method.ChannelFlow(true)))
  try Test.eq(Methods.decode(Hex.bytes_of("0014 0015 fe")), ok(Types.Method.ChannelFlowOk(false)))
  try Test.eq(Methods.decode(Hex.bytes_of("0014 000b 00000003 616263")), ok(Types.Method.ChannelOpenOk))
  Test.eq(Methods.decode(Hex.bytes_of("000a 0029 06 6f7468657273")), ok(Types.Method.ConnectionOpenOk))
end

# exchange.declare has five bits (passive, durable, auto-delete, internal, no-wait), queue.declare five
# (passive, durable,
# exclusive, auto-delete, no-wait), queue.delete three: the no-wait bit and the padding are not read, and the reserved
# ticket is dropped whatever it holds.
def test_the_bits_of_exchange_and_queue_methods_are_read_from_one_octet() -> Result[Void]
  declared = Methods.decode(Hex.bytes_of("0032 000a 0005 01 71 ff 00000000"))
  try Test.eq(
    declared,
    ok(
      Types.Method.QueueDeclare(
        Types.QueueSpec(queue: "q", passive: true, durable: true, exclusive: true, auto_delete: true, arguments: {}),
      ),
    ),
  )

  deleted = Methods.decode(Hex.bytes_of("0032 0028 0000 01 71 ff"))
  try Test.eq(deleted, ok(Types.Method.QueueDelete(Types.QueueRemoval(queue: "q", if_unused: true, if_empty: true))))
  # Bind has a no-wait bit and unbind has not: the arguments of a bind are not an unbind.
  Test.eq(kind_of_decode("0032 0032 0000 01 71 02 6578 03 6b2e2a 00 00000000"), "amqp.protocol")
end

def test_a_method_cut_at_any_byte_is_a_protocol_error() -> Result[Void]
  for vector in vectors()
    wire = Hex.bytes_of(vector.wire)
    for size in 0...wire.size
      try Test.eq(Hex.outcome(Methods.decode(wire.take(size))), "amqp.protocol")
    end
  end

  ok()
end

def test_bytes_after_the_last_argument_are_a_protocol_error() -> Result[Void]
  for vector in vectors()
    try Test.eq(Hex.outcome(Methods.decode(Hex.bytes_of(vector.wire) + Hex.bytes_of("00"))), "amqp.protocol")
  end

  ok()
end

# 540 (not implemented) is the reply code that the connection tells the broker for them.
def test_an_unknown_class_or_method_is_a_protocol_error_with_the_code_540() -> Result[Void]
  wires = [
    "0064 000a",
    "003c 0063",
    "000a 0046",
    "000a 0000",
    "0014 0016",
    "0014 0032",
    "0028 0063",
    "0032 0063",
    "ffff ffff",
  ]

  for wire in wires
    case Methods.decode(Hex.bytes_of(wire))
      error(e) -> try Test.eq("#{wire}: #{e.kind} #{e.code}", "#{wire}: amqp.protocol some(540)")
      ok(_) -> return error("#{wire} was read")
    end
  end

  ok()
end

def test_lengths_that_point_past_the_data_are_protocol_errors() -> Result[Void]
  hostile = [
    "000a 0014 ffffffff 6162",
    "000a 0014 00000003 6162",
    "000a 0028 ff 2f",
    "000a 0032 0140 ff 41",
    "000a 000a 00 09 ffffffff",
    "000a 000b 00000000 05 504c41494e ffffffff 00 05 656e5f5553",
    "000a 000b 00000000 ff 41",
  ]

  for wire in hostile
    try Test.eq(kind_of_decode(wire), "amqp.protocol")
  end

  ok()
end

# The reply text of a close is for people: it reads with replacement characters, so a close keeps its code. Every
# other short string is strict.
def test_a_reply_text_that_is_not_utf_8_keeps_the_reply_code() -> Result[Void]
  expected = Types.Close(code: 320, text: "�(", class_id: 0, method_id: 0)
  try Test.eq(
    Methods.decode(Hex.bytes_of("000a 0032 0140 02 c328 0000 0000")),
    ok(Types.Method.ConnectionClose(expected)),
  )

  try Test.eq(
    Methods.decode(Hex.bytes_of("0014 0028 0140 02 c328 0000 0000")),
    ok(Types.Method.ChannelClose(expected)),
  )

  # The size and the bytes of the text are still checked.
  Test.eq(kind_of_decode("000a 0032 0140 05 ff41 0000 0000"), "amqp.protocol")
end

# publish has mandatory and immediate, nack has multiple and requeue, confirm.select has no-wait: the bit that the
# client does not use is not read. A delivery tag is 64 bits, and one that is over what an Int holds is not read.
def test_the_bits_and_the_tag_of_the_basic_methods() -> Result[Void]
  publication = Types.Publication(exchange: "", routing_key: "q", mandatory: false)
  try Test.eq(Methods.decode(Hex.bytes_of("003c 0028 0000 00 01 71 02")), ok(Types.Method.BasicPublish(publication)))
  try Test.eq(
    Methods.decode(Hex.bytes_of("003c 0078 0000000000000005 03")),
    ok(Types.Method.BasicNack(Types.Nack(tag: 5, multiple: true, requeue: true))),
  )

  try Test.eq(Methods.decode(Hex.bytes_of("0055 000a 01")), ok(Types.Method.ConfirmSelect))
  # The cluster id of get-empty is reserved: it is read and dropped.
  try Test.eq(Methods.decode(Hex.bytes_of("003c 0048 02 636c")), ok(Types.Method.BasicGetEmpty))
  try Test.eq(kind_of_decode("003c 0050 8000000000000000 00"), "amqp.protocol")
  try Test.eq(kind_of_decode("003c 0078 ffffffffffffffff 00"), "amqp.protocol")
  try Test.eq(kind_of_decode("003c 0047 8000000000000000 00 00 00 00000000"), "amqp.protocol")
  try Test.eq(kind_of_decode("003c 003c 00 8000000000000000 00 00 00"), "amqp.protocol")
  try Test.eq(kind_of_decode("003c 005a ffffffffffffffff 00"), "amqp.protocol")
  # Consume has no-local, no-ack, exclusive and no-wait in one octet, and reject has requeue alone: the bits above are
  # not read. The ticket of consume is reserved, and read and dropped.
  consume = Methods.decode(Hex.bytes_of("003c 0014 0007 01 71 00 f0 00000000"))
  try Test.eq(
    consume,
    ok(
      Types.Method.BasicConsume(
        Types.Consume(
          queue: "q",
          consumer_tag: "",
          no_local: false,
          no_ack: false,
          exclusive: false,
          nowait: false,
          arguments: {},
        ),
      ),
    ),
  )

  # The reply text of a return is for people, as the one of a close.
  Test.eq(kind_of_decode("003c 0032 0138 02 c328 00 00"), "ok")
end

def test_text_that_is_not_utf_8_is_a_protocol_error_in_the_other_strings() -> Result[Void]
  try Test.eq(kind_of_decode("000a 0028 01 ff 00 00"), "amqp.protocol")
  try Test.eq(kind_of_decode("000a 003c 01 ff"), "amqp.protocol")
  # A key of the properties table that is not UTF-8.
  Test.eq(kind_of_decode("000a 000a 00 09 00000004 01 ff 56 00 00000000 00000000"), "amqp.protocol")
end

def test_a_method_that_cannot_be_written_is_an_argument_error() -> Result[Void]
  long_text = "x" * 256
  tune = Types.Tune(channel_max: 65536, frame_max: 4096, heartbeat: 0)
  bad = [
    Types.Method.ConnectionOpen(long_text),
    Types.Method.ConnectionBlocked(long_text),
    Types.Method.ConnectionClose(Types.Close(code: 320, text: long_text, class_id: 0, method_id: 0)),
    Types.Method.ConnectionClose(Types.Close(code: -1, text: "", class_id: 0, method_id: 0)),
    Types.Method.ChannelClose(Types.Close(code: 200, text: "", class_id: 0, method_id: 65536)),
    Types.Method.ConnectionTune(tune),
    Types.Method.ConnectionTuneOk(tune.with(channel_max: 1, frame_max: 4294967296)),
    Types.Method.ConnectionTuneOk(tune.with(channel_max: 1, heartbeat: -1)),
    Types.Method.QueuePurge(long_text),
    Types.Method.ExchangeDeclare(
      Types.ExchangeSpec(
        exchange: long_text,
        kind: "direct",
        passive: false,
        durable: false,
        auto_delete: false,
        internal: false,
        arguments: {},
      ),
    ),
    Types.Method.QueueBind(Types.Binding(queue: "q", exchange: "ex", routing_key: "k", arguments: deep(40))),
    Types.Method.QueueDeclareOk(Types.QueueState(name: "q", messages: 4_294_967_296, consumers: 0)),
    Types.Method.QueueDeleteOk(-1),
    Types.Method.BasicAck(Types.Ack(tag: -1, multiple: false)),
    Types.Method.BasicNack(Types.Nack(tag: -1, multiple: false, requeue: false)),
    Types.Method.BasicGetOk(
      Types.GetOk(tag: 1, redelivered: false, exchange: long_text, routing_key: "", messages: 0),
    ),
    Types.Method.BasicGetOk(Types.GetOk(tag: 1, redelivered: false, exchange: "", routing_key: "", messages: -1)),
    Types.Method.BasicQos(Types.Qos(prefetch_size: 0, prefetch_count: 65_536, global: false)),
    Types.Method.BasicQos(Types.Qos(prefetch_size: -1, prefetch_count: 1, global: false)),
    Types.Method.BasicReject(Types.Reject(tag: -1, requeue: true)),
    Types.Method.BasicDeliver(
      Types.Deliver(consumer_tag: long_text, tag: 1, redelivered: false, exchange: "", routing_key: ""),
    ),
    Types.Method.BasicDeliver(
      Types.Deliver(consumer_tag: "", tag: -1, redelivered: false, exchange: "", routing_key: ""),
    ),
    Types.Method.BasicConsume(
      Types.Consume(
        queue: long_text,
        consumer_tag: "",
        no_local: false,
        no_ack: false,
        exclusive: false,
        nowait: false,
        arguments: {},
      ),
    ),
    Types.Method.BasicCancel(Types.Cancel(consumer_tag: long_text, nowait: false)),
    Types.Method.BasicReturn(Types.Return(code: 65_536, text: "", exchange: "", routing_key: "")),
    Types.Method.BasicPublish(Types.Publication(exchange: "", routing_key: long_text, mandatory: false)),
    Types.Method.ConnectionStart(
      Types.Start(version_major: 256, version_minor: 0, properties: {}, mechanisms: "".bytes, locales: "".bytes),
    ),
  ]

  for method in bad
    try Test.eq(Hex.outcome(Methods.encode(method)), "amqp.argument")
  end

  ok()
end

def test_a_method_frame_is_the_method_on_its_channel_and_cannot_pass_the_frame_max() -> Result[Void]
  frame = Methods.frame(3, Types.Method.ConnectionCloseOk, Types.MIN_FRAME_MAX)
  try Test.eq(Hex.of(frame.unwrap!), "01000300000004000a0033ce")
  try Test.eq(Hex.outcome(Methods.frame(70_000, Types.Method.ConnectionCloseOk, Types.MIN_FRAME_MAX)), "amqp.argument")
  start = Types.Method.ConnectionStart(
    Types.Start(
      version_major: 0,
      version_minor: 9,
      properties: {"x": Types.Value.Text((1..500).map { |_| "0123456789" }.join(""))},
      mechanisms: "PLAIN".bytes,
      locales: "en_US".bytes,
    ),
  )

  Test.eq(Hex.outcome(Methods.frame(0, start, Types.MIN_FRAME_MAX)), "amqp.too_large")
end
