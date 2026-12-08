# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

- **Breaking:** needs Agentica 0.42.0, the release of the 0.42.0-beta.2 this package ran on. No behaviour changes.

## [0.5.0] - 2026-12-08

- **Breaking:** needs Agentica 0.42.0-beta.2, where an actor message carries an `Actor.Reply[R]` and not a `Channel[R]`: the client actor's messages (`tools` and `call`) are the only change inside the package. No behaviour changes: `Client.tools` and `Client.call` still send with `Actor.call`, and a failed wait is still `mcp.unavailable` with the actor error as its cause.

## [0.4.1] - 2026-12-07

- The client goes on with a server that answers `initialize` with MCP 2024-11-05, on stdio and on Streamable HTTP, as many servers of older SDKs do; it still asks for 2025-11-25 and refuses any other version it does not speak. The old HTTP+SSE transport of 2024-11-05 is not spoken. `Lifecycle.accepted?` and `Lifecycle.OLDER` name these versions; the server answers and checks the same versions as before.

## [0.4.0] - 2026-12-02

- The HTTP server speaks MCP 2026-07-28 to the clients that speak it (no session and no `initialize`; `server/discover`, `tools/list` and `tools/call`), and the older versions to the others, request by request.
- **Breaking:** `HttpOptions.sessions` is `Optional[Bool]`, and by default only a live registry has sessions. A server whose registry is not live serves its 2025 clients as `sessions: false` does, unless it sets `sessions: some(true)`: `initialize` gives no `Mcp-Session-Id`, DELETE is 405, `notifications/cancelled` cancels nothing (leaving an SSE answer still does), `logging/setLevel` lasts for its request only, and `max_sessions` and `max_sessions_per_identity` do not apply.
- A `Context` whose level is not a log level (such as `""`) sends no log messages; before, it sent them all.

## [0.3.0] - 2026-12-02

- `HttpOptions(sessions: false)` serves Streamable HTTP with no sessions, for clients that open a session for every call; sessions stay the default.

## [0.2.0] - 2026-12-01

Needs Agentica 0.40.0.

- A tool knows who calls it: `Server.identity(context)` gives what the `Auth` of the HTTP endpoint gave, or on stdio the new `identity` of `serve_stdio`. `detached` takes an identity for tests.
- `HttpOptions` caps the sessions of one identity (`max_sessions_per_identity`, 100 by default, so a server whose callers keep more open sets it): its `initialize` past it gets 429 with `Retry-After`, after its own idle sessions ended, and the other identities go on. The identity `""` keeps only `max_sessions`.

## [0.1.0] - 2026-12-01

Needs Agentica 0.40.0.

- Add the MCP client (`pkg/mcp/mcp`): it starts a server on stdio or opens a session on Streamable HTTP, lists the tools (every page) and calls them, and starts the server again after it failed. Its options take `client_name`, the name it gives in `initialize`. It refuses a server whose protocol version it does not speak, and fails a call at once when the server answers it with a broken message. A server that refuses `initialize` is `mcp.unavailable` on both transports.
- Add the JSON-RPC 2.0 messages (`pkg/mcp/jsonrpc`: requests, notifications and answers, with the error codes of the spec) and the start of a session (`pkg/mcp/lifecycle`: `initialize` and the protocol version, 2025-11-25, 2025-06-18 or 2025-03-26: the one the client asks for when it is spoken, else the newest; `Implementation` takes an optional `description`).
- Add the server (`pkg/mcp/server`): tools (the input schema and the arguments from a struct), resources (text or bytes) and prompts declared as plain functions in a registry, served over stdio with `serve_stdio`, with pages for the lists and the error codes of the spec.
- Serve over Streamable HTTP (`serve_http`, or `http_app` and `mount` in another app such as a Bond app): sessions with `Mcp-Session-Id` that end on DELETE or when idle, answers as JSON or as SSE, 403 for an `Origin` not allowed, and an auth hook (`bearer` checks a token).
- A tool handler can take the context of its request (`context_tool`): it tells its progress (`progress`), logs to the client at the level the client asked for (`log`, `logging/setLevel`) and stops when the client cancels the request (`cancelled?`). On stdio the requests run at once, each in a task of its own.
- Over HTTP a request whose handler sends notifications is answered with an SSE stream of them and then the answer. `Auth` gives who sent the request (`Result[String]`), and a session belongs to who opened it. A handler that crashes gets -32603 and the server goes on.
- A registry can change while it is served (`live`, `change`, `close`): the clients get `list_changed`, on stdio and on the GET stream of each HTTP session, which resumes after `Last-Event-ID`.
- The client passes on the progress and log lines of a call and the lists that changed (`client.notices`), reading the GET stream of a server whose lists may change, and cancels on the server a call that times out or that the caller cancels (`canceller`, `cancel`, `mcp.cancelled`).
- Add resource templates (`template`): URIs such as `note://days/{day}.txt`, listed by `resources/templates/list` and read with their parts, percent-decoded.
- Over HTTP the client polls a stream that the server closes after each event, as long as each stream gives a new event id, waiting the `retry` the server asks for (100 ms when it gives none).
