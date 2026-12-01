# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

Needs Agentica 0.40.0.

- Add the MCP client of agc-agent: it starts a server on stdio or opens a session on Streamable HTTP, lists the tools (every page) and calls them, and starts the server again after it failed. Its options take `client_name`, the name it gives in `initialize`. It refuses a server whose protocol version it does not speak on stdio too (before, only over HTTP), and fails a call at once when the server answers it with a broken message. A server that refuses `initialize` is `mcp.unavailable` on both transports.
- Add the JSON-RPC 2.0 messages (`pkg/mcp/jsonrpc`: requests, notifications and answers, with the error codes of the spec) and the start of a session (`pkg/mcp/lifecycle`: `initialize` and the protocol version, 2025-11-25, 2025-06-18 or 2025-03-26, the first the one the client asks for; `Implementation` takes an optional `description`).
- Add the server (`pkg/mcp/server`): tools (the input schema and the arguments from a struct), resources (text or bytes) and prompts declared as plain functions in a registry, served over stdio with `serve_stdio`, with pages for the lists and the error codes of the spec.
- Over HTTP the client polls a stream that the server closes after each event, as long as each stream gives a new event id, waiting the `retry` the server asks for (100 ms when it gives none).
