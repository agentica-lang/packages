# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.1.0] - 2026-12-20

- Add `skills`: a command-line package (`agentica deps/skills/cli.agc`) that lists and reads the Agent Skills (`skills/<name>/SKILL.md` and Markdown references) of a project's direct dependencies and workspace dependency members from `agentica.lock`. Fetches git dependencies at their locked commit (depth 1, no checkout) into a dedicated cache folder under the user's cache directory, reads path dependencies and local workspace members in place, falls back to listing `agentica doc` commands when a package ships no skill, supports `--json`, and escapes control characters in third-party text. Needs Agentica 0.40.0.
