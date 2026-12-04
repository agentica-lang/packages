import Compression from "../src/codec"
import Header from "../src/header"
import Pages from "../src/pages"
import Plain from "../src/plain"

private

MALFORMED = "parquet.malformed"
UNCOMPRESSED = 0
SNAPPY = 1
GZIP = 2

def must(condition: Bool, text: String) -> Result[Void]
  return ok() if condition

  error(text)
end

def refused[T](result: Result[T], kind: String) -> Result[Void]
  case result
    ok(_) -> error("a bad page was read")
    error(e) -> must(e.kind == kind, "gave kind #{e.kind}")
  end
end

def test_an_empty_body_is_empty_under_every_codec() -> Result[Void]
  plain = try Compression.expand(UNCOMPRESSED, "".bytes, 0)
  snappy = try Compression.expand(SNAPPY, "".bytes, 0)
  gzip = try Compression.expand(GZIP, "".bytes, 0)
  must(plain.size == 0 and snappy.size == 0 and gzip.size == 0, "a body was not empty")
end

def test_an_empty_gzip_stream_is_an_empty_page_and_other_bytes_are_not() -> Result[Void]
  stream = Zlib.gzip("".bytes).unwrap!
  body = try Compression.expand(GZIP, stream, 0)
  try must(body.size == 0, "the stream was not empty")
  refused(Compression.expand(GZIP, "not gzip".bytes, 0), MALFORMED)
end

def v2_header(definition: Int, repetition: Int, size: Int, is_compressed: Bool) -> Header.Header
  Header.Header(
    kind: 3,
    size: size,
    compressed: size,
    count: 1,
    encoding: 0,
    level_encoding: 3,
    definition_bytes: definition,
    repetition_bytes: repetition,
    is_compressed: is_compressed,
    start: 0,
  )
end

def v2_values(header: Header.Header, codec: Int) -> Result[Void]
  layout = Pages.Layout(
    kind: Plain.Kind(physical: Plain.INT32, text: false, width: 0, unsigned: false),
    max_level: 0,
    codec: codec,
  )

  refused(Pages.page_values(header, "abcde".bytes, layout, none), MALFORMED)
end

def test_an_uncompressed_v2_page_must_have_the_size_its_header_says() -> Result[Void]
  v2_values(v2_header(0, 0, 10, false), UNCOMPRESSED)
end

def test_a_v2_page_with_bad_levels_or_a_bad_compressed_body_is_malformed() -> Result[Void]
  try v2_values(v2_header(6, 0, 5, false), UNCOMPRESSED)
  try v2_values(v2_header(0, 1, 5, false), UNCOMPRESSED)
  try v2_values(v2_header(0, 0, 5, true), SNAPPY)
  v2_values(v2_header(0, 0, 5, true), GZIP)
end

def test_a_gzip_page_must_expand_to_the_size_its_header_says_and_be_whole() -> Result[Void]
  stream = Zlib.gzip("abc".bytes).unwrap!
  body = try Compression.expand(GZIP, stream, 3)
  try must(body == "abc".bytes, "a good page read as another body")
  try refused(Compression.expand(GZIP, stream, 4), MALFORMED)
  try refused(Compression.expand(GZIP, stream, 2), MALFORMED)
  try refused(Compression.expand(GZIP, stream.slice(0, stream.size - 6), 3), MALFORMED)
  refused(Compression.expand(GZIP, "not gzip".bytes, 3), MALFORMED)
end

def test_a_v1_page_with_bad_level_framing_is_malformed() -> Result[Void]
  header = Header.Header(
    kind: 0,
    size: 3,
    compressed: 3,
    count: 1,
    encoding: 0,
    level_encoding: 3,
    definition_bytes: 0,
    repetition_bytes: 0,
    is_compressed: false,
    start: 0,
  )

  layout = Pages.Layout(
    kind: Plain.Kind(physical: Plain.INT32, text: false, width: 0, unsigned: false),
    max_level: 1,
    codec: UNCOMPRESSED,
  )

  try refused(Pages.page_values(header, "abc".bytes, layout, none), MALFORMED)
  longer = header.with(size: 8, compressed: 8)
  refused(
    Pages.page_values(longer, Bytes.from_list([255, 255, 255, 127, 1, 0, 0, 0]).unwrap!, layout, none),
    MALFORMED,
  )
end
