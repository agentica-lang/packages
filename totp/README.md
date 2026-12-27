# totp

One-time passwords for Agentica: HOTP (RFC 4226) and TOTP (RFC 6238) codes of 6 to 8 digits under HMAC-SHA1, SHA256 or SHA512, a Base32 secret (`Totp.generate_secret`, `Totp.secret_text`, `Totp.secret_from_text`), a verification window with a constant-time compare, and the `otpauth://` provisioning URI. It is written in Agentica over the `OpenSSL.HMAC` and `OpenSSL.Digest.sha1` builtins (SHA-1 has no HMAC builtin, so the package builds RFC 2104 over the digest), with no C, and it stores nothing. The tests are unit tests with the vectors of both RFCs.

Needs Agentica 0.46.0 or later. Add it in a project with an `agentica.toml`:

```sh
agentica add totp https://github.com/agentica-lang/packages --tag totp-0.1.0 --subdir totp
```

The docs, with examples and the API: <https://www.agentica-lang.com/packages/totp/>.
