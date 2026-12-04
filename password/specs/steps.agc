## The steps of `password.feature`. The package runs in the step itself, and `fixtures/golden.json` holds fixed
## known-answer vectors from an independent scrypt implementation.

import BDD from "std/bdd"
import Password from "../src/password"

def main() -> Void
  BDD.run([
    BDD.step("I hash {string} twice", &hash_twice),
    BDD.step("the golden digest {string}", &golden),
    BDD.step("a digest with cost {int} and parallelism {int}", &digest_with_cost),
    BDD.step("I ask what is wrong with {int} copies of {string}", &ask_problem),
    BDD.step("I check against nobody", &check_nobody),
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
    BDD.step("verifying {int} copies of {string} against the digest is false", &long_verify_is_false),
    BDD.step("the check against nobody completes", &nobody_completed),
  ])
end

private

GOLDEN = "specs/fixtures/golden.json"
DIGEST = "digest"
DIGEST_TWO = "digest_two"
GOLDEN_PASSWORD = "golden_password"
ANSWER = "answer"
NOBODY_DONE = "nobody_done"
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

def golden(ctx: BDD.Context, args: List[String]) -> BDD.Context
  text = File.read_text(GOLDEN).unwrap!
  vectors = JSON.decode(text, List[Vector]).unwrap!
  found = vectors.find do |vector| vector.name == args[0] end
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

def check_nobody(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  Password.verify_nobody()
  BDD.set(ctx, NOBODY_DONE, JSON.from(true))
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

def long_verify_is_false(ctx: BDD.Context, args: List[String]) -> BDD.Context
  verdict = Password.verify(List.repeat(args[1], args[0].to_i!).join(""), text_of(ctx, DIGEST))
  BDD.assert(ctx, verdict == ok(false), "verify gave #{verdict}")
end

def nobody_completed(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  done = JSON.bool(BDD.get(ctx, NOBODY_DONE).unwrap!).unwrap!
  BDD.assert(ctx, done, "verify_nobody did not run")
end

def text_of(ctx: BDD.Context, name: String) -> String = JSON.string(BDD.get(ctx, name).unwrap!).unwrap!
