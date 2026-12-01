## MCP on Streamable HTTP, the server side: one endpoint, where each message from the client is a POST. `initialize`
## starts a session, whose id the answer gives in `Mcp-Session-Id`; each later request carries it, and a DELETE ends
## it. A request is answered with JSON, or with an SSE stream of one event when `stream` is set; a notification or an
## answer gets 202. The server sends no messages of its own yet, so a GET is 405.
##
## Before the session, each request passes two checks: an `Origin` header that is not in `origins` is 403 (a browser
## page of another site, or DNS rebinding), and `auth`, when given, refuses with 401. No CORS headers are sent, so a
## browser page can call only from its own origin, and only when that origin is in `origins`. A session that is idle
## for `idle_ms` ends. The requests of all the sessions run at once, each in the task of its connection.

import Dispatch from "dispatch"
import HTTP from "std/http"
import JsonRpc from "jsonrpc"
import Offer from "registry"
import {Message} from "jsonrpc"

## The kind of the error of options that cannot be served.
OPTIONS = "mcp.options"

## How the endpoint serves.
struct HttpOptions
  ## The path of the endpoint.
  path: String = "/mcp"
  ## The `Origin` values that may call, such as `http://localhost:8080` for a page of the server itself. A request
  ## with no `Origin`, from a program and not a browser, is served.
  origins: List[String] = []
  ## Answers each request as an SSE stream of one event instead of JSON.
  stream: Bool = false
  ## The largest body of `serve_http`; a server that mounts the endpoint sets its own (`HTTP.ServerOptions`).
  max_body_bytes: Int = 4_194_304
  ## The most sessions at once; an `initialize` past it, when no session is idle, gets 503.
  max_sessions: Int = 1000
  ## How long a session lives with no request (30 minutes unless given); after it the session is 404.
  idle_ms: Int = 1_800_000
end

## A check of each request, before it is served: it gives who sent it (`""` when it does not tell people apart), or
## an `error` that refuses it with 401 and the error's message. A session belongs to who opened it: a request of
## another one is 404.
type Auth = Fn[HTTP.Request, Result[String]]

## The check of `Authorization: Bearer TOKEN`: the scheme in any case, the token in constant time. An empty token
## refuses every request. Everyone with the token is the same `""`.
def bearer(token: String) -> Auth
  ->(request: HTTP.Request) {
    given = HTTP.header_values(request.headers, "authorization").join(",")
    scheme = given.slice(0, [given.length, 7].min.unwrap!)
    sent = given.slice(scheme.length, given.length - scheme.length)
    if scheme.downcase == "bearer " and not token.empty? and OpenSSL.HMAC.secure_compare(sent.bytes, token.bytes)
      return ok("")
    end

    error("a bearer token is needed")
  }
end

## The endpoint as an `HTTP.App`. A registry that cannot be served is an `mcp.registry` error, and options that
## cannot (`max_sessions` or `idle_ms` under 1) an `mcp.options` error.
def http_app(
  registry: Offer.Registry,
  options: HttpOptions = HttpOptions(),
  auth: Optional[Auth] = none,
) -> Result[HTTP.App]
  ready = try Offer.check(registry)
  if options.max_sessions < 1 or options.idle_ms < 1
    return error("mcp: max_sessions and idle_ms must be at least 1", kind: OPTIONS)
  end

  sessions = Sessions(
    versions: ATS.new(),
    seen: ATS.new(),
    owners: ATS.new(),
    levels: ATS.new(),
    running: ATS.new(),
    counts: ATS.new(),
    events: ATS.new(),
    streams: ATS.new(),
  )

  ok(->(request: HTTP.Request, body: HTTP.RequestBody) { ok(answer(ready, options, auth, sessions, request, body)) })
end

## The app that serves `mcp` on `path` and `rest` on every other path: an MCP endpoint in another app, such as a Bond
## app (`Bond.handle_stream`). `path` is the `path` of the options of `mcp`.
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
# The messages of a session that wait for its GET stream: the last KEEP, polled every POLL_MS.
KEEP = 100
POLL_MS = 50

# The version of each session, which only `opened` writes, and the time of its last request; who opened it and the
# level of log messages it wants; the requests in flight (`session|id`); and the messages for its GET stream, counted
# per session and kept as `session|n`, with the number of the last GET stream, the one that sends them.
struct Sessions
  versions: ATS[String, String]
  seen: ATS[String, Int]
  owners: ATS[String, String]
  levels: ATS[String, String]
  running: ATS[String, Bool]
  counts: ATS[String, Int]
  events: ATS[String, String]
  streams: ATS[String, Int]
end

