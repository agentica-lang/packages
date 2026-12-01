## MCP on Streamable HTTP, the server side: one endpoint, where each message from the client is a POST. `initialize`
## starts a session, whose id the answer gives in `Mcp-Session-Id`; each later request carries it, and a DELETE ends
## it. A request is answered with JSON, or with an SSE stream of one event when `stream` is set; a notification or an
## answer gets 202. The server sends no messages of its own yet, so a GET is 405.
##
## Before the session, each request passes two checks: an `Origin` header that is not in `origins` is 403 (a browser
## page of another site, or DNS rebinding), and `auth`, when given, refuses with 401. The requests of all the sessions
## run at once, each in the task of its connection.

import Dispatch from "dispatch"
import HTTP from "std/http"
import JsonRpc from "jsonrpc"
import Offer from "registry"
import {Message} from "jsonrpc"

## How the endpoint serves.
struct HttpOptions
  ## The path of the endpoint.
  path: String = "/mcp"
  ## The `Origin` values that may call, such as `https://app.example.com`. A request with no `Origin`, from a program
  ## and not a browser, is served.
  origins: List[String] = []
  ## Answers each request as an SSE stream of one event instead of JSON.
  stream: Bool = false
  max_body_bytes: Int = 4_194_304
  ## The most sessions at once; an `initialize` past it gets 503.
  max_sessions: Int = 1000
end

## A check of each request, before it is served: an `error` refuses it with 401 and the error's message.
type Auth = Fn[HTTP.Request, Result[Void]]

## The check of `Authorization: Bearer TOKEN`, in constant time.
def bearer(token: String) -> Auth
  wanted = "Bearer #{token}".bytes
  ->(request: HTTP.Request) {
    given = HTTP.header_values(request.headers, "authorization").join(",")
    return ok() if OpenSSL.HMAC.secure_compare(given.bytes, wanted)

    error("a bearer token is needed")
  }
end

## The endpoint as an `HTTP.App`. A registry that cannot be served is an `mcp.registry` error.
def http_app(
  registry: Offer.Registry,
  options: HttpOptions = HttpOptions(),
  auth: Optional[Auth] = none,
) -> Result[HTTP.App]
  ready = try Offer.check(registry)
  sessions: ATS[String, String] = ATS.new()
  ok(->(request: HTTP.Request, body: HTTP.RequestBody) { ok(answer(ready, options, auth, sessions, request, body)) })
end

## The app that serves `mcp` on `path` and `rest` on every other path: an MCP endpoint in another app, such as a Bond
## app (`Bond.handle_answer`).
def mount(mcp: HTTP.App, path: String, rest: HTTP.App) -> HTTP.App
  ->(request: HTTP.Request, body: HTTP.RequestBody) {
    return mcp.call(request, body) if request.path == path

    rest.call(request, body)
  }
end

## Serves the endpoint alone on `host` and `port` (0 for a free one, `HTTP.local_port` tells which). The server
## belongs to the task that calls this, as for `HTTP.serve`.
def serve_http(
  registry: Offer.Registry,
  host: String,
  port: Int,
  options: HttpOptions = HttpOptions(),
  auth: Optional[Auth] = none,
) -> Result[HTTP.Server]
  app = try http_app(registry, options, auth)
  HTTP.serve(host, port, app, HTTP.ServerOptions(max_body_bytes: options.max_body_bytes))
end

private

SESSION = "mcp-session-id"
VERSION = "mcp-protocol-version"

def answer(
  registry: Offer.Registry,
  options: HttpOptions,
  auth: Optional[Auth],
  sessions: ATS[String, String],
  request: HTTP.Request,
  body: HTTP.RequestBody,
) -> HTTP.Answer
  return empty(404, []) if request.path != options.path

  origin = header(request, "origin")
  return empty(403, []) if not origin.empty? and not options.origins.include?(origin)

  checked = auth.map { |check| check.call(request) }.unwrap_or(ok())
  if not checked.ok?
    return whole(401, [HTTP.Header(name: "WWW-Authenticate", value: "Bearer")], checked.message.bytes, "text/plain")
  end

  case request.method
    "POST" -> post(registry, options, sessions, request, body)
    "DELETE" -> delete(sessions, request)
    _ -> empty(405, [HTTP.Header(name: "Allow", value: "POST, DELETE")])
  end
