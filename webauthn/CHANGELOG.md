# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.1.0] - 2026-11-30

- Add `webauthn`: passkey registration and authentication over `webauthn-rs` (`start_registration`, `finish_registration`, `start_authentication`, `finish_authentication`, `update_passkey`, `credential_id`), with JSON ceremony state and a C shim over the Rust staticlib. Needs Agentica 0.39.1.
