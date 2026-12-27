---
title: totp
description: One-time passwords (RFC 4226 and RFC 6238) — HOTP and TOTP codes of 6 to 8 digits under SHA-1, SHA-256 or SHA-512; a Base32 secret and the otpauth URI.
category: Infrastructure
keywords: [totp, hotp, otp, one-time password, two-factor, rfc4226, rfc6238]
---

`totp` makes and checks one-time passwords: HOTP codes of a counter (RFC 4226) and TOTP codes of the time (RFC 6238), with SHA-1, SHA-256 or SHA-512, 6 to 8 digits, a Base32 secret and the `otpauth://` provisioning URI. It is the part that is easy to get wrong: the counter in 8 bytes big-endian, the dynamic truncation of the HMAC, a code that starts with 0 and so is a string and not a number, a secret written in Base32 as authenticator apps expect it, and an acceptance window of one step either side of the current code. HMAC-SHA256 and HMAC-SHA512 are the `OpenSSL.HMAC` builtins; SHA-1 has no HMAC builtin, so the package builds RFC 2104 over `OpenSSL.Digest.sha1`. It is Agentica over those builtins, with no C, and it stores nothing: the caller keeps the secret.

## Install

Needs Agentica 0.46.0 or later. Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add totp https://github.com/agentica-lang/packages --tag totp-0.1.0 --subdir totp
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
totp = { git = "https://github.com/agentica-lang/packages", tag = "totp-0.1.0", subdir = "totp" }
```

The releases and their notes are in the [changelog](https://github.com/agentica-lang/packages/blob/main/totp/CHANGELOG.md).

## Example

With the secret of the RFC examples, and the time given as `now_ms` so the example is deterministic:

```agentica
import Totp from "pkg/totp/totp"

def main() -> Void
  secret = "12345678901234567890".bytes
  puts(Totp.secret_text(secret))
  puts(Totp.code(secret, 59_000).unwrap!)
  # The code of the previous step still verifies, one step later.
  puts(Totp.verify(secret, "287082", 89_000).unwrap!)
  puts(Totp.verify(secret, "287083", 59_000).unwrap!)
  puts(Totp.provisioning_uri(secret, "ana@example.com", "Example").unwrap!)
end
```

```output
GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ
287082
true
false
otpauth://totp/Example:ana%40example.com?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Example&algorithm=SHA1&digits=6&period=30
```

## The secret

A secret is bytes, at least 16 of them, and the floor is enforced wherever a secret enters: `generate_secret` draws one from the secure random source (20 bytes, 160 bits, by default — the length RFC 6238 recommends for SHA-1), and `secret_from_text`, `hotp`, `code`, `verify` and `provisioning_uri` refuse a shorter one. Keep it out of the code, per user, and enroll it with its Base32: authenticator apps take the secret as Base32 text, either in the `otpauth://` URI (below) or typed by hand, so `secret_from_text` reads it back in either case, with spaces between groups and with the padding or without it. An imported secret of more than 1 MiB is refused too, the same bound `generate_secret` draws within.

```agentica
import Totp from "pkg/totp/totp"

def main() -> Void
  puts(Totp.generate_secret().unwrap!.size)
  puts(Totp.secret_from_text("gezd gnbv gy3t qojq gezd gnbv gy3t qojq").unwrap!.size)
  puts(Totp.secret_from_text("GEZD*").ok?)
end
```

```output
20
20
false
```

## Codes

`hotp` is the code of a counter; `code` is the code of `now_ms`, whose counter is the whole periods of `period_s` since the epoch. Both take the algorithm and the digits of `Rules` (the defaults: SHA1, 6 digits, 30 seconds). A code is truncated to its last `digits` digits and zero-padded, so it is a `String`: at 1111111109 seconds the SHA-1 code of 8 digits is `"07081804"`, leading zero included. `code_now` and `verify_now` are the same with the system clock.

## Verifying

`verify` accepts the code of the current step and of `window` steps either side (1 by default, at most `MAX_WINDOW` = 10), for a clock that runs a little ahead or behind. Every non-negative candidate is computed and compared in constant time, so the answer does not say which step matched. A code that is not exactly `digits` digits is `false`, never an error, so a sign-in answers every bad code the same way.

The package is stateless, and that has a consequence: within the window the same code verifies more than once, and two sign-ins can race. To refuse a code already used, the caller finds the counter it belonged to — recomputing `hotp(secret, counter, rules.digits, rules.algorithm)` for the neighbouring counters — and, per credential, atomically checks and consumes it *before* granting the sign-in: record the highest counter accepted and reject every code of that counter or an earlier one (the same digits can also recur at two counters). Limit attempts per account as well, as with any sign-in. Storing that is the caller's, like storing the secret.

## Provisioning

`provisioning_uri` is the `otpauth://totp/…` URI of a secret for an account under an issuer, to show as a QR code: the secret in Base32 without its padding (as `secret_text` keeps it, so only the URI drops it), the label and the parameters percent-encoded, and the algorithm, digits and period spelled out. An empty issuer leaves the issuer out of the label and the parameters. Account and issuer cannot contain `:`, which would forge the label's own separator. Drawing the QR code is the app's business.

## API

The functions are in `pkg/totp/totp`; the error kinds are `totp.malformed` (a secret text that is not Base32). Invalid secrets, rules, counters and times are `argument` errors, like in `jwt`.

### `Totp.generate_secret(count = 20) -> Result[Bytes]`

A new secret of `count` bytes from `OpenSSL.Random.random_bytes`; fewer than 16 bytes is an `argument` error.

### `Totp.hotp(secret, counter, digits = 6, algorithm = SHA1) -> Result[String]`

The code of `counter` (RFC 4226 §5.3). A negative counter, digits outside 6 to 8, or a secret of fewer than 16 bytes is an `argument` error.

### `Totp.code(secret, now_ms, rules = Rules()) -> Result[String]`

The code at `now_ms` milliseconds since the epoch.

### `Totp.code_now(secret, rules = Rules()) -> Result[String]`

The code now, with `Time.now_ms`.

### `Totp.verify(secret, value, now_ms, rules = Rules()) -> Result[Bool]`

Whether `value` is the code of `now_ms` or of a counter `rules.window` steps either side; a `value` that is not `rules.digits` digits is `false`.

### `Totp.verify_now(secret, value, rules = Rules()) -> Result[Bool]`

Whether `value` is the code now, with `Time.now_ms`.

### `Totp.secret_text(secret) -> String`

The secret in Base32, uppercase, with padding.

### `Totp.secret_from_text(text) -> Result[Bytes]`

The secret of a Base32 text in either case, with spaces or tabs between groups and the padding present or missing. Anything else is a `totp.malformed` error, and so is a secret of fewer than 16 bytes or of more than 1 MiB.

### `Totp.provisioning_uri(secret, account, issuer = "", rules = Rules()) -> Result[String]`

The `otpauth://totp/…` URI for enrollment, with the secret in Base32 without padding. An empty account, a `:` in the account or the issuer, or a `.`/`..` account with no issuer, is an `argument` error.

### `Totp.Rules(algorithm = SHA1, digits = 6, period_s = 30, window = 1)`

What a code is: the HMAC algorithm, the digits (6 to 8), the seconds of each step, and how many steps either side `verify` accepts (0 to `MAX_WINDOW` = 10).
