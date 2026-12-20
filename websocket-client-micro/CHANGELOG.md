# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.1.0] - 2026-12-20

- Add `websocket-client-micro`: a WebSocket client (RFC 6455) for the micro profile, with the same public API as `websocket-client` 0.4.0 (`connect`, `handshake`, `send_text`, `send_binary`, `send_ping`, `send_pong`, `receive`, `close`, `Client`, `Options`, `Message`, `Handshake`). The protocol code is the one of `websocket-client`, unchanged apart from the three outside-profile builtins it used: the SHA-1 of `Sec-WebSocket-Accept` is `Sha1.digest` of the sibling `sha1` package, the Base64 of the keys is `Base64Pure.encode` of the sibling `base64` package, and the entropy of the `Sec-WebSocket-Key` and of each frame mask is the host module `NetRandom` (`boards/net/random`), which the target provides and this package only declares. Both entropy call sites check the returned size: anything other than the count asked (16 for the key, 4 for a mask) is an `error` ("the entropy host gave N bytes for M asked") and nothing is dialled or written; the host contract is to return exactly `count` bytes or refuse (`RUNTIME-HOST`). The `0.1.0` tag follows the micro socket proof against the raw scripted peer (phase B). Needs Agentica 0.46.0.
