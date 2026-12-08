import Hex from "../support/hex"
import Table from "../../src/protocol/table"
import Reader from "../../src/protocol/reader"
import Frames from "../../src/protocol/frames"

# The expected bytes come from the layout of the specification (amqp0-9-1.xml, domain `table`, and 4.2.5.5) with the
# letters of RabbitMQ (https://www.rabbitmq.com/amqp-0-9-1-errata, item 3), worked out by hand: the size of the
# table, then
# for each entry the key as a short string, the letter and the value. All of them are the table {"k": value}.
struct Vector
  letter: String
  value: Frames.Value
  wire: String
end

private

def vectors() -> List[Vector]
  [
    Vector(letter: "t", value: Frames.Value.Flag(true), wire: "00000004 016b 74 01"),
    Vector(letter: "t", value: Frames.Value.Flag(false), wire: "00000004 016b 74 00"),
    Vector(letter: "b", value: Frames.Value.Int8(-128), wire: "00000004 016b 62 80"),
    Vector(letter: "B", value: Frames.Value.UInt8(255), wire: "00000004 016b 42 ff"),
    Vector(letter: "s", value: Frames.Value.Int16(-2), wire: "00000005 016b 73 fffe"),
    Vector(letter: "u", value: Frames.Value.UInt16(65535), wire: "00000005 016b 75 ffff"),
    Vector(letter: "I", value: Frames.Value.Int32(-100000), wire: "00000007 016b 49 fffe7960"),
    Vector(letter: "i", value: Frames.Value.UInt32(4294967295), wire: "00000007 016b 69 ffffffff"),
    Vector(
      letter: "l",
      value: Frames.Value.Int64(-9223372036854775807 - 1),
      wire: "0000000b 016b 6c 8000000000000000",
    ),
    Vector(letter: "f", value: Frames.Value.Float32(1.5), wire: "00000007 016b 66 3fc00000"),
    Vector(letter: "d", value: Frames.Value.Float64(-0.0025), wire: "0000000b 016b 64 bf647ae147ae147b"),
    Vector(letter: "D", value: Frames.Value.Decimal(2, -1234), wire: "00000008 016b 44 02 fffffb2e"),
    Vector(letter: "S", value: Frames.Value.Text("añ"), wire: "0000000a 016b 53 00000003 61c3b1"),
    Vector(letter: "S", value: Frames.Value.RawText(Hex.bytes_of("ff")), wire: "00000008 016b 53 00000001 ff"),
    Vector(letter: "x", value: Frames.Value.Binary(Hex.bytes_of("00ff80")), wire: "0000000a 016b 78 00000003 00ff80"),
    Vector(letter: "T", value: Frames.Value.Timestamp(1700000000), wire: "0000000b 016b 54 000000006553f100"),
    Vector(
      letter: "A",
      value: Frames.Value.List([Frames.Value.Flag(true), Frames.Value.Text(""), Frames.Value.Void]),
      wire: "0000000f 016b 41 00000008 7401 53 00000000 56",
    ),
    Vector(letter: "F", value: Frames.Value.Table({"a": Frames.Value.Void}), wire: "0000000a 016b 46 00000003 016156"),
    Vector(letter: "V", value: Frames.Value.Void, wire: "00000003 016b 56"),
  ]
end

def entry(value: Frames.Value) -> Map[String, Frames.Value] = {"k": value}

# A table of one entry at the bottom of `levels` tables that hold each other, the first one being level 1.
def nested(levels: Int) -> Bytes
  inner = Hex.bytes_of("00000000")
  for _ in 2..levels
    body = Hex.bytes_of("0161 46") + inner
    inner = Table.encode_long(body).unwrap!
  end

  inner
end

def nested_value(levels: Int) -> Map[String, Frames.Value]
  table: Map[String, Frames.Value] = {}
  for _ in 2..levels
    table = {"a": Frames.Value.Table(table)}
  end

  table
end

def test_each_value_type_has_its_exact_bytes() -> Result[Void]
  for vector in vectors()
    try Test.eq(Hex.of(Table.encode(entry(vector.value)).unwrap!), vector.wire.replace(" ", ""))
    try Test.eq(Table.decode(Hex.bytes_of(vector.wire)), ok(entry(vector.value)))
  end

  ok()
end

