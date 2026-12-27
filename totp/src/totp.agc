## One-time passwords (RFC 4226 HOTP, RFC 6238 TOTP): `code` is the code of the counter of `now_ms`, `hotp` the code
## of a counter, and `verify` accepts the code of the current counter and of `window` counters either side of it.
## A secret is bytes, at least 16 of them, enforced wherever one enters (`generate_secret` makes one,
## `secret_text` and `secret_from_text` carry it in Base32), and a code is a String, because it may start with 0.
## Nothing is stored: whoever enrolls a user keeps the secret, and whoever must refuse a code used twice
## atomically consumes the counter it matched.
##
## HMAC-SHA256 and HMAC-SHA512 are the `OpenSSL.HMAC` builtins. SHA-1 has none — the builtin family has only the
## two above — so `hmac_sha1` below builds RFC 2104 over `OpenSSL.Digest.sha1`, which exists for the formats that
## still ask for SHA-1. The composition is short and the tests pin it with the vectors of both RFCs.

import Base32 from "base32"

## The kind of the errors of `secret_from_text`: the text is not the Base32 of a secret.
MALFORMED = "totp.malformed"

## The bytes of a generated secret by default: 160 bits, the length RFC 6238 recommends for SHA-1.
SECRET_BYTES = 20

## The most steps either side of the current counter that `verify` accepts: enough for a clock minutes fast or
## slow, and a bound on the work of one verification (at most 21 HMACs).
MAX_WINDOW = 10

enum Algorithm
  SHA1
  SHA256
  SHA512
end

## What a code is. The defaults are the ones authenticator apps use: SHA-1, 6 digits, a new code every 30 seconds,
## and `verify` accepting a code of one step either side, for a clock that runs ahead or behind.
struct Rules
  algorithm: Algorithm = Algorithm.SHA1
  digits: Int = 6
  period_s: Int = 30
  ## Steps either side of the current counter that `verify` accepts, from 0 to `MAX_WINDOW`.
  window: Int = 1
end

## A new secret of `count` bytes (at least 16) from the secure random source, to keep for a user and to enroll
## with `secret_text` or `provisioning_uri`.
def generate_secret(count: Int = SECRET_BYTES) -> Result[Bytes]
  return error("totp: a secret needs at least #{MIN_SECRET_BYTES} bytes", kind: "argument") if count < MIN_SECRET_BYTES

  if count > MAX_SECRET_BYTES
    return error("totp: a secret of more than 1048576 bytes cannot be drawn", kind: "argument")
  end

  ok(OpenSSL.Random.random_bytes(count))
end

## The code of `counter` (RFC 4226 §5.3): HMAC of the counter in 8 bytes, the dynamic truncation, and the value
## with `digits` digits (6 to 8), zero-padded. A counter cannot be negative and a secret needs at least 16 bytes.
def hotp(secret: Bytes, counter: Int, digits: Int = 6, algorithm: Algorithm = Algorithm.SHA1) -> Result[String]
  return error("totp: #{secret_problem(secret)}", kind: "argument") if secret_problem(secret) != ""

  return error("totp: the counter cannot be negative", kind: "argument") if counter < 0

  return error("totp: digits must be between 6 and 8", kind: "argument") if digits < 6 or digits > 8

  ok(code_at(secret, counter, digits, algorithm))
end

## The code at `now_ms` (milliseconds since the epoch) under `rules`: the counter is the whole periods of
## `rules.period_s` since the epoch. The time is a parameter, as in `Jwt.decode`, so a caller (and a test) owns the clock.
def code(secret: Bytes, now_ms: Int, rules: Rules = Rules()) -> Result[String]
  return error("totp: #{secret_problem(secret)}", kind: "argument") if secret_problem(secret) != ""

  return error("totp: #{rules_problem(rules)}", kind: "argument") if rules_problem(rules) != ""

  return error("totp: the time cannot be before the epoch", kind: "argument") if now_ms < 0

  ok(code_at(secret, now_ms / 1000 / rules.period_s, rules.digits, rules.algorithm))
end

## The code now, with the system clock (`Time.now_ms`).
def code_now(secret: Bytes, rules: Rules = Rules()) -> Result[String] = code(secret, Time.now_ms(), rules)

