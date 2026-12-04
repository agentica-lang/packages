import {hdr, hex} from "helpers"
import Hpack from "../src/hpack"
import Wire from "../src/wire"

def test_dynamic_table_pending_minimum_and_oversized_entry() -> Result[Void]
  s0 = try Hpack.set_decoder_limit(Hpack.decoder(), 34)
  s1 = (try Hpack.decode(s0, hex("3f034001610162"))).state
  # Oversized entry (35 > 34) succeeds and clears the dynamic table.
  s2 = try Hpack.decode(s1, hex("7e026465"))
  try Test.eq(s2.headers, [hdr("a", "de")])
  try expect_error(Hpack.decode(s2.state, hex("be")), "hpack.index")
  s3 = (try Hpack.decode(s2.state, hex("4001610162"))).state
  s4 = try Hpack.set_decoder_limit(s3, 0)
  s5 = try Hpack.set_decoder_limit(s4, 34)
  try expect_error(Hpack.decode(s5, "".bytes), "hpack.table_size")
  try expect_error(Hpack.decode(s5, hex("3f03")), "hpack.table_size")
  s6 = try Hpack.decode(s5, hex("203f03"))
  try Test.eq(s6.headers, [])
  expect_error(Hpack.decode(s6.state, hex("be")), "hpack.index")
end

def test_wire_and_huffman_error_variants() -> Result[Void]
  state = Hpack.decoder()
  try expect_error(Hpack.decode(state, hex("ffffffffffffffffff7f")), "hpack.integer")
  try expect_error(Hpack.decode(state, hex("020361")), "hpack.truncated")
  try expect_error(Hpack.decode(state, hex("0284ffffffff")), "hpack.huffman")
  try expect_error(Hpack.decode(state, hex("0281ff")), "hpack.huffman")
  try expect_error(Hpack.decode(state, hex("8220")), "hpack.table_size")
  try expect_error(Hpack.decode(state, hex("ff00")), "hpack.index")
  try expect_error(Hpack.decode(state, "".bytes, -1), "hpack.limit")
  try Test.ok?(Hpack.set_decoder_limit(state, 4_294_967_295))
  expect_error(Hpack.set_decoder_limit(state, 4_294_967_296), "hpack.limit")
end

def test_header_list_size_boundaries() -> Result[Void]
  state = Hpack.decoder()
  try Test.eq((try Hpack.decode(state, hex("82"), 42)).headers, [hdr(":method", "GET")])
  try expect_error(Hpack.decode(state, hex("8282"), 83), "hpack.header_list_size")
  try expect_error(Hpack.decode(state, hex("00"), 31), "hpack.header_list_size")
  try Test.eq((try Hpack.decode(state, hex("000000"), 32)).headers, [hdr("", "")])
  try expect_error(Hpack.decode(state, hex("00016100"), 32), "hpack.header_list_size")
  try Test.eq((try Hpack.decode(state, hex("00016100"), 33)).headers, [hdr("a", "")])
  try expect_error(Hpack.decode(state, hex("0200"), 38), "hpack.header_list_size")
  try Test.eq((try Hpack.decode(state, hex("0200"), 39)).headers, [hdr(":method", "")])
  try expect_error(Hpack.decode(state, hex("020161"), 39), "hpack.header_list_size")
  try Test.eq((try Hpack.decode(state, hex("020161"), 40)).headers, [hdr(":method", "a")])
  try expect_error(Hpack.decode(state, hex("02811f"), 39), "hpack.header_list_size")
  Test.eq((try Hpack.decode(state, hex("02811f"), 40)).headers, [hdr(":method", "a")])
end

def test_encode_wire_bytes_and_prefix_integers() -> Result[Void]
  empty = try Hpack.encode([])
  try Test.eq(empty, hex("20"))
  raw_fields = [
    hdr(":method", "GET"),
    hdr(":path", "/a"),
    Hpack.Header(name: "x".bytes, value: hex("ff00")),
    Hpack.Header(name: "x".bytes, value: hex("00")),
  ]

  raw_block = try Hpack.encode(raw_fields)
  try Test.eq(raw_block, hex("208204022f6100017802ff000001780100"))
  raw_decoded = try Hpack.decode(Hpack.decoder(), raw_block)
  try Test.eq(raw_decoded.headers, raw_fields)
  sensitive = [
    hdr(":method", "GET", never_indexed: true),
    Hpack.Header(name: "authorization".bytes, value: hex("01"), never_indexed: true),
    hdr("y", "", never_indexed: true),
  ]

  sensitive_block = try Hpack.encode(sensitive)
  try Test.eq(sensitive_block, hex("2012034745541f08010110017900"))
  sensitive_decoded = try Hpack.decode(Hpack.decoder(), sensitive_block)
  try Test.eq(sensitive_decoded.headers, sensitive)
  long_field = [hdr("a" * 127, "b" * 255)]
  long_block = try Hpack.encode(long_field)
  expected_long = Bytes.build do |out|
    out.write(hex("20007f00"), ("a" * 127).bytes, hex("7f8001"), ("b" * 255).bytes)
  end

  try Test.eq(long_block, expected_long)
  try Test.eq((try Hpack.decode(Hpack.decoder(), long_block)).headers, long_field)
  try Test.eq(Wire.write_int(31, 5, 32), hex("3f00"))
  try Test.eq(Wire.write_int(63, 6, 64), hex("7f00"))
  try Test.eq(Wire.write_int(127, 7, 128), hex("ff00"))
  try Test.eq(Wire.write_int(255, 7, 128), hex("ff8001"))
  decoded_6bit = try Hpack.decode(Hpack.decoder(), hex("400161013140016201327f000133"))
  Test.eq(decoded_6bit.headers, [hdr("a", "1"), hdr("b", "2"), hdr("a", "3")])
end

private

def expect_error[T](result: Result[T], kind: String) -> Result[Void]
  case result
    ok(_) -> Test.assert(false, "expected #{kind}, got ok")
    error(e) -> Test.assert(e.is_a?(kind), "expected #{kind}, got #{e.message}")
  end
end
