## Field tables, arrays and strings of AMQP 0-9-1, with the type letters RabbitMQ uses (the errata of the
## specification: `s` is a signed 16-bit integer and `l` a signed 64-bit one). Everything here is a pure function on
## `Bytes`. A reader checks every length against the bytes that are left, by subtraction, before it reads, and a
## container never reads past the end of its parent, so bytes from the network give an `amqp.protocol` error and never
## halt.
##
## A key is a short string and must be valid UTF-8, or the table is an error. A value `S` may hold any bytes: see
## `Frames.Value`. A key that is repeated keeps its first place and its first value; phase 4 checks that against the
## broker. Tables and arrays nest at most `MAX_DEPTH` levels, the first table being level 1. The functions that take
## `at` and `stop` give an `amqp.argument` error when they do not fit the bytes (`at` below 0, `stop` past the end).

import Binary from "std/binary"
import Errors from "../errors"
import Frames from "../protocol/frames"

## The type letters of the values, one for each variant of `Frames.Value`.
TAGS = "tbBsuIilfdDSATFVx"
MAX_DEPTH = 32
## The most bytes of a short string: its size is one octet.
MAX_SHORT_BYTES = 255
# A size is a 32-bit field.
MAX_LENGTH = 4_294_967_295

## A table as bytes: its size (4 bytes) and its entries. Entries over `max_bytes` bytes are `amqp.too_large`; a table
## nested past `MAX_DEPTH` levels and a key of more than 255 bytes are `amqp.argument`.
def encode(table: Map[String, Frames.Value], max_bytes: Int = Frames.DEFAULT_FRAME_MAX) -> Result[Bytes]
  body = try encode_entries(table, 1)
  return Errors.too_large("a table", body.size, max_bytes) if body.size > max_bytes

  sized(body)
end

## The table that fills `data`. A size over `max_bytes`, bytes left over and everything `read_table` refuses are
## `amqp.protocol`.
def decode(data: Bytes, max_bytes: Int = Frames.DEFAULT_FRAME_MAX) -> Result[Map[String, Frames.Value]]
  found = try read_table(data, 0, data.size, max_bytes)
  return Errors.protocol("#{data.size - found.next} bytes follow a table") if found.next != data.size

  ok(found.value)
end

## The table that starts at `at`, with its size, and the offset after it. `stop` is the end of the bytes it may use.
def read_table(data: Bytes, at: Int, stop: Int, max_bytes: Int) -> Result[Frames.Read[Map[String, Frames.Value]]]
  try check_span(data, at, stop)
  read_table_in(data, at, stop, 1, max_bytes)
end

## A short string: its size (1 byte) and its UTF-8 text. More than 255 bytes is `amqp.argument`.
def encode_short(text: String) -> Result[Bytes]
  raw = text.bytes
  if raw.size > MAX_SHORT_BYTES
    return Errors.argument("a short string has at most #{MAX_SHORT_BYTES} bytes, not #{raw.size}")
  end

  ok(Binary.write_u8(raw.size.to_uint8!) + raw)
end

## The short string that starts at `at`, and the offset after it.
def read_short(data: Bytes, at: Int, stop: Int) -> Result[Frames.Read[String]]
  try check_span(data, at, stop)
  try room(at, stop, 1, "a short string")
  size = (try Binary.read_u8(data, at)).to_i
  try room(at + 1, stop, size, "a short string")
  text = try text_of(data.slice(at + 1, size), "a short string")
  ok(Frames.Read(value: text, next: at + 1 + size))
end

## A long string: its size (4 bytes) and its bytes. It is `Bytes`: the mechanisms of a login are text, a response
## is not.
def encode_long(data: Bytes) -> Result[Bytes] = sized(data)

## The long string that starts at `at`, and the offset after it.
def read_long(data: Bytes, at: Int, stop: Int) -> Result[Frames.Read[Bytes]]
  try check_span(data, at, stop)
  size = try read_size(data, at, stop, "a long string")
  try room(at + 4, stop, size, "a long string")
  ok(Frames.Read(value: data.slice(at + 4, size), next: at + 4 + size))
end

private

MIN_INT32 = -2_147_483_648
MAX_INT32 = 2_147_483_647
# The bytes of each fixed-size value, after its letter.
WIDTHS = {"t": 1, "b": 1, "B": 1, "s": 2, "u": 2, "I": 4, "i": 4, "l": 8, "f": 4, "d": 8, "D": 5, "T": 8, "V": 0}

def sized(body: Bytes) -> Result[Bytes]
  return Errors.too_large("a value", body.size, MAX_LENGTH) if body.size > MAX_LENGTH

  ok(Binary.write_u32_be(body.size.to_uint32!) + body)
end

