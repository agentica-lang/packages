# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.2.0] - 2026-12-17

- Add prebuilt libraries for `linux-arm64`, `macos-x86_64`, `macos-arm64` and `windows-x86_64`.
- `open` fails with `rocksdb.corrupt` for a folder that has tables but no `CURRENT` nor list of files; it made an empty database there.
- With no free thread, `open` can give a `rocksdb.io` error where the whole program ended.
- The native side is C++ in place of Rust, over the same RocksDB 11.8.1: a database of 0.1.0 opens as before.

## [0.1.0] - 2026-12-16

- Add `rocksdb`: keys and values on disk in key order over RocksDB 11.8.1, as a prebuilt native module for `linux-x86_64` (`open`, `close`, `get`, `put`, `delete`, `write`, `scan`, `checkpoint`). Needs Agentica 0.45.2.
