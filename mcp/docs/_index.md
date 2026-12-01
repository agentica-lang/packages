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

## API of the client

`import Mcp from "pkg/mcp/mcp"`. A client and its server are a resource: `stop` each client you `start`. A client sends one request at a time.

### Mcp.Server

`Server(name: String, command: String = "", args: List[String] = [], env: Map[String, String] = {}, log: String = "", cwd: String = ".", url: String = "", headers: Map[String, String] = {})`

How to reach a server: a `command` with its `args`, started on stdio in its own process group in the folder `cwd`, with `env` added to the environment and its stderr written to the file `log` (`""` leaves it on ours); or a `url` on Streamable HTTP, with `headers` sent on each request. A header value is never shown in an error, and neither is the query of the `url`.

### Mcp.Options

`Options(client_name: String = "agentica-mcp", start_ms: Int = 30_000, timeout_ms: Int = 60_000, max_message_bytes: Int = 4_194_304)`

`client_name` is the name the client gives in `initialize`. `start_ms` bounds the start of the server and its `initialize`; `timeout_ms` bounds one request, after the start (all the pages of `tools` share it). `max_message_bytes` is the largest JSON answer or event over HTTP.

### Mcp.start

`start(server: Server, options: Options = Options()) -> Client`

Makes the client. Nothing starts until the first `tools` or `call`.

### Mcp.tools

`tools(client: Client) -> Result[List[Tool]]`

The tools of the server, every page of `tools/list`, at most 100 pages; a cursor seen before ends the list.

### Mcp.call

`call(client: Client, name: String, arguments: JSON.Value) -> Result[Output]`

Calls the tool `name` with the JSON object `arguments`.

### Mcp.stop

`stop(client: Client) -> Void`

Stops the client, ends the HTTP session (a DELETE) or the server process and what it started.

### Mcp.Tool and Mcp.Output

`Tool(name: String, description: String, input_schema: JSON.Value)` is a tool of the server; a tool with no name is left out. `Output(text: String, is_error: Bool)` is what a call gave: the text parts joined by lines, other parts named (`[image image/png]`), or the structured content when there is no part, and whether the tool says it failed.

## API of the messages

`import JsonRpc from "pkg/mcp/jsonrpc"`. Pure.

### JsonRpc.Message

`Message.Request(Call)`, `Message.Notification(Note)` or `Message.Response(Answer)`. `Call(id: Id, method: String, params: Optional[JSON.Value] = none)` waits for an answer with its id; `Note(method: String, params: Optional[JSON.Value] = none)` has none. `params`, when given, is an object or an array. `Answer(id: Optional[Id], outcome: Outcome)` carries `Outcome.Success(JSON.Value)` or `Outcome.Failed(Failure)`, and has no id only when it answers a request that could not be read. `Id` is `Id.Number(Int)` or `Id.Text(String)`. `Failure(code: Int, message: String, data: Optional[JSON.Value] = none)`.

### JsonRpc.request, notification, reply and refuse

`request(id: Int, method: String, params: JSON.Value) -> Message`, `notification(method: String) -> Message`, `reply(id: Id, result: JSON.Value) -> Message` and `refuse(id: Id, code: Int, message: String) -> Message` build the common messages.

### JsonRpc.encode and JsonRpc.decode

`encode(message: Message) -> String` writes a message as JSON on one line; `decode(text: String) -> Result[Message]` reads one back. A text that is not JSON is an error of the kind `mcp.jsonrpc` with the code `PARSE_ERROR` (-32700), and JSON that is no message one with `INVALID_REQUEST` (-32600).

```agentica
import JsonRpc from "pkg/mcp/jsonrpc"

def main() -> Void
  text = JsonRpc.encode(JsonRpc.refuse(JsonRpc.Id.Text("a"), JsonRpc.METHOD_NOT_FOUND, "no such method"))
  puts(text)
  puts(JsonRpc.decode(text) == ok(JsonRpc.refuse(JsonRpc.Id.Text("a"), -32601, "no such method")))
  case JsonRpc.decode("{\"id\": 1}")
    ok(_) -> puts("a message")
    error(e) -> puts("#{e.kind} #{e.code.unwrap_or(0)}")
  end
end
```

```output
{"jsonrpc":"2.0","id":"a","error":{"code":-32601,"message":"no such method"}}
true
mcp.jsonrpc -32600
```

The other codes are `METHOD_NOT_FOUND` (-32601), `INVALID_PARAMS` (-32602) and `INTERNAL_ERROR` (-32603).

### JsonRpc.outcome

`outcome(answer: Answer) -> Result[JSON.Value]`

The result of an answer, or its failure as an error of the kind `mcp.rpc` with the failure's code as `code`.

## API of the session start

`import Lifecycle from "pkg/mcp/lifecycle"`. Pure.

### Lifecycle.Hello, Welcome and Implementation

`Hello(protocol_version: String = LATEST, capabilities: JSON.Value, client: Implementation)` is the params of `initialize`, and `Welcome(protocol_version: String, capabilities: JSON.Value, server: Implementation, instructions: String = "")` its result. `Implementation(name: String, version: String)` names a client or a server. `hello_json` and `welcome_json` write them; `read_hello` and `read_welcome` read them back. `read_welcome` refuses a version that is not spoken (kind `mcp.lifecycle`), and takes a missing `capabilities` or `serverInfo` as `{}` and `""`.

### Lifecycle.negotiate and supported?

`negotiate(wanted: String) -> String` is the version a server answers: `wanted` when it is spoken (`VERSIONS`: 2025-06-18 and 2025-03-26), else `LATEST`. `supported?(version: String) -> Bool` says whether a version is spoken.

```agentica
import Lifecycle from "pkg/mcp/lifecycle"

def main() -> Void
  puts(Lifecycle.negotiate("2025-03-26"))
  puts(Lifecycle.negotiate("2024-11-05"))
  puts(Lifecycle.supported?("2099-01-01"))
end
```

```output
2025-03-26
2025-06-18
false
```

### Lifecycle.answer

`answer(call: JsonRpc.Call) -> JsonRpc.Message`

What a client with no capability answers to a request of the server: `{}` to `ping`, and `METHOD_NOT_FOUND` to any other.

The modules `pkg/mcp/sse` and `pkg/mcp/tools` belong to the client and may change.

## Errors

| Kind | When |
|---|---|
| `mcp.unavailable` | the server did not start, exited, could not be reached, answered nothing in time, speaks another protocol version or broke the protocol: it is stopped, and the next use starts it again |
| `mcp.rpc` | the server answered with a JSON-RPC error; its code is the `code` of the error |

A tool that fails says so in `Output.is_error`, not as an error.
