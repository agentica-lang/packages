import Hex from "../support/hex"
import Reader from "../../src/protocol/reader"

# The readers count the bytes that are left before they read, so a number at the end of the data is read and one
# a byte past it is an `amqp.protocol` error that never halts.
private

BIG = 4_294_967_296

def test_each_number_is_read_at_the_last_place_it_fits_and_not_one_byte_after() -> Result[Void]
  data = Hex.bytes_of("00 01 02 03 04 05 06 07 08")
  try Test.eq(Reader.u8(data, data.size - 1), ok(Reader.Read(value: 8, next: 9)))
  try Test.eq(Reader.u16(data, data.size - 2), ok(Reader.Read(value: 0x0708, next: 9)))
  try Test.eq(Reader.u32(data, data.size - 4), ok(Reader.Read(value: 0x05060708, next: 9)))
  try Test.eq(Reader.u64(data, data.size - 8, "a tag"), ok(Reader.Read(value: 0x0102030405060708, next: 9)))

  try Test.eq(Hex.outcome(Reader.u8(data, data.size)), "amqp.protocol")
  try Test.eq(Hex.outcome(Reader.u16(data, data.size - 1)), "amqp.protocol")
  try Test.eq(Hex.outcome(Reader.u32(data, data.size - 3)), "amqp.protocol")
  try Test.eq(Hex.outcome(Reader.u64(data, data.size - 7, "a tag")), "amqp.protocol")
  Test.eq(Hex.outcome(Reader.u8(Bytes.from_list([]).unwrap!, 0)), "amqp.protocol")
end

# A size that the wire allows can be any 32-bit number, or 63 bits: the check is a subtraction, so a count that is far
# over what is left, or at the edge of an `Int`, is refused and nothing overflows.
def test_room_refuses_a_count_over_what_is_left_for_any_size_of_count() -> Result[Void]
  try Test.eq(Hex.outcome(Reader.room(0, 10, 10, "x")), "ok")
  try Test.eq(Hex.outcome(Reader.room(4, 10, 6, "x")), "ok")
  try Test.eq(Hex.outcome(Reader.room(4, 10, 7, "x")), "amqp.protocol")
  try Test.eq(Hex.outcome(Reader.room(0, 10, BIG - 1, "x")), "amqp.protocol")
  try Test.eq(Hex.outcome(Reader.room(0, 10, BIG, "x")), "amqp.protocol")
  try Test.eq(Hex.outcome(Reader.room(0, 10, 9_223_372_036_854_775_807, "x")), "amqp.protocol")
  Test.eq(Hex.outcome(Reader.need(Hex.bytes_of("0102"), 1, BIG, "x")), "amqp.protocol")
end

# An unsigned 64-bit number over the greatest `Int` does not fit: it is the broker's error and not a wrapped number.
def test_a_64_bit_number_over_the_greatest_int_is_a_protocol_error() -> Result[Void]
  most = Hex.bytes_of("7fffffffffffffff")
  try Test.eq(Reader.u64(most, 0, "a tag"), ok(Reader.Read(value: 9_223_372_036_854_775_807, next: 8)))
  over = Hex.bytes_of("8000000000000000")
  try Test.eq(Hex.outcome(Reader.u64(over, 0, "a tag")), "amqp.protocol")
  Test.eq(Hex.outcome(Reader.u64(Hex.bytes_of("ffffffffffffffff"), 0, "a tag")), "amqp.protocol")
end
