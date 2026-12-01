## JSON Web Tokens (RFC 7519) signed with HMAC: `encode` signs claims under a key, and `decode` checks a token against
## a list of keys and the `Rules`. The key decides the algorithm, never the token: `alg: none` and a token whose `alg`
## is not the one of its key are refused.

import Segments from "segments"

## The kinds of the errors of `decode`. A caller branches on these, never on the message.
MALFORMED = "jwt.malformed"
ALGORITHM = "jwt.algorithm"
KEY = "jwt.key"
SIGNATURE = "jwt.signature"
EXPIRED = "jwt.expired"
NOT_YET_VALID = "jwt.not_yet_valid"
CLAIM = "jwt.claim"

## The fewest bytes of an HS256 secret and of an HS512 secret: the size of the hash (RFC 7518 §3.2).
HS256_SECRET_BYTES = 32
HS512_SECRET_BYTES = 64

enum Algorithm
  HS256
  HS512
end

## A secret, the algorithm it signs with and its `kid`, all private so that no caller can pair a secret with another
## algorithm. The secret is held in a function, so a key cannot be printed, compared or encoded as JSON.
struct Key
  private

  algorithm: Algorithm
  kid: String
  mac: Fn[Bytes, Bytes]
end

## What `decode` checks besides the signature. `none` skips a check. The times are in seconds, as in the claims.
struct Rules
  issuer: Optional[String] = none
  ## Matches `aud` when it is this text or a list that holds it; with `none`, a token that has `aud` is refused.
  audience: Optional[String] = none
  ## The header `typ`, without case and with an optional `application/` in front (RFC 7515 §4.1.9).
  typ: Optional[String] = none
  ## The clock skew allowed for `exp`, `nbf` and `iat`.
  leeway_s: Int = 30
  max_bytes: Int = 8192
  require_exp: Bool = true
end

## A key that signs with HMAC-SHA256. A secret of fewer than `HS256_SECRET_BYTES` bytes is an `argument` error.
def hs256(secret: Bytes, kid: String = "") -> Result[Key]
  return short_secret(Algorithm.HS256, HS256_SECRET_BYTES) if secret.size < HS256_SECRET_BYTES

  ok(Key(algorithm: Algorithm.HS256, kid: kid, mac: ->(data) { OpenSSL.HMAC.sha256(secret, data) }))
end

## A key that signs with HMAC-SHA512. A secret of fewer than `HS512_SECRET_BYTES` bytes is an `argument` error.
def hs512(secret: Bytes, kid: String = "") -> Result[Key]
  return short_secret(Algorithm.HS512, HS512_SECRET_BYTES) if secret.size < HS512_SECRET_BYTES

  ok(Key(algorithm: Algorithm.HS512, kid: kid, mac: ->(data) { OpenSSL.HMAC.sha512(secret, data) }))
end

## The algorithm `key` signs with.
def algorithm(key: Key) -> Algorithm = key.algorithm

## The `kid` of `key`, which names it in the header of its tokens so that `decode` picks it among others; "" for none.
def kid(key: Key) -> String = key.kid

## The compact token of `claims` signed with `key`, with `typ` in the header ("" leaves it out). `claims` must be a
## JSON object, or it is an `argument` error.
def encode(claims: JSON.Value, key: Key, typ: String = "JWT") -> Result[String]
  case claims.node
    JSON.Node.Object(_) -> ok(sign(header_of(key, typ), claims, key))
    _ -> error("jwt: the claims must be a JSON object", kind: "argument")
  end
end

## The claims of `token` when one of `keys` signed it and it meets `rules` at `now_ms` (milliseconds since the epoch).
## The token's `kid` picks the key; a token with no `kid` takes the key with an empty `kid`. The payload is read only
## after the signature is checked. Each failure has one of the kinds above.
def decode(token: String, keys: List[Key], now_ms: Int, rules: Rules = Rules()) -> Result[JSON.Value]
  return error("jwt: leeway_s and max_bytes cannot be negative", kind: "argument") if bad_rules?(rules)

  return fail(MALFORMED, "the token has more than #{rules.max_bytes} bytes") if token.bytesize > rules.max_bytes

  parts = token.split(".")
  return fail(MALFORMED, "a token has three parts") if parts.size != 3

  header = try malformed(object_of(parts[0]), "the header")
  key = try key_for(header, keys)
  signature = try malformed(Segments.decode(parts[2]), "the signature")
  expected = key.mac("#{parts[0]}.#{parts[1]}".bytes)
  return fail(SIGNATURE, "the signature does not match") if not OpenSSL.HMAC.secure_compare(expected, signature)

  try check_typ(header, rules.typ)

  claims = try malformed(object_of(parts[1]), "the payload")
  try check_claims(claims, rules, now_ms.to_f / 1000.0)
  ok(JSON.object(claims))
end

private

APPLICATION = "application/"
ISS = "iss"
AUD = "aud"

def short_secret(algorithm: Algorithm, bytes: Int) -> Result[Key]
  error("jwt: an #{algorithm.name} secret needs at least #{bytes} bytes", kind: "argument")
end

def header_of(key: Key, typ: String) -> JSON.Value
  fields = {"alg": JSON.from(key.algorithm.name), "typ": JSON.from(typ), "kid": JSON.from(key.kid)}
  JSON.object(fields.select { |_name, value| value != JSON.from("") })
end

