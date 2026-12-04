import Prop from "pkg/prop/prop"
import Snappy from "../src/snappy"

private

def compressed(data: Bytes) -> Bytes = Snappy.compress(data)

def decompressed(block: Bytes) -> Result[Bytes] = Snappy.decompress(block)

def shown(data: Bytes) -> String = "#{data.to_a}"

# A run of a short piece, so that the compressor finds copies, some of them overlapping.
def run_of(pair: Prop.Pair[Bytes, Int]) -> Bytes = Bytes.concat(List.repeat(pair.first, pair.second))

# A valid block of the data, damaged in one of three ways: a byte changed, cut short, or a byte added.
def damaged(pair: Prop.Pair[Bytes, Int]) -> Bytes
  block = Snappy.compress(pair.first)
  at = pair.second % block.size
  if pair.second % 3 == 0
    block.slice(0, at)
  elsif pair.second % 3 == 1
    block.slice(0, at) + one_byte((block[at] + 1) % 256) + block.slice(at + 1, block.size - at - 1)
  else
    block + one_byte(at)
  end
end

def bytes_of(values: List[Int]) -> Bytes = Bytes.from_list(values).unwrap!

def one_byte(value: Int) -> Bytes = bytes_of([value])

def must(condition: Bool, text: String) -> Result[Void]
  return ok() if condition

  error(text)
end

# The bytes i % 251 for i below size: a literal that does not repeat within a copy's offset.
def pattern(size: Int) -> List[Int] = (0...size).map(->(i) { i % 251 })

# What the block of the test decodes to, computed one byte at a time: copies read the output as it is written.
def model(literal: List[Int]) -> List[Int]
  out: List[Int] = literal
  for _ in 0...20
    out = out.push(out[out.size - 4110])
  end

  for _ in 0...60
    out = out.push(out[out.size - 3])
  end

  for _ in 0...8
    out = out.push(out[out.size - 30])
  end

  out
end

# size pseudo-random bytes from a linear congruential generator.
def period_bytes(size: Int) -> Bytes
  values: List[Int] = []
  state = 7
  for _ in 0...size
    state = (state * 1_103_515_245 + 12_345) % 2_147_483_648
    values = values.push(state.shift_right(16).bit_and(0xFF))
  end

  Bytes.from_list(values).unwrap!
end

def test_random_bytes_come_back_unchanged() -> Result[Void]
  Prop.roundtrip(Prop.bytes(0, 300), &compressed, Prop.Config(runs: 100), &decompressed)
end

def test_runs_of_a_short_piece_come_back_unchanged() -> Result[Void]
  runs = Prop.map_shown(Prop.pair(Prop.bytes(1, 6), Prop.int(1, 40)), &shown, &run_of)
  Prop.roundtrip(runs, &compressed, Prop.Config(runs: 100), &decompressed)
end

def test_a_damaged_block_is_ok_or_malformed() -> Result[Void]
  gen = Prop.map_shown(Prop.pair(Prop.bytes(1, 200), Prop.int(0, 300)), &shown, &damaged)
  Prop.check(gen, Prop.Config(runs: 100)) do |block|
    case decompressed(block)
      ok(_) -> ok()
      error(e) -> must(e.kind == "snappy.malformed", "kind #{e.kind}")
    end
  end
end

# The preamble says 8288. A literal of 8200 bytes fills two chunks, so the copies after it read chunks. Copy2 of 20 at
# offset 4110 reads bytes 4090 to 4109: it crosses from the first chunk into the second. Copy2 of 60 at offset 3
# overlaps. Copy1 of 8 at offset 30 reads from byte 8190 and crosses from the second chunk into the tail.
def test_copies_across_a_chunk_boundary_decode_as_the_model_says() -> Result[Void]
  literal = pattern(8200)
  block = bytes_of([0xE0, 0x40, 0xF4, 0x07, 0x20] + literal + [0x4E, 0x0E, 0x10, 0xEE, 0x03, 0x00, 0x11, 0x1E])
  case decompressed(block)
    ok(data) -> must(data == bytes_of(model(literal)), "a copy across the boundary differs from the model")
    error(e) -> error("decode failed: #{e.message}")
  end
end

