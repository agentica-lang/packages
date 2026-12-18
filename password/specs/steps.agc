## The steps of `password.feature`. The package runs in the step itself, and `fixtures/golden.json` holds fixed
## known-answer vectors from an independent scrypt implementation.

import BDD from "std/bdd"
import Digest from "../src/digest"
import Password from "../src/password"

def main() -> Void
  BDD.run([
    BDD.step("I hash {string} twice", &hash_twice),
    BDD.step("I hash {string} with cost {int}, block size {int} and parallelism {int}", &hash_with),
    BDD.step("hashing with cost {int}, block size {int} and parallelism {int} is an argument error", &invalid_cost),
    BDD.step("the golden digest {string}", &golden),
    BDD.step("a digest with cost {int} and parallelism {int}", &digest_with_cost),
    BDD.step("I ask what is wrong with {int} copies of {string}", &ask_problem),
    BDD.step("I measure verify, verify_nobody, and a 257-byte verify", &measure_work),
    BDD.step("the digest starts with {string}", &digest_starts),
    BDD.step("the digest does not contain {string}", &digest_lacks),
    BDD.step("the two digests differ", &digests_differ),
    BDD.step("both verify {string}", &both_verify),
    BDD.step("the password {string} does not verify against the digest", &does_not_verify),
    BDD.step("its password verifies against it", &golden_verifies),
    BDD.step("{string} does not verify against it", &golden_rejects),
    BDD.step("verifying against the digest {string} is an error", &verify_is_error),
    BDD.step("verifying {string} against the digest is an error", &verify_digest_is_error),
    BDD.step("the answer mentions {string}", &answer_mentions),
    BDD.step("the answer is empty", &answer_empty),
    BDD.step("hashing {int} copies of {string} is an error", &hashing_is_error),
    BDD.step("verifying {int} copies of {string} against a matching digest is false", &matching_long_is_false),
    BDD.step("verify_nobody takes at least {int} percent of a verify", &nobody_ratio),
    BDD.step("the 257-byte verify is false in under {int} percent of a verify", &long_verify_ratio),
  ])
end

private

GOLDEN = "specs/fixtures/golden.json"
DIGEST = "digest"
DIGEST_TWO = "digest_two"
GOLDEN_PASSWORD = "golden_password"
ANSWER = "answer"
VERIFY_MS = "verify_ms"
NOBODY_MS = "nobody_ms"
LONG_MS = "long_ms"
LONG_REJECTED = "long_rejected"
TEST_SALT = "AAAAAAAAAAAAAAAAAAAAAA=="
TEST_KEY = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="

struct Vector
  name: String
  password: String
  digest: String
end

def hash_twice(ctx: BDD.Context, args: List[String]) -> BDD.Context
  first = BDD.set(ctx, DIGEST, JSON.from(Password.hash(args[0]).unwrap!))
  BDD.set(first, DIGEST_TWO, JSON.from(Password.hash(args[0]).unwrap!))
end

def hash_with(ctx: BDD.Context, args: List[String]) -> BDD.Context
  digest = Password.hash_with(args[0], args[1].to_i!, args[2].to_i!, args[3].to_i!).unwrap!
  BDD.set(BDD.set(ctx, DIGEST, JSON.from(digest)), GOLDEN_PASSWORD, JSON.from(args[0]))
end

def invalid_cost(ctx: BDD.Context, args: List[String]) -> BDD.Context
  result = Password.hash_with("test password", args[0].to_i!, args[1].to_i!, args[2].to_i!)
  case result
    ok(_) -> BDD.assert(ctx, false, "accepted invalid parameters")
    error(e) -> BDD.assert(ctx, e.kind == "argument", "expected an argument error")
  end
end

def golden(ctx: BDD.Context, args: List[String]) -> BDD.Context
  found = golden_vector(args[0])
  return BDD.assert(ctx, false, "no golden digest named #{args[0].inspect}") if not found.ok?

  BDD.set(BDD.set(ctx, DIGEST, JSON.from(found.unwrap!.digest)), GOLDEN_PASSWORD, JSON.from(found.unwrap!.password))
end

def digest_with_cost(ctx: BDD.Context, args: List[String]) -> BDD.Context
  digest = "scrypt$#{args[0]}$8$#{args[1]}$#{TEST_SALT}$#{TEST_KEY}"
  BDD.set(ctx, DIGEST, JSON.from(digest))
end

def ask_problem(ctx: BDD.Context, args: List[String]) -> BDD.Context
  text = List.repeat(args[1], args[0].to_i!).join("")
  BDD.set(ctx, ANSWER, JSON.from(Password.problem(text)))
end

