# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.2.0] - 2026-11-30

- **Breaking:** needs Agentica 0.40.0. `s3.agc` moved to `src/`, because Agentica 0.40 resolves `pkg/s3/s3` only inside `src/` of a package that has one; the import does not change.
- **Breaking:** `std/http` of Agentica 0.40 has no connection pool (`HTTP.client` and `HTTP.Client` are gone), so each request opens a connection of its own and reads the answer from an `HTTP.open` stream. `S3.close` stays and does nothing. `Options.timeout_ms` bounds the time to the head of the answer, and each wait for body bytes is bounded by 120 s. An answer over `max_body_bytes`, and a body that `put` sends from memory over it, is an `error` of the kind `http.too_large`.

## [0.1.0] - 2026-11-25

- Add `s3`: an S3 client for AWS S3, MinIO and rustfs, written in Agentica over `std/http` and the `OpenSSL` builtins. Signature Version 4 in the header and in the query, path-style and virtual-host addressing, a configurable endpoint and region, session tokens, presigned `GET`, `PUT` and part URLs, `put`, `put_file`, `get`, `get_range`, `get_file`, `open`, `head` and `delete`, multipart uploads (`create_multipart`, `upload_part`, `complete_multipart`, `abort_multipart`, `list_parts`) and `upload_file`, which cuts a file into parts. The kind of an error is the S3 error code (`s3.no_such_key`). Needs Agentica 0.35.0.
