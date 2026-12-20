# Tests of `pkg/base64/base64`: the RFC 4648 vectors, round trips at every length, and the strict decode.
# Every check passes silently and fails with `FAIL <name>`.

import Base64Pure from "../src/base64"

private

def must(name: String, good: Bool) -> Result[Void]
  return ok() if good

  error("FAIL #{name}")
end

def refuses(text: String) -> Bool
  case Base64Pure.decode(text)
    ok(_) -> false
    error(e) -> e.kind == Base64Pure.MALFORMED
  end
end

def range_bytes(count: Int) -> Bytes
  out: List[Int] = []
  for i in 0...count
    out = out.push(i)
  end

  Bytes.from_list(out).unwrap!
end

def test_base64() -> Result[Void]
  vectors = [
    ["", ""],
    ["f", "Zg=="],
    ["fo", "Zm8="],
    ["foo", "Zm9v"],
    ["foob", "Zm9vYg=="],
    ["fooba", "Zm9vYmE="],
    ["foobar", "Zm9vYmFy"],
  ]

  for pair in vectors
    try must("encode #{pair[0]}", Base64Pure.encode(pair[0].bytes) == pair[1])
    try must("decode #{pair[1]}", Base64Pure.decode(pair[1]).unwrap! == pair[0].bytes)
  end

  try must("16 bytes", Base64Pure.encode(range_bytes(16)) == "AAECAwQFBgcICQoLDA0ODw==")
  try must("20 bytes", Base64Pure.encode(range_bytes(20)) == "AAECAwQFBgcICQoLDA0ODxAREhM=")
  try must(
    "256 bytes",
    Base64Pure.encode(range_bytes(256)) ==
    "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISIjJCUmJygpKissLS4vMDEyMzQ1Njc4OTo7PD0+P0BBQkNERUZHSElKS0xNTk9QUVJTVFVWV1hZWltcXV5fYGFiY2RlZmdoaWprbG1ub3BxcnN0dXZ3eHl6e3x9fn+AgYKDhIWGh4iJiouMjY6PkJGSk5SVlpeYmZqbnJ2en6ChoqOkpaanqKmqq6ytrq+wsbKztLW2t7i5uru8vb6/wMHCw8TFxsfIycrLzM3Oz9DR0tPU1dbX2Nna29zd3t/g4eLj5OXm5+jp6uvs7e7v8PHy8/T19vf4+fr7/P3+/w==",
  )

  for size in [0, 1, 2, 3, 4, 5, 15, 16, 17, 255, 256]
    data = range_bytes(size)
    try must("round trip #{size}", Base64Pure.decode(Base64Pure.encode(data)).unwrap! == data)
  end

  try must("refuses length 3", refuses("Zg="))
  try must("refuses length 5", refuses("Zm9vY"))
  try must("refuses bad character", refuses("Zm9*"))
  try must("refuses padding in the middle", refuses("Zg==Zg=="))
  try must("refuses leading padding", refuses("====Zm9v"))
  try must("refuses non-zero padding bits (2)", refuses("Zh=="))
  try must("refuses non-zero padding bits (1)", refuses("Zm9="))
  try must("refuses space", refuses("Zm9v Yg=="))
  ok()
end