def test_a_repeated_period_of_5000_bytes_round_trips() -> Result[Void]
  period = period_bytes(5000)
  data = period + period + period
  case decompressed(compressed(data))
    ok(back) -> must(back == data, "the 15000 bytes do not come back")
    error(e) -> error("decode failed: #{e.message}")
  end
end

# A literal of 60 bytes is the longest with its length in the tag (59 << 2); 61 takes one more byte for it (60 << 2).
def test_reads_a_literal_of_60_bytes_and_one_of_61() -> Result[Void]
  try Test.eq(decompressed(bytes_of([60, 0xEC] + List.repeat(0x41, 60))), ok(bytes_of(List.repeat(0x41, 60))))
  Test.eq(decompressed(bytes_of([61, 0xF0, 60] + List.repeat(0x42, 61))), ok(bytes_of(List.repeat(0x42, 61))))
end

# 70000 bytes of noise, then a copy of 8 at offset 70000 (tag 7 << 2 | 3, the offset in four bytes), so the copy
# reaches back past 65535. The preamble is 70008 (f8 a2 04) and the literal has 69999 in three bytes after its tag
# (62 << 2).
def test_reads_a_copy_that_reaches_back_past_65535_bytes() -> Result[Void]
  noise = period_bytes(70_000)
  block = bytes_of([0xF8, 0xA2, 0x04, 0xF8, 0x6F, 0x11, 0x01]) + noise + bytes_of([0x1F, 0x70, 0x11, 0x01, 0x00])
  Test.eq(decompressed(block), ok(noise + noise.take(8)))
end

# The blocks this encoder writes, which the format allows (another encoder may choose others): a literal with its
# length in the tag, in one byte and in two, and copies with one byte of offset, at 4 and at 300 (the high bits of the
# offset in the tag: 1 | 1 << 5, then 0x2C). The noise has no 4-byte word twice in its first 300 bytes; if a literal
# case fails, look at the noise first; the copy at 300 also depends on where the skips of MISS_SHIFT land. A literal
# of 65537 bytes has its length in three bytes (tag 62 << 2).
def test_writes_each_literal_form_and_a_short_copy() -> Result[Void]
  noise = period_bytes(300)
  try Test.eq(compressed("abcdabcd".bytes), bytes_of([8, 0x0C, 0x61, 0x62, 0x63, 0x64, 0x01, 0x04]))
  try Test.eq(compressed(noise.take(60)), bytes_of([60, 0xEC]) + noise.take(60))
  try Test.eq(compressed(noise.take(61)), bytes_of([61, 0xF0, 60]) + noise.take(61))
  try Test.eq(compressed(noise.take(257)), bytes_of([0x81, 0x02, 0xF4, 0x00, 0x01]) + noise.take(257))
  at_300 = bytes_of([0xB0, 0x02, 0xF4, 0x2B, 0x01]) + noise + bytes_of([0x21, 0x2C])
  try Test.eq(compressed(noise + noise.take(4)), at_300)
  Test.eq(compressed(period_bytes(65_537)).take(7), bytes_of([0x81, 0x80, 0x04, 0xF8, 0x00, 0x00, 0x01]))
end

# A copy with one byte of offset reaches back up to 2047: the top 3 bits of the offset are in the tag.
def test_reads_a_short_copy_at_an_offset_over_255() -> Result[Void]
  literal = pattern(300)
  block = bytes_of([0xB0, 0x02, 0xF4, 0x2B, 0x01] + literal + [0x21, 0x2C])
  Test.eq(decompressed(block), ok(bytes_of(literal + literal.take(4))))
end

# A repeat at an offset of 3000 needs a copy with two bytes of offset, at 70000 one with four. The decoder reads each
# form as the format says (the tests above and decode.feature), so the data coming back proves the blocks valid, and a
# block shorter than its data proves that copies were written.
def test_a_repeat_far_back_is_written_as_a_copy_and_comes_back() -> Result[Void]
  noise = period_bytes(70_000)
  for data in [noise.take(3000) + noise.take(3000), noise + noise.take(3000)]
    block = compressed(data)
    try Test.eq(decompressed(block), ok(data))
    try Test.eq(block.size < data.size - 2000, true)
  end

  ok()
end