def answer(
  registry: Offer.Registry,
  options: HttpOptions,
  auth: Optional[Auth],
  sessions: Sessions,
  request: HTTP.Request,
  body: HTTP.RequestBody,
) -> HTTP.Answer
  return empty(404, []) if request.path != options.path

  origin = header(request, "origin")
  return empty(403, []) if not origin.empty? and not options.origins.include?(origin)

  checked = auth.map { |check| check.call(request) }.unwrap_or(ok(""))
  if not checked.ok?
    return whole(401, [HTTP.Header(name: "WWW-Authenticate", value: "Bearer")], checked.message.bytes, "text/plain")
  end

  who = checked.unwrap!
  case request.method
    "POST" -> post(registry, options, sessions, who, request, body)
    "GET" -> get(options, sessions, who, request)
    "DELETE" -> delete(options, sessions, who, request)
    _ -> empty(405, [HTTP.Header(name: "Allow", value: "GET, POST, DELETE")])
  end
end

def post(
  registry: Offer.Registry,
  options: HttpOptions,
  sessions: Sessions,
  who: String,
  request: HTTP.Request,
  body: HTTP.RequestBody,
) -> HTTP.Answer
  accepted = accepted_types(request)
  return empty(406, []) if not accepted.include?("application/json") or not accepted.include?("text/event-stream")

  data = HTTP.read_all(body, options.max_body_bytes)
  return HTTP.body_refusal(data.message) if not data.ok?

  text = String.from_bytes(data.unwrap!).unwrap_or("")
  decoded = JsonRpc.decode(text)
  case decoded
    ok(_) -> nil
    error(e) -> return json(400, [], Dispatch.refused(text, e))
  end

  message = decoded.unwrap!
  return opened(registry, options, sessions, who, message) if initialize?(message) and header(request, SESSION).empty?

  id = header(request, SESSION)
  return empty(400, []) if id.empty?

  known = live(options, sessions, id, who)
  return empty(404, []) if known.none?

  version = known.unwrap!
  asked = header(request, VERSION)
  return empty(400, []) if not asked.empty? and asked != version

  session = Dispatch.Session(version: version, level: sessions.levels.get(id).unwrap_or("info"))
  return streamed(registry, sessions, id, session, message) if options.stream and request?(message)

  link = Dispatch.Link(
    send: ->(note: Message) { queue(sessions, id, note) },
    running: sessions.running,
    prefix: "#{id}|",
  )

  handled = handled_in(registry, sessions, id, session, message, link)
  case handled.reply
    some(reply) -> replied(options, [], reply)
    none -> empty(202, [])
  end
end

# A request answered on an SSE stream, with the notifications of its handler before its answer. A cancelled request
# ends the stream with no answer.
def streamed(
  registry: Offer.Registry,
  sessions: Sessions,
  id: String,
  session: Dispatch.Session,
  message: Message,
) -> HTTP.Answer
  events: Channel[Bytes] = Channel.new(16)
  link = Dispatch.Link(
    send: ->(note: Message) { _ = events.send(event_bytes(note), 60_000) },
    running: sessions.running,
    prefix: "#{id}|",
  )

  Task.spawn do
    reply = handled_in(registry, sessions, id, session, message, link).reply
    if reply.some?
      _ = events.send(event_bytes(reply.unwrap!), 60_000)
    end

    events.close
  end

  HTTP.Answer.Stream(HTTP.StreamResponse(status: 200, headers: sse_headers([]), body: events))
end

def handled_in(
  registry: Offer.Registry,
  sessions: Sessions,
  id: String,
  session: Dispatch.Session,
  message: Message,
  link: Dispatch.Link,
) -> Dispatch.Handled
  handled = Dispatch.handle(registry, session, message, link)
  if handled.session.level != session.level
    sessions.levels.put(id, handled.session.level)
  end

  handled
end

# The GET stream of a session: the messages that are not the answer to a request, from the one after `Last-Event-ID`
# while it is kept, or else from the next one. A new GET stream of the session ends the one before it.
def get(options: HttpOptions, sessions: Sessions, who: String, request: HTTP.Request) -> HTTP.Answer
  return empty(406, []) if not accepted_types(request).include?("text/event-stream")

  id = header(request, SESSION)
  return empty(400, []) if id.empty?
  return empty(404, []) if live(options, sessions, id, who).none?
  number = sessions.streams.add(id, 1)
  from = sessions.counts.get(id).unwrap_or(0) + 1
  last = header(request, "last-event-id").to_i
  if last.ok?
    from = last.unwrap! + 1
  end

  body: Channel[Bytes] = Channel.new(16)
  Task.spawn do pump(sessions, id, number, from, body) end
  HTTP.Answer.Stream(HTTP.StreamResponse(status: 200, headers: sse_headers([]), body: body))
end

