# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.3.0] - 2026-12-18

- Add `Password.hash_with` for custom scrypt parameters and expose `Password.COST`, `Password.BLOCK_SIZE` and `Password.PARALLELISM`. `Password.hash` keeps the standard profile and `Password.verify` reads either profile without a change of format.

## [0.2.0] - 2026-11-30

- **Breaking:** needs Agentica 0.40.0. `password.agc` moved to `src/`, because Agentica 0.40 resolves `pkg/password/password` only inside `src/` of a package that has one; the import does not change.

## [0.1.0] - 2026-11-25

- Add `password`, moved from Campfire: `Password.hash` and `Password.verify` over scrypt with a digest `scrypt$N$r$p$salt$key` that carries its cost, `Password.problem` for the limits of a new password, and `Password.verify_nobody` for the same work when a user does not exist. A digest that is not of that form, or out of the bounds of one that `hash` could make (at most 256 MiB of memory, and the sizes of the salt and the key), is an `error` of `verify`. Needs Agentica 0.35.0.
