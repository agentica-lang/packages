---
title: mcp
description: The Model Context Protocol in Agentica. A client for MCP servers on stdio or Streamable HTTP, and the JSON-RPC 2.0 core. A server comes next.
category: Web and HTTP
keywords: [mcp, model-context-protocol, json-rpc, llm, agents, tools]
---

`mcp` speaks the Model Context Protocol (MCP), the protocol that lets an agent use the tools of a server. It is written in Agentica, with no C.

## Status

Not released yet. The package grows one piece at a time ([packages#333](https://github.com/agentica-lang/packages/issues/333)), and `mcp-0.1.0` comes when it has both a client and a server. Today it has:

- the client: it starts a server on stdio, or opens a session with one on Streamable HTTP, lists its tools (every page) and calls them;
- the JSON-RPC 2.0 messages (`pkg/mcp/jsonrpc`) and the start of a session (`pkg/mcp/lifecycle`): `initialize`, the protocol version (2025-06-18 or 2025-03-26) and `notifications/initialized`.

## Example

A client starts its server on the first use, and starts it again on the next use after it failed:

```agentica {mode="check"}
import Mcp from "pkg/mcp/mcp"

def main() -> Void
  server = Mcp.Server(name: "files", command: "my-mcp-server", args: ["--root", "."])
  client = Mcp.start(server, Mcp.Options(timeout_ms: 10_000))
  case Mcp.call(client, "read_file", JSON.object({"path": JSON.from("README.md")}))
    ok(output) if output.is_error -> puts("the tool failed: #{output.text}")
    ok(output) -> puts(output.text)
    error(e) -> puts("#{e.kind}: #{e.message}")
  end

  Mcp.stop(client)
end
```

A server on HTTP is a `url`, with the headers to send, such as a bearer token: `Mcp.Server(name: "web", url: "https://example.com/mcp", headers: {"Authorization": "Bearer ..."})`.

The messages are plain values, written and read with no I/O:

```agentica
import JsonRpc from "pkg/mcp/jsonrpc"

def main() -> Void
  text = JsonRpc.encode(JsonRpc.request(1, "tools/list", JSON.object({})))
  puts(text)
  case JsonRpc.decode("{\"jsonrpc\": \"2.0\", \"id\": 1, \"error\": {\"code\": -32601, \"message\": \"no\"}}")
    ok(JsonRpc.Message.Response(answer)) -> puts(JsonRpc.outcome(answer).message)
    _ -> puts("not an answer")
  end
end
```

```output
{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}
mcp: no
```

## Errors

| Kind | When |
|---|---|
| `mcp.unavailable` | the server did not start, exited, could not be reached, answered nothing in time, speaks another protocol version or broke the protocol: it is stopped, and the next use starts it again |
| `mcp.rpc` | the server answered with a JSON-RPC error; its code is the `code` of the error |

A tool that fails says so in `Output.is_error`, not as an error.
