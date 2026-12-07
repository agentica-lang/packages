## The start of an MCP session: the client sends `initialize` with the protocol version it wants, the server answers
## with the version they will speak, and the client sends `notifications/initialized`. Pure.
##
## A server speaks the versions with Streamable HTTP. A client also takes 2024-11-05 from a server, on stdio and on
## Streamable HTTP; the older HTTP+SSE transport of that version is not spoken.

import JsonRpc from "jsonrpc"
import {Call, Message} from "jsonrpc"

## The newest version, the one a client asks for.
LATEST = "2025-11-25"
## The versions spoken, newest first.
VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26"]
## The older versions a client takes from a server that answers `initialize` with one; a server never answers them.
OLDER = ["2024-11-05"]
INITIALIZE = "initialize"
INITIALIZED = "notifications/initialized"
PING = "ping"
## The kind of the error of an `initialize` request or answer that cannot be read.
INVALID = "mcp.lifecycle"

## A client or a server: its name and version, and a description for people (2025-11-25; `""` for none).
struct Implementation
  name: String
  version: String
  description: String = ""
end

## The params of `initialize`.
struct Hello
  protocol_version: String = LATEST
  capabilities: JSON.Value
  client: Implementation
end

## The result of `initialize`.
struct Welcome
  protocol_version: String
  capabilities: JSON.Value
  server: Implementation
  ## How to use the server, for a model; `""` when it gives none.
  instructions: String = ""
end

## Whether this package speaks `version`.
def supported?(version: String) -> Bool = VERSIONS.include?(version)

## Whether a client goes on with a server that answers `initialize` with `version`.
def accepted?(version: String) -> Bool = supported?(version) or OLDER.include?(version)

## The version a server answers to a client that asks for `wanted`: that one when spoken, else the newest.
def negotiate(wanted: String) -> String
  return wanted if supported?(wanted)

  LATEST
end

def hello_json(hello: Hello) -> JSON.Value
  JSON.object({
    "protocolVersion": JSON.from(hello.protocol_version),
    "capabilities": hello.capabilities,
    "clientInfo": implementation_json(hello.client),
  })
end

def read_hello(params: JSON.Value) -> Result[Hello]
  ok(
    Hello(
      protocol_version: try text_at(params, "protocolVersion"),
      capabilities: try object_at(params, "capabilities"),
      client: try implementation_at(params, "clientInfo"),
    ),
  )
end

def welcome_json(welcome: Welcome) -> JSON.Value
  fields = {
    "protocolVersion": JSON.from(welcome.protocol_version),
    "capabilities": welcome.capabilities,
    "serverInfo": implementation_json(welcome.server),
  }

  return JSON.object(fields) if welcome.instructions.empty?

  JSON.object(fields.put("instructions", JSON.from(welcome.instructions)))
end

## The result of `initialize`. A version that is neither spoken nor older (`OLDER`) is an error: the client must not go on. A server that
## leaves out `capabilities` or a part of `serverInfo` is still taken, with `{}` and `""` for them, as the client of
## agc-agent took it.
def read_welcome(result: JSON.Value) -> Result[Welcome]
  version = try text_at(result, "protocolVersion")
  if not accepted?(version)
    wanted = (VERSIONS + OLDER).join(", ")
    return error("mcp: the server speaks MCP #{version.inspect}, not one of #{wanted}", kind: INVALID)
  end

  info = object_at(result, "serverInfo").unwrap_or(JSON.object({}))
  server = Implementation(
    name: loose_text(info, "name"),
    version: loose_text(info, "version"),
    description: loose_text(info, "description"),
  )

  ok(
    Welcome(
      protocol_version: version,
      capabilities: object_at(result, "capabilities").unwrap_or(JSON.object({})),
      server: server,
      instructions: loose_text(result, "instructions"),
    ),
  )
end

## The answer of a client to a request of the server: `{}` to `ping`, and method not found to any other, since the
## client offers no capability.
def answer(call: Call) -> Message
  return JsonRpc.reply(call.id, JSON.object({})) if call.method == PING

  JsonRpc.refuse(call.id, JsonRpc.METHOD_NOT_FOUND, "method not found: #{call.method}")
end

private

def implementation_json(implementation: Implementation) -> JSON.Value
  fields = {"name": JSON.from(implementation.name), "version": JSON.from(implementation.version)}
  return JSON.object(fields) if implementation.description.empty?

  JSON.object(fields.put("description", JSON.from(implementation.description)))
end

def implementation_at(json: JSON.Value, key: String) -> Result[Implementation]
  object = try object_at(json, key)
  name = try text_at(object, "name")
  ok(
    Implementation(
      name: name,
      version: try text_at(object, "version"),
      description: loose_text(object, "description"),
    ),
  )
end

def loose_text(json: JSON.Value, key: String) -> String = text_at(json, key).unwrap_or("")

def text_at(json: JSON.Value, key: String) -> Result[String]
  case JSON.get(json, key)
    ok(value) if JSON.kind(value) == "string" -> ok(JSON.string(value).unwrap!)
    _ -> error("mcp: no string #{key.inspect} in #{INITIALIZE}", kind: INVALID)
  end
end

def object_at(json: JSON.Value, key: String) -> Result[JSON.Value]
  case JSON.get(json, key)
    ok(value) if JSON.kind(value) == "object" -> ok(value)
    _ -> error("mcp: no object #{key.inspect} in #{INITIALIZE}", kind: INVALID)
  end
end