# The two work properties (`verify_nobody` runs scrypt, and `verify` skips scrypt above `MAX_BYTES`) are proved with
# ratios of wall-clock times against one default-cost `verify`. That is a deliberate exception to the no-timing rule:
# the output is the same either way, scrypt is one native call, and no seam exists without changing the `src/` API.
# The correctness of the 257-byte rule is the deterministic matching-digest step, not this one.
def measure_work(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  ref = golden_vector("default cost").unwrap!
  long_pw = List.repeat("x", 257).join("")
  heavy = "scrypt$131072$8$16$#{TEST_SALT}$#{TEST_KEY}"
  t0 = Time.now_ms()
  ref_ok = Password.verify(ref.password, ref.digest) == ok(true)
  first_ms = Time.now_ms() - t0
  t0b = Time.now_ms()
  _ = Password.verify(ref.password, ref.digest)
  second_ms = Time.now_ms() - t0b
  verify_ms = [first_ms, second_ms].min.unwrap!
  t1 = Time.now_ms()
  Password.verify_nobody()
  nobody_ms = Time.now_ms() - t1
  t2 = Time.now_ms()
  long_rejected = Password.verify(long_pw, heavy) == ok(false)
  long_ms = Time.now_ms() - t2
  checked = BDD.assert(ctx, ref_ok, "reference verify failed")
  c1 = BDD.set(checked, VERIFY_MS, JSON.from(verify_ms))
  c2 = BDD.set(c1, NOBODY_MS, JSON.from(nobody_ms))
  c3 = BDD.set(c2, LONG_MS, JSON.from(long_ms))
  BDD.set(c3, LONG_REJECTED, JSON.from(long_rejected))
end

def digest_starts(ctx: BDD.Context, args: List[String]) -> BDD.Context
  digest = text_of(ctx, DIGEST)
  BDD.assert(ctx, digest.start_with?(args[0]), "the digest is #{digest}")
end

def digest_lacks(ctx: BDD.Context, args: List[String]) -> BDD.Context
  BDD.assert(ctx, not text_of(ctx, DIGEST).include?(args[0]), "the digest holds #{args[0].inspect}")
end

def does_not_verify(ctx: BDD.Context, args: List[String]) -> BDD.Context
  verdict = Password.verify(args[0], text_of(ctx, DIGEST))
  BDD.assert(ctx, verdict == ok(false), "verify gave #{verdict}")
end

def digests_differ(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  BDD.assert(ctx, text_of(ctx, DIGEST) != text_of(ctx, DIGEST_TWO), "the two digests are the same")
end

def both_verify(ctx: BDD.Context, args: List[String]) -> BDD.Context
  first = Password.verify(args[0], text_of(ctx, DIGEST))
  second = Password.verify(args[0], text_of(ctx, DIGEST_TWO))
  BDD.assert(ctx, first == ok(true) and second == ok(true), "verify gave #{first} and #{second}")
end

def golden_verifies(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  verdict = Password.verify(text_of(ctx, GOLDEN_PASSWORD), text_of(ctx, DIGEST))
  BDD.assert(ctx, verdict == ok(true), "verify gave #{verdict} for #{text_of(ctx, DIGEST)}")
end

def golden_rejects(ctx: BDD.Context, args: List[String]) -> BDD.Context
  verdict = Password.verify(args[0], text_of(ctx, DIGEST))
  BDD.assert(ctx, verdict == ok(false), "verify gave #{verdict}")
end

def verify_is_error(ctx: BDD.Context, args: List[String]) -> BDD.Context
  verdict = Password.verify("any password", args[0])
  BDD.assert(ctx, not verdict.ok?, "verify gave #{verdict}")
end

def verify_digest_is_error(ctx: BDD.Context, args: List[String]) -> BDD.Context
  verdict = Password.verify(args[0], text_of(ctx, DIGEST))
  BDD.assert(ctx, not verdict.ok?, "verify gave #{verdict}")
end

def answer_mentions(ctx: BDD.Context, args: List[String]) -> BDD.Context
  BDD.assert(ctx, text_of(ctx, ANSWER).include?(args[0]), "the answer is #{text_of(ctx, ANSWER).inspect}")
end

def answer_empty(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  BDD.assert(ctx, text_of(ctx, ANSWER) == "", "the answer is #{text_of(ctx, ANSWER).inspect}")
end

def hashing_is_error(ctx: BDD.Context, args: List[String]) -> BDD.Context
  hashed = Password.hash(List.repeat(args[1], args[0].to_i!).join(""))
  BDD.assert(ctx, not hashed.ok?, "hash gave a digest")
end

def matching_long_is_false(ctx: BDD.Context, args: List[String]) -> BDD.Context
  long_pw = List.repeat(args[1], args[0].to_i!).join("")
  salt = Base64.strict_decode64(TEST_SALT).unwrap!
  key = OpenSSL.KDF.scrypt(long_pw.bytes, salt, 1024, 8, 2, 32).unwrap!
  digest = Digest.write(Digest.Parts(cost: 1024, block_size: 8, parallelism: 2, salt: salt, key: key))
  verdict = Password.verify(long_pw, digest)
  BDD.assert(ctx, verdict == ok(false), "verify gave #{verdict}")
end

def nobody_ratio(ctx: BDD.Context, args: List[String]) -> BDD.Context
  verify_ms = int_of(ctx, VERIFY_MS)
  nobody_ms = int_of(ctx, NOBODY_MS)
  pct = args[0].to_i!
  BDD.assert(
    ctx,
    verify_ms > 0 and nobody_ms * 100 >= verify_ms * pct,
    "verify_nobody took #{nobody_ms} ms vs #{verify_ms} ms for verify",
  )
end

def long_verify_ratio(ctx: BDD.Context, args: List[String]) -> BDD.Context
  verify_ms = int_of(ctx, VERIFY_MS)
  long_ms = int_of(ctx, LONG_MS)
  rejected = JSON.bool(BDD.get(ctx, LONG_REJECTED).unwrap!).unwrap!
  pct = args[0].to_i!
  BDD.assert(
    ctx,
    rejected and long_ms * 100 <= verify_ms * pct,
    "257-byte verify took #{long_ms} ms vs #{verify_ms} ms (rejected=#{rejected})",
  )
end

# The vectors were recorded once from Python's `hashlib.scrypt` (the differential peer this suite no longer runs) and
# committed, so they stand as a fixed known-answer check.
def golden_vector(name: String) -> Result[Vector]
  text = File.read_text(GOLDEN).unwrap!
  vectors = JSON.decode(text, List[Vector]).unwrap!
  vectors.find do |vector| vector.name == name end
end

def int_of(ctx: BDD.Context, name: String) -> Int = JSON.int(BDD.get(ctx, name).unwrap!).unwrap!

def text_of(ctx: BDD.Context, name: String) -> String = JSON.string(BDD.get(ctx, name).unwrap!).unwrap!
