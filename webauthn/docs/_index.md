---
title: webauthn
description: Passkey registration and authentication over webauthn-rs as a prebuilt native module.
category: Web and HTTP
keywords: [webauthn, passkey, fido2, authentication, security]
---

`webauthn` runs WebAuthn passkey registration and authentication ceremonies over the Rust crate [`webauthn-rs`](https://crates.io/crates/webauthn-rs), shipped as a prebuilt native module so applications need no Rust toolchain.

Every function is stateless: the library returns ceremony state as JSON that the server stores between the start and finish calls, and returns registered passkeys as JSON strings for your database.

## Install

The released version needs Agentica 0.40.0. Add it in a project with an `agentica.toml`:

```sh
agentica add webauthn agentica-lang/packages --tag webauthn-0.2.0 --subdir webauthn
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
webauthn = { git = "https://github.com/agentica-lang/packages", tag = "webauthn-0.2.0", subdir = "webauthn" }
```

## Example

Start a registration and read the options that go to the browser. The challenge in them is random; the relying party and the user are the ones given:

```agentica
import Webauthn from "pkg/webauthn/webauthn"

def main() -> Void
  rp = Webauthn.RelyingParty(id: "example.com", origin: "https://example.com", name: "Example")
  start = Webauthn.start_registration(rp, OpenSSL.Random.uuid(), "alice", "Alice").unwrap!
  options = JSON.parse(start.options_json).unwrap!.get("publicKey").unwrap!
  puts(options.get("rp").unwrap!.get("id").unwrap!.string.unwrap!)
  puts(options.get("user").unwrap!.get("name").unwrap!.string.unwrap!)
  puts(Webauthn.start_authentication(rp, []).ok?)
end
```

```output
example.com
alice
false
```

## Server-side state

Store `state_json` from `start_registration`, `start_authentication` and `start_discoverable_authentication` on the server (such as in a database or server-side session) and delete it immediately before or when the matching finish runs, so a challenge can never be replayed.

When `finish_authentication` or `finish_discoverable_authentication` returns `needs_update == true`, call `Webauthn.update_passkey(passkey_json, outcome)` and persist the returned passkey JSON so cloned or replayed counters are rejected.

## Sign-in without a user name

A passkey that the authenticator stores (a resident key) lets a person sign in without typing a name: the browser offers the passkeys of the site, and the assertion names its user.

1. Register with `resident_key: Webauthn.ResidentKey.Required`, keep a `user_id` UUID per person (the same for each of their passkeys), and store each passkey with its `credential_id`. Keep `credential_id` unique (a unique index) and refuse a registration whose ID is already stored.
2. `start_discoverable_authentication(rp)` gives options with no allowed credentials and `"mediation": "conditional"` (browser autofill); a page that signs in on a button click can drop `mediation`.
3. `identify_discoverable_authentication(credential_json)` reads the `claimed_user_id` and `credential_id` of the assertion. Nothing is verified yet: use them only to look up one stored passkey.
4. `finish_discoverable_authentication(rp, credential_json, state_json, owner_user_id, passkey_json)` verifies the assertion against that passkey and checks that its user handle is `owner_user_id`. Pass the user id you stored for the owner of the passkey, never `claimed_user_id`, and sign in that stored owner: anybody can put another person's user handle in an assertion signed by their own key.

## API

### `Webauthn.RelyingParty`

Relying party identity: `id` (the domain, such as `"example.com"`), `origin` (full origin URL, such as `"https://example.com"`), and `name` (human-readable site name).

### `Webauthn.RegistrationStart`

Returned by `start_registration`: `options_json` (JSON for `navigator.credentials.create`) and `state_json` (single-use ceremony state to keep on the server).

### `Webauthn.AuthenticationStart`

Returned by `start_authentication`: `options_json` (JSON for `navigator.credentials.get`) and `state_json` (single-use ceremony state to keep on the server).

### `Webauthn.AuthenticationOutcome`

Returned by `finish_authentication` and `finish_discoverable_authentication`: `credential_id` (base64url credential ID), `counter` (signature counter), `user_verified` (`Bool`), `backup_eligible` (`Bool`), `backup_state` (`Bool`), `needs_update` (`Bool`), and `result_json` (serialized `AuthenticationResult` for `update_passkey`).

### `Webauthn.DiscoverableIdentity`

Returned by `identify_discoverable_authentication`: `claimed_user_id` (the UUID string of the assertion's user handle, lowercase with hyphens) and `credential_id` (base64url, as `credential_id` gives it). Both are claims, not verified.

### `Webauthn.ResidentKey`

Whether registration asks the authenticator to store the credential (`residentKey` of the options): `Discouraged`, `Preferred` or `Required`. A sign-in without a user name finds only a stored one. It is a request to the authenticator: `finish_registration` cannot check where the key was stored, so a passkey registered with `Required` may still not be discoverable.

### `Webauthn.start_registration(rp, user_id, user_name, display_name, exclude_passkeys = [], resident_key = ResidentKey.Discouraged) -> Result[RegistrationStart]`

Starts passkey registration for `user_id` (a UUID string), optionally excluding already-registered `exclude_passkeys` JSON strings. `resident_key` sets `residentKey` of the options (and `requireResidentKey` for `Required`). Fails if `rp` or `user_id` is invalid.

```agentica
import Webauthn from "pkg/webauthn/webauthn"

def main() -> Void
  rp = Webauthn.RelyingParty(id: "example.com", origin: "https://example.com", name: "Example")
  start = Webauthn.start_registration(
    rp,
    OpenSSL.Random.uuid(),
    "alice",
    "Alice",
    resident_key: Webauthn.ResidentKey.Required,
  ).unwrap!
  options = JSON.parse(start.options_json).unwrap!.get("publicKey").unwrap!
  puts(options.get("authenticatorSelection").unwrap!.get("residentKey").unwrap!.string.unwrap!)
end
```

```output
required
```

### `Webauthn.finish_registration(rp, credential_json, state_json) -> Result[String]`

Verifies the browser's `RegisterPublicKeyCredential` JSON against `state_json` and returns the serialized passkey JSON to store for the user.

### `Webauthn.start_authentication(rp, passkeys) -> Result[AuthenticationStart]`

Starts passkey authentication for a non-empty list of stored `passkeys` JSON strings.

```agentica
import Webauthn from "pkg/webauthn/webauthn"

def start_login(rp: Webauthn.RelyingParty, stored_passkeys: List[String]) -> Result[Webauthn.AuthenticationStart]
  Webauthn.start_authentication(rp, stored_passkeys)
end
```

### `Webauthn.finish_authentication(rp, credential_json, state_json) -> Result[AuthenticationOutcome]`

Verifies the browser's `PublicKeyCredential` assertion JSON against `state_json` and returns the verified `AuthenticationOutcome`.

### `Webauthn.start_discoverable_authentication(rp) -> Result[AuthenticationStart]`

Starts a sign-in without a user name: the options allow no credential, ask for user verification and for conditional mediation.

```agentica
import Webauthn from "pkg/webauthn/webauthn"

def main() -> Void
  rp = Webauthn.RelyingParty(id: "example.com", origin: "https://example.com", name: "Example")
  start = Webauthn.start_discoverable_authentication(rp).unwrap!
  options = JSON.parse(start.options_json).unwrap!
  puts(options.get("mediation").unwrap!.string.unwrap!)
  puts(options.get("publicKey").unwrap!.get("userVerification").unwrap!.string.unwrap!)
end
```

```output
conditional
required
```

### `Webauthn.identify_discoverable_authentication(credential_json) -> Result[DiscoverableIdentity]`

Reads the user handle and the credential ID of the browser's assertion, without verifying anything. Fails when the JSON is not an assertion, has no user handle, or the handle is not a UUID.

```agentica
import Webauthn from "pkg/webauthn/webauthn"

def main() -> Void
  puts(Webauthn.identify_discoverable_authentication("{}").ok?)
end
```

```output
false
```

### `Webauthn.finish_discoverable_authentication(rp, credential_json, state_json, owner_user_id, passkey_json) -> Result[AuthenticationOutcome]`

Verifies the assertion against `state_json` (from `start_discoverable_authentication` only: the state of `start_authentication` is refused) and the one stored `passkey_json`, and checks that the assertion's user handle is `owner_user_id`. Fails for another credential, another user, a missing user handle, another challenge or origin, a missing user verification, or a counter that did not go up.

### `Webauthn.update_passkey(passkey_json, outcome) -> Result[String]`

Applies counter and backup-flag updates from `outcome` to a stored `passkey_json` string and returns the updated passkey JSON. Fails if `outcome` belongs to a different credential ID.

```agentica
import Webauthn from "pkg/webauthn/webauthn"

def save_updated(passkey_json: String, outcome: Webauthn.AuthenticationOutcome) -> Result[String]
  return ok(passkey_json) if not outcome.needs_update

  Webauthn.update_passkey(passkey_json, outcome)
end
```

### `Webauthn.credential_id(passkey_json) -> Result[String]`

Extracts the base64url credential ID from a stored `passkey_json` string.
