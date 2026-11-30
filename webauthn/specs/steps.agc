## BDD steps for webauthn.feature.

import BDD from "std/bdd"
import Authenticator from "fixtures/authenticator"
import Webauthn from "../webauthn"

def main() -> Void
  BDD.run([
    BDD.step("a relying party {string} at {string} named {string}", &given_rp),
    BDD.step("a software authenticator for {string}", &given_authenticator),
    BDD.step("a registered passkey for user {string} named {string}", &given_registered_passkey),
    BDD.step("I register a passkey for user {string} named {string}", &when_register),
    BDD.step("I start registration for user {string} named {string}", &when_start_registration),
    BDD.step(
      "I start a second registration for user {string} excluding the registered passkey",
      &when_start_excluding,
    ),
    BDD.step("I authenticate with the registered passkey", &when_authenticate),
    BDD.step("I authenticate with a mismatched ceremony state", &when_authenticate_mismatched_state),
    BDD.step("I authenticate with a tampered signature", &when_authenticate_tampered_sig),
    BDD.step("registration succeeds and returns a passkey with a credential id", &then_registration_ok),
    BDD.step("authentication succeeds with the same credential id and user verification", &then_auth_ok),
    BDD.step("the registration options exclude the registered credential id", &then_excludes_cred),
    BDD.step("the ceremony fails", &then_ceremony_failed),
  ])
end

private

KEY_RP_ID = "rp_id"
KEY_RP_ORIGIN = "rp_origin"
KEY_RP_NAME = "rp_name"
KEY_WORK_DIR = "work_dir"
KEY_CRED_JSON = "cred_json"
KEY_PASSKEY = "passkey"
KEY_CRED_ID = "cred_id"
KEY_OPTIONS = "options"
KEY_OUTCOME = "outcome"
KEY_ERROR = "error"

def cleanup(ctx: BDD.Context) -> Result[Void]
  case BDD.get(ctx, KEY_WORK_DIR)
    ok(v) ->
      dir = v.string.unwrap!
      if dir != ""
        case Dir.list(dir)
          ok(entries) ->
            for name in entries
              _ = Path.remove("#{dir}/#{name}")
            end

            _ = Path.remove(dir)
          error(_e) -> _ = ok()
        end
      end

      ok()
    error(_e) -> ok()
  end
end

def get_rp(ctx: BDD.Context) -> Webauthn.RelyingParty
  Webauthn.RelyingParty(
    id: BDD.get(ctx, KEY_RP_ID).unwrap!.string.unwrap!,
    origin: BDD.get(ctx, KEY_RP_ORIGIN).unwrap!.string.unwrap!,
    name: BDD.get(ctx, KEY_RP_NAME).unwrap!.string.unwrap!,
  )
end

def get_cred(ctx: BDD.Context) -> Authenticator.Credential
  raw = BDD.get(ctx, KEY_CRED_JSON).unwrap!.string.unwrap!
  JSON.decode(raw, Authenticator.Credential).unwrap!
end

def given_rp(ctx: BDD.Context, args: List[String]) -> BDD.Context
  c1 = BDD.set(ctx, KEY_RP_ID, JSON.from(args[0]))
  c2 = BDD.set(c1, KEY_RP_ORIGIN, JSON.from(args[1]))
  BDD.set(c2, KEY_RP_NAME, JSON.from(args[2]))
end

def given_authenticator(ctx: BDD.Context, args: List[String]) -> BDD.Context
  work_dir = "/tmp/webauthn_spec_#{OpenSSL.Random.hex(8)}"
  Dir.mkdir_private(work_dir).unwrap!
  cred = Authenticator.create(work_dir, args[0]).unwrap!
  c1 = BDD.set(ctx, KEY_WORK_DIR, JSON.from(work_dir))
  c2 = BDD.set(c1, KEY_CRED_JSON, JSON.from(JSON.encode(cred)))
  BDD.after(c2, &cleanup)
end

def given_registered_passkey(ctx: BDD.Context, args: List[String]) -> BDD.Context
  rp = get_rp(ctx)
  cred = get_cred(ctx)
  start = Webauthn.start_registration(rp, OpenSSL.Random.uuid(), args[0], args[1]).unwrap!
  resp = Authenticator.register(cred, start.options_json).unwrap!
  passkey = Webauthn.finish_registration(rp, resp, start.state_json).unwrap!
  cred_id = Webauthn.credential_id(passkey).unwrap!
  c1 = BDD.set(ctx, KEY_PASSKEY, JSON.from(passkey))
  BDD.set(c1, KEY_CRED_ID, JSON.from(cred_id))
end

def when_register(ctx: BDD.Context, args: List[String]) -> BDD.Context
  rp = get_rp(ctx)
  cred = get_cred(ctx)
  case Webauthn.start_registration(rp, OpenSSL.Random.uuid(), args[0], args[1])
    error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
    ok(start) ->
      resp = Authenticator.register(cred, start.options_json).unwrap!
      case Webauthn.finish_registration(rp, resp, start.state_json)
        error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
        ok(passkey) ->
          cred_id = Webauthn.credential_id(passkey).unwrap!
          c1 = BDD.set(ctx, KEY_PASSKEY, JSON.from(passkey))
          BDD.set(c1, KEY_CRED_ID, JSON.from(cred_id))
      end
  end
end