def test_the_letters_of_rabbitmq_are_not_the_ones_of_the_specification() -> Result[Void]
  # In the specification `s` is a short string and `l` an unsigned 64-bit integer; here they are a signed 16-bit and a
  # signed 64-bit one, and `L` and `U` do not exist.
  try Test.eq(Table.decode(Hex.bytes_of("00000005 016b 73 8000")), ok(entry(Frames.Value.Int16(-32768))))
  try Test.eq(Table.decode(Hex.bytes_of("0000000b 016b 6c ffffffffffffffff")), ok(entry(Frames.Value.Int64(-1))))
  try Test.eq(Hex.outcome(Table.decode(Hex.bytes_of("00000005 016b 55 0000"))), "amqp.protocol")
  Test.eq(Hex.outcome(Table.decode(Hex.bytes_of("0000000b 016b 4c 0000000000000000"))), "amqp.protocol")
end

def test_every_letter_has_a_value_and_every_other_byte_is_unknown() -> Result[Void]
  letters = vectors().map { |vector| vector.letter }
  for letter in Table.TAGS.split("")
    try Test.assert(letters.include?(letter), "no vector for the letter #{letter}")
  end

  for letter in letters
    try Test.assert(Table.TAGS.include?(letter), "the vector of #{letter} is not a letter of the codec")
  end

  for byte in 0..255
    letter = Bytes.from_list([byte]).unwrap!.decode("latin-1").unwrap!
    next if Table.TAGS.include?(letter)

    wire = Hex.bytes_of("0000000a 016b") + Bytes.from_list([byte]).unwrap! + Hex.bytes_of("00000000 0000")
    try Test.eq(Hex.outcome(Table.decode(wire)), "amqp.protocol")
  end

  ok()
end

def test_a_table_of_tables_and_arrays_round_trips_in_order() -> Result[Void]
  # The shape of the client properties of connection.start-ok (amqp0-9-1.xml, connection class, method 11).
  table = {
    "product": Frames.Value.Text("agentica"),
    "capabilities": Frames.Value.Table({
      "publisher_confirms": Frames.Value.Flag(true),
      "basic.nack": Frames.Value.Flag(true),
      "versions": Frames.Value.List([
        Frames.Value.List([Frames.Value.Int32(1), Frames.Value.Void]),
        Frames.Value.Table({}),
      ]),
    }),
    "x-at": Frames.Value.Timestamp(9223372036854775807),
    "x-big": Frames.Value.Int64(9223372036854775807),
    "x-ratio": Frames.Value.Decimal(255, 2147483647),
    "x-bytes": Frames.Value.Binary("".bytes),
  }

  back = Table.decode(Table.encode(table).unwrap!).unwrap!
  try Test.eq(back, table)
  Test.eq(back.keys, ["product", "capabilities", "x-at", "x-big", "x-ratio", "x-bytes"])
end

def test_strings_have_their_sizes_in_bytes() -> Result[Void]
  try Test.eq(Hex.of(Table.encode_short("añ").unwrap!), "0361c3b1")
  try Test.eq(Table.read_short(Hex.bytes_of("0361c3b1ff"), 0, 5), ok(Reader.Read(value: "añ", next: 4)))
  try Test.eq(Hex.of(Table.encode_long("hi".bytes).unwrap!), "000000026869")
  try Test.eq(Hex.outcome(Table.encode_short("a" * 255)), "ok")
  try Test.eq(Hex.outcome(Table.encode_short("a" * 256)), "amqp.argument")
  try Test.eq(Hex.outcome(Table.encode_short("é" * 128)), "amqp.argument")
  long_key = "a" * 256
  try Test.eq(Hex.outcome(Table.encode({long_key: Frames.Value.Void})), "amqp.argument")
  Test.eq(Hex.outcome(Table.read_short(Hex.bytes_of("0361c3"), 0, 3)), "amqp.protocol")
end

def test_a_table_cut_inside_an_entry_is_a_protocol_error() -> Result[Void]
  # The size of the table is changed to fit the cut, so the cut is in the entry and not in the size.
  for vector in vectors()
    entry_bytes = Hex.bytes_of(vector.wire).drop(4)
    for kept in 1...entry_bytes.size
      cut = Table.encode_long(entry_bytes.take(kept)).unwrap!
      try Test.eq(Hex.outcome(Table.decode(cut)), "amqp.protocol")
    end
  end

  ok()
