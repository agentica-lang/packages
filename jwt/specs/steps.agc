## The steps of `jwt.feature`. The package runs in the step itself; the peer (`fixtures/jwt_peer.py`) is a program that
## a step runs for its answer. The keys and the rules of a scenario are kept as JSON and built at each decode.

import BDD from "std/bdd"
import Jwt from "../src/jwt"

def main() -> Void
  BDD.run([
    BDD.step("the HS256 key of RFC 7515 A.1", &rfc_key),
    BDD.step("the token of RFC 7515 A.1", &rfc_token),
    BDD.step("an {string} key {string}", &add_key),
    BDD.step("the rules allow a leeway of {int} seconds", &rule_leeway),
    BDD.step("the rules allow at most {int} bytes", &rule_max_bytes),
    BDD.step("the rules do not require exp", &rule_no_exp),
    BDD.step("the rules want the issuer {string}", &rule_issuer),
    BDD.step("the rules want the audience {string}", &rule_audience),
    BDD.step("the rules want the typ {string}", &rule_typ),
    BDD.step("the package signs {string} with the key {string}", &package_signs),
    BDD.step("the package signs {string} with the key {string} and typ {string}", &package_signs_typ),
    BDD.step("the package signs claims with {int} bytes of padding with the key {string}", &package_signs_padded),
    BDD.step("the peer signs the header {string} and the claims {string} with the key {string}", &peer_signs),
    BDD.step("the token is changed: a new first signature letter", &change_signature_letter),
    BDD.step("the token is changed: another payload", &change_payload),
    BDD.step("the token is changed: an empty signature", &change_empty_signature),
    BDD.step("the token is changed: padding on the signature", &change_pad_signature),
    BDD.step("the token is changed: a spare bit set in the signature", &change_spare_bit),
    BDD.step("the token is changed: padding on the header", &change_pad_header),
    BDD.step("the token is changed: a standard base64 header", &change_standard_header),
    BDD.step("the token is changed: no signature part", &change_two_parts),
    BDD.step("the token is changed: a fourth part", &change_four_parts),
    BDD.step("the token is changed: a space at the end", &change_space),
    BDD.step("I decode it at {int} ms", &decode_at),
    BDD.step("it is accepted with the claim {string} as {string}", &accepted_with),
    BDD.step("it is refused as {string}", &refused_as),
    BDD.step("the outcome is {string}", &outcome_is),
    BDD.step("the peer accepts it as {string} with the key {string}", &peer_accepts),
    BDD.step("the peer refuses it as {string} with the key {string}", &peer_refuses),
    BDD.step("a {string} key of {int} bytes is {string}", &key_of_size),
  ])
end

private

PEER = "specs/fixtures/jwt_peer.py"
PEER_MS = 30_000
KEYS = "keys"
RULES = "rules"
TOKEN = "token"
OUTCOME = "outcome"
CLAIMS = "claims"
ACCEPTED = "accepted"
RFC_KID = "rfc 7515"
URL_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
# RFC 7515 A.1: the `k` of the JWK, and the token (its header and payload hold CR LF, so they are written verbatim).
RFC_SECRET = "AyM1SysPpbyDfgZld3umj1qzKObwVMkoqQ-EstJQLr_T-1qS0gZH75aKtMN3Yj0iPS4hcgUuTwjAzZr1Z9CAow"
RFC_TOKEN = (
  "eyJ0eXAiOiJKV1QiLA0KICJhbGciOiJIUzI1NiJ9" +
  ".eyJpc3MiOiJqb2UiLA0KICJleHAiOjEzMDA4MTkzODAsDQogImh0dHA6Ly9leGFtcGxlLmNvbS9pc19yb290Ijp0cnVlfQ" +
  ".dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
)

struct KeySpec
  alg: String
  kid: String
end

