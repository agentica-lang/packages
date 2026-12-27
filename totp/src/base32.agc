## The secret in text (RFC 4648 §6): Base32, the alphabet A-Z2-7 with `=` padding. Agentica has no Base32 builtin,
## so this is the codec in the open: `encode` writes the canonical form, and `decode` reads what a person copies
## from an authenticator app — either case, spaces or tabs between groups, padding present or missing — and refuses
## anything else, the spare bits of the last character included (as `pkg/jwt/segments` refuses them in base64url).

## The kind of the errors of `decode`. A caller branches on this, never on the message.
MALFORMED = "base32.malformed"

## The Base32 of `data`, uppercase, with the `=` padding of the last group when there is one.
def encode(data: Bytes) -> String
  out: List[Int] = []
  buffer = 0
  bits = 0
  for byte in data
    buffer = buffer.shift_left(8).bit_or(byte)
    bits = bits + 8
    while bits >= 5
      bits = bits - 5
      out = out.push(ALPHABET.at(buffer.shift_right(bits).bit_and(31)))
    end

    if bits == 0
      buffer = 0
    else
      buffer = buffer.bit_and(low_mask(bits))
    end
  end

  if bits > 0
    out = out.push(ALPHABET.at(buffer.shift_left(5 - bits).bit_and(31)))
  end

  while out.size % 8 != 0
    out = out.push(61)
  end

  String.from_bytes(Bytes.from_list(out).unwrap!).unwrap!
end

## The bytes of a Base32 `text`, or a `base32.malformed` error. Spaces and tabs are skipped and letters may be
## either case, as they are typed by hand; the padding may be left out, but when it is there it must close the
## last group of eight, and the bits after the last byte must be zero.
def decode(text: String) -> Result[Bytes]
  values: List[Int] = []
  padding = 0
  seen_padding = false
  for byte in text.bytes
    code = byte
    if code >= 97 and code <= 122
      code = code - 32
    end

    if not (code == 32 or code == 9)
      if code == 61
        seen_padding = true
        padding = padding + 1
      else
        return error("base32: padding in the middle", kind: MALFORMED) if seen_padding

        value = value_of(code)
        return error("base32: a character is not in the alphabet", kind: MALFORMED) if value < 0

        values = values.push(value)
      end
    end
  end

  if padding > 0 and padding != (8 - values.size % 8) % 8
    return error("base32: the padding does not close a group of eight", kind: MALFORMED)
  end

  rest = values.size % 8
  if rest == 1 or rest == 3 or rest == 6
    return error("base32: #{values.size} characters cannot hold whole bytes", kind: MALFORMED)
  end

  spare = (values.size * 5) % 8
  if spare > 0 and values.at(values.size - 1).bit_and(low_mask(spare)) != 0
    return error("base32: the spare bits of the last character are not zero", kind: MALFORMED)
  end

  out: List[Int] = []
  buffer = 0
  bits = 0
  for value in values
    buffer = buffer.shift_left(5).bit_or(value)
    bits = bits + 5
    if bits >= 8
      bits = bits - 8
      out = out.push(buffer.shift_right(bits).bit_and(255))
      if bits == 0
        buffer = 0
      else
        buffer = buffer.bit_and(low_mask(bits))
      end
    end
  end

  ok(Bytes.from_list(out).unwrap!)
end

private

ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".bytes

## The value of a byte of the alphabet (already uppercased), or -1 when it is not one.
def value_of(code: Int) -> Int
  return code - 65 if code >= 65 and code <= 90

  return code - 24 if code >= 50 and code <= 55

  -1
end

## `bits` ones: the low `bits` bits set, for keeping only what is left of `buffer`.
def low_mask(bits: Int) -> Int
  mask = 0
  for _step in 0...bits
    mask = mask.shift_left(1).bit_or(1)
  end

  mask
end
