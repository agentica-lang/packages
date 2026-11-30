# Changelog

## [0.2.0] - 2026-11-30

- **Breaking:** needs Agentica 0.40.0. `hpack.agc` moved to `src/`, because Agentica 0.40 resolves `pkg/hpack/hpack` only inside `src/` of a package that has one; the import does not change.

## [0.1.0] - 2026-11-20

- Add an HPACK decoder with dynamic tables and Huffman decoding and a stateless encoder with static indexes and raw literals. Needs Agentica 0.35.0.