# Sends the messages of the session from `from` on as they come, until the session ends, the client leaves or another
# GET stream takes over.
def pump(sessions: Sessions, id: String, number: Int, from: Int, body: Channel[Bytes]) -> Void
  at = from
  while sessions.streams.get(id).unwrap_or(0) == number and not body.closed?
    at = [at, sessions.counts.get(id).unwrap_or(0) - KEEP + 1].max.unwrap!
    case sessions.events.get("#{id}|#{at}")
      ok(text) ->
        break if not body.send("id: #{at}\nevent: message\ndata: #{text}\n\n".bytes, 60_000).ok?

        at = at + 1
      error(_) -> Task.sleep(POLL_MS)
    end
  end

  body.close
end

# Keeps a message for the GET stream of the session, and drops the one KEEP before it.
def queue(sessions: Sessions, id: String, message: Message) -> Void
  n = sessions.counts.add(id, 1)
  sessions.events.put("#{id}|#{n}", JsonRpc.encode(message))
  sessions.events.delete("#{id}|#{n - KEEP}")
end

# A new session for `initialize`, kept only when the server agreed on a version.
def opened(
  registry: Offer.Registry,
  options: HttpOptions,
  sessions: Sessions,
  who: String,
  message: Message,
) -> HTTP.Answer
  sweep(options, sessions)
  return empty(503, []) if sessions.versions.size >= options.max_sessions

  quiet = Dispatch.Link(send: ->(_note: Message) { nil }, running: sessions.running, prefix: "-|")
  handled = Dispatch.handle(registry, Dispatch.Session(), message, quiet)
  reply = handled.reply.unwrap!
  return replied(options, [], reply) if handled.session.version.empty?

  id = OpenSSL.Random.hex(16)
  sessions.seen.put(id, Time.monotonic_ms())
  sessions.owners.put(id, who)
  sessions.versions.put(id, handled.session.version)
  if sessions.versions.size > options.max_sessions
    ended(sessions, id)
    return empty(503, [])
  end

  replied(options, [HTTP.Header(name: "Mcp-Session-Id", value: id)], reply)
end

def delete(options: HttpOptions, sessions: Sessions, who: String, request: HTTP.Request) -> HTTP.Answer
  id = header(request, SESSION)
  return empty(400, []) if id.empty?
  return empty(404, []) if live(options, sessions, id, who).none?

  ended(sessions, id)
  empty(200, [])
end

# Ends the sessions that are idle, once there is no room for another.
def sweep(options: HttpOptions, sessions: Sessions) -> Void
  return if sessions.versions.size < options.max_sessions

  now = Time.monotonic_ms()
  for id in sessions.versions.keys
    next if sessions.seen.get(id).unwrap_or(now) >= now - options.idle_ms

    ended(sessions, id)
  end
end

# The version of a session that is still live, which this request keeps live; an idle one ends here. A session at
# the idle limit may still end in a `sweep` while one of its requests is answered. The time is
# written after the version is read, so a session that ends meanwhile is seen gone on the second read.
def live(options: HttpOptions, sessions: Sessions, id: String, who: String) -> Optional[String]
  version = sessions.versions.get(id)
  return none if not version.ok? or sessions.owners.get(id).unwrap_or("") != who

  now = Time.monotonic_ms()
  if sessions.seen.get(id).unwrap_or(0) < now - options.idle_ms
    ended(sessions, id)
    return none
  end

  sessions.seen.put(id, now)
  if not sessions.versions.has_key?(id)
    sessions.seen.delete(id)
    return none
  end

  some(version.unwrap!)
end

def ended(sessions: Sessions, id: String) -> Void
  sessions.versions.delete(id)
  sessions.seen.delete(id)
  sessions.owners.delete(id)
  sessions.levels.delete(id)
  sessions.streams.delete(id)
  count = sessions.counts.get(id).unwrap_or(0)
  sessions.counts.delete(id)
  for n in [count - KEEP + 1, 1].max.unwrap!..count
    sessions.events.delete("#{id}|#{n}")
  end
end

def request?(message: Message) -> Bool
  case message
    Message.Request(_) -> true
    _ -> false
  end
end

def accepted_types(request: HTTP.Request) -> List[String]
  HTTP.header_values(request.headers, "accept").join(",").downcase.split(",").map { |t| t.split(";")[0].strip }
end

def event_bytes(message: Message) -> Bytes = "event: message\ndata: #{JsonRpc.encode(message)}\n\n".bytes

def sse_headers(headers: List[HTTP.Header]) -> List[HTTP.Header]
  (
    headers +
    [
      HTTP.Header(name: "Content-Type", value: "text/event-stream"),
      HTTP.Header(name: "Cache-Control", value: "no-cache"),
    ]
  )
end

def initialize?(message: Message) -> Bool
  case message
    Message.Request(call) -> call.method == "initialize"
    _ -> false
  end
end

def replied(options: HttpOptions, headers: List[HTTP.Header], reply: Message) -> HTTP.Answer
  return json(200, headers, reply) if not options.stream

  whole(
    200,
    headers.push(HTTP.Header(name: "Cache-Control", value: "no-cache")),
    event_bytes(reply),
    "text/event-stream",
  )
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
