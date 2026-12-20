## Base64 (RFC 4648) in pure Agentica, with no outside-profile builtin: the standard alphabet (`A` to `Z`, `a` to
## `z`, `0` to `9`, `+`, `/`) with `=` padding. `encode` writes it as `Base64.strict_encode64` does; `decode` is its
## strict inverse. It serves where the builtin is not available (the micro profile).

## The kind of the errors of `decode`. A caller branches on this, never on the message.
MALFORMED = "base64.malformed"

## The bytes of `data` as Base64 with padding (RFC 4648 section 4).
def encode(data: Bytes) -> String
  out: List[Int] = []
  i = 0
  while i < data.size
    left = data.size - i
    a = data.at(i)
    b = 0
    c = 0
    if left > 1
      b = data.at(i + 1)
    end

    if left > 2
      c = data.at(i + 2)
    end

    triple = a.shift_left(16).bit_or(b.shift_left(8)).bit_or(c)
    out = out.push(ALPHABET.at(triple.shift_right(18).bit_and(63)))
    out = out.push(ALPHABET.at(triple.shift_right(12).bit_and(63)))
    if left > 1
      out = out.push(ALPHABET.at(triple.shift_right(6).bit_and(63)))
    else
      out = out.push(61)
    end

    if left > 2
      out = out.push(ALPHABET.at(triple.bit_and(63)))
    else
      out = out.push(61)
    end

    i = i + 3
  end

  String.from_bytes(Bytes.from_list(out).unwrap!).unwrap!
end

## The bytes of a Base64 text, exactly as `encode` writes: the length is a multiple of 4, every character is in the
## alphabet, `=` padding (at most two) is only at the end, and the padding bits are zero. Anything else is an error
## of kind `MALFORMED`.
def decode(text: String) -> Result[Bytes]
  codes = text.bytes
  return error("invalid base64 length #{codes.size}", kind: MALFORMED) if codes.size % 4 != 0

  padding = 0
  if codes.size > 0 and codes.at(codes.size - 1) == 61
    padding = padding + 1
  end

  if codes.size > 1 and codes.at(codes.size - 2) == 61
    padding = padding + 1
  end

  values: List[Int] = []
  for i in 0...(codes.size - padding)
    code = codes.at(i)
    return error("base64 padding in the middle", kind: MALFORMED) if code == 61

    value = value_of(code)
    return error("invalid base64 character at #{i}", kind: MALFORMED) if value < 0

    values = values.push(value)
  end

  if padding == 1 and values.at(values.size - 1).bit_and(3) != 0
    return error("non-zero base64 padding bits", kind: MALFORMED)
  end

  if padding == 2 and values.at(values.size - 1).bit_and(15) != 0
    return error("non-zero base64 padding bits", kind: MALFORMED)
  end

  out: List[Int] = []
  i = 0
  while i < values.size
    left = values.size - i
    triple = values.at(i).shift_left(18)
    if left > 1
      triple = triple.bit_or(values.at(i + 1).shift_left(12))
    end

    if left > 2
      triple = triple.bit_or(values.at(i + 2).shift_left(6))
    end

    if left > 3
      triple = triple.bit_or(values.at(i + 3))
    end

    # A group of 2 values holds 1 byte, of 3 holds 2, of 4 holds 3; only the last group may be short.
    out = out.push(triple.shift_right(16).bit_and(255))
    if left > 2
      out = out.push(triple.shift_right(8).bit_and(255))
    end

    if left > 3
      out = out.push(triple.bit_and(255))
    end

    i = i + 4
  end

  ok(Bytes.from_list(out).unwrap!)
end

private

# The alphabet as byte codes.
ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".bytes

# The value of a byte code of the alphabet, or -1 outside it.
def value_of(code: Int) -> Int
  for i in 0...64
    return i if ALPHABET.at(i) == code
  end

  -1
end