## Whether `value` is the code of `now_ms` or of a counter `rules.window` steps either side of it. Every
## non-negative candidate is computed and compared in constant time (`OpenSSL.HMAC.secure_compare`), so the
## answer does not say which one matched. A `value` that is not exactly `rules.digits` digits is false, never an
## error; an invalid secret, rules or time is an `argument` error. It stores nothing, so the same code verifies
## again within the window until the caller atomically consumes the counter it matched (found with `hotp` of the
## neighbours), records the highest counter accepted, and refuses every code of that counter or an earlier one.
def verify(secret: Bytes, value: String, now_ms: Int, rules: Rules = Rules()) -> Result[Bool]
  return error("totp: #{secret_problem(secret)}", kind: "argument") if secret_problem(secret) != ""

  return error("totp: #{rules_problem(rules)}", kind: "argument") if rules_problem(rules) != ""

  return error("totp: the time cannot be before the epoch", kind: "argument") if now_ms < 0

  return ok(false) if not code_shape?(value, rules.digits)

  current = now_ms / 1000 / rules.period_s
  matched = false
  # `window` is at most MAX_WINDOW here and `current` comes from `now_ms / 1000`, so neither bound overflows.
  counter = current - rules.window
  if counter < 0
    counter = 0
  end

  while counter <= current + rules.window
    expected = code_at(secret, counter, rules.digits, rules.algorithm)
    matched = OpenSSL.HMAC.secure_compare(expected.bytes, value.bytes) or matched
    counter = counter + 1
  end

  ok(matched)
end

## Whether `value` is the code now, with the system clock (`Time.now_ms`).
def verify_now(secret: Bytes, value: String, rules: Rules = Rules()) -> Result[Bool]
  verify(secret, value, Time.now_ms(), rules)
end

## The secret in text: Base32 (RFC 4648 §6), uppercase, to enroll by hand or in a `provisioning_uri`.
def secret_text(secret: Bytes) -> String = Base32.encode(secret)

## The secret of a Base32 `text`, as typed or copied from an authenticator app: either case, spaces between
## groups and padding or not (`Base32.decode`). A secret of fewer than 16 bytes or of more than
## `MAX_SECRET_BYTES`, like any other bad text, is `totp.malformed`. The raw text is refused before decoding
## when it is longer than twice the most bytes a secret of that size can take with spaces between its groups.
def secret_from_text(text: String) -> Result[Bytes]
  return fail(MALFORMED, "the secret text is too long") if text.bytesize > MAX_SECRET_TEXT_BYTES

  decoded = Base32.decode(text)
  return fail(MALFORMED, "the secret is not Base32: #{decoded.message}") if not decoded.ok?

  bytes = decoded.unwrap!

  if bytes.size < MIN_SECRET_BYTES
    return fail(MALFORMED, "the secret has #{bytes.size} bytes; it needs at least #{MIN_SECRET_BYTES}")
  end

  return fail(MALFORMED, "the secret has more than #{MAX_SECRET_BYTES} bytes") if bytes.size > MAX_SECRET_BYTES

  ok(bytes)
end

## The `otpauth://totp/…` URI of a secret for `account` under `issuer`, to show as a QR code for enrollment. The
## secret goes in Base32 without its padding, as the Key URI format writes it, and the label and parameters are
## percent-encoded; the issuer is left out when it is "". Account and issuer cannot contain `:`, the label's own
## separator, and an account of `.` or `..` needs an issuer, or URI normalization would eat the label.
## Rendering the QR code is the app's business, not this package's.
def provisioning_uri(secret: Bytes, account: String, issuer: String = "", rules: Rules = Rules()) -> Result[String]
  return error("totp: #{secret_problem(secret)}", kind: "argument") if secret_problem(secret) != ""

  return error("totp: #{rules_problem(rules)}", kind: "argument") if rules_problem(rules) != ""

  return error("totp: the account cannot be empty", kind: "argument") if account.length == 0

  return error("totp: the account cannot contain ':'", kind: "argument") if account.include?(":")

  return error("totp: the issuer cannot contain ':'", kind: "argument") if issuer.include?(":")

  if issuer.length == 0 and (account == "." or account == "..")
    return error("totp: an account of '.' or '..' needs an issuer", kind: "argument")
  end

  label = percent_encode(account)
  if issuer.length > 0
    label = "#{percent_encode(issuer)}:#{label}"
  end

  params = "secret=#{unpadded(secret_text(secret))}"
  if issuer.length > 0
    params = "#{params}&issuer=#{percent_encode(issuer)}"
  end

  params = "#{params}&algorithm=#{rules.algorithm.name}&digits=#{rules.digits}&period=#{rules.period_s}"
  ok("otpauth://totp/#{label}?#{params}")
end

private

MIN_SECRET_BYTES = 16
MAX_SECRET_BYTES = 1_048_576
MAX_SECRET_TEXT_BYTES = 2_097_152
HEXDIGITS = "0123456789ABCDEF".bytes

## What is wrong with `secret`, or "" when it is fine: at least `MIN_SECRET_BYTES` bytes, wherever a secret
## enters — generated, imported, coded, verified or enrolled.
def secret_problem(secret: Bytes) -> String
  return "the secret needs at least #{MIN_SECRET_BYTES} bytes" if secret.size < MIN_SECRET_BYTES

  ""
