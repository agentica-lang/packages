import Amqp from "../../src/amqp"
import Hex from "../support/hex"
import Table from "../../src/protocol/table"
import Wire from "../../src/protocol/wire"

# A frame worked out by hand from amqp0-9-1.xml (connection is class 10, channel is class 20, `close-ok` is method 51,
# `open` is method 10 with one short string). The heartbeat is the 8 bytes of the errata of RabbitMQ, item 12.
struct Sample
  wire: String
  kind: Amqp.FrameKind
  channel: Int
  payload: String
end

private

FRAME_MAX = 4_096

def samples() -> List[Sample]
  [
    Sample(wire: "08 0000 00000000 ce", kind: Amqp.FrameKind.Heartbeat, channel: 0, payload: ""),
    Sample(wire: "01 0000 00000004 000a0033 ce", kind: Amqp.FrameKind.Method, channel: 0, payload: "000a0033"),
    Sample(wire: "01 0001 00000005 0014000a00 ce", kind: Amqp.FrameKind.Method, channel: 1, payload: "0014000a00"),
    Sample(
      wire: "02 0001 0000000e 003c0000 0000000000000005 0000 ce",
      kind: Amqp.FrameKind.Header,
      channel: 1,
      payload: "003c0000 0000000000000005 0000",
    ),
    Sample(wire: "03 ffff 00000005 68656c6c6f ce", kind: Amqp.FrameKind.Body, channel: 65535, payload: "68656c6c6f"),
  ]
end

def frame_of(sample: Sample) -> Amqp.Frame
  Amqp.Frame(kind: sample.kind, channel: sample.channel, payload: Hex.bytes_of(sample.payload))
end

# Byte i is i mod 256, so a payload that is cut or moved does not read as the same one.
def pattern(size: Int) -> Bytes = Bytes.from_list((0...size).map { |i| i % 256 }).unwrap!

def decoded(wire: String, frame_max: Int = FRAME_MAX) -> String
  Hex.outcome(Amqp.decode_frame(Hex.bytes_of(wire), frame_max))
end

def test_the_protocol_header_is_amqp_0_0_9_1() -> Result[Void]
  Test.eq(Hex.of(Wire.protocol_header()), "414d515000000901")
end

def test_the_frames_of_the_specification_have_their_exact_bytes() -> Result[Void]
  for sample in samples()
    try Test.eq(Amqp.decode_frame(Hex.bytes_of(sample.wire), FRAME_MAX), ok(frame_of(sample)))
    try Test.eq(Amqp.encode_frame(frame_of(sample), FRAME_MAX), ok(Hex.bytes_of(sample.wire)))
  end

  ok()
end

# connection.start (class 10, method 10): version 0-9, a table, the mechanisms and the locales, as long strings.
def test_a_connection_start_is_read_field_by_field() -> Result[Void]
  wire = (
    "01 0000 00000031 000a000a 0009 00000015 07 70726f64756374 53 00000008 5261626269744d51 " +
    "00000005 504c41494e 00000005 656e5f5553 ce"
  )

  start = try Amqp.decode_frame(Hex.bytes_of(wire), FRAME_MAX)
  try Test.eq(start.kind, Amqp.FrameKind.Method)
  try Test.eq(Hex.of(start.payload.take(6)), "000a000a0009")
  properties = try Table.read_table(start.payload, 6, start.payload.size, Amqp.DEFAULT_FRAME_MAX)
  try Test.eq(properties.value, {"product": Amqp.Value.Text("RabbitMQ")})
  mechanisms = try Table.read_long(start.payload, properties.next, start.payload.size)
  locales = try Table.read_long(start.payload, mechanisms.next, start.payload.size)
  try Test.eq(mechanisms.value, "PLAIN".bytes)
  try Test.eq(locales.value, "en_US".bytes)
  Test.eq(locales.next, start.payload.size)
end

def test_a_frame_of_any_size_up_to_the_frame_max_round_trips() -> Result[Void]
  most = FRAME_MAX - Wire.OVERHEAD
  for kind in [Amqp.FrameKind.Method, Amqp.FrameKind.Header, Amqp.FrameKind.Body]
    for size in [0, 1, 255, 256, most]
      frame = Amqp.Frame(kind: kind, channel: size % 7, payload: pattern(size))
      wire = try Amqp.encode_frame(frame, FRAME_MAX)
      try Test.eq(wire.size, size + Wire.OVERHEAD)
      try Test.eq(Amqp.decode_frame(wire, FRAME_MAX), ok(frame))
    end
  end

  big = Amqp.Frame(kind: Amqp.FrameKind.Body, channel: 3, payload: pattern(300_000))
  try Test.eq(Hex.outcome(Amqp.encode_frame(big)), "amqp.too_large")
  big_wire = try Amqp.encode_frame(big, 300_008)
  Test.eq(Amqp.decode_frame(big_wire, 300_008), ok(big))
end

