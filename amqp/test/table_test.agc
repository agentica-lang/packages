import Amqp from "../src/amqp"
import Hex from "hex"
import Table from "../src/table"
import Types from "../src/types"

# The expected bytes come from the layout of the specification (amqp0-9-1.xml, domain `table`, and 4.2.5.5) with the
# letters of RabbitMQ (https://www.rabbitmq.com/amqp-0-9-1-errata, item 3), worked out by hand: the size of the
# table, then
# for each entry the key as a short string, the letter and the value. All of them are the table {"k": value}.
struct Vector
  letter: String
  value: Amqp.Value
  wire: String
end

private

def vectors() -> List[Vector]
  [
    Vector(letter: "t", value: Amqp.Value.Flag(true), wire: "00000004 016b 74 01"),
    Vector(letter: "t", value: Amqp.Value.Flag(false), wire: "00000004 016b 74 00"),
    Vector(letter: "b", value: Amqp.Value.Int8(-128), wire: "00000004 016b 62 80"),
    Vector(letter: "B", value: Amqp.Value.UInt8(255), wire: "00000004 016b 42 ff"),
    Vector(letter: "s", value: Amqp.Value.Int16(-2), wire: "00000005 016b 73 fffe"),
    Vector(letter: "u", value: Amqp.Value.UInt16(65535), wire: "00000005 016b 75 ffff"),
    Vector(letter: "I", value: Amqp.Value.Int32(-100000), wire: "00000007 016b 49 fffe7960"),
    Vector(letter: "i", value: Amqp.Value.UInt32(4294967295), wire: "00000007 016b 69 ffffffff"),
    Vector(letter: "l", value: Amqp.Value.Int64(-9223372036854775807 - 1), wire: "0000000b 016b 6c 8000000000000000"),
    Vector(letter: "f", value: Amqp.Value.Float32(1.5), wire: "00000007 016b 66 3fc00000"),
    Vector(letter: "d", value: Amqp.Value.Float64(-0.0025), wire: "0000000b 016b 64 bf647ae147ae147b"),
    Vector(letter: "D", value: Amqp.Value.Decimal(2, -1234), wire: "00000008 016b 44 02 fffffb2e"),
    Vector(letter: "S", value: Amqp.Value.Text("añ"), wire: "0000000a 016b 53 00000003 61c3b1"),
    Vector(letter: "S", value: Amqp.Value.RawText(Hex.bytes_of("ff")), wire: "00000008 016b 53 00000001 ff"),
    Vector(letter: "x", value: Amqp.Value.Binary(Hex.bytes_of("00ff80")), wire: "0000000a 016b 78 00000003 00ff80"),
    Vector(letter: "T", value: Amqp.Value.Timestamp(1700000000), wire: "0000000b 016b 54 000000006553f100"),
    Vector(
      letter: "A",
      value: Amqp.Value.List([Amqp.Value.Flag(true), Amqp.Value.Text(""), Amqp.Value.Void]),
      wire: "0000000f 016b 41 00000008 7401 53 00000000 56",
    ),
    Vector(letter: "F", value: Amqp.Value.Table({"a": Amqp.Value.Void}), wire: "0000000a 016b 46 00000003 016156"),
    Vector(letter: "V", value: Amqp.Value.Void, wire: "00000003 016b 56"),
  ]
end

def entry(value: Amqp.Value) -> Map[String, Amqp.Value] = {"k": value}

# A table of one entry at the bottom of `levels` tables that hold each other, the first one being level 1.
def nested(levels: Int) -> Bytes
  inner = Hex.bytes_of("00000000")
  for _ in 2..levels
    body = Hex.bytes_of("0161 46") + inner
    inner = Table.encode_long(body).unwrap!
  end

  inner
end

def nested_value(levels: Int) -> Map[String, Amqp.Value]
  table: Map[String, Amqp.Value] = {}
  for _ in 2..levels
    table = {"a": Amqp.Value.Table(table)}
  end

  table
end

