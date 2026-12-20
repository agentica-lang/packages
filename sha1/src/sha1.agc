## The SHA-1 digest (RFC 3174) in pure Agentica, with no outside-profile builtin: `digest` is the 20 bytes of the
## hash of some bytes. It serves where `OpenSSL.Digest.sha1` is not available (the micro profile), for inputs of any
## size; the padding and the 80 rounds are arithmetic on plain lists of bytes.

## The SHA-1 digest of `data`: 20 bytes (RFC 3174 section 6).
def digest(data: Bytes) -> Bytes
  state = [1732584193, 4023233417, 2562383102, 271733878, 3285377520]
  block = 0
  padded = padded_bytes(data)
  while block < padded.size
    state = compress(state, padded, block)
    block = block + 64
  end

  out: List[Int] = []
  for word in state
    out = out.push(word.shift_right(24).bit_and(255))
    out = out.push(word.shift_right(16).bit_and(255))
    out = out.push(word.shift_right(8).bit_and(255))
    out = out.push(word.bit_and(255))
  end

  Bytes.from_list(out).unwrap!
end

private

# Every word is kept in 0 to 2^32 - 1, in the low bits of an Int.
MASK32 = 4294967295

# The data with the RFC 3174 padding: a 1 bit, zeros to 56 bytes in the last block, and the length in bits as 8
# big-endian bytes.
def padded_bytes(data: Bytes) -> List[Int]
  out: List[Int] = []
  for i in 0...data.size
    out = out.push(data.at(i))
  end

  out = out.push(128)
  while out.size % 64 != 56
    out = out.push(0)
  end

  bits = data.size * 8
  for shift in [56, 48, 40, 32, 24, 16, 8, 0]
    out = out.push(bits.shift_right(shift).bit_and(255))
  end

  out
end

# One round of the compression function over the 64 bytes at `offset`: either a round function `f` and a constant
# `k` a caller chooses, or the state itself when the block is done reading.
def compress(state: List[Int], padded: List[Int], offset: Int) -> List[Int]
  w: List[Int] = []
  for i in 0...16
    j = offset + i * 4
    w = w.push(
      padded.at(j)
        .shift_left(24)
        .bit_or(padded.at(j + 1).shift_left(16).bit_or(padded.at(j + 2).shift_left(8).bit_or(padded.at(j + 3)))),
    )
  end

  for i in 16...80
    w = w.push(rotate(w.at(i - 3).bit_xor(w.at(i - 8)).bit_xor(w.at(i - 14)).bit_xor(w.at(i - 16)), 1))
  end

  a = state[0]
  b = state[1]
  c = state[2]
  d = state[3]
  e = state[4]
  for i in 0...80
    f = 0
    k = 0
    if i < 20
      f = d.bit_xor(b.bit_and(c.bit_xor(d)))
      k = 1518500249
    elsif i < 40
      f = b.bit_xor(c).bit_xor(d)
      k = 1859775393
    elsif i < 60
      f = b.bit_and(c).bit_or(b.bit_and(d)).bit_or(c.bit_and(d))
      k = 2400959708
    else
      f = b.bit_xor(c).bit_xor(d)
      k = 3395469782
    end

    temp = rotate(a, 5).bit_and(MASK32) + f + e + k + w.at(i)
    e = d
    d = c
    c = rotate(b, 30)
    b = a
    a = temp.bit_and(MASK32)
  end

  out: List[Int] = []
  for word in [state[0] + a, state[1] + b, state[2] + c, state[3] + d, state[4] + e]
    out = out.push(word.bit_and(MASK32))
  end

  out
end

# A 32-bit word turned left by `count` places, still in 0 to 2^32 - 1.
def rotate(word: Int, count: Int) -> Int
  word.bit_and(MASK32).shift_left(count).bit_and(MASK32).bit_or(word.bit_and(MASK32).shift_right(32 - count))
end
