# Changelog

## [0.2.0] - 2026-11-30

- **Breaking:** needs Agentica 0.40.0. `snappy.agc` moved to `src/`, because Agentica 0.40 resolves `pkg/snappy/snappy` only inside `src/` of a package that has one; the import does not change.
- The tests use `prop` 0.5.0.

## [0.1.0] - 2026-11-24

- Add `snappy`: the Snappy raw block format in pure Agentica, a decoder that refuses every malformed block with a `snappy.malformed` error, and a greedy encoder. Needs Agentica 0.37.0.