end

def test_a_table_cut_anywhere_is_a_protocol_error() -> Result[Void]
  whole = Table.encode({
    "a": Frames.Value.Text("text"),
    "b": Frames.Value.List([Frames.Value.Int32(1), Frames.Value.Table({"c": Frames.Value.Flag(true)})]),
  }).unwrap!

  for kept in 0...whole.size
    try Test.eq(Hex.outcome(Table.decode(whole.take(kept))), "amqp.protocol")
  end

  try Test.eq(Hex.outcome(Table.decode(whole + Hex.bytes_of("00"))), "amqp.protocol")
  Test.ok?(Table.decode(whole))
end

def test_a_length_that_points_past_the_data_is_a_protocol_error() -> Result[Void]
  hostile = [
    "ffffffff",
    "7fffffff",
    "00000005 016b 53 ffffffff",
    "00000005 016b 78 ffffffff 00",
    "00000005 016b 41 ffffffff",
    "00000005 016b 46 ffffffff",
    "00000009 016b 41 00000005 46 00000003 0161",
    "00000007 016b 46 00000009 0161 56",
    "00000004 ff 6b 56 00",
  ]

  for text in hostile
    try Test.eq(Hex.outcome(Table.decode(Hex.bytes_of(text))), "amqp.protocol")
  end

  # The largest size the wire allows, read as a plain long string.
  Test.eq(Hex.outcome(Table.read_long(Hex.bytes_of("ffffffff 00"), 0, 5)), "amqp.protocol")
end

def test_a_nested_table_cannot_use_the_bytes_of_its_parent() -> Result[Void]
  # The inner table says 3 bytes, but the parent ends after 2 of them.
  Test.eq(Hex.outcome(Table.decode(Hex.bytes_of("00000008 016b 46 00000003 0161 56"))), "amqp.protocol")
end

def test_the_limits_of_size_depth_and_names_are_errors() -> Result[Void]
  two = entry(Frames.Value.Int64(1))
  wire = Table.encode(two).unwrap!
  entries = wire.size - 4
  try Test.eq(Hex.outcome(Table.encode(two, entries)), "ok")
  try Test.eq(Hex.outcome(Table.encode(two, entries - 1)), "amqp.too_large")
  try Test.eq(Hex.outcome(Table.decode(wire, entries)), "ok")
  try Test.eq(Hex.outcome(Table.decode(wire, entries - 1)), "amqp.protocol")

  try Test.eq(Hex.outcome(Table.encode(nested_value(Table.MAX_DEPTH))), "ok")
  try Test.eq(Hex.outcome(Table.encode(nested_value(Table.MAX_DEPTH + 1))), "amqp.argument")
  try Test.eq(Table.decode(nested(Table.MAX_DEPTH)), ok(nested_value(Table.MAX_DEPTH)))
  try Test.eq(Hex.outcome(Table.decode(nested(Table.MAX_DEPTH + 1))), "amqp.protocol")
  deep_list = Frames.Value.List([Frames.Value.Table(nested_value(Table.MAX_DEPTH - 1))])
  try Test.eq(Hex.outcome(Table.encode(entry(deep_list))), "amqp.argument")

  try Test.eq(Hex.outcome(Table.encode(entry(Frames.Value.Decimal(256, 1)))), "amqp.argument")
  try Test.eq(Hex.outcome(Table.encode(entry(Frames.Value.Decimal(-1, 1)))), "amqp.argument")
  try Test.eq(Hex.outcome(Table.encode(entry(Frames.Value.Decimal(0, 2147483648)))), "amqp.argument")
  Test.eq(Hex.outcome(Table.encode(entry(Frames.Value.Timestamp(-1)))), "amqp.argument")
end

