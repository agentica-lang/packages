---
title: Testing
description: How the package is tested, how to run its specs on a real server, and how to use its S3 stand-in in the specs of an app.
weight: 3
---

## What checks the package

- The signing is checked against the published examples of the AWS documentation, in `test/sigv4_test.agc`: [the header examples](https://docs.aws.amazon.com/AmazonS3/latest/API/sig-v4-header-based-auth.html) (GET with a range, PUT with an encoded key, a lifecycle query, a list), [the query example](https://docs.aws.amazon.com/AmazonS3/latest/API/sigv4-query-string-auth.html) (a presigned URL), and the get-vanilla case of [the AWS signature test suite](https://docs.aws.amazon.com/general/latest/gr/signature-v4-test-suite.html). The other cases of that suite are for services that sign a normalized, twice-encoded path (dot segments, repeated slashes); S3 signs the path as it is, encoded once, so they do not apply to it.
- Fixed inputs also cover a non-default region, temporary credentials, encoded and repeated query parameters, a signed `Range` header, a `HEAD` request and signatures for different keys, secrets and part numbers.
- The features run on loopback with `specs/fixtures/s3_stub.py`, which does not check signatures: the signature bytes are the fixed vectors' job, and a server that rejects a wrong secret or a changed URL is the job of the run on a real server (below). Run the full suite with `make test PACKAGES=s3` from the repository root.

## The stand-in server

`specs/fixtures/s3_stub.py` uses Python's standard library. It serves one bucket with object, range and multipart operations. It checks request fields such as the access key, session token and presigned expiry. The fixed signing vectors verify the signature bytes. The stub returns `SignatureDoesNotMatch` for the key `fail-signature` and fails the second part of uploads under `fail-part-2/`.

```sh
python3 -I specs/fixtures/s3_stub.py --bucket photos --access-key fake-access-key
```

An app can start it from a step (`Process.spawn_captured`), read the `port N` line and point its `S3.Config` at `http://127.0.0.1:PORT`; it does not check signatures. Run the command from the package directory. The server prints `port N`, serves on `127.0.0.1`, and removes its temporary files on SIGTERM. `GET /__stub/requests` lists the requests it saw. Set `--session-token` to require temporary credentials. Non-final parts must be 5 MiB or more.

## A real server

Set these variables and the same specs run against MinIO, rustfs or AWS S3, in keys with a prefix of their own:

```sh
S3_TEST_ENDPOINT=http://127.0.0.1:9000 S3_TEST_REGION=us-east-1 S3_TEST_BUCKET=photos \
  S3_TEST_ACCESS_KEY=fake-access-key S3_TEST_SECRET_KEY=fake-secret-key agentica test
```

The bucket must exist. A server with a self-signed certificate is trusted by pointing `SSL_CERT_FILE` at its certificate. The scenarios that need the stand-in (the session token, the virtual host, the failing part, a bucket that is not ours) skip, and the ones that need a server that checks signatures (a wrong secret, a changed presigned URL) skip on the stand-in. Each scenario works under a prefix `spec-...` and deletes what it left there (and aborts its multipart upload) when it ends.

rustfs, MinIO and S3 do not answer every case alike, and the specs accept both where it does not matter: an access key that does not exist is a 403 `InvalidAccessKeyId` on S3 and a 401 on rustfs, and the parts of an aborted upload are a 404 `NoSuchUpload` on S3 and a 400 `InvalidPart` on rustfs. A reverse proxy in front of a server may also refuse a big body (nginx answers 413 above 1 MiB unless `client_max_body_size` is raised): the multipart specs send parts of 5 MiB.
