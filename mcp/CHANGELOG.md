# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

Needs Agentica 0.40.0.

- Add the MCP client of agc-agent: it starts a server on stdio or opens a session on Streamable HTTP, lists the tools (every page) and calls them, and starts the server again after it failed. Its options take `client_name`, the name it gives in `initialize`. It refuses a server whose protocol version it does not speak on stdio too (before, only over HTTP), and fails a call at once when the server answers it with a broken message. A server that refuses `initialize` is `mcp.unavailable` on both transports.
- Add the JSON-RPC 2.0 messages (`pkg/mcp/jsonrpc`: requests, notifications and answers, with the error codes of the spec) and the start of a session (`pkg/mcp/lifecycle`: `initialize` and the protocol version, 2025-06-18 or 2025-03-26).