end

def post(
  registry: Offer.Registry,
  options: HttpOptions,
  sessions: ATS[String, String],
  request: HTTP.Request,
  body: HTTP.RequestBody,
) -> HTTP.Answer
  accept = header(request, "accept")
  return empty(406, []) if not accept.include?("application/json") or not accept.include?("text/event-stream")

  data = HTTP.read_all(body, options.max_body_bytes)
  return HTTP.body_refusal(data.message) if not data.ok?

  text = String.from_bytes(data.unwrap!).unwrap_or("")
  decoded = JsonRpc.decode(text)
  case decoded
    ok(_) -> nil
    error(e) -> return json(400, [], Dispatch.refused(text, e))
  end

  message = decoded.unwrap!
  return opened(registry, options, sessions, message) if initialize?(message) and header(request, SESSION).empty?

  id = header(request, SESSION)
  return empty(400, []) if id.empty?

  known = sessions.get(id)
  return empty(404, []) if not known.ok?

  version = known.unwrap!
  asked = header(request, VERSION)
  return empty(400, []) if not asked.empty? and asked != version

  handled = Dispatch.handle(registry, Dispatch.Session(version: version), message)
  case handled.reply
    some(reply) -> replied(options, [], reply)
    none -> empty(202, [])
  end
end

# A new session for `initialize`, kept only when the server agreed on a version.
def opened(
  registry: Offer.Registry,
  options: HttpOptions,
  sessions: ATS[String, String],
  message: Message,
) -> HTTP.Answer
  return empty(503, []) if sessions.size >= options.max_sessions

  handled = Dispatch.handle(registry, Dispatch.Session(), message)
  reply = handled.reply.unwrap!
  return replied(options, [], reply) if handled.session.version.empty?

  id = OpenSSL.Random.hex(16)
  sessions.put(id, handled.session.version)
  replied(options, [HTTP.Header(name: "Mcp-Session-Id", value: id)], reply)
end

def delete(sessions: ATS[String, String], request: HTTP.Request) -> HTTP.Answer
  id = header(request, SESSION)
  return empty(400, []) if id.empty?
  return empty(404, []) if not sessions.has_key?(id)

  sessions.delete(id)
  empty(200, [])
end

def initialize?(message: Message) -> Bool
  case message
    Message.Request(call) -> call.method == "initialize"
    _ -> false
  end
end

def replied(options: HttpOptions, headers: List[HTTP.Header], reply: Message) -> HTTP.Answer
  return json(200, headers, reply) if not options.stream

  event = "event: message\ndata: #{JsonRpc.encode(reply)}\n\n"
  whole(200, headers.push(HTTP.Header(name: "Cache-Control", value: "no-cache")), event.bytes, "text/event-stream")
end

def json(status: Int, headers: List[HTTP.Header], reply: Message) -> HTTP.Answer
  whole(status, headers, JsonRpc.encode(reply).bytes, "application/json")
end

def whole(status: Int, headers: List[HTTP.Header], body: Bytes, content_type: String) -> HTTP.Answer
  typed = headers.push(HTTP.Header(name: "Content-Type", value: content_type))
  HTTP.Answer.Whole(HTTP.Response(status: status, headers: typed, body: body))
end

def empty(status: Int, headers: List[HTTP.Header]) -> HTTP.Answer
  HTTP.Answer.Whole(HTTP.Response(status: status, headers: headers, body: "".bytes))
end

def header(request: HTTP.Request, name: String) -> String
  values = HTTP.header_values(request.headers, name)
  return "" if values.empty?

  values[0]
end
