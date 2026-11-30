## Native bindings for webauthn-rs. src/webauthn.agc wraps and re-exports this module.

## Relying party configuration for WebAuthn ceremonies.
struct RelyingParty
  id: String
  origin: String
  name: String
end

## Challenge options and server-side state returned by `start_registration`.
struct RegistrationStart
  options_json: String
  state_json: String
end

## Challenge options and server-side state returned by `start_authentication`.
struct AuthenticationStart
  options_json: String
  state_json: String
end

## Verified authentication result returned by `finish_authentication`.
struct AuthenticationOutcome
  credential_id: String
  counter: Int
  user_verified: Bool
  backup_eligible: Bool
  backup_state: Bool
  needs_update: Bool
  result_json: String
end

extern module "webauthn"
  ## Begins passkey registration and returns PublicKeyCredentialCreationOptions JSON and ceremony state JSON.
  compute def start_registration(
    rp: RelyingParty,
    user_id: String,
    user_name: String,
    display_name: String,
    exclude_passkeys_json: String,
  ) -> Result[RegistrationStart]
  ## Verifies the registration response against the ceremony state and returns the stored passkey JSON.
  compute def finish_registration(rp: RelyingParty, credential_json: String, state_json: String) -> Result[String]
  ## Begins passkey authentication and returns PublicKeyCredentialRequestOptions JSON and ceremony state JSON.
  compute def start_authentication(rp: RelyingParty, passkeys_json: String) -> Result[AuthenticationStart]
  ## Verifies the authentication assertion against the ceremony state.
  compute def finish_authentication(
    rp: RelyingParty,
    credential_json: String,
    state_json: String,
  ) -> Result[AuthenticationOutcome]
  ## Updates a stored passkey JSON string with counter and backup flags from `outcome`.
  def update_passkey(passkey_json: String, result_json: String) -> Result[String]
  ## Extracts the base64url credential ID from a stored passkey JSON string.
  def credential_id(passkey_json: String) -> Result[String]
end
