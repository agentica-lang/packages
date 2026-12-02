## MCP 2026-07-28 on Streamable HTTP, the tools subset: no session and no `initialize`. Each request carries its
## version and the capabilities of its client in `_meta`, and its version, method and tool name again in headers,
## which must match the body. Served: `server/discover`, `tools/list` and `tools/call`; every result says
## `resultType: complete` and names the server in `_meta`. Pure.

import Context from "context"
import Lifecycle from "lifecycle"
import Offer from "registry"
import {Answer, Call, Failure, Message, Outcome} from "jsonrpc"

## The modern versions spoken.
VERSIONS = ["2026-07-28"]

## The methods served to a modern request; another one is method not found.
METHODS = ["server/discover", "tools/list", "tools/call"]

## The method that tells the versions, the capabilities and the name of the server.
DISCOVER = "server/discover"

## The code of headers that do not match the body, or are missing.
HEADER_MISMATCH = -32020

## The code of a version that is not spoken; its `data` lists the versions that are.
UNSUPPORTED_VERSION = -32022

## How long a client may keep `server/discover` and `tools/list` of a registry that is not live (5 minutes); a live
## registry says 0.
TTL_MS = 300_000

## The headers of a request that mirror its body.
struct Mirrored
  version: String = ""
  method: String = ""
  name: String = ""
end

## Whether `call` speaks a modern version: its `_meta` names a version that `initialize` does not speak, or its
## `MCP-Protocol-Version` header (`header`) does. A version that no era speaks counts as modern, so that it gets
## `UNSUPPORTED_VERSION`. `initialize` is never modern: it starts the older protocol.
def modern?(call: Call, header: String) -> Bool
  return false if call.method == Lifecycle.INITIALIZE
  return VERSIONS.include?(header) if not JSON.get(meta_of(call), PROTOCOL).ok?

  not Lifecycle.supported?(text_at(meta_of(call), PROTOCOL))
end

## The refusal of a modern request that cannot be served: a `_meta` without its version is `INVALID_PARAMS`; a version
## not spoken `UNSUPPORTED_VERSION`, before any other check, since a later version may carry other fields; a `_meta`
## without the capabilities of its client, or with a log level that is not one, `INVALID_PARAMS`; headers that do not
## match `HEADER_MISMATCH`. On HTTP each one is a 400.
def refusal(call: Call, headers: Mirrored) -> Optional[Message]
  meta = meta_of(call)
  version = text_at(meta, PROTOCOL)
  return refused(call, -32602, "_meta needs #{PROTOCOL}", none) if version.empty?

  if not VERSIONS.include?(version)
    supported = JSON.array((VERSIONS + Lifecycle.VERSIONS).map { |v| JSON.from(v) })
    data = JSON.object({"supported": supported, "requested": JSON.from(version)})
    return refused(call, UNSUPPORTED_VERSION, "Unsupported protocol version", some(data))
  end

  capabilities = JSON.kind(JSON.get(meta, CAPABILITIES).unwrap_or(JSON.null()))
  return refused(call, -32602, "_meta needs #{CAPABILITIES}", none) if capabilities != "object"
  return refused(call, -32602, "an unknown #{LOG_LEVEL}", none) if level_of(call) == "?"

  return mismatch(call, "MCP-Protocol-Version", headers.version, version) if headers.version != version
  return mismatch(call, "Mcp-Method", headers.method, call.method) if headers.method != call.method

  if call.method == "tools/call"
    name = text_at(call.params.unwrap_or(JSON.object({})), "name")
    sent = decoded(headers.name)
    return mismatch(call, "Mcp-Name", headers.name, name) if sent.none? or sent.unwrap! != name
  end

  none
end

## The level of log messages the client of `call` wants: none (`""`) unless its `_meta` names one, and `"?"` for a
## level that is not one.
def level_of(call: Call) -> String
  given = JSON.get(meta_of(call), LOG_LEVEL)
  return "" if not given.ok?

  level = JSON.string(given.unwrap!).unwrap_or("")
  return "?" if not Context.LEVELS.include?(level)

  level
end

