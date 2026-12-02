## BDD steps for webauthn.feature.

import BDD from "std/bdd"
import Authenticator from "fixtures/authenticator"
import Webauthn from "../src/webauthn"

def main() -> Void
  BDD.run([
    BDD.step("a relying party {string} at {string} named {string}", &given_rp),
    BDD.step("a software authenticator for {string}", &given_authenticator),
    BDD.step("a registered passkey for user {string} named {string}", &given_registered_passkey),
    BDD.step("I register a passkey for user {string} named {string}", &when_register),
    BDD.step("I register a passkey with authenticator RP id {string}", &when_register_wrong_rp_hash),
    BDD.step("I start registration for user {string} named {string}", &when_start_registration),
    BDD.step("I start registration with user id {string} for {string} named {string}", &when_start_with_uuid),
    BDD.step(
      "I start a second registration for user {string} excluding the registered passkey",
      &when_start_excluding,
    ),
    BDD.step("I authenticate with the registered passkey at counter {int}", &when_authenticate),
    BDD.step("I update the stored passkey from the authentication outcome", &when_update_passkey),
    BDD.step("I authenticate from origin {string}", &when_authenticate_wrong_origin),
    BDD.step("I authenticate with authenticator RP id {string}", &when_authenticate_wrong_rp_hash),
    BDD.step("I authenticate with a mismatched ceremony state", &when_authenticate_mismatched_state),
    BDD.step("I authenticate with a signature from a different key", &when_authenticate_wrong_key),
    BDD.step("I start authentication with no passkeys", &when_start_auth_empty),
    BDD.step(
      "I start registration for user {string} named {string} with resident key {string}",
      &when_start_with_resident_key,
    ),
    BDD.step("a registered discoverable passkey for user {string} named {string}", &given_discoverable_passkey),
    BDD.step("I start a discoverable authentication", &when_start_discoverable),
    BDD.step("I answer the discoverable authentication at counter {int}", &when_answer_discoverable),
    BDD.step(
      "I answer the discoverable authentication at counter {int} without a user handle",
      &when_answer_without_handle,
    ),
    BDD.step(
      "I answer the discoverable authentication at counter {int} from origin {string}",
      &when_answer_from_origin,
    ),
    BDD.step(
      "I answer the discoverable authentication at counter {int} without user verification",
      &when_answer_without_verification,
    ),
    BDD.step("I start an authentication with the registered passkey", &when_start_listed),
    BDD.step("I identify the discoverable assertion", &when_identify),
    BDD.step("I finish the discoverable authentication as the stored owner", &when_finish_as_stored_owner),
    BDD.step(
      "another user answers the discoverable authentication with the user handle of {string}",
      &when_other_claims_user,
    ),
    BDD.step("I finish the discoverable authentication as another user", &when_finish_as_other_user),
    BDD.step(
      "I finish the discoverable authentication with another registered passkey",
      &when_finish_with_other_passkey,
    ),
    BDD.step("registration succeeds and returns a passkey with a credential id", &then_registration_ok),
    BDD.step("authentication succeeds with the same credential id and user verification", &then_auth_ok),
    BDD.step("the registration options exclude the registered credential id", &then_excludes_cred),
    BDD.step("the registration options ask for resident key {string} and require it: {string}", &then_resident_key),
    BDD.step(
      "the authentication options allow no credential and ask for conditional mediation",
      &then_discoverable_options,
    ),
    BDD.step("the assertion names the registered user and credential id", &then_assertion_names_user),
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
KEY_USER_ID = "user_id"
KEY_USER_HANDLE = "user_handle"
KEY_STATE = "state"
KEY_ASSERTION = "assertion"
KEY_IDENTITY = "identity"

def cleanup(ctx: BDD.Context) -> Result[Void]
  case BDD.get(ctx, KEY_WORK_DIR)
    ok(v) ->
      dir = v.string.unwrap!
      if dir != ""
        _ = Path.remove(dir)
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

def finish_auth_result(ctx: BDD.Context, rp: Webauthn.RelyingParty, resp: String, state_json: String) -> BDD.Context
  case Webauthn.finish_authentication(rp, resp, state_json)
    error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
    ok(outcome) -> BDD.set(ctx, KEY_OUTCOME, JSON.from(JSON.encode(outcome)))
  end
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

def run_register(
  ctx: BDD.Context,
  user_name: String,
  display_name: String,
  rp_id_override: Optional[String],
) -> BDD.Context
  rp = get_rp(ctx)
  cred = get_cred(ctx)
  case Webauthn.start_registration(rp, OpenSSL.Random.uuid(), user_name, display_name)
    error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
    ok(start) ->
      case Authenticator.register(cred, start.options_json, rp_id_override)
        error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
        ok(resp) ->
          case Webauthn.finish_registration(rp, resp, start.state_json)
            error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
            ok(passkey) ->
              cred_id = Webauthn.credential_id(passkey).unwrap!
              c1 = BDD.set(ctx, KEY_PASSKEY, JSON.from(passkey))
              BDD.set(c1, KEY_CRED_ID, JSON.from(cred_id))
          end
      end
  end
end

def when_register(ctx: BDD.Context, args: List[String]) -> BDD.Context = run_register(ctx, args[0], args[1], none)

def when_register_wrong_rp_hash(ctx: BDD.Context, args: List[String]) -> BDD.Context
  run_register(ctx, "alice", "Alice", some(args[0]))
end

def when_start_registration(ctx: BDD.Context, args: List[String]) -> BDD.Context
  rp = get_rp(ctx)
  case Webauthn.start_registration(rp, OpenSSL.Random.uuid(), args[0], args[1])
    error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
    ok(start) -> BDD.set(ctx, KEY_OPTIONS, JSON.from(start.options_json))
  end
end

def when_start_with_uuid(ctx: BDD.Context, args: List[String]) -> BDD.Context
  rp = get_rp(ctx)
  case Webauthn.start_registration(rp, args[0], args[1], args[2])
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

def when_authenticate(ctx: BDD.Context, args: List[String]) -> BDD.Context
  rp = get_rp(ctx)
  cred = get_cred(ctx)
  work_dir = BDD.get(ctx, KEY_WORK_DIR).unwrap!.string.unwrap!
  passkey = BDD.get(ctx, KEY_PASSKEY).unwrap!.string.unwrap!
  counter = args[0].to_i!
  case Webauthn.start_authentication(rp, [passkey])
    error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
    ok(start) ->
      case Authenticator.authenticate(cred, start.options_json, counter, work_dir)
        error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
        ok(resp) -> finish_auth_result(ctx, rp, resp, start.state_json)
      end
  end
end

def when_update_passkey(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  passkey = BDD.get(ctx, KEY_PASSKEY).unwrap!.string.unwrap!
  raw = BDD.get(ctx, KEY_OUTCOME).unwrap!.string.unwrap!
  outcome = JSON.decode(raw, Webauthn.AuthenticationOutcome).unwrap!
  updated = Webauthn.update_passkey(passkey, outcome).unwrap!
  BDD.set(ctx, KEY_PASSKEY, JSON.from(updated))
end

def when_authenticate_wrong_origin(ctx: BDD.Context, args: List[String]) -> BDD.Context
  rp = get_rp(ctx)
  base_cred = get_cred(ctx)
  wrong_cred = Authenticator.Credential(
    key_pem_path: base_cred.key_pem_path,
    cred_id_b64: base_cred.cred_id_b64,
    x_b64: base_cred.x_b64,
    y_b64: base_cred.y_b64,
    origin: args[0],
  )

  work_dir = BDD.get(ctx, KEY_WORK_DIR).unwrap!.string.unwrap!
  passkey = BDD.get(ctx, KEY_PASSKEY).unwrap!.string.unwrap!
  start = Webauthn.start_authentication(rp, [passkey]).unwrap!
  case Authenticator.authenticate(wrong_cred, start.options_json, 1, work_dir)
    error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
    ok(resp) -> finish_auth_result(ctx, rp, resp, start.state_json)
  end
end

def when_authenticate_wrong_rp_hash(ctx: BDD.Context, args: List[String]) -> BDD.Context
  rp = get_rp(ctx)
  cred = get_cred(ctx)
  work_dir = BDD.get(ctx, KEY_WORK_DIR).unwrap!.string.unwrap!
  passkey = BDD.get(ctx, KEY_PASSKEY).unwrap!.string.unwrap!
  start = Webauthn.start_authentication(rp, [passkey]).unwrap!
  case Authenticator.authenticate(cred, start.options_json, 1, work_dir, some(args[0]))
    error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
    ok(resp) -> finish_auth_result(ctx, rp, resp, start.state_json)
  end
end

def when_authenticate_mismatched_state(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  rp = get_rp(ctx)
  cred = get_cred(ctx)
  work_dir = BDD.get(ctx, KEY_WORK_DIR).unwrap!.string.unwrap!
  passkey = BDD.get(ctx, KEY_PASSKEY).unwrap!.string.unwrap!
  start_one = Webauthn.start_authentication(rp, [passkey]).unwrap!
  start_two = Webauthn.start_authentication(rp, [passkey]).unwrap!
  case Authenticator.authenticate(cred, start_one.options_json, 1, work_dir)
    error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
    ok(resp) -> finish_auth_result(ctx, rp, resp, start_two.state_json)
  end
end

def when_authenticate_wrong_key(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  rp = get_rp(ctx)
  cred = get_cred(ctx)
  work_dir = BDD.get(ctx, KEY_WORK_DIR).unwrap!.string.unwrap!
  other_dir = "#{work_dir}/other"
  Dir.mkdir_private(other_dir).unwrap!
  other_cred = Authenticator.create(other_dir, rp.origin).unwrap!
  passkey = BDD.get(ctx, KEY_PASSKEY).unwrap!.string.unwrap!
  start = Webauthn.start_authentication(rp, [passkey]).unwrap!
  res = Authenticator.authenticate(cred, start.options_json, 1, work_dir, none, some(other_cred.key_pem_path))
  case res
    error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
    ok(resp) -> finish_auth_result(ctx, rp, resp, start.state_json)
  end
end

def when_start_auth_empty(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  rp = get_rp(ctx)
  case Webauthn.start_authentication(rp, [])
    error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
    ok(start) -> BDD.set(ctx, KEY_OPTIONS, JSON.from(start.options_json))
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

def text(ctx: BDD.Context, key: String) -> String = BDD.get(ctx, key).unwrap!.string.unwrap!

def resident_key_named(name: String) -> Optional[Webauthn.ResidentKey]
  case name
    "discouraged" -> some(Webauthn.ResidentKey.Discouraged)
    "preferred" -> some(Webauthn.ResidentKey.Preferred)
    "required" -> some(Webauthn.ResidentKey.Required)
    _ -> none
  end
end

def when_start_with_resident_key(ctx: BDD.Context, args: List[String]) -> BDD.Context
  rp = get_rp(ctx)
  user_id = OpenSSL.Random.uuid()
  start = case resident_key_named(args[2])
    some(rk) -> Webauthn.start_registration(rp, user_id, args[0], args[1], resident_key: rk).unwrap!
    none -> Webauthn.start_registration(rp, user_id, args[0], args[1]).unwrap!
  end

  BDD.set(ctx, KEY_OPTIONS, JSON.from(start.options_json))
end

## Registers a resident passkey for a fresh user id with `cred`; returns the user id, the user handle the options
## carry (base64url) and the passkey.
def register_discoverable(rp: Webauthn.RelyingParty, cred: Authenticator.Credential, name: String) -> List[String]
  user_id = OpenSSL.Random.uuid()
  start = Webauthn.start_registration(rp, user_id, name, name, resident_key: Webauthn.ResidentKey.Required).unwrap!
  handle = JSON.parse(start.options_json).unwrap!.get("publicKey").unwrap!.get("user").unwrap!.get("id").unwrap!
  resp = Authenticator.register(cred, start.options_json).unwrap!
  passkey = Webauthn.finish_registration(rp, resp, start.state_json).unwrap!
  [user_id, handle.string.unwrap!, passkey]
end

def given_discoverable_passkey(ctx: BDD.Context, args: List[String]) -> BDD.Context
  registered = register_discoverable(get_rp(ctx), get_cred(ctx), args[0])
  c1 = BDD.set(ctx, KEY_USER_ID, JSON.from(registered[0]))
  c2 = BDD.set(c1, KEY_USER_HANDLE, JSON.from(registered[1]))
  c3 = BDD.set(c2, KEY_PASSKEY, JSON.from(registered[2]))
  BDD.set(c3, KEY_CRED_ID, JSON.from(Webauthn.credential_id(registered[2]).unwrap!))
end

def when_start_discoverable(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  start = Webauthn.start_discoverable_authentication(get_rp(ctx)).unwrap!
  c1 = BDD.set(ctx, KEY_OPTIONS, JSON.from(start.options_json))
  BDD.set(c1, KEY_STATE, JSON.from(start.state_json))
end

def answer(
  ctx: BDD.Context,
  cred: Authenticator.Credential,
  counter: Int,
  handle: Optional[String],
  verified: Bool = true,
) -> BDD.Context
  work_dir = text(ctx, KEY_WORK_DIR)
  options = text(ctx, KEY_OPTIONS)
  resp = Authenticator.authenticate(cred, options, counter, work_dir, none, none, handle, verified).unwrap!
  BDD.set(ctx, KEY_ASSERTION, JSON.from(resp))
end

def when_answer_discoverable(ctx: BDD.Context, args: List[String]) -> BDD.Context
  answer(ctx, get_cred(ctx), args[0].to_i!, some(text(ctx, KEY_USER_HANDLE)))
end

def when_answer_without_handle(ctx: BDD.Context, args: List[String]) -> BDD.Context
  answer(ctx, get_cred(ctx), args[0].to_i!, none)
end

def when_answer_from_origin(ctx: BDD.Context, args: List[String]) -> BDD.Context
  base = get_cred(ctx)
  cred = Authenticator.Credential(
    key_pem_path: base.key_pem_path,
    cred_id_b64: base.cred_id_b64,
    x_b64: base.x_b64,
    y_b64: base.y_b64,
    origin: args[1],
  )

  answer(ctx, cred, args[0].to_i!, some(text(ctx, KEY_USER_HANDLE)))
end

def when_answer_without_verification(ctx: BDD.Context, args: List[String]) -> BDD.Context
  answer(ctx, get_cred(ctx), args[0].to_i!, some(text(ctx, KEY_USER_HANDLE)), false)
end

## The state of a ceremony with a list of passkeys, kept where a discoverable one would be.
def when_start_listed(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  start = Webauthn.start_authentication(get_rp(ctx), [text(ctx, KEY_PASSKEY)]).unwrap!
  BDD.set(ctx, KEY_STATE, JSON.from(start.state_json))
end

def when_identify(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  case Webauthn.identify_discoverable_authentication(text(ctx, KEY_ASSERTION))
    error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
    ok(identity) -> BDD.set(ctx, KEY_IDENTITY, JSON.from(JSON.encode(identity)))
  end
end

def finish_discoverable(ctx: BDD.Context, user_id: String, passkey: String) -> BDD.Context
  case Webauthn.finish_discoverable_authentication(
    get_rp(ctx),
    text(ctx, KEY_ASSERTION),
    text(ctx, KEY_STATE),
    user_id,
    passkey,
  )
    error(e) -> BDD.set(ctx, KEY_ERROR, JSON.from(e.message))
    ok(outcome) -> BDD.set(ctx, KEY_OUTCOME, JSON.from(JSON.encode(outcome)))
  end
end

## As an app does: the user id is the stored owner of the passkey, never the one the assertion claims.
def when_finish_as_stored_owner(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  finish_discoverable(ctx, text(ctx, KEY_USER_ID), text(ctx, KEY_PASSKEY))
end

## Bob answers with his own key and Alice's user handle; the app finds Bob's passkey and passes Bob's stored id.
def when_other_claims_user(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  rp = get_rp(ctx)
  other_dir = "#{text(ctx, KEY_WORK_DIR)}/bob"
  Dir.mkdir_private(other_dir).unwrap!
  bob_cred = Authenticator.create(other_dir, rp.origin).unwrap!
  bob = register_discoverable(rp, bob_cred, "bob")
  forged = answer(ctx, bob_cred, 1, some(text(ctx, KEY_USER_HANDLE)))
  finish_discoverable(forged, bob[0], bob[2])
end

def when_finish_as_other_user(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  finish_discoverable(ctx, OpenSSL.Random.uuid(), text(ctx, KEY_PASSKEY))
end

def when_finish_with_other_passkey(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  rp = get_rp(ctx)
  other_dir = "#{text(ctx, KEY_WORK_DIR)}/bob"
  Dir.mkdir_private(other_dir).unwrap!
  other = register_discoverable(rp, Authenticator.create(other_dir, rp.origin).unwrap!, "bob")
  finish_discoverable(ctx, text(ctx, KEY_USER_ID), other[2])
end

def then_resident_key(ctx: BDD.Context, args: List[String]) -> BDD.Context
  root = JSON.parse(text(ctx, KEY_OPTIONS)).unwrap!
  selection = root.get("publicKey").unwrap!.get("authenticatorSelection").unwrap!
  c1 = BDD.assert(ctx, selection.get("residentKey").unwrap!.string.unwrap! == args[0], "residentKey mismatch")
  required = selection.get("requireResidentKey").unwrap!.bool.unwrap!
  BDD.assert(c1, required == (args[1] == "true"), "requireResidentKey mismatch")
end

def then_discoverable_options(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  root = JSON.parse(text(ctx, KEY_OPTIONS)).unwrap!
  allowed = case root.get("publicKey").unwrap!.get("allowCredentials")
    ok(list) -> list.list.unwrap!.length
    error(_e) -> 0
  end

  c1 = BDD.assert(ctx, allowed == 0, "expected no allowed credentials")
  BDD.assert(c1, root.get("mediation").unwrap!.string.unwrap! == "conditional", "expected conditional mediation")
end

def then_assertion_names_user(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  identity = Webauthn.identify_discoverable_authentication(text(ctx, KEY_ASSERTION)).unwrap!
  c1 = BDD.assert(ctx, identity.claimed_user_id == text(ctx, KEY_USER_ID), "user_id mismatch")
  BDD.assert(c1, identity.credential_id == text(ctx, KEY_CRED_ID), "credential_id mismatch")
end
