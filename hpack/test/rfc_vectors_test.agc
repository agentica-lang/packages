import Hpack from "../src/hpack"

def test_rfc_7541_c2_individual_fields() -> Result[Void]
  state = Hpack.decoder()
  r1 = try Hpack.decode(state, hex("400a637573746f6d2d6b65790d637573746f6d2d686561646572"))
  try Test.eq(r1.headers, [hdr("custom-key", "custom-header")])
  r2 = try Hpack.decode(r1.state, hex("040c2f73616d706c652f70617468"))
  try Test.eq(r2.headers, [hdr(":path", "/sample/path")])
  r3 = try Hpack.decode(r2.state, hex("100870617373776f726406736563726574"))
  try Test.eq(r3.headers, [hdr("password", "secret", never_indexed: true)])
  r4 = try Hpack.decode(r3.state, hex("82"))
  Test.eq(r4.headers, [hdr(":method", "GET")])
end

def test_rfc_7541_c3_raw_request_sequence() -> Result[Void]
  check_sequence(
    Hpack.decoder(),
    [
      "828684410f7777772e6578616d706c652e636f6d",
      "828684be58086e6f2d6361636865",
      "828785bf400a637573746f6d2d6b65790c637573746f6d2d76616c7565",
    ],
    request_expected(),
  )
end

def test_rfc_7541_c4_huffman_request_sequence() -> Result[Void]
  check_sequence(
    Hpack.decoder(),
    [
      "828684418cf1e3c2e5f23a6ba0ab90f4ff",
      "828684be5886a8eb10649cbf",
      "828785bf408825a849e95ba97d7f8925a849e95bb8e8b4bf",
    ],
    request_expected(),
  )
end

def test_rfc_7541_c5_raw_response_sequence() -> Result[Void]
  state = try Hpack.set_decoder_limit(Hpack.decoder(), 256)
  c5_1 = (
    "3fe1014803333032580770726976617465611d4d6f6e2c203231204f637420323031332032303a31333a323120474d54" +
    "6e1768747470733a2f2f7777772e6578616d706c652e636f6d"
  )

  c5_3 = (
    "88c1611d4d6f6e2c203231204f637420323031332032303a31333a323220474d54c05a04677a69707738666f6f3d4153" +
    "444a4b48514b425a584f5157454f50495541585157454f49553b206d61782d6167653d333630303b2076657273696f6e3d31"
  )

  check_sequence(state, [c5_1, "4803333037c1c0bf", c5_3], response_expected())
end

def test_rfc_7541_c6_huffman_response_sequence() -> Result[Void]
  state = try Hpack.set_decoder_limit(Hpack.decoder(), 256)
  c6_1 = (
    "3fe101488264025885aec3771a4b6196d07abe941054d444a8200595040b8166e082a62d1bff6e919d29ad171863c78f" +
    "0b97c8e9ae82ae43d3"
  )

  c6_3 = (
    "88c16196d07abe941054d444a8200595040b8166e084a62d1bffc05a839bd9ab77ad94e7821dd7f2e6c7b335dfdfcd5b" +
    "3960d5af27087f3672c1ab270fb5291f9587316065c003ed4ee5b1063d5007"
  )

  check_sequence(state, [c6_1, "4883640effc1c0bf", c6_3], response_expected())
end

private

def check_sequence(
  initial: Hpack.DecoderState,
  blocks: List[String],
  expected: List[List[Hpack.Header]],
) -> Result[Void]
  state = initial
  for i in 0...blocks.size
    decoded = try Hpack.decode(state, hex(blocks[i]))
    try Test.eq(decoded.headers, expected[i])
    state = decoded.state
  end

  ok()
end

def request_expected() -> List[List[Hpack.Header]]
  [
    [hdr(":method", "GET"), hdr(":scheme", "http"), hdr(":path", "/"), hdr(":authority", "www.example.com")],
    [
      hdr(":method", "GET"),
      hdr(":scheme", "http"),
      hdr(":path", "/"),
      hdr(":authority", "www.example.com"),
      hdr("cache-control", "no-cache"),
    ],
    [
      hdr(":method", "GET"),
      hdr(":scheme", "https"),
      hdr(":path", "/index.html"),
      hdr(":authority", "www.example.com"),
      hdr("custom-key", "custom-value"),
    ],
  ]
end

def response_expected() -> List[List[Hpack.Header]]
  [
    [
      hdr(":status", "302"),
      hdr("cache-control", "private"),
      hdr("date", "Mon, 21 Oct 2013 20:13:21 GMT"),
      hdr("location", "https://www.example.com"),
    ],
    [
      hdr(":status", "307"),
      hdr("cache-control", "private"),
      hdr("date", "Mon, 21 Oct 2013 20:13:21 GMT"),
      hdr("location", "https://www.example.com"),
    ],
    [
      hdr(":status", "200"),
      hdr("cache-control", "private"),
      hdr("date", "Mon, 21 Oct 2013 20:13:22 GMT"),
      hdr("location", "https://www.example.com"),
      hdr("content-encoding", "gzip"),
      hdr("set-cookie", "foo=ASDJKHQKBZXOQWEOPIUAXQWEOIU; max-age=3600; version=1"),
    ],
  ]
end

def hdr(name: String, value: String, never_indexed: Bool = false) -> Hpack.Header
  Hpack.Header(name: name.bytes, value: value.bytes, never_indexed: never_indexed)
end

def hex(text: String) -> Bytes = OpenSSL.Digest.hexdecode(text).unwrap!