def sign(header: JSON.Value, claims: JSON.Value, key: Key) -> String
  input = "#{part(JSON.encode(header).bytes)}.#{part(JSON.encode(claims).bytes)}"
  "#{input}.#{part(key.mac(input.bytes))}"
end

def object_of(text: String) -> Result[Map[String, JSON.Value]]
  bytes = try Segments.decode(text)
  Segments.object(bytes)
end

def part(bytes: Bytes) -> String = Base64.urlsafe_encode64(bytes, false)

def fail[T](kind: String, message: String) -> Result[T] = error("jwt: #{message}", kind: kind)

def malformed[T](result: Result[T], what: String) -> Result[T]
  case result
    ok(value) -> ok(value)
    error(e) -> fail(MALFORMED, "#{what} is not valid: #{e.message}")
  end
end

def bad_rules?(rules: Rules) -> Bool = rules.leeway_s < 0 or rules.max_bytes < 0

# The key comes from the list the caller trusts, picked by `kid` alone (a token with no `kid` takes the key with none);
# the header's `alg` must then be the key's own, so a token cannot choose `none` or move a key to another algorithm.
# The message names neither the key's algorithm nor its kid, as it may reach whoever sent the token.
def key_for(header: Map[String, JSON.Value], keys: List[Key]) -> Result[Key]
  return fail(MALFORMED, "the header has `crit`, which no extension here understands") if header.key?("crit")

  kid = try header_text(header, "kid", "")
  alg = try header_text(header, "alg", "")
  picked = keys.select { |key| key.kid == kid }
  return fail(KEY, "no key has the kid of the token") if picked.empty?

  return fail(KEY, "two keys have the kid of the token") if picked.size > 1

  key = picked[0]
  return fail(ALGORITHM, "the token's alg is not the one of its key") if alg != key.algorithm.name

  ok(key)
end

def header_text(header: Map[String, JSON.Value], name: String, missing: String) -> Result[String]
  case header.get(name)
    some(value) -> malformed(value.string, "the header `#{name}`")
    none -> ok(missing)
  end
end

def check_typ(header: Map[String, JSON.Value], wanted: Optional[String]) -> Result[Void]
  case wanted
    some(typ) ->
      given = try header_text(header, "typ", "")
      return fail(CLAIM, "the header typ is not the expected one") if media_type(given) != media_type(typ)

      ok()
    none -> ok()
  end
end

# RFC 7515 §4.1.9: `application/` may be left out only when the rest has no other `/`.
def media_type(text: String) -> String
  lower = text.downcase
  return lower if not lower.start_with?(APPLICATION)

  rest = lower.slice(APPLICATION.length, lower.length - APPLICATION.length)
  return lower if rest.include?("/")

  rest
end

def check_claims(claims: Map[String, JSON.Value], rules: Rules, now_s: Float) -> Result[Void]
  leeway = rules.leeway_s.to_f
  exp = try time_claim(claims, "exp")
  return fail(CLAIM, "the token has no exp") if rules.require_exp and exp.none?

  return fail(EXPIRED, "the token has expired") if exp.some? and now_s >= exp.unwrap! + leeway

  nbf = try time_claim(claims, "nbf")
  return fail(NOT_YET_VALID, "the token is not valid yet (nbf)") if nbf.some? and nbf.unwrap! > now_s + leeway

  iat = try time_claim(claims, "iat")
  return fail(NOT_YET_VALID, "the token was issued in the future (iat)") if iat.some? and iat.unwrap! > now_s + leeway

  try check_issuer(claims, rules.issuer)
  check_audience(claims, rules.audience)
end

# A NumericDate (RFC 7519 §2) is an Int or a Float of seconds; an integer too large for an Int is refused, not rounded.
def time_claim(claims: Map[String, JSON.Value], name: String) -> Result[Optional[Float]]
  case claims.get(name)
    some(value) -> seconds_of(value, name)
    none -> ok(none)
  end
end

def seconds_of(value: JSON.Value, name: String) -> Result[Optional[Float]]
  case value.node
    JSON.Node.Int(seconds) -> ok(some(seconds.to_f))
    JSON.Node.Float(seconds) -> ok(some(seconds))
    _ -> fail(CLAIM, "#{name} is not a number of seconds")
  end
end

def check_issuer(claims: Map[String, JSON.Value], wanted: Optional[String]) -> Result[Void]
  case wanted
    some(issuer) ->
      given = claims.get(ISS)
      if not given.some? or given.unwrap!.string != ok(issuer)
        return fail(CLAIM, "the token's iss is not the expected one")
      end

      ok()
    none -> ok()
  end
end

def check_audience(claims: Map[String, JSON.Value], wanted: Optional[String]) -> Result[Void]
  case wanted
    some(audience) ->
      if not audiences(claims).include?(audience)
        return fail(CLAIM, "the token's aud does not name the expected audience")
      end

      ok()
    none ->
      # RFC 7519 §4.1.3: a reader that does not find itself in `aud` refuses the token, so a token made for another
      # audience is not taken by a reader that names none.
      return fail(CLAIM, "the token has an aud and the rules name no audience") if claims.key?(AUD)

      ok()
  end
end

def audiences(claims: Map[String, JSON.Value]) -> List[String]
  case claims.get(AUD, JSON.null()).node
    JSON.Node.String(one) -> [one]
    JSON.Node.Array(items) -> items.select { |item| item.string.ok? }.map { |item| item.string.unwrap! }
    _ -> []
  end
end
