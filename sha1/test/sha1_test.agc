# Tests of `pkg/sha1/sha1`: the RFC 3174 vectors, the padding edges at 55, 56 and 64 bytes, and longer inputs.
# Every check passes silently and fails with `FAIL <name>`.

import Sha1 from "../src/sha1"

private

def must(name: String, good: Bool) -> Result[Void]
  return ok() if good

  error("FAIL #{name}")
end

def hex(data: Bytes) -> String = OpenSSL.Digest.hexencode(data)

def digest_of(text: String) -> String = hex(Sha1.digest(text.bytes))

def run() -> Result[Void]
  try must("empty", digest_of("") == "da39a3ee5e6b4b0d3255bfef95601890afd80709")
  try must("a", digest_of("a") == "86f7e437faa5a7fce15d1ddcb9eaeaea377667b8")
  try must("abc", digest_of("abc") == "a9993e364706816aba3e25717850c26c9cd0d89d")
  try must(
    "fox",
    digest_of("The quick brown fox jumps over the lazy dog") == "2fd4e1c67a2d28fced849ee1bb76e7391b93eb12",
  )

  try must(
    "rfc3174-56",
    digest_of("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq") ==
    "84983e441c3bd26ebaae4aa1f95129e5e54670f1",
  )

  try must("55 bytes", digest_of("a" * 55) == "c1c8bbdc22796e28c0e15163d20899b65621d65a")
  try must("56 bytes", digest_of("a" * 56) == "c2db330f6083854c99d4b5bfb6e8f29f201be699")
  try must("64 bytes", digest_of("a" * 64) == "0098ba824b5c16427bd7a1122a5a442a25ec644d")
  try must("1000 a", digest_of("a" * 1000) == "291e9a6c66994949b57ba5e650361e98fc36b1ba")
  try must("size is 20", Sha1.digest("abc".bytes).size == 20)
  ok()
end

def test_vectors() -> Result[Void] = run()
