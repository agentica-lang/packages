import Hpack from "../src/hpack"

def test_dynamic_table_pending_minimum_and_oversized_entry() -> Result[Void]
  s0 = try Hpack.set_decoder_limit(Hpack.decoder(), 34)
  s1 = (try Hpack.decode(s0, hex("3f034001610162"))).state
  # Oversized entry (35 > 34) succeeds and clears the dynamic table.
  s2 = try Hpack.decode(s1, hex("7e026465"))
  try Test.eq(s2.headers, [Hpack.Header(name: "a".bytes, value: "de".bytes)])
  try expect_error(Hpack.decode(s2.state, hex("be")), "hpack.index")
  # Re-insert, then reduce to 0 and raise to 34: pending minimum 0 stays enforced.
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
  expect_error(Hpack.decode(state, "".bytes, -1), "hpack.limit")
end

def test_header_list_size_boundaries() -> Result[Void]
  state = Hpack.decoder()
  # :method=GET entry weight is 7 + 3 + 32 = 42.
  exact = try Hpack.decode(state, hex("82"), 42)
  try Test.eq(exact.headers, [Hpack.Header(name: ":method".bytes, value: "GET".bytes)])
  try expect_error(Hpack.decode(state, hex("8282"), 83), "hpack.header_list_size")
  try expect_error(Hpack.decode(state, hex("020161"), 39), "hpack.header_list_size")
  expect_error(Hpack.decode(state, hex("02811f"), 39), "hpack.header_list_size")
end

def test_encode_wire_bytes() -> Result[Void]
  empty = try Hpack.encode([])
  try Test.eq(empty, hex("20"))
  raw_fields = [
    Hpack.Header(name: ":method".bytes, value: "GET".bytes),
    Hpack.Header(name: ":path".bytes, value: "/a".bytes),
    Hpack.Header(name: "x".bytes, value: hex("ff00")),
    Hpack.Header(name: "x".bytes, value: hex("00")),
  ]

  raw_block = try Hpack.encode(raw_fields)
  try Test.eq(raw_block, hex("208204022f6100017802ff000001780100"))
  raw_decoded = try Hpack.decode(Hpack.decoder(), raw_block)
  try Test.eq(raw_decoded.headers, raw_fields)
  # never_indexed keeps static index 2 as literal (12) and uses multi-byte index 23 (1f08) for authorization.
  sensitive = [
    Hpack.Header(name: ":method".bytes, value: "GET".bytes, never_indexed: true),
    Hpack.Header(name: "authorization".bytes, value: hex("01"), never_indexed: true),
    Hpack.Header(name: "y".bytes, value: "".bytes, never_indexed: true),
  ]

  sensitive_block = try Hpack.encode(sensitive)
  try Test.eq(sensitive_block, hex("2012034745541f08010110017900"))
  sensitive_decoded = try Hpack.decode(Hpack.decoder(), sensitive_block)
  Test.eq(sensitive_decoded.headers, sensitive)
end

private

def expect_error[T](result: Result[T], kind: String) -> Result[Void]
  case result
    ok(_) -> Test.assert(false, "expected #{kind}, got ok")
    error(e) -> Test.assert(e.is_a?(kind), "expected #{kind}, got #{e.message}")
  end
end

def hex(text: String) -> Bytes = OpenSSL.Digest.hexdecode(text).unwrap!
