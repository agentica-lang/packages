## The codewords of a symbol (ISO/IEC 18004 §7.4 to §7.6): the data in byte mode, split in blocks, each with its
## Reed-Solomon correction, and the blocks interleaved.

import Blocks from "blocks"
import ReedSolomon from "reed_solomon"

## The bytes that a version holds in byte mode.
def capacity(version: Int, level: Blocks.Level) -> Int
  Blocks.data_codewords(version, level) - 1 - count_bytes(version)
end

## The codewords of `data` in the order they are placed; `data` is at most `capacity(version, level)` bytes.
def interleaved(data: Bytes, version: Int, level: Blocks.Level) -> List[Int]
  codewords = data_codewords(data, version, level)
  blocks = Blocks.block_count(version, level)
  short_size = codewords.size / blocks
  long_from = blocks - codewords.size % blocks
  correction_count = Blocks.correction_per_block(version, level)
  generator = ReedSolomon.generator(correction_count)

  data_blocks: List[List[Int]] = []
  start = 0
  for i in 0...blocks
    size = short_size
    if i >= long_from
      size += 1
    end

    data_blocks = data_blocks.push(codewords.drop(start).take(size))
    start += size
  end

  corrections = data_blocks.map do |block| ReedSolomon.correction(block, generator) end
  columns(columns([], data_blocks, short_size + 1), corrections, correction_count)
end

private

# The mode indicator of byte mode, in the high half of the first codeword.
BYTE_MODE = 0x40
PADS = [0xec, 0x11]

# The character count of byte mode takes one byte up to version 9 and two from version 10.
def count_bytes(version: Int) -> Int
  if version < 10
    1
  else
    2
  end
end

def count_field(count: Int, version: Int) -> List[Int]
  if version < 10
    [count]
  else
    [count / 256, count % 256]
  end
end

# The mode (4 bits), the count and the data take a whole number of bytes and a half, so the terminator (4 zero bits)
# ends a byte: every byte of them lies across two codewords.
def data_codewords(data: Bytes, version: Int, level: Blocks.Level) -> List[Int]
  codewords: List[Int] = []
  high = BYTE_MODE
  for byte in count_field(data.size, version)
    codewords = codewords.push(high + byte / 16)
    high = (byte % 16) * 16
  end

  for byte in data
    codewords = codewords.push(high + byte / 16)
    high = (byte % 16) * 16
  end

  codewords = codewords.push(high)
  for i in 0...(Blocks.data_codewords(version, level) - codewords.size)
    codewords = codewords.push(PADS[i % 2])
  end

  codewords
end

# The codewords of the blocks taken one of each in turn; a shorter block is skipped at the end.
def columns(out: List[Int], blocks: List[List[Int]], longest: Int) -> List[Int]
  taken = out
  for i in 0...longest
    for block in blocks
      if i < block.size
        taken = taken.push(block[i])
      end
    end
  end

  taken
end
