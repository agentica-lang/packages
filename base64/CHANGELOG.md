# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.1.0] - 2026-12-20

- Add `base64`: Base64 (RFC 4648) in pure Agentica, the standard alphabet with padding: `encode`, and a strict `decode` that refuses a bad length, a character outside the alphabet, padding in the middle, and non-zero padding bits, all as a `base64.malformed` error. No outside-profile builtin, so it runs where `Base64.strict_encode64` is not available. Needs Agentica 0.46.0.
