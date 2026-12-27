# Unit tests of `pkg/totp/base32`: the RFC 4648 §10 vectors, round trips at every length, the text as it is
# copied by hand (case, spaces, missing padding), and what a strict decode refuses. The vectors are bytes
# throughout, so they stay here and out of any scenario text.

import Base32 from "../src/base32"

def refuses(text: String) -> Bool
  case Base32.decode(text)
    ok(_) -> false
    error(e) -> e.kind == Base32.MALFORMED
  end
end

def range_bytes(count: Int) -> Bytes
  out: List[Int] = []
  for i in 0...count
    out = out.push(i)
  end

  Bytes.from_list(out).unwrap!
end

def main() -> Void
  Test.run([
    Test.test("the RFC 4648 vectors encode and decode") do
      vectors = [
        ["", ""],
        ["f", "MY======"],
        ["fo", "MZXQ===="],
        ["foo", "MZXW6==="],
        ["foob", "MZXW6YQ="],
        ["fooba", "MZXW6YTB"],
        ["foobar", "MZXW6YTBOI======"],
      ]

      for pair in vectors
        try Test.eq(Base32.encode(pair[0].bytes), pair[1])
        try Test.eq(Base32.decode(pair[1]).unwrap!, pair[0].bytes)
      end

      try Test.eq(Base32.encode("12345678901234567890".bytes), "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ")
      Test.eq(Base32.encode(range_bytes(20)), "AAAQEAYEAUDAOCAJBIFQYDIOB4IBCEQT")
    end,
    Test.test("every length round trips") do
      for size in [0, 1, 2, 3, 4, 5, 15, 16, 20, 255]
        data = range_bytes(size)
        try Test.eq(Base32.decode(Base32.encode(data)).unwrap!, data)
      end

      Test.assert(Base32.decode(Base32.encode(range_bytes(20))).unwrap!.size == 20, "20 bytes")
    end,
    Test.test("the copied text is read: either case, spaces, no padding") do
      try Test.eq(Base32.decode("mzxw6ytb").unwrap!, "fooba".bytes)
      try Test.eq(Base32.decode("MZ XW 6YTB").unwrap!, "fooba".bytes)
      try Test.eq(Base32.decode("MZ\tXW6YTB").unwrap!, "fooba".bytes)
      try Test.eq(Base32.decode("MY").unwrap!, "f".bytes)
      try Test.eq(Base32.decode("MZXW6YTBOI").unwrap!, "foobar".bytes)
      Test.eq(Base32.decode("gezdgnbvgy3tqojqgezdgnbvgy3tqojq").unwrap!, "12345678901234567890".bytes)
    end,
    Test.test("a strict decode refuses the rest, with the kind") do
      bad = [
        "M",
        "MZX",
        "MZXW6Y",
        "MZXW6YTBOI=====",
        "MY======MY======",
        "MZ*W6YTB",
        "MZ======",
        "MZXW6YT1",
        "=========",
      ]

      Test.eq(bad.select { |text| refuses(text) }, bad)
    end,
  ])
end
