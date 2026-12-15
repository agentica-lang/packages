# Changelog

## [Unreleased]

- **Breaking:** needs Agentica 0.45.0, for `std/derive` and `comptime for`. No behaviour change in the functions that were already there.
- Add `parse_as` and `encode_as`: read the rows of a text as a list of structs and write a list of structs, with a header that comes from the fields (an empty list still writes it). An error names the row. A missing column is an error, an empty cell of an `Optional[Int]` is an error, and the fields are the types of `std/derive`.
- **Breaking:** `Reader` and `Feed` have new fields (`Feed.offsets`, and the counters of the reader), so code that builds them by hand, or matches them whole, must change; `reader`, `feed` and `finish` are used as before.
- Add the offset of each row, to resume after a failure: `Csv.reader(separator, offset, line, offsets)` with `offsets: true` makes `Feed.offsets` hold the byte offset in the input where each finished row starts (off by default: nothing is counted and `offsets` is empty), `parse_offsets` gives the rows of a whole text with theirs, and a reader made with an `offset` above 0 starts at a row start so that its offsets and lines are absolute (and a byte order mark past the start is data). `Csv.resume_offset` returns a `Result`, the offset where the first unfinished row starts, and resuming needs `offsets: true` on the first reader (`csv.invalid` otherwise). An `offset` or `line` above 2^53 is `csv.invalid`.
- Add `rows_as`: the rows after a header, such as a reader gave, as a list of structs, with the checks of `parse_as`.
- Add `pkg/csv/stream`, which reads a file (the only module of the package that does I/O): `Stream.lazy(path, from:, ...)` is a `Lazy` of the rows with the offset where each starts, read a chunk at a time and opened only for each read, so that a stream that stops early holds no file. `Stream.lazy_as[T]` gives each row as a `T` with its offset; it reads the header from offset 0, so a read from `from` needs no header. A failure (a malformed row, bytes that are not UTF-8, a row over `max_row_bytes`, a file that changed or cannot be read) ends the stream after the rows before it, with the offset to resume at in the message: resume after a failure. A new error kind, `csv.changed`, for a file whose size or modification time changed during the stream.

## [0.2.0] - 2026-11-30

- **Breaking:** needs Agentica 0.40.0. `csv.agc` moved to `src/`, because Agentica 0.40 resolves `pkg/csv/csv` only inside `src/` of a package that has one; the import does not change.
- The tests use `prop` 0.5.0.
- Make `parse`, `feed` and `encode` faster: a line with no quote is cut with the native `split`, and `encode` checks fields with native calls. The rows and errors are the same.

## [0.1.0] - 2026-11-25

- Add `csv`: reads and writes CSV (RFC 4180) in pure Agentica, as rows of lists or maps, with a chosen separator, a reader that takes the text in chunks, and an error with its line for a malformed file. Needs Agentica 0.37.0.
