# Changelog

## [0.3.0] - 2026-11-30

- **Breaking:** needs Agentica 0.40.0. `release.agc` moved to `src/`, because Agentica 0.40 resolves `pkg/release/release` only inside `src/` of a package that has one; the import does not change. `cli.agc` stays at the root, because it is a program that you run by its path (`agentica deps/release/cli.agc`) and nobody imports it.

## [0.2.0] - 2026-11-25

- **Breaking:** a release keeps the agentica binary in `runtime/`, not `erts/`; `inspect` of this version refuses a release built by 0.1.0.

## [0.1.0] - 2026-11-25

- Add `release`: builds an app into a folder that runs on another machine (the `agentica` binary, the compiled program, a launcher and a manifest with sha256 of every file), packs it as a `.tar.gz` and checks it again with `inspect`. Needs Agentica 0.39.0.
