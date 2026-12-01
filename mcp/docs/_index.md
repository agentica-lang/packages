---
title: mcp
description: The Model Context Protocol in Agentica. A client for MCP servers on stdio or Streamable HTTP, and a server of tools, resources and prompts on stdio.
category: Web and HTTP
keywords: [mcp, model-context-protocol, json-rpc, llm, agents, tools]
---

`mcp` speaks the Model Context Protocol (MCP), the protocol that lets an agent use the tools of a server. It is written in Agentica, with no C.

## Status

Not released yet. The package grows one piece at a time ([packages#333](https://github.com/agentica-lang/packages/issues/333)), and `mcp-0.1.0` comes when it has both a client and a server. Today it has:

- the server: tools, resources and prompts declared as plain functions, served over stdio (`pkg/mcp/server`); Streamable HTTP, progress, logging and cancellation come next;
- the client: it starts a server on stdio, or opens a session with one on Streamable HTTP, lists its tools (every page) and calls them;
- the JSON-RPC 2.0 messages (`pkg/mcp/jsonrpc`) and the start of a session (`pkg/mcp/lifecycle`): `initialize`, the protocol version (2025-11-25, 2025-06-18 or 2025-03-26) and `notifications/initialized`.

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

## A server

A tool is a function of a struct: `JSON.schema` of the struct is its input schema, and its codec reads the arguments. Arguments that do not read as the struct are a failed tool result that names the problem, so a model can correct them. Run the program as the `command` of a client:

```agentica {mode="check"}
import Server from "pkg/mcp/server"

struct Echo
  text: String
end

def echo(args: Echo) -> Result[Server.ToolResult] = ok(Server.text(args.text))

def readme(_uri: String) -> Result[Server.Body] = ok(Server.Body.Text("Read me first."))

def main() -> Void
  registry = Server.registry("notes", "1.0.0")
    |> Server.tool("echo", "Gives the text back.", JSON.schema(Echo), Echo.codec, &echo)
    |> Server.resource(Server.Resource(uri: "note://readme", name: "readme", mime_type: "text/plain", read: &readme))

  case Server.serve_stdio(registry)
    ok(_) -> nil
    error(e) -> IO.warn(e.message)
  end
end
```

## API of the server

`import Server from "pkg/mcp/server"`. The handlers run one request at a time, in the order the requests come. On stdio, stdout carries the messages and nothing else: a handler that logs writes to stderr (`IO.warn`). A handler gives its failures as `error`; one that halts (an `unwrap!` of an error) ends the whole server, as it ends any program.

### Server.registry

`registry(name: String, version: String, instructions: String = "") -> Registry`

A server with nothing in it yet: its name and version, as `initialize` gives them, and instructions for a model.

### Server.Registry

`Registry(server: String, version: String, description: String = "", instructions: String = "", tools, resources, prompts, page_size: Int = 100)`

What a server offers. Build it with `registry` and the functions below; set the other fields with `with`: `registry.with(page_size: 20, description: "Notes of the team.")`. `page_size` is how many items a page of a list holds, and `description` is for people, in `serverInfo` (2025-11-25).

### Server.tool

`tool[T](registry: Registry, name: String, description: String, schema: JSON.Value, codec: Codec[T], handler: Fn[T, Result[ToolResult]]) -> Registry`

Adds a tool. A name has 1 to 128 letters, digits, `_`, `-` or `.`. `schema` and `codec` come from the same struct, `JSON.schema(Args)` and `Args.codec`: a generic function cannot make the schema from `T`. An `error` of the handler is a failed tool result with its message.

### Server.ToolResult

`ToolResult(content: List[JSON.Value], structured: Optional[JSON.Value] = none, is_error: Bool = false)`

What a tool gives: its content parts, as MCP writes them (text, images and others), its structured content, and whether it failed. A failed result is for the model to read, not a protocol error.

### Server.text, Server.json and Server.failure

`text(value: String) -> ToolResult` is one text part; `json(value: JSON.Value) -> ToolResult` is structured content, with the same value as text for a client that reads only text; `failure(message: String) -> ToolResult` is a failed result.

```agentica
import Server from "pkg/mcp/server"

def main() -> Void
  puts(Server.text("hi").content[0])
  sum = Server.json(JSON.object({"sum": JSON.from(5)}))
  puts("#{sum.content[0]} #{sum.structured.unwrap!}")
  failed = Server.failure("the disk is full")
  puts("#{failed.is_error} #{failed.content[0]}")
end
```

```output
{"type":"text","text":"hi"}
{"type":"text","text":"{\"sum\":5}"} {"sum":5}
true {"type":"text","text":"the disk is full"}
```

### Server.resource

`resource(registry: Registry, resource: Resource) -> Registry`

Adds a resource. An unknown URI is the error -32002, and an `error` of `read` -32603.

### Server.Resource and Server.Body

`Resource(uri: String, name: String, description: String = "", mime_type: String = "", read: Fn[String, Result[Body]])`

A resource: `read` gets the URI and gives a `Body`, `Body.Text(String)` or `Body.Binary(Bytes)`; bytes are sent as base64.

### Server.prompt

`prompt(registry: Registry, prompt: Prompt) -> Registry`

Adds a prompt. A required argument that is missing is the error -32602, and an `error` of `get` -32603.

### Server.Prompt, Server.Argument, Server.PromptMessage and Server.Role

`Prompt(name: String, description: String = "", arguments: List[Argument] = [], get: Fn[Map[String, String], Result[List[PromptMessage]]])` is a prompt: `get` takes the arguments a client gives and makes its messages. `Argument(name: String, description: String = "", required: Bool = false)` is one of its arguments. `PromptMessage(role: Role, text: String)` is one message, where `Role` is `Role.User` or `Role.Assistant`.

### Server.serve_stdio

`serve_stdio(registry: Registry) -> Result[Void]`

Serves the registry on stdin and stdout until stdin ends. A registry with a bad tool name, or a name or URI twice, is an `mcp.registry` error before any message is read. Before `initialize` only `ping` is served; an unknown method is -32601, and a line that is no message -32700 or -32600.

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

`negotiate(wanted: String) -> String` is the version a server answers: `wanted` when it is spoken (`VERSIONS`: 2025-11-25, 2025-06-18 and 2025-03-26), else `LATEST`. `supported?(version: String) -> Bool` says whether a version is spoken.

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
2025-11-25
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