## The version of a modern request that passed `refusal`.
def version_of(call: Call) -> String = text_at(meta_of(call), PROTOCOL)

## The answer to `server/discover`.
def discovered(registry: Offer.Registry, call: Call) -> Message
  fields = {
    "supportedVersions": JSON.array(VERSIONS.map { |v| JSON.from(v) }),
    "capabilities": JSON.object({"tools": JSON.object({}), "logging": JSON.object({})}),
  }

  if not registry.instructions.empty?
    fields = fields.put("instructions", JSON.from(registry.instructions))
  end

  shaped(registry, call.method, reply(call, JSON.object(fields)))
end

## `answer` as a modern result: `resultType` and the name of the server in `_meta`, and for a list or `server/discover`
## how long it may be kept (`ttlMs`, and always `cacheScope: private`, since an `Auth` may tell callers apart). An error is as
## it is.
def shaped(registry: Offer.Registry, method: String, answer: Message) -> Message
  case answer
    Message.Response(sent) ->
      case sent.outcome
        Outcome.Success(result) ->
          Message.Response(sent.with(outcome: Outcome.Success(result_of(registry, method, result))))
        _ -> answer
      end

    _ -> answer
  end
end

private

PROTOCOL = "io.modelcontextprotocol/protocolVersion"
CAPABILITIES = "io.modelcontextprotocol/clientCapabilities"
LOG_LEVEL = "io.modelcontextprotocol/logLevel"
SERVER_INFO = "io.modelcontextprotocol/serverInfo"
BASE64_OPEN = "=?base64?"
BASE64_CLOSE = "?="

def result_of(registry: Offer.Registry, method: String, result: JSON.Value) -> JSON.Value
  fields = case JSON.node(result)
    JSON.Node.Object(given) -> given
    _ -> {}
  end

  server = {"name": JSON.from(registry.server), "version": JSON.from(registry.version)}
  meta = case JSON.node(JSON.get(result, "_meta").unwrap_or(JSON.object({})))
    JSON.Node.Object(given) -> given
    _ -> {}
  end

  fields = (
    fields.put("resultType", JSON.from("complete"))
      .put("_meta", JSON.object(meta.put(SERVER_INFO, JSON.object(server))))
  )

  return JSON.object(fields) if method != DISCOVER and method != "tools/list"

  ttl = TTL_MS
  if registry.live.some?
    ttl = 0
  end

  JSON.object(fields.put("ttlMs", JSON.from(ttl)).put("cacheScope", JSON.from("private")))
end

# A header value as the client meant it: Base64 between `=?base64?` and `?=`, else as it is.
def decoded(value: String) -> Optional[String]
  return some(value) if not value.start_with?(BASE64_OPEN) or not value.end_with?(BASE64_CLOSE)
  return none if value.length < BASE64_OPEN.length + BASE64_CLOSE.length

  inner = value.slice(BASE64_OPEN.length, value.length - BASE64_OPEN.length - BASE64_CLOSE.length)
  bytes = Base64.strict_decode64(inner)
  return none if not bytes.ok?

  text = String.from_bytes(bytes.unwrap!)
  return none if not text.ok?

  some(text.unwrap!)
end

def mismatch(call: Call, header: String, sent: String, body: String) -> Optional[Message]
  why = "Header mismatch: #{header} header value #{sent.inspect} does not match body value #{body.inspect}"
  refused(call, HEADER_MISMATCH, why, none)
end

def refused(call: Call, code: Int, message: String, data: Optional[JSON.Value]) -> Optional[Message]
  failure = Failure(code: code, message: message, data: data)
  some(Message.Response(Answer(id: some(call.id), outcome: Outcome.Failed(failure))))
end

def reply(call: Call, result: JSON.Value) -> Message
  Message.Response(Answer(id: some(call.id), outcome: Outcome.Success(result)))
end

def meta_of(call: Call) -> JSON.Value
  JSON.get(call.params.unwrap_or(JSON.object({})), "_meta").unwrap_or(JSON.object({}))
end

def text_at(json: JSON.Value, key: String) -> String
  JSON.string(JSON.get(json, key).unwrap_or(JSON.null())).unwrap_or("")
end
