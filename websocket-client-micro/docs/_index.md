---
title: websocket-client-micro
description: A WebSocket client (RFC 6455) for the micro profile, with the same API as websocket-client, pure sha1 and base64, and entropy from a host module.
category: Web and HTTP
keywords: [websocket, rfc6455, client, micro]
---

`websocket-client-micro` is a WebSocket client of RFC 6455 for programs on the micro profile, where the builtins `OpenSSL.Random.random_bytes`, `OpenSSL.Digest.sha1` and `Base64.strict_encode64` are not available. Its public API is the same as `websocket-client`, and its protocol code is that package's, unchanged apart from those three calls:

- the SHA-1 of the `Sec-WebSocket-Accept` check is `Sha1.digest` of [`sha1`](https://www.agentica-lang.com/packages/sha1/), in pure Agentica;
- the Base64 of the `Sec-WebSocket-Key` is `Base64Pure.encode` of [`base64`](https://www.agentica-lang.com/packages/base64/), in pure Agentica;
- the entropy of the `Sec-WebSocket-Key` (16 bytes) and of each frame mask (4 bytes) is the host module `NetRandom` below, which the target provides. No clock seed: RFC 6455 masking keys must be unpredictable.

It does the HTTP/1.1 upgrade, masks every frame it sends, checks the answer of the server, joins fragments, answers pings, and runs the close handshake, as `websocket-client` does.

## Install

Needs Agentica 0.46.0 or later. Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add websocket-client-micro https://github.com/agentica-lang/packages --tag websocket-client-micro-0.1.0 --subdir websocket-client-micro
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock` (with `sha1` and `base64`, which it depends on):

```toml
[dependencies]
websocket-client-micro = { git = "https://github.com/agentica-lang/packages", tag = "websocket-client-micro-0.1.0", subdir = "websocket-client-micro" }
```

The releases and their notes are in the [changelog](https://github.com/agentica-lang/packages/blob/main/websocket-client-micro/CHANGELOG.md).

## The host module it needs

Connecting asks the host for entropy, through the declaration below, shipped by the target as `boards/net/random.agc` and carried by this package at `src/boards/net/random.agc` so that the import resolves the same way in both trees. The target registers an implementation under the name `NetRandom`:

```agentica
host module NetRandom
  def bytes(count: Int) -> Bytes
end
```

The contract of `bytes(count)`: `count` unpredictable bytes from the target's entropy source (the hosted `/dev/urandom`, Android `SecureRandom` or its `/dev/urandom`), and a refusal (`RUNTIME-HOST`) past 64 bytes; this client asks for 16 and for 4. Where no such source exists the host refuses the call rather than seeding from a clock. On a hosted VM with no `NetRandom` registered, calling `connect` fails with `unknown builtin: NetRandom.bytes/1`: a hosted program uses `websocket-client` instead.

## Example

```agentica
import WebSocket from "pkg/websocket-client-micro/websocket"

def talk(url: String) -> Result[Void]
  ws = try WebSocket.connect(url, WebSocket.Options(protocols: ["actioncable-v1-json"]))
  try WebSocket.send_text(ws, "hello")
  case try WebSocket.receive(ws)
    WebSocket.Message.Text(text) -> puts(text)
    WebSocket.Message.Binary(data) -> puts("#{data.size} bytes")
    WebSocket.Message.Close(code, reason) -> puts("closed #{code} #{reason}")
  end

  WebSocket.close(ws)
end
```

## API

The functions are in `pkg/websocket-client-micro/websocket`. A `Client` is what `connect` returns, and the functions take it first.

```text
WebSocket.connect(url: String, options: WebSocket.Options = WebSocket.Options()) -> Result[WebSocket.Client]
WebSocket.handshake(url: String, options: WebSocket.Options = WebSocket.Options()) -> Result[WebSocket.Handshake]
WebSocket.send_text(client, text: String) -> Result[Void]
WebSocket.send_binary(client, data: Bytes) -> Result[Void]
WebSocket.send_ping(client, data: Bytes) -> Result[Void]
WebSocket.send_pong(client, data: Bytes) -> Result[Void]
WebSocket.receive(client) -> Result[WebSocket.Message]
WebSocket.close(client, code: Int = 1000, reason: String = "") -> Result[Void]

WebSocket.Message: Text(String), Binary(Bytes), Close(Int, String)
WebSocket.Handshake: Open(WebSocket.Client), Refused(status: Int, headers: List[HTTP.Header], body: String)
WebSocket.Client(socket, protocol: String, options, status: Int, headers: List[HTTP.Header])
WebSocket.Options(headers: List[HTTP.Header] = [], protocols: List[String] = [], max_message_bytes: Int = 1048576,
                  timeout_ms: Int = 30000, read_timeout_ms: Int = 30000, close_timeout_ms: Int = 5000,
                  tls: Optional[TLS.Context] = none)
```

[How it behaves](behavior.md) has what `receive` does with each frame, the limits, the errors, headers, subprotocols, `wss` and the use from several tasks.