def rfc_key(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  BDD.set(ctx, KEYS, JSON.from([KeySpec(alg: "HS256", kid: RFC_KID)]))
end

def rfc_token(ctx: BDD.Context, _args: List[String]) -> BDD.Context = BDD.set(ctx, TOKEN, JSON.from(RFC_TOKEN))

def add_key(ctx: BDD.Context, args: List[String]) -> BDD.Context
  BDD.set(ctx, KEYS, JSON.from(key_specs(ctx).push(KeySpec(alg: args[0], kid: args[1]))))
end

def rule_leeway(ctx: BDD.Context, args: List[String]) -> BDD.Context
  set_rule(ctx, "leeway_s", JSON.from(args[0].to_i!))
end

def rule_max_bytes(ctx: BDD.Context, args: List[String]) -> BDD.Context
  set_rule(ctx, "max_bytes", JSON.from(args[0].to_i!))
end

def rule_no_exp(ctx: BDD.Context, _args: List[String]) -> BDD.Context = set_rule(ctx, "require_exp", JSON.from(false))

def rule_issuer(ctx: BDD.Context, args: List[String]) -> BDD.Context = set_rule(ctx, "issuer", JSON.from(args[0]))

def rule_audience(ctx: BDD.Context, args: List[String]) -> BDD.Context = set_rule(ctx, "audience", JSON.from(args[0]))

def rule_typ(ctx: BDD.Context, args: List[String]) -> BDD.Context = set_rule(ctx, "typ", JSON.from(args[0]))

def package_signs(ctx: BDD.Context, args: List[String]) -> BDD.Context = sign_with(ctx, args[0], args[1], "JWT")

def package_signs_typ(ctx: BDD.Context, args: List[String]) -> BDD.Context = sign_with(ctx, args[0], args[1], args[2])

def package_signs_padded(ctx: BDD.Context, args: List[String]) -> BDD.Context
  claims = JSON.encode({"sub": "ana", "exp": "5000", "pad": "x" * args[0].to_i!})
  sign_with(ctx, claims.replace("\"5000\"", "5000"), args[1], "JWT")
end

def sign_with(ctx: BDD.Context, claims: String, kid: String, typ: String) -> BDD.Context
  token = Jwt.encode(JSON.parse(claims).unwrap!, key_named(ctx, kid), typ).unwrap!
  BDD.set(ctx, TOKEN, JSON.from(token))
end

def peer_signs(ctx: BDD.Context, args: List[String]) -> BDD.Context
  output = run_peer(["sign", args[0], args[1], Base64.urlsafe_encode64(secret_of(args[2]), false)])
  BDD.set(ctx, TOKEN, JSON.from(output.stdout.strip))
end

def change_signature_letter(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  parts = token_parts(ctx)
  first = "A"
  if parts[2].start_with?("A")
    first = "B"
  end

  set_parts(ctx, [parts[0], parts[1], first + parts[2].slice(1, parts[2].length - 1)])
end

def change_payload(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  parts = token_parts(ctx)
  other = Base64.urlsafe_encode64("{\"sub\":\"admin\",\"exp\":2000000000}".bytes, false)
  set_parts(ctx, [parts[0], other, parts[2]])
end

def change_empty_signature(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  parts = token_parts(ctx)
  set_parts(ctx, [parts[0], parts[1], ""])
end

def change_pad_signature(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  parts = token_parts(ctx)
  set_parts(ctx, [parts[0], parts[1], parts[2] + "="])
end

# The last letter of a 32-byte signature holds 2 bits of it and 4 spare bits, which must be zero; setting the lowest
# writes the same bytes as another text.
def change_spare_bit(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  parts = token_parts(ctx)
  last = parts[2].length - 1
  letter = URL_ALPHABET.at(URL_ALPHABET.index_of(parts[2].at(last)).unwrap! + 1)
  set_parts(ctx, [parts[0], parts[1], parts[2].slice(0, last) + letter])
end

def change_pad_header(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  parts = token_parts(ctx)
  set_parts(ctx, [Base64.urlsafe_encode64(Base64.urlsafe_decode64(parts[0]).unwrap!, true), parts[1], parts[2]])
end

# A header whose base64 has a `+` or `/`, which only the standard alphabet allows.
def change_standard_header(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  parts = token_parts(ctx)
  header = Base64.strict_encode64("{\"alg\":\"HS256\",\"kid\":\"k1\",\"x\":\"~~~\"}".bytes)
  set_parts(ctx, [header.replace("=", ""), parts[1], parts[2]])
end

def change_two_parts(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  parts = token_parts(ctx)
  set_parts(ctx, [parts[0], parts[1]])
end

def change_four_parts(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  set_parts(ctx, token_parts(ctx).push("e30"))
end

def change_space(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  BDD.set(ctx, TOKEN, JSON.from(text_of(ctx, TOKEN) + " "))
end

def decode_at(ctx: BDD.Context, args: List[String]) -> BDD.Context
  keys = key_specs(ctx).map { |spec| key_of(spec) }
  decoded = Jwt.decode(text_of(ctx, TOKEN), keys, args[0].to_i!, rules_of(ctx))
  case decoded
    ok(claims) -> BDD.set(BDD.set(ctx, OUTCOME, JSON.from(ACCEPTED)), CLAIMS, claims)
    error(e) -> BDD.set(ctx, OUTCOME, JSON.from(e.kind))
  end
end

def accepted_with(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = outcome_is(ctx, [ACCEPTED])
  claim = BDD.get(ctx, CLAIMS).unwrap!.get(args[0])
  BDD.assert(checked, claim == ok(JSON.from(args[1])), "the claim #{args[0]} is #{claim}")
end

def refused_as(ctx: BDD.Context, args: List[String]) -> BDD.Context = outcome_is(ctx, args)

def outcome_is(ctx: BDD.Context, args: List[String]) -> BDD.Context
  outcome = text_of(ctx, OUTCOME)
  BDD.assert(ctx, outcome == args[0], "the outcome is #{outcome}")
end

def peer_accepts(ctx: BDD.Context, args: List[String]) -> BDD.Context
  output = run_peer(["verify", args[0], Base64.urlsafe_encode64(secret_of(args[1]), false), text_of(ctx, TOKEN)])
  read = JSON.parse(output.stdout)
  wanted = JSON.parse("{\"sub\":\"ana\",\"exp\":2000000000}").unwrap!
  BDD.assert(ctx, read.ok? and read.unwrap! == wanted, "the peer said #{output.stdout}")
end

def peer_refuses(ctx: BDD.Context, args: List[String]) -> BDD.Context
  output = run_peer(["verify", args[0], Base64.urlsafe_encode64(secret_of(args[1]), false), text_of(ctx, TOKEN)])
  BDD.assert(ctx, output.stdout.strip == "refused", "the peer said #{output.stdout}")
end

def key_of_size(ctx: BDD.Context, args: List[String]) -> BDD.Context
  secret = Bytes.from_list(List.repeat(7, args[1].to_i!)).unwrap!
  made = make_key(args[0], secret, "")
  outcome = "refused"
  if made.ok?
    outcome = ACCEPTED
  end

  BDD.assert(ctx, outcome == args[2], "the key was #{outcome}: #{made.message}")
end

def run_peer(args: List[String]) -> Process.Output
  peer = Process.spawn_captured("python3", ["-I", PEER] + args, Process.Options(timeout_ms: PEER_MS)).unwrap!
  Process.output(peer, PEER_MS).unwrap!
end

def key_specs(ctx: BDD.Context) -> List[KeySpec]
  case BDD.get(ctx, KEYS)
    ok(keys) -> JSON.decode(keys, List[KeySpec]).unwrap!
    error(_) -> []
  end
end

def key_named(ctx: BDD.Context, kid: String) -> Jwt.Key
  key_of(key_specs(ctx).find { |spec| spec.kid == kid }.unwrap!)
end

def key_of(spec: KeySpec) -> Jwt.Key
  return make_key(spec.alg, secret_of(spec.kid), "").unwrap! if spec.kid == RFC_KID

  make_key(spec.alg, secret_of(spec.kid), spec.kid).unwrap!
end

def make_key(alg: String, secret: Bytes, kid: String) -> Result[Jwt.Key]
  return Jwt.hs256(secret, kid) if alg == "HS256"

  Jwt.hs512(secret, kid)
end

def secret_of(name: String) -> Bytes
  return Base64.urlsafe_decode64(RFC_SECRET).unwrap! if name == RFC_KID

  OpenSSL.Digest.sha512("jwt spec #{name}".bytes)
end

def set_rule(ctx: BDD.Context, name: String, value: JSON.Value) -> BDD.Context
  case BDD.get(ctx, RULES).unwrap_or(JSON.object({})).node
    JSON.Node.Object(fields) -> BDD.set(ctx, RULES, JSON.object(fields.put(name, value)))
    _ -> BDD.assert(ctx, false, "the rules are not an object")
  end
end

def rules_of(ctx: BDD.Context) -> Jwt.Rules
  rules = BDD.get(ctx, RULES).unwrap_or(JSON.object({}))
  defaults = Jwt.Rules()
  Jwt.Rules(
    issuer: optional_text(rules, "issuer"),
    audience: optional_text(rules, "audience"),
    typ: optional_text(rules, "typ"),
    leeway_s: rules.get("leeway_s").unwrap_or(JSON.from(defaults.leeway_s)).int.unwrap!,
    max_bytes: rules.get("max_bytes").unwrap_or(JSON.from(defaults.max_bytes)).int.unwrap!,
    require_exp: rules.get("require_exp").unwrap_or(JSON.from(defaults.require_exp)).bool.unwrap!,
  )
end

def optional_text(rules: JSON.Value, name: String) -> Optional[String]
  case rules.get(name)
    ok(value) -> some(value.string.unwrap!)
    error(_) -> none
  end
end

def token_parts(ctx: BDD.Context) -> List[String] = text_of(ctx, TOKEN).split(".")

def set_parts(ctx: BDD.Context, parts: List[String]) -> BDD.Context = BDD.set(ctx, TOKEN, JSON.from(parts.join(".")))

def text_of(ctx: BDD.Context, name: String) -> String = JSON.string(BDD.get(ctx, name).unwrap!).unwrap!