def encode_entries(table: Map[String, Frames.Value], depth: Int) -> Result[Bytes]
  return Errors.argument("tables and arrays nest at most #{MAX_DEPTH} levels") if depth > MAX_DEPTH

  parts: List[Bytes] = []
  for key in table.keys
    parts = parts.push(try encode_short(key))
    parts = parts.push(try encode_value(table[key], depth))
  end

  ok(Bytes.concat(parts))
end

def encode_value(value: Frames.Value, depth: Int) -> Result[Bytes]
  case value
    Frames.Value.Flag(flag) -> tagged("t", Binary.write_u8(flag_octet(flag)))
    Frames.Value.Int8(n) -> tagged("b", Binary.write_i8(n))
    Frames.Value.UInt8(n) -> tagged("B", Binary.write_u8(n))
    Frames.Value.Int16(n) -> tagged("s", Binary.write_i16_be(n))
    Frames.Value.UInt16(n) -> tagged("u", Binary.write_u16_be(n))
    Frames.Value.Int32(n) -> tagged("I", Binary.write_i32_be(n))
    Frames.Value.UInt32(n) -> tagged("i", Binary.write_u32_be(n))
    Frames.Value.Int64(n) -> tagged("l", Binary.write_i64_be(n))
    Frames.Value.Float32(x) -> tagged("f", Binary.write_f32_be(x))
    Frames.Value.Float64(x) -> tagged("d", Binary.write_f64_be(x))
    Frames.Value.Decimal(scale, number) -> encode_decimal(scale, number)
    Frames.Value.Text(text) -> tagged("S", try encode_long(text.bytes))
    Frames.Value.RawText(data) -> tagged("S", try encode_long(data))
    Frames.Value.Binary(data) -> tagged("x", try encode_long(data))
    Frames.Value.Timestamp(seconds) -> encode_timestamp(seconds)
    Frames.Value.List(items) -> encode_array(items, depth + 1)
    Frames.Value.Table(entries) -> tagged("F", try sized(try encode_entries(entries, depth + 1)))
    Frames.Value.Void -> tagged("V", "".bytes)
  end
end

# The value is signed (the errata of RabbitMQ, item 3: "We treat the decimal value as signed integer"), though the
# grammar of the specification says long-uint.
def encode_decimal(scale: Int, number: Int) -> Result[Bytes]
  return Errors.argument("a decimal has a scale of 0 to 255, not #{scale}") if scale < 0 or scale > 255
  return Errors.argument("a decimal has a value of 32 bits, not #{number}") if number < MIN_INT32 or number > MAX_INT32

  tagged("D", Binary.write_u8(scale.to_uint8!) + Binary.write_i32_be(number.to_int32!))
end

def encode_timestamp(seconds: Int) -> Result[Bytes]
  return Errors.argument("a timestamp is not negative, not #{seconds}") if seconds < 0

  tagged("T", Binary.write_u64_be(seconds.to_uint64!))
end

def encode_array(items: List[Frames.Value], depth: Int) -> Result[Bytes]
  return Errors.argument("tables and arrays nest at most #{MAX_DEPTH} levels") if depth > MAX_DEPTH

  parts: List[Bytes] = []
  for item in items
    parts = parts.push(try encode_value(item, depth))
  end

  tagged("A", try sized(Bytes.concat(parts)))
end

def tagged(letter: String, payload: Bytes) -> Result[Bytes] = ok(letter.bytes + payload)

def flag_octet(flag: Bool) -> UInt8
  if flag
    1
  else
    0
  end
end

def read_table_in(
  data: Bytes,
  at: Int,
  stop: Int,
  depth: Int,
  max_bytes: Int,
) -> Result[Frames.Read[Map[String, Frames.Value]]]
  return Errors.protocol("tables and arrays nest at most #{MAX_DEPTH} levels") if depth > MAX_DEPTH

  size = try read_size(data, at, stop, "a table")
  return Errors.protocol("a table of #{size} bytes is over the limit of #{max_bytes}") if size > max_bytes

  start = at + 4
  try room(start, stop, size, "a table")
  finish = start + size
  entries: Map[String, Frames.Value] = {}
  place = start
  while place < finish
    key = try read_short(data, place, finish)
    value = try read_value(data, key.next, finish, depth, max_bytes)
    if not entries.key?(key.value)
      entries = entries.put(key.value, value.value)
    end

    place = value.next
  end

  ok(Frames.Read(value: entries, next: finish))
end

def read_value(data: Bytes, at: Int, stop: Int, depth: Int, max_bytes: Int) -> Result[Frames.Read[Frames.Value]]
  try room(at, stop, 1, "a value")
  tag = data.slice(at, 1).decode("latin-1").unwrap!
  body = at + 1
  case WIDTHS.get(tag)
    some(width) ->
      try room(body, stop, width, "the value of type #{describe(data[at])}")
      value = try read_fixed(tag, data, body)
      ok(Frames.Read(value: value, next: body + width))
    none -> read_sized(tag, data, body, stop, depth, max_bytes)
  end