end

## What is wrong with `rules`, or "" when it is fine.
def rules_problem(rules: Rules) -> String
  return "digits must be between 6 and 8" if rules.digits < 6 or rules.digits > 8

  return "period_s must be positive" if rules.period_s <= 0

  return "window must be between 0 and #{MAX_WINDOW}" if rules.window < 0 or rules.window > MAX_WINDOW

  ""
end

def fail[T](kind: String, message: String) -> Result[T] = error("totp: #{message}", kind: kind)

## The code (with its leading zeros) of `counter`. The caller has checked the secret, the counter and the digits.
def code_at(secret: Bytes, counter: Int, digits: Int, algorithm: Algorithm) -> String
  digest = mac(algorithm, secret, counter_bytes(counter))
  offset = digest.at(digest.size - 1).bit_and(15)
  value = (
    digest.at(offset)
      .bit_and(127)
      .shift_left(24)
      .bit_or(
        digest.at(offset + 1).shift_left(16).bit_or(digest.at(offset + 2).shift_left(8).bit_or(digest.at(offset + 3))),
      )
  )

  text = "#{value % modulus(digits)}"
  while text.length < digits
    text = "0#{text}"
  end

  text
end

## The counter in 8 bytes, big-endian (RFC 4226 §5.1).
def counter_bytes(counter: Int) -> Bytes
  out: List[Int] = []
  for shift in [56, 48, 40, 32, 24, 16, 8, 0]
    out = out.push(counter.shift_right(shift).bit_and(255))
  end

  Bytes.from_list(out).unwrap!
end

def modulus(digits: Int) -> Int
  out = 1
  for _step in 0...digits
    out = out * 10
  end

  out
end

def mac(algorithm: Algorithm, secret: Bytes, data: Bytes) -> Bytes
  case algorithm
    Algorithm.SHA1 -> hmac_sha1(secret, data)
    Algorithm.SHA256 -> OpenSSL.HMAC.sha256(secret, data)
    Algorithm.SHA512 -> OpenSSL.HMAC.sha512(secret, data)
  end
end

## HMAC-SHA1 (RFC 2104) over the `Digest.sha1` builtin: a key longer than the 64-byte block is hashed first, the
## key is padded with zeros to the block, and the message is hashed under the key xor 0x36, then under xor 0x5c.
def hmac_sha1(secret: Bytes, data: Bytes) -> Bytes
  key = secret
  if key.size > 64
    key = OpenSSL.Digest.sha1(key)
  end

  ipad: List[Int] = []
  opad: List[Int] = []
  for i in 0...64
    byte = 0
    if i < key.size
      byte = key.at(i)
    end

    ipad = ipad.push(byte.bit_xor(54))
    opad = opad.push(byte.bit_xor(92))
  end

  inner = OpenSSL.Digest.sha1(Bytes.from_list(ipad + data.to_a).unwrap!)
  OpenSSL.Digest.sha1(Bytes.from_list(opad + inner.to_a).unwrap!)
end

## The text with the Base32 padding (`=`) taken off its end, as the `otpauth` secret parameter writes it. The
## public `secret_text` keeps the padding; only the URI drops it.
def unpadded(text: String) -> String
  bytes = text.bytes
  end_at = bytes.size
  while end_at > 0 and bytes.at(end_at - 1) == 61
    end_at = end_at - 1
  end

  String.from_bytes(bytes.take(end_at)).unwrap!
end

## Whether `value` is exactly `digits` ASCII digits.
def code_shape?(value: String, digits: Int) -> Bool
  return false if value.length != digits

  for byte in value.bytes
    return false if byte < 48 or byte > 57
  end

  true
end

## The text with every byte outside the unreserved set of RFC 3986 (§2.3) as `%XX`, uppercase: what an
## `otpauth://` label or parameter needs.
def percent_encode(text: String) -> String
  out: List[Int] = []
  for byte in text.bytes
    if unreserved?(byte)
      out = out.push(byte)
    else
      out = out.push(37)
      out = out.push(HEXDIGITS.at(byte.shift_right(4)))
      out = out.push(HEXDIGITS.at(byte.bit_and(15)))
    end
  end

  String.from_bytes(Bytes.from_list(out).unwrap!).unwrap!
end

def unreserved?(byte: Int) -> Bool
  (
    (byte >= 65 and byte <= 90) or
    (byte >= 97 and byte <= 122) or
    (byte >= 48 and byte <= 57) or
    byte == 45 or
    byte == 46 or
    byte == 95 or
    byte == 126
  )
end
