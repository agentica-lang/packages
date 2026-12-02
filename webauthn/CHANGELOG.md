# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

- The docs example runs and shows its output (the relying party and the user of the registration options).

## [0.2.0] - 2026-11-30

- **Breaking:** needs Agentica 0.40.0. `webauthn.agc` moved to `src/`, because Agentica 0.40 resolves `pkg/webauthn/webauthn` only inside `src/` of a package that has one; the import does not change.

## [0.1.0] - 2026-11-30

- Add `webauthn`: passkey registration and authentication over `webauthn-rs` (`start_registration`, `finish_registration`, `start_authentication`, `finish_authentication`, `update_passkey`, `credential_id`), with JSON ceremony state and a C shim over the Rust staticlib. Needs Agentica 0.39.1.
