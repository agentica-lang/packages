# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.1.0] - 2026-12-27

- Add `totp`: one-time passwords (RFC 4226 HOTP, RFC 6238 TOTP). `Totp.code` and `Totp.hotp` make the code of the time or of a counter under `Totp.Rules` (`algorithm` SHA1/SHA256/SHA512, `digits` 6 to 8, `period_s` 30, `window` 1, at most `Totp.MAX_WINDOW` = 10); `Totp.verify` accepts the neighbouring steps and compares in constant time. A secret needs at least 16 bytes wherever one enters, imported included: `Totp.generate_secret`, `Totp.secret_text` and `Totp.secret_from_text` carry it in Base32, and `Totp.provisioning_uri` writes the `otpauth://` URI for enrollment with the secret unpadded. SHA-256 and SHA-512 use `OpenSSL.HMAC`; SHA-1, which has no HMAC builtin, is built over `OpenSSL.Digest.sha1`. Needs Agentica 0.46.0.
