# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

- **Breaking:** needs Agentica 0.42.0, the release of the 0.42.0-beta.2 this package ran on. No behaviour change.

## [0.2.0] - 2026-12-08

- **Breaking:** needs Agentica 0.42.0-beta.2. No behaviour change: the package does not use `std/actor`.

## [0.1.0] - 2026-12-08

- Add `stream`, moved from agc-rss-indexer: `Stream.async_map` runs a function on each item of a list in its own task, at most `max_concurrency` at a time, and gives the results as a `Lazy`, in completion or input order, with per-item errors, crashes and timeouts. Needs Agentica 0.41.0.