# RabbitMQ keeps `S` as raw bytes and pika sends `bytes` as `S`, so a header that is not UTF-8 is a value and not an
# error (errata of RabbitMQ, item 16).
def test_a_long_string_that_is_not_utf_8_is_a_raw_value() -> Result[Void]
  try Test.eq(
    Table.decode(Hex.bytes_of("00000008 016b 53 00000001 ff")),
    ok(entry(Frames.Value.RawText(Hex.bytes_of("ff")))),
  )

  # A text and bytes that are valid UTF-8 are the same wire bytes and read as `Text`.
  wire = Table.encode(entry(Frames.Value.RawText("añ".bytes))).unwrap!
  try Test.eq(Table.decode(wire), ok(entry(Frames.Value.Text("añ"))))
  # Cut inside a character, in the middle of a table of other values.
  mixed = {
    "a": Frames.Value.RawText(Hex.bytes_of("c3")),
    "b": Frames.Value.Text("ok"),
    "c": Frames.Value.RawText("".bytes),
  }

  Test.eq(
    Table.decode(Table.encode(mixed).unwrap!),
    ok({"a": Frames.Value.RawText(Hex.bytes_of("c3")), "b": Frames.Value.Text("ok"), "c": Frames.Value.Text("")}),
  )
end

def test_a_repeated_key_keeps_its_place_and_its_first_value() -> Result[Void]
  wire = Hex.bytes_of("0000000b 0161 74 01 0162 56 0161 74 00")
  back = Table.decode(wire).unwrap!
  try Test.eq(back, {"a": Frames.Value.Flag(true), "b": Frames.Value.Void})
  Test.eq(back.keys, ["a", "b"])
end

def test_bytes_that_the_codec_does_not_read_as_written_are_errors() -> Result[Void]
  # A key that is not UTF-8 and a timestamp past the largest Int.
  try Test.eq(Hex.outcome(Table.decode(Hex.bytes_of("00000004 01ff 56 00"))), "amqp.protocol")
  try Test.eq(Hex.outcome(Table.decode(Hex.bytes_of("0000000b 016b 54 8000000000000000"))), "amqp.protocol")
  # Any other octet than 0 is a true flag, as in RabbitMQ.
  Test.eq(Table.decode(Hex.bytes_of("00000004 016b 74 07")), ok(entry(Frames.Value.Flag(true))))
end

def test_a_span_outside_the_bytes_is_an_argument_error_and_never_halts() -> Result[Void]
  data = Hex.bytes_of("0161 00000000")
  try Test.eq(Hex.outcome(Table.read_short(data, 0, 99)), "amqp.argument")
  try Test.eq(Hex.outcome(Table.read_short(data, -1, 3)), "amqp.argument")
  try Test.eq(Hex.outcome(Table.read_long(data, 0, data.size + 1)), "amqp.argument")
  try Test.eq(Hex.outcome(Table.read_long(data, 5, 3)), "amqp.argument")
  try Test.eq(Hex.outcome(Table.read_table(data, 2, data.size + 1, 100)), "amqp.argument")
  try Test.eq(Hex.outcome(Table.read_table(data, -4, 2, 100)), "amqp.argument")
  Test.eq(Hex.outcome(Table.read_table(data, 2, data.size, 100)), "ok")
end

# The root holds the middle table "x" and then the entry "y". The inner table of "x" says 6 bytes, but the
# middle table has 3 left: the other 3 are the entry "y" of the root, which the inner table must not read.
def test_an_inner_table_cannot_read_the_bytes_of_its_grandparent() -> Result[Void]
  wire = "00000014 0178 46 0000000a 0169 46 00000006 016156 017956"
  try Test.eq(Hex.outcome(Table.decode(Hex.bytes_of(wire))), "amqp.protocol")
  # The same bytes with the size of the inner table that fits.
  Test.eq(Hex.outcome(Table.decode(Hex.bytes_of("00000014 0178 46 0000000a 0169 46 00000003 016156 017956"))), "ok")
end

def test_an_unknown_letter_is_written_in_hex_and_never_as_the_peer_sent_it() -> Result[Void]
  failed = Table.decode(Hex.bytes_of("00000004 016b 0a 00"))
  try Test.eq(Hex.outcome(failed), "amqp.protocol")
  Test.assert(
    failed.message.include?("0x0A") and not failed.message.include?("\n"),
    "the message is #{failed.message}",
  )
end

# About the most that the default `max_bytes` holds: 16000 entries of 8 bytes or less, read and written again.
def test_a_table_of_many_small_entries_round_trips_byte_for_byte() -> Result[Void]
  table: Map[String, Frames.Value] = {}
  for number in 1..16_000
    table = table.put("k#{number}", Frames.Value.Void)
  end

  wire = try Table.encode(table)
  back = try Table.decode(wire)
  try Test.eq(back.size, 16_000)
  try Test.eq(back, table)
  Test.eq(Table.encode(back), ok(wire))
end
