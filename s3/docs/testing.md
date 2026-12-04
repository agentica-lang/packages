---
title: Testing
description: The package's signing vectors, local S3 integration tests, and test server.
weight: 3
---

## What checks the package

- The signing is checked against the published examples of the AWS documentation, in `test/sigv4_test.agc`: [the header examples](https://docs.aws.amazon.com/AmazonS3/latest/API/sig-v4-header-based-auth.html) (GET with a range, PUT with an encoded key, a lifecycle query, a list), [the query example](https://docs.aws.amazon.com/AmazonS3/latest/API/sigv4-query-string-auth.html) (a presigned URL), and the get-vanilla case of [the AWS signature test suite](https://docs.aws.amazon.com/general/latest/gr/signature-v4-test-suite.html). The other cases of that suite are for services that sign a normalized, twice-encoded path (dot segments, repeated slashes); S3 signs the path as it is, encoded once, so they do not apply to it.
- Fixed inputs also cover a non-default region, temporary credentials, encoded and repeated query parameters, signed headers and signatures for different keys and secrets.
- The features run on loopback with `specs/fixtures/s3_stub.py`. Run the full suite with `make test PACKAGES=s3` from the repository root.

## The stand-in server

`specs/fixtures/s3_stub.py` uses Python's standard library. It serves one bucket with object, range and multipart operations. It checks request fields such as the access key, session token and presigned expiry. The fixed signing vectors verify the signature bytes. The stub returns `SignatureDoesNotMatch` for the key `fail-signature` and fails the second part of uploads under `fail-part-2/`.

```sh
python3 -I specs/fixtures/s3_stub.py --bucket photos --access-key fake-access-key
```

Run the command from the package directory. The server prints `port N`, serves on `127.0.0.1`, and removes its temporary files on SIGTERM. `GET /__stub/requests` lists the requests it saw. Set `--session-token` to require temporary credentials or `--min-part-bytes` to change the default 5 MiB minimum for non-final parts. The multipart specs set the stub minimum to 1 KiB for manual uploads and use 5 MiB for `upload_file` to exercise the client's minimum.
