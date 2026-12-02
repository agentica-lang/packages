## Passkey registration and authentication over webauthn-rs.

import Native from "native"

export Native.RelyingParty
export Native.RegistrationStart
export Native.AuthenticationStart
export Native.AuthenticationOutcome
export Native.DiscoverableIdentity
export Native.finish_registration
export Native.finish_authentication
export Native.start_discoverable_authentication
export Native.identify_discoverable_authentication
export Native.finish_discoverable_authentication
export Native.credential_id

## Whether the authenticator is asked to store the credential, so that it can be found without a user name
## (WebAuthn `residentKey`).
enum ResidentKey
  Discouraged
  Preferred
  Required
end

## Begins passkey registration for `user_id` (a UUID string), returning browser options JSON and server-side state JSON.
def start_registration(
  rp: Native.RelyingParty,
  user_id: String,
  user_name: String,
  display_name: String,
  exclude_passkeys: List[String] = [],
  resident_key: ResidentKey = ResidentKey.Discouraged,
) -> Result[Native.RegistrationStart]
  requirement = case resident_key
    ResidentKey.Discouraged -> "discouraged"
    ResidentKey.Preferred -> "preferred"
    ResidentKey.Required -> "required"
  end

  Native.start_registration(rp, user_id, user_name, display_name, JSON.encode(exclude_passkeys), requirement)
end

## Begins passkey authentication for `passkeys` (JSON strings from `finish_registration`).
def start_authentication(rp: Native.RelyingParty, passkeys: List[String]) -> Result[Native.AuthenticationStart]
  Native.start_authentication(rp, JSON.encode(passkeys))
end

## Updates a stored `passkey_json` string with the counter and backup flags from `outcome`.
def update_passkey(passkey_json: String, outcome: Native.AuthenticationOutcome) -> Result[String]
  Native.update_passkey(passkey_json, outcome.result_json)
end