def test_each_value_type_has_its_exact_bytes() -> Result[Void]
  for vector in vectors()
    try Test.eq(Hex.of(Amqp.encode_table(entry(vector.value)).unwrap!), vector.wire.replace(" ", ""))
    try Test.eq(Amqp.decode_table(Hex.bytes_of(vector.wire)), ok(entry(vector.value)))
  end

  ok()
end

def test_the_letters_of_rabbitmq_are_not_the_ones_of_the_specification() -> Result[Void]
  # In the specification `s` is a short string and `l` an unsigned 64-bit integer; here they are a signed 16-bit and a
  # signed 64-bit one, and `L` and `U` do not exist.
  try Test.eq(Amqp.decode_table(Hex.bytes_of("00000005 016b 73 8000")), ok(entry(Amqp.Value.Int16(-32768))))
  try Test.eq(Amqp.decode_table(Hex.bytes_of("0000000b 016b 6c ffffffffffffffff")), ok(entry(Amqp.Value.Int64(-1))))
  try Test.eq(Hex.outcome(Amqp.decode_table(Hex.bytes_of("00000005 016b 55 0000"))), "amqp.protocol")
  Test.eq(Hex.outcome(Amqp.decode_table(Hex.bytes_of("0000000b 016b 4c 0000000000000000"))), "amqp.protocol")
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
    try Test.eq(Hex.outcome(Amqp.decode_table(wire)), "amqp.protocol")
  end

  ok()
end

def test_a_table_of_tables_and_arrays_round_trips_in_order() -> Result[Void]
  # The shape of the client properties of connection.start-ok (amqp0-9-1.xml, connection class, method 11).
  table = {
    "product": Amqp.Value.Text("agentica"),
    "capabilities": Amqp.Value.Table({
      "publisher_confirms": Amqp.Value.Flag(true),
      "basic.nack": Amqp.Value.Flag(true),
      "versions": Amqp.Value.List([Amqp.Value.List([Amqp.Value.Int32(1), Amqp.Value.Void]), Amqp.Value.Table({})]),
    }),
    "x-at": Amqp.Value.Timestamp(9223372036854775807),
    "x-big": Amqp.Value.Int64(9223372036854775807),
    "x-ratio": Amqp.Value.Decimal(255, 2147483647),
    "x-bytes": Amqp.Value.Binary("".bytes),
  }

  back = Amqp.decode_table(Amqp.encode_table(table).unwrap!).unwrap!
  try Test.eq(back, table)
  Test.eq(back.keys, ["product", "capabilities", "x-at", "x-big", "x-ratio", "x-bytes"])
end

def test_strings_have_their_sizes_in_bytes() -> Result[Void]
  try Test.eq(Hex.of(Table.encode_short("añ").unwrap!), "0361c3b1")
  try Test.eq(Table.read_short(Hex.bytes_of("0361c3b1ff"), 0, 5), ok(Types.Read(value: "añ", next: 4)))
  try Test.eq(Hex.of(Table.encode_long("hi".bytes).unwrap!), "000000026869")
  try Test.eq(Hex.outcome(Table.encode_short("a" * 255)), "ok")
  try Test.eq(Hex.outcome(Table.encode_short("a" * 256)), "amqp.argument")
  try Test.eq(Hex.outcome(Table.encode_short("é" * 128)), "amqp.argument")
  long_key = "a" * 256
  try Test.eq(Hex.outcome(Amqp.encode_table({long_key: Amqp.Value.Void})), "amqp.argument")
  Test.eq(Hex.outcome(Table.read_short(Hex.bytes_of("0361c3"), 0, 3)), "amqp.protocol")
end

def test_a_table_cut_inside_an_entry_is_a_protocol_error() -> Result[Void]
  # The size of the table is changed to fit the cut, so the cut is in the entry and not in the size.
  for vector in vectors()
    entry_bytes = Hex.bytes_of(vector.wire).drop(4)
    for kept in 1...entry_bytes.size
      cut = Table.encode_long(entry_bytes.take(kept)).unwrap!
      try Test.eq(Hex.outcome(Amqp.decode_table(cut)), "amqp.protocol")
    end
  end

  ok()
end

