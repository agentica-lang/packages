# Changelog

## [0.3.0] - 2026-12-15

- **Breaking:** needs Agentica 0.45.0 (`std/derive`, `comptime for`).
- Add `parse_as`, `encode_as` and `rows_as`: rows as a list of structs, and a list of structs written with a header from its fields. An error names the row.
- **Breaking:** `Reader` and `Feed` have new fields, so code that builds them by hand, or matches them whole, must change.
- Add row offsets to resume after a failure: `offsets: true` on a reader, `parse_offsets`, and `Csv.resume_offset`.
- Add `pkg/csv/stream`: `Stream.lazy` and `Stream.lazy_as` read the rows of a file with their offsets, a chunk at a time. A failure ends the stream with the offset to resume at.
- Add the `csv.changed` error for a file that changes during a stream.

## [0.2.0] - 2026-11-30

- **Breaking:** needs Agentica 0.40.0. `csv.agc` moved to `src/`, because Agentica 0.40 resolves `pkg/csv/csv` only inside `src/` of a package that has one; the import does not change.
- The tests use `prop` 0.5.0.
- Make `parse`, `feed` and `encode` faster: a line with no quote is cut with the native `split`, and `encode` checks fields with native calls. The rows and errors are the same.

## [0.1.0] - 2026-11-25

- Add `csv`: reads and writes CSV (RFC 4180) in pure Agentica, as rows of lists or maps, with a chosen separator, a reader that takes the text in chunks, and an error with its line for a malformed file. Needs Agentica 0.37.0.