end

def read_fixed(tag: String, data: Bytes, at: Int) -> Result[Frames.Value]
  case tag
    "t" -> ok(Frames.Value.Flag(try Binary.read_u8(data, at) != 0))
    "b" -> ok(Frames.Value.Int8(try Binary.read_i8(data, at)))
    "B" -> ok(Frames.Value.UInt8(try Binary.read_u8(data, at)))
    "s" -> ok(Frames.Value.Int16(try Binary.read_i16_be(data, at)))
    "u" -> ok(Frames.Value.UInt16(try Binary.read_u16_be(data, at)))
    "I" -> ok(Frames.Value.Int32(try Binary.read_i32_be(data, at)))
    "i" -> ok(Frames.Value.UInt32(try Binary.read_u32_be(data, at)))
    "l" -> ok(Frames.Value.Int64(try Binary.read_i64_be(data, at)))
    "f" -> ok(Frames.Value.Float32(try Binary.read_f32_be(data, at)))
    "d" -> ok(Frames.Value.Float64(try Binary.read_f64_be(data, at)))
    "D" -> read_decimal(data, at)
    "T" -> read_timestamp(data, at)
    "V" -> ok(Frames.Value.Void)
    _ -> Errors.protocol("no reader for the field type #{tag}")
  end
end

def read_decimal(data: Bytes, at: Int) -> Result[Frames.Value]
  scale = (try Binary.read_u8(data, at)).to_i
  number = (try Binary.read_i32_be(data, at + 1)).to_i
  ok(Frames.Value.Decimal(scale, number))
end

def read_timestamp(data: Bytes, at: Int) -> Result[Frames.Value]
  seconds = try Binary.read_u64_be(data, at)
  case seconds.to_i
    ok(n) -> ok(Frames.Value.Timestamp(n))
    error(_) -> Errors.protocol("a timestamp of #{seconds} seconds does not fit an Int")
  end
end

def read_sized(
  tag: String,
  data: Bytes,
  at: Int,
  stop: Int,
  depth: Int,
  max_bytes: Int,
) -> Result[Frames.Read[Frames.Value]]
  case tag
    "S" ->
      long = try read_long(data, at, stop)
      ok(Frames.Read(value: text_value(long.value), next: long.next))
    "x" ->
      long = try read_long(data, at, stop)
      ok(Frames.Read(value: Frames.Value.Binary(long.value), next: long.next))
    "A" -> read_array(data, at, stop, depth + 1, max_bytes)
    "F" ->
      table = try read_table_in(data, at, stop, depth + 1, max_bytes)
      ok(Frames.Read(value: Frames.Value.Table(table.value), next: table.next))
    _ -> Errors.protocol("unknown field type #{describe(data[at - 1])}")
  end
end

def read_array(data: Bytes, at: Int, stop: Int, depth: Int, max_bytes: Int) -> Result[Frames.Read[Frames.Value]]
  return Errors.protocol("tables and arrays nest at most #{MAX_DEPTH} levels") if depth > MAX_DEPTH

  size = try read_size(data, at, stop, "an array")
  start = at + 4
  try room(start, stop, size, "an array")
  finish = start + size
  items: List[Frames.Value] = []
  place = start
  while place < finish
    item = try read_value(data, place, finish, depth, max_bytes)
    items = items.push(item.value)
    place = item.next
  end

  ok(Frames.Read(value: Frames.Value.List(items), next: finish))
end

# RabbitMQ treats `S` as bytes, so bytes that are not UTF-8 are still a value.
def text_value(raw: Bytes) -> Frames.Value
  case String.from_bytes(raw)
    ok(text) -> Frames.Value.Text(text)
    error(_) -> Frames.Value.RawText(raw)
  end
end

def check_span(data: Bytes, at: Int, stop: Int) -> Result[Void]
  if at < 0 or stop > data.size or at > stop
    return Errors.argument("the span #{at} to #{stop} is not inside the #{data.size} bytes")
  end

  ok()
end

def read_size(data: Bytes, at: Int, stop: Int, what: String) -> Result[Int]
  try room(at, stop, 4, "the size of #{what}")
  ok((try Binary.read_u32_be(data, at)).to_i)
end

# `stop - at` cannot overflow and `count` may be any size the wire allows, so the check is a subtraction.
def room(at: Int, stop: Int, count: Int, what: String) -> Result[Void]
  return Errors.protocol("#{what} needs #{count} bytes at #{at} and #{stop - at} are left") if count > stop - at

  ok()
end

def text_of(raw: Bytes, what: String) -> Result[String]
  case String.from_bytes(raw)
    ok(text) -> ok(text)
    error(_) -> Errors.protocol("#{what} is not valid UTF-8")
  end
end

# Only the hex form: a letter from the peer could hold a line break.
def describe(octet: Int) -> String = Errors.hex(octet)
