## Passkey registration and authentication over webauthn-rs.

import Native from "src/native"

export Native.RelyingParty
export Native.RegistrationStart
export Native.AuthenticationStart
export Native.AuthenticationOutcome
export Native.finish_registration
export Native.finish_authentication
export Native.credential_id

## Begins passkey registration for `user_id` (a UUID string), returning browser options JSON and server-side state JSON.
def start_registration(
  rp: Native.RelyingParty,
  user_id: String,
  user_name: String,
  display_name: String,
  exclude_passkeys: List[String] = [],
) -> Result[Native.RegistrationStart]
  Native.start_registration(rp, user_id, user_name, display_name, JSON.encode(exclude_passkeys))
end

## Begins passkey authentication for `passkeys` (JSON strings from `finish_registration`).
def start_authentication(rp: Native.RelyingParty, passkeys: List[String]) -> Result[Native.AuthenticationStart]
  Native.start_authentication(rp, JSON.encode(passkeys))
end

## Updates a stored `passkey_json` string with the counter and backup flags from `outcome`.
def update_passkey(passkey_json: String, outcome: Native.AuthenticationOutcome) -> Result[String]
  Native.update_passkey(passkey_json, outcome.result_json)
end