def when_start_registration(ctx: BDD.Context, args: List[String]) -> BDD.Context
  rp = get_rp(ctx)
  case Webauthn.start_registration(rp, OpenSSL.Random.uuid(), args[0], args[1])
    error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
    ok(start) -> BDD.set(ctx, KEY_OPTIONS, JSON.from(start.options_json))
  end
end

def when_start_excluding(ctx: BDD.Context, args: List[String]) -> BDD.Context
  rp = get_rp(ctx)
  passkey = BDD.get(ctx, KEY_PASSKEY).unwrap!.string.unwrap!
  start = Webauthn.start_registration(rp, OpenSSL.Random.uuid(), args[0], args[0], [passkey]).unwrap!
  BDD.set(ctx, KEY_OPTIONS, JSON.from(start.options_json))
end

def when_authenticate(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  rp = get_rp(ctx)
  cred = get_cred(ctx)
  work_dir = BDD.get(ctx, KEY_WORK_DIR).unwrap!.string.unwrap!
  passkey = BDD.get(ctx, KEY_PASSKEY).unwrap!.string.unwrap!
  start = Webauthn.start_authentication(rp, [passkey]).unwrap!
  resp = Authenticator.authenticate(cred, start.options_json, 1, work_dir).unwrap!
  case Webauthn.finish_authentication(rp, resp, start.state_json)
    error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
    ok(outcome) -> BDD.set(ctx, KEY_OUTCOME, JSON.from(JSON.encode(outcome)))
  end
end

def when_authenticate_mismatched_state(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  rp = get_rp(ctx)
  cred = get_cred(ctx)
  work_dir = BDD.get(ctx, KEY_WORK_DIR).unwrap!.string.unwrap!
  passkey = BDD.get(ctx, KEY_PASSKEY).unwrap!.string.unwrap!
  start_one = Webauthn.start_authentication(rp, [passkey]).unwrap!
  start_two = Webauthn.start_authentication(rp, [passkey]).unwrap!
  resp = Authenticator.authenticate(cred, start_one.options_json, 1, work_dir).unwrap!
  case Webauthn.finish_authentication(rp, resp, start_two.state_json)
    error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
    ok(outcome) -> BDD.set(ctx, KEY_OUTCOME, JSON.from(JSON.encode(outcome)))
  end
end

def when_authenticate_tampered_sig(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  rp = get_rp(ctx)
  cred = get_cred(ctx)
  work_dir = BDD.get(ctx, KEY_WORK_DIR).unwrap!.string.unwrap!
  passkey = BDD.get(ctx, KEY_PASSKEY).unwrap!.string.unwrap!
  start = Webauthn.start_authentication(rp, [passkey]).unwrap!
  resp = Authenticator.authenticate(cred, start.options_json, 1, work_dir).unwrap!
  root = JSON.parse(resp).unwrap!
  sig = root.get("response").unwrap!.get("signature").unwrap!.string.unwrap!
  prefix = case sig.start_with?("A")
    true -> "B"
    _ -> "A"
  end

  bad_sig = prefix + sig.slice(1, sig.length - 1)
  bad_resp = resp.replace(sig, bad_sig)
  case Webauthn.finish_authentication(rp, bad_resp, start.state_json)
    error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
    ok(outcome) -> BDD.set(ctx, KEY_OUTCOME, JSON.from(JSON.encode(outcome)))
  end
end

def assert_no_error(ctx: BDD.Context) -> BDD.Context
  case BDD.get(ctx, KEY_ERROR)
    ok(v) -> BDD.assert(ctx, false, "unexpected error: #{v.string.unwrap!}")
    error(_e) -> ctx
  end
end

def then_registration_ok(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  c1 = assert_no_error(ctx)
  passkey = BDD.get(c1, KEY_PASSKEY).unwrap!.string.unwrap!
  cred_id = BDD.get(c1, KEY_CRED_ID).unwrap!.string.unwrap!
  c2 = BDD.assert(c1, not passkey.empty?, "passkey should not be empty")
  BDD.assert(c2, not cred_id.empty?, "credential_id should not be empty")
end

def then_auth_ok(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  c1 = assert_no_error(ctx)
  expected_id = BDD.get(c1, KEY_CRED_ID).unwrap!.string.unwrap!
  raw = BDD.get(c1, KEY_OUTCOME).unwrap!.string.unwrap!
  outcome = JSON.decode(raw, Webauthn.AuthenticationOutcome).unwrap!
  c2 = BDD.assert(c1, outcome.credential_id == expected_id, "credential_id mismatch")
  c3 = BDD.assert(c2, outcome.user_verified, "expected user_verified")
  BDD.assert(c3, outcome.counter == 1, "expected counter 1")
end

def then_excludes_cred(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  expected_id = BDD.get(ctx, KEY_CRED_ID).unwrap!.string.unwrap!
  opts = BDD.get(ctx, KEY_OPTIONS).unwrap!.string.unwrap!
  root = JSON.parse(opts).unwrap!
  excludes = root.get("publicKey").unwrap!.get("excludeCredentials").unwrap!.list.unwrap!
  c1 = BDD.assert(ctx, excludes.length == 1, "expected one excluded credential")
  BDD.assert(c1, excludes[0].get("id").unwrap!.string.unwrap! == expected_id, "excluded id mismatch")
end

def then_ceremony_failed(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  BDD.assert(ctx, BDD.get(ctx, KEY_ERROR).ok?, "expected ceremony to fail")
end