def test_a_table_cut_anywhere_is_a_protocol_error() -> Result[Void]
  whole = Amqp.encode_table({
    "a": Amqp.Value.Text("text"),
    "b": Amqp.Value.List([Amqp.Value.Int32(1), Amqp.Value.Table({"c": Amqp.Value.Flag(true)})]),
  }).unwrap!

  for kept in 0...whole.size
    try Test.eq(Hex.outcome(Amqp.decode_table(whole.take(kept))), "amqp.protocol")
  end

  try Test.eq(Hex.outcome(Amqp.decode_table(whole + Hex.bytes_of("00"))), "amqp.protocol")
  Test.ok?(Amqp.decode_table(whole))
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
    try Test.eq(Hex.outcome(Amqp.decode_table(Hex.bytes_of(text))), "amqp.protocol")
  end

  # The largest size the wire allows, read as a plain long string.
  Test.eq(Hex.outcome(Table.read_long(Hex.bytes_of("ffffffff 00"), 0, 5)), "amqp.protocol")
end

def test_a_nested_table_cannot_use_the_bytes_of_its_parent() -> Result[Void]
  # The inner table says 3 bytes, but the parent ends after 2 of them.
  Test.eq(Hex.outcome(Amqp.decode_table(Hex.bytes_of("00000008 016b 46 00000003 0161 56"))), "amqp.protocol")
end

def test_the_limits_of_size_depth_and_names_are_errors() -> Result[Void]
  two = entry(Amqp.Value.Int64(1))
  wire = Amqp.encode_table(two).unwrap!
  entries = wire.size - 4
  try Test.eq(Hex.outcome(Amqp.encode_table(two, entries)), "ok")
  try Test.eq(Hex.outcome(Amqp.encode_table(two, entries - 1)), "amqp.too_large")
  try Test.eq(Hex.outcome(Amqp.decode_table(wire, entries)), "ok")
  try Test.eq(Hex.outcome(Amqp.decode_table(wire, entries - 1)), "amqp.protocol")

  try Test.eq(Hex.outcome(Amqp.encode_table(nested_value(Table.MAX_DEPTH))), "ok")
  try Test.eq(Hex.outcome(Amqp.encode_table(nested_value(Table.MAX_DEPTH + 1))), "amqp.argument")
  try Test.eq(Amqp.decode_table(nested(Table.MAX_DEPTH)), ok(nested_value(Table.MAX_DEPTH)))
  try Test.eq(Hex.outcome(Amqp.decode_table(nested(Table.MAX_DEPTH + 1))), "amqp.protocol")
  deep_list = Amqp.Value.List([Amqp.Value.Table(nested_value(Table.MAX_DEPTH - 1))])
  try Test.eq(Hex.outcome(Amqp.encode_table(entry(deep_list))), "amqp.argument")

  try Test.eq(Hex.outcome(Amqp.encode_table(entry(Amqp.Value.Decimal(256, 1)))), "amqp.argument")
  try Test.eq(Hex.outcome(Amqp.encode_table(entry(Amqp.Value.Decimal(-1, 1)))), "amqp.argument")
  try Test.eq(Hex.outcome(Amqp.encode_table(entry(Amqp.Value.Decimal(0, 2147483648)))), "amqp.argument")
  Test.eq(Hex.outcome(Amqp.encode_table(entry(Amqp.Value.Timestamp(-1)))), "amqp.argument")
end

# RabbitMQ keeps `S` as raw bytes and pika sends `bytes` as `S`, so a header that is not UTF-8 is a value and not an
# error (errata of RabbitMQ, item 16).
def test_a_long_string_that_is_not_utf_8_is_a_raw_value() -> Result[Void]
  try Test.eq(
    Amqp.decode_table(Hex.bytes_of("00000008 016b 53 00000001 ff")),
    ok(entry(Amqp.Value.RawText(Hex.bytes_of("ff")))),
  )

  # A text and bytes that are valid UTF-8 are the same wire bytes and read as `Text`.
  wire = Amqp.encode_table(entry(Amqp.Value.RawText("añ".bytes))).unwrap!
  try Test.eq(Amqp.decode_table(wire), ok(entry(Amqp.Value.Text("añ"))))
  # Cut inside a character, in the middle of a table of other values.
  mixed = {"a": Amqp.Value.RawText(Hex.bytes_of("c3")), "b": Amqp.Value.Text("ok"), "c": Amqp.Value.RawText("".bytes)}
  Test.eq(
    Amqp.decode_table(Amqp.encode_table(mixed).unwrap!),
    ok({"a": Amqp.Value.RawText(Hex.bytes_of("c3")), "b": Amqp.Value.Text("ok"), "c": Amqp.Value.Text("")}),
  )