def test_a_frame_over_the_frame_max_is_refused_by_both_sides() -> Result[Void]
  over = Amqp.Frame(kind: Amqp.FrameKind.Body, channel: 1, payload: pattern(FRAME_MAX - 7))
  try Test.eq(Hex.outcome(Amqp.encode_frame(over, FRAME_MAX)), "amqp.too_large")
  # The size field says more than the frame-max allows, whatever follows it, and the largest size the wire holds.
  try Test.eq(decoded("03 0001 00000ff9 00 ce"), "amqp.protocol")
  try Test.eq(decoded("03 0001 ffffffff"), "amqp.protocol")
  Test.eq(Hex.outcome(Amqp.encode_frame(over, 8_192)), "ok")
end

def test_the_head_says_how_many_bytes_follow() -> Result[Void]
  try Test.eq(Wire.rest_size(Hex.bytes_of("01 0000 00000004"), FRAME_MAX), ok(5))
  try Test.eq(Wire.rest_size(Hex.bytes_of("08 0000 00000000"), FRAME_MAX), ok(1))
  try Test.eq(Wire.rest_size(Hex.bytes_of("03 0001 00000ff8"), FRAME_MAX), ok(4089))
  try Test.eq(Hex.outcome(Wire.rest_size(Hex.bytes_of("03 0001 00000ff9"), FRAME_MAX)), "amqp.protocol")
  try Test.eq(Hex.outcome(Wire.rest_size(Hex.bytes_of("03 0001 ffffffff"), FRAME_MAX)), "amqp.protocol")
  Test.eq(Hex.outcome(Wire.rest_size(Hex.bytes_of("01 0000 0000"), FRAME_MAX)), "amqp.protocol")
end

def test_a_frame_end_other_than_0xce_is_a_protocol_error() -> Result[Void]
  try Test.eq(decoded("01 0000 00000004 000a0033 cf"), "amqp.protocol")
  try Test.eq(decoded("01 0000 00000004 000a0033 00"), "amqp.protocol")
  try Test.eq(decoded("01 0000 00000004 000a0033 ce"), "ok")
  # A size smaller than the payload puts the frame-end on a byte of the payload.
  try Test.eq(decoded("01 0000 00000003 000a0033 ce"), "amqp.protocol")
  Test.eq(decoded("08 0000 00000000 00"), "amqp.protocol")
end

def test_an_unknown_frame_type_is_a_protocol_error() -> Result[Void]
  # 4 to 7 are not used and 9 and above are not frames. 0x41 is the `A` of `AMQP`: a broker that answers a client with
  # its own protocol header.
  for octet in ["00", "04", "05", "07", "09", "41", "ce", "ff"]
    try Test.eq(decoded("#{octet} 0000 00000000 ce"), "amqp.protocol")
  end

  Test.eq(decoded("414d5150 00000901"), "amqp.protocol")
end

def test_a_frame_cut_anywhere_or_followed_by_bytes_is_a_protocol_error() -> Result[Void]
  whole = "01 0001 00000005 0014000a00 ce"
  total = Hex.bytes_of(whole).size
  for kept in 0...total
    try Test.eq(Hex.outcome(Amqp.decode_frame(Hex.bytes_of(whole).take(kept), FRAME_MAX)), "amqp.protocol")
  end

  try Test.eq(decoded(whole + " 00"), "amqp.protocol")
  Test.eq(decoded(whole), "ok")
end

def test_a_heartbeat_has_channel_0_and_no_payload() -> Result[Void]
  try Test.eq(decoded("08 0001 00000000 ce"), "amqp.protocol")
  try Test.eq(decoded("08 0000 00000001 00 ce"), "amqp.protocol")
  beat = Amqp.Frame(kind: Amqp.FrameKind.Heartbeat, channel: 0, payload: "".bytes)
  try Test.eq(
    Hex.outcome(Amqp.encode_frame(Amqp.Frame(kind: beat.kind, channel: 1, payload: beat.payload))),
    "amqp.argument",
  )

  Test.eq(Hex.outcome(Amqp.encode_frame(Amqp.Frame(kind: beat.kind, channel: 0, payload: "x".bytes))), "amqp.argument")
end

def test_a_value_that_cannot_be_written_is_an_argument_error() -> Result[Void]
  method = Amqp.Frame(kind: Amqp.FrameKind.Method, channel: 0, payload: "".bytes)
  try Test.eq(
    Hex.outcome(Amqp.encode_frame(Amqp.Frame(kind: method.kind, channel: 65536, payload: method.payload))),
    "amqp.argument",
  )

  try Test.eq(
    Hex.outcome(Amqp.encode_frame(Amqp.Frame(kind: method.kind, channel: -1, payload: method.payload))),
    "amqp.argument",
  )

  # The frame-max that can be negotiated is 4096 to 2^32 - 1.
  try Test.eq(Hex.outcome(Amqp.encode_frame(method, Amqp.MIN_FRAME_MAX - 1)), "amqp.argument")
  try Test.eq(Hex.outcome(Amqp.encode_frame(method, 4_294_967_296)), "amqp.argument")
  try Test.eq(Hex.outcome(Amqp.encode_frame(method, Amqp.MIN_FRAME_MAX)), "ok")
  Test.eq(decoded("01 0000 00000000 ce", 4_095), "amqp.argument")
end