end

def test_a_repeated_key_keeps_its_place_and_its_last_value() -> Result[Void]
  wire = Hex.bytes_of("0000000b 0161 74 01 0162 56 0161 74 00")
  back = Amqp.decode_table(wire).unwrap!
  try Test.eq(back, {"a": Amqp.Value.Flag(false), "b": Amqp.Value.Void})
  Test.eq(back.keys, ["a", "b"])
end

def test_bytes_that_the_codec_does_not_read_as_written_are_errors() -> Result[Void]
  # A key that is not UTF-8 and a timestamp past the largest Int.
  try Test.eq(Hex.outcome(Amqp.decode_table(Hex.bytes_of("00000004 01ff 56 00"))), "amqp.protocol")
  try Test.eq(Hex.outcome(Amqp.decode_table(Hex.bytes_of("0000000b 016b 54 8000000000000000"))), "amqp.protocol")
  # Any other octet than 0 is a true flag, as in RabbitMQ.
  Test.eq(Amqp.decode_table(Hex.bytes_of("00000004 016b 74 07")), ok(entry(Amqp.Value.Flag(true))))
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
  try Test.eq(Hex.outcome(Amqp.decode_table(Hex.bytes_of(wire))), "amqp.protocol")
  # The same bytes with the size of the inner table that fits.
  Test.eq(
    Hex.outcome(Amqp.decode_table(Hex.bytes_of("00000014 0178 46 0000000a 0169 46 00000003 016156 017956"))),
    "ok",
  )
end

def test_an_unknown_letter_is_written_in_hex_and_never_as_the_peer_sent_it() -> Result[Void]
  failed = Amqp.decode_table(Hex.bytes_of("00000004 016b 0a 00"))
  try Test.eq(Hex.outcome(failed), "amqp.protocol")
  Test.assert(
    failed.message.include?("0x0A") and not failed.message.include?("\n"),
    "the message is #{failed.message}",
  )
end

def table_of(entries: Int) -> Map[String, Amqp.Value]
  table: Map[String, Amqp.Value] = {}
  for number in 1..entries
    table = table.put("k#{number}", Amqp.Value.Flag(true))
  end

  table
end

def milliseconds(block: Fn[Void]) -> Int
  started = Time.monotonic_ms()
  block.call()
  Time.monotonic_ms() - started
end

# Four times the entries must cost about four times the time, not sixteen: the table is built and read in one pass.
def test_a_table_of_many_small_entries_costs_time_in_proportion_to_its_size() -> Result[Void]
  small = table_of(4_000)
  large = table_of(16_000)
  small_wire = Amqp.encode_table(small, 1_000_000).unwrap!
  large_wire = Amqp.encode_table(large, 1_000_000).unwrap!
  try Test.eq(Amqp.decode_table(large_wire, 1_000_000), ok(large))
  small_ms = milliseconds(-> { _ = Amqp.decode_table(small_wire, 1_000_000) })
  large_ms = milliseconds(-> { _ = Amqp.decode_table(large_wire, 1_000_000) })
  small_encode_ms = milliseconds(-> { _ = Amqp.encode_table(small, 1_000_000) })
  large_encode_ms = milliseconds(-> { _ = Amqp.encode_table(large, 1_000_000) })
  try Test.assert(
    large_ms < 10 * [small_ms, 20].max.unwrap!,
    "decode took #{small_ms} ms for 4000 entries and #{large_ms} ms for 16000",
  )

  Test.assert(
    large_encode_ms < 10 * [small_encode_ms, 20].max.unwrap!,
    "encode took #{small_encode_ms} and #{large_encode_ms} ms",
  )
end
