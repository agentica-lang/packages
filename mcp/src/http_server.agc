## MCP on Streamable HTTP, the server side: one endpoint, where each message from the client is a POST. A request of
## MCP 2026-07-28 (`_meta` with its version) is served with no session (`src/modern.agc`); `initialize` starts the
## older protocol, 2025-03-26 to 2025-11-25, with or without sessions (`sessions`). With sessions, `initialize` starts
## a session, whose id the answer gives in `Mcp-Session-Id`; each later request carries it, and a DELETE ends
## it. A request is answered with JSON, or with an SSE stream: of one event when `stream` is set, and of the
## notifications of its handler and then the answer once the handler sends one. A notification or an answer gets 202.
## A GET opens the stream of a session, which tells the changes of a live registry and resumes after `Last-Event-ID`;
## the server of a registry that is not live has nothing to send outside a request, so a GET is 405.
##
## Before the session, each request passes two checks: an `Origin` header that is not in `origins` is 403 (a browser
## page of another site, or DNS rebinding), and `auth`, when given, refuses with 401. No CORS headers are sent, so a
## browser page can call only from its own origin, and only when that origin is in `origins`. A session that is idle
## for `idle_ms` ends. The requests of all the sessions run at once, each in a task of its own.
##
## Without sessions the endpoint holds none: `initialize` gives no `Mcp-Session-Id`, each request stands on its own
## with the version of its `MCP-Protocol-Version` (2025-03-26 when it has none, as the spec says), and DELETE and GET
## are 405.

import Dispatch from "dispatch"
import HTTP from "std/http"
import JsonRpc from "jsonrpc"
import Lifecycle from "lifecycle"
import Modern from "modern"
import Offer from "registry"
import {Call, Message} from "jsonrpc"

## The kind of the error of options that cannot be served.
OPTIONS = "mcp.options"

## How the endpoint serves.
struct HttpOptions
  ## The path of the endpoint.
  path: String = "/mcp"
  ## The `Origin` values that may call, such as `http://localhost:8080` for a page of the server itself. A request
  ## with no `Origin`, from a program and not a browser, is served.
  origins: List[String] = []
  ## Answers with SSE even a request whose handler sends no notification.
  stream: Bool = false
  ## The largest body of `serve_http`; a server that mounts the endpoint sets its own (`HTTP.ServerOptions`).
  max_body_bytes: Int = 4_194_304
  ## The most sessions at once; an `initialize` past it, when no session is idle, gets 503.
  max_sessions: Int = 1000
  ## The most sessions of one identity (what `Auth` gives) at once; its `initialize` past it, when none of its
  ## sessions is idle, gets 429, and the other identities go on. The identity `""` (no `Auth`, or `bearer`) has only
  ## `max_sessions`.
  max_sessions_per_identity: Int = 100
  ## How long a session lives with no request (30 minutes unless given); after it the session is 404.
  idle_ms: Int = 1_800_000
  ## Whether `initialize` starts a session; by default only for a live registry, whose changes go out on the GET
  ## stream of each session. Without sessions no request needs one, the limits of sessions do not apply, and a
  ## `logging/setLevel` lasts for its own request only; a live registry needs them.
  sessions: Optional[Bool] = none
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
## cannot (`max_sessions`, `max_sessions_per_identity` or `idle_ms` under 1, or a live registry with no `sessions`) an
## `mcp.options` error.
def http_app(
  registry: Offer.Registry,
  options: HttpOptions = HttpOptions(),
  auth: Optional[Auth] = none,
) -> Result[HTTP.App]
  ready = try Offer.check(registry)
  if [options.max_sessions, options.max_sessions_per_identity, options.idle_ms].min.unwrap! < 1
    return error("mcp: max_sessions, max_sessions_per_identity and idle_ms must be at least 1", kind: OPTIONS)
  end

  held = options.sessions.unwrap_or(registry.live.some?)
  if not held and registry.live.some?
    return error("mcp: a live registry needs sessions, to tell its changes on their streams", kind: OPTIONS)
  end

  sessions = Sessions(
    held: held,
    versions: ATS.new(),
    seen: ATS.new(),
    owners: ATS.new(),
    levels: ATS.new(),
    running: ATS.new(),
    streams: ATS.new(),
    starts: ATS.new(),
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
# How often a stream with nothing to send looks whether its client left.
LOOK_MS = 200
# How often a GET stream looks for changes.
POLL_MS = 100
VERSION = "mcp-protocol-version"
# The version of a request with no `MCP-Protocol-Version` and no session, as the spec says.
UNSAID_VERSION = "2025-03-26"

# The version of each session, which only `opened` writes, and the time of its last request; who opened it and the
# level of log messages it wants; the requests in flight (`session|id`, or `~random|id` with no sessions), true once
# cancelled; and the number of its last GET stream, the one that sends, and the last change of the registry when it
# opened. `held` says whether `initialize` starts a session.
struct Sessions
  versions: ATS[String, String]
  seen: ATS[String, Int]
  owners: ATS[String, String]
  levels: ATS[String, String]
  running: ATS[String, Bool]
  streams: ATS[String, Int]
  starts: ATS[String, Int]
  held: Bool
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
    "DELETE" if sessions.held -> delete(options, sessions, who, request)
    "GET" if registry.live.some? -> get(registry, options, sessions, who, request)
    _ -> empty(405, [HTTP.Header(name: "Allow", value: allowed(registry, sessions))])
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
  case message
    Message.Request(call) if Modern.modern?(call, header(request, VERSION)) ->
      return modern(registry, options, sessions, who, request, call)
    _ -> nil
  end

  return alone(registry, options, sessions, who, request, message) if not sessions.held
  return opened(registry, options, sessions, who, message) if initialize?(message) and header(request, SESSION).empty?

  id = header(request, SESSION)
  return empty(400, []) if id.empty?

  known = live(options, sessions, id, who)
  return empty(404, []) if known.none?

  version = known.unwrap!
  asked = header(request, VERSION)
  return empty(400, []) if not asked.empty? and asked != version

  session = Dispatch.Session(version: version, level: sessions.levels.get(id).unwrap_or("info"), identity: who)
  return answered(registry, options, sessions, id, session, message, &as_is) if request?(message)

  quiet = Dispatch.Link(send: ->(_note: Message) { nil }, running: sessions.running, prefix: "#{id}|")
  _ = handled_in(registry, sessions, id, session, quiet, message)
  empty(202, [])
end

# A request runs in a task of its own. Its answer is JSON (or one SSE event with `stream`) when the handler sends
# nothing first; once the handler sends a notification, the answer is an SSE stream of the notifications and then the
# answer. A cancelled request gets an SSE stream with no event.
def answered(
  registry: Offer.Registry,
  options: HttpOptions,
  sessions: Sessions,
  id: String,
  session: Dispatch.Session,
  message: Message,
  shape: Fn[Message, Message],
) -> HTTP.Answer
  out: Channel[Message] = Channel.new(16)
  link = Dispatch.Link(
    send: ->(note: Message) { _ = out.send(note, 60_000) },
    running: sessions.running,
    prefix: "#{id}|",
  )

  Dispatch.started(link, message)
  Task.spawn do
    reply = handled_in(registry, sessions, id, session, link, message).reply
    if reply.some?
      _ = out.send(shape.call(reply.unwrap!), 60_000)
    end

    out.close
  end

  first = next_of(out)
  return whole(200, sse_headers([]), "".bytes, "text/event-stream") if first.none?

  case first.unwrap!
    Message.Response(_) -> replied(options, [], first.unwrap!)
    _ ->
      events: Channel[Bytes] = Channel.new(16)
      Task.spawn do forward(first.unwrap!, out, events, link, message) end
      HTTP.Answer.Stream(HTTP.StreamResponse(status: 200, headers: sse_headers([]), body: events))
  end
end

# The next message of `out`, or none once it is closed and empty.
def next_of(out: Channel[Message]) -> Optional[Message]
  while true
    case out.recv(60_000)
      ok(message) -> return some(message)
      error(_) -> return none if out.closed? and out.empty?
    end
  end

  none
end

# Sends the messages of `out` on the stream. When the client leaves, the request is cancelled and `out` closes, so
# that its handler stops instead of waiting on a stream no one reads.
def forward(
  first: Message,
  out: Channel[Message],
  events: Channel[Bytes],
  link: Dispatch.Link,
  request: Message,
) -> Void
  sent = events.send(event_bytes(first), 60_000).ok?
  while sent
    case out.recv(LOOK_MS)
      ok(message) -> sent = events.send(event_bytes(message), 60_000).ok?
      error(_) ->
        break if out.closed? and out.empty?

        sent = not events.closed?
    end
  end

  if not sent
    Dispatch.abandon(link, request)
    out.close
  end

  events.close
end

def handled_in(
  registry: Offer.Registry,
  sessions: Sessions,
  id: String,
  session: Dispatch.Session,
  link: Dispatch.Link,
  message: Message,
) -> Dispatch.Handled
  handled = Dispatch.guarded(Offer.current(registry), session, message, link)
  if handled.session.level != session.level and sessions.versions.has_key?(id)
    sessions.levels.put(id, handled.session.level)
    if not sessions.versions.has_key?(id)
      sessions.levels.delete(id)
    end
  end

  handled
end

# A message with no session. Each one is in flight under a key of its own, since many clients may send the same id: a
# `notifications/cancelled` finds nothing to cancel, and a request stops when its client leaves its SSE answer (an
# answer is SSE with `stream`, or once its handler sends a notification).
def alone(
  registry: Offer.Registry,
  options: HttpOptions,
  sessions: Sessions,
  who: String,
  request: HTTP.Request,
  message: Message,
) -> HTTP.Answer
  key = "~#{OpenSSL.Random.hex(8)}"
  quiet = Dispatch.Link(send: ->(_note: Message) { nil }, running: sessions.running, prefix: "#{key}|")
  if initialize?(message)
    return replied(
      options,
      [],
      Dispatch.handle(Offer.current(registry), Dispatch.Session(), message, quiet).reply.unwrap!,
    )
  end

  version = header(request, VERSION)
  if version.empty?
    version = UNSAID_VERSION
  end

  return empty(400, []) if not Lifecycle.supported?(version)

  session = Dispatch.Session(version: version, identity: who)
  return answered(registry, options, sessions, key, session, message, &as_is) if request?(message)

  _ = handled_in(registry, sessions, key, session, quiet, message)
  empty(202, [])
end

# A request of MCP 2026-07-28 (`Modern`): checked against its headers, then served with no session, under a key of its
# own, at the log level of its `_meta`. A method not served is 404, as the spec asks.
def modern(
  registry: Offer.Registry,
  options: HttpOptions,
  sessions: Sessions,
  who: String,
  request: HTTP.Request,
  call: Call,
) -> HTTP.Answer
  mirrored = Modern.Mirrored(
    version: header(request, VERSION),
    method: header(request, "mcp-method"),
    name: header(request, "mcp-name"),
  )

  refused = Modern.refusal(call, mirrored)
  return json(400, [], refused.unwrap!) if refused.some?

  if not Modern.METHODS.include?(call.method)
    return json(404, [], JsonRpc.refuse(call.id, JsonRpc.METHOD_NOT_FOUND, "method not found: #{call.method}"))
  end

  current = Offer.current(registry)
  return replied(options, [], Modern.discovered(current, call)) if call.method == Modern.DISCOVER

  session = Dispatch.Session(version: Modern.version_of(call), level: Modern.level_of(call), identity: who)
  shape = ->(answer: Message) { Modern.shaped(current, call.method, answer) }
  answered(registry, options, sessions, "~#{OpenSSL.Random.hex(8)}", session, Message.Request(call), shape)
end

def as_is(message: Message) -> Message = message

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
  return too_many(options, sessions, who) if crowded?(options, sessions, who, 0)

  quiet = Dispatch.Link(send: ->(_note: Message) { nil }, running: sessions.running, prefix: "-|")
  handled = Dispatch.handle(Offer.current(registry), Dispatch.Session(), message, quiet)
  reply = handled.reply.unwrap!
  return replied(options, [], reply) if handled.session.version.empty?

  id = OpenSSL.Random.hex(16)
  sessions.seen.put(id, Time.monotonic_ms())
  sessions.owners.put(id, who)
  sessions.starts.put(id, Offer.last_change(registry))
  sessions.versions.put(id, handled.session.version)
  if sessions.versions.size > options.max_sessions
    ended(sessions, id)
    return empty(503, [])
  end

  if crowded?(options, sessions, who, 1)
    ended(sessions, id)
    return too_many(options, sessions, who)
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

# Whether `who` has more than `max_sessions_per_identity - room` sessions once its idle ones ended: `room` is 0
# before its new session is kept and 1 after, when two that open at once can both be counted.
def crowded?(options: HttpOptions, sessions: Sessions, who: String, room: Int) -> Bool
  return false if who.empty?

  owned = sessions.owners.keys.select { |id| sessions.owners.get(id).unwrap_or("") == who }
  return false if owned.size < options.max_sessions_per_identity + room

  now = Time.monotonic_ms()
  for id in owned
    if sessions.seen.get(id).unwrap_or(now) < now - options.idle_ms
      ended(sessions, id)
    end
  end

  (
    sessions.owners.keys.select { |id| sessions.owners.get(id).unwrap_or("") == who }.size >=
    options.max_sessions_per_identity + room
  )
end

# A 429 whose `Retry-After` is the time until the session of `who` that was used last longest ago goes idle.
def too_many(options: HttpOptions, sessions: Sessions, who: String) -> HTTP.Answer
  now = Time.monotonic_ms()
  owned = sessions.owners.keys.select { |id| sessions.owners.get(id).unwrap_or("") == who }
  oldest = owned.map { |id| sessions.seen.get(id).unwrap_or(now) }.min.unwrap_or(now)
  seconds = [(oldest + options.idle_ms - now + 999) / 1000, 1].max.unwrap!
  message = "this caller has #{options.max_sessions_per_identity} sessions open already"
  whole(429, [HTTP.Header(name: "Retry-After", value: "#{seconds}")], message.bytes, "text/plain")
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

def allowed(registry: Offer.Registry, sessions: Sessions) -> String
  return "POST" if not sessions.held
  return "GET, POST, DELETE" if registry.live.some?

  "POST, DELETE"
end

# The GET stream of a session: the changes of the registry after `Last-Event-ID`, of those it keeps, or else from the
# next one. A new GET stream of the session ends the one before it.
def get(
  registry: Offer.Registry,
  options: HttpOptions,
  sessions: Sessions,
  who: String,
  request: HTTP.Request,
) -> HTTP.Answer
  return empty(406, []) if not accepted_types(request).include?("text/event-stream")

  id = header(request, SESSION)
  return empty(400, []) if id.empty?
  version = live(options, sessions, id, who)
  return empty(404, []) if version.none?

  asked = header(request, VERSION)
  return empty(400, []) if not asked.empty? and asked != version.unwrap!

  number = sessions.streams.add(id, 1)
  if not sessions.versions.has_key?(id)
    sessions.streams.delete(id)
    return empty(404, [])
  end

  last = Offer.last_change(registry)
  asked_after = header(request, "last-event-id").to_i.unwrap_or(sessions.starts.get(id).unwrap_or(last))
  after = [[asked_after, 0].max.unwrap!, last].min.unwrap!
  body: Channel[Bytes] = Channel.new(16)
  Task.spawn do pump(registry, options, sessions, id, number, after, body) end
  HTTP.Answer.Stream(HTTP.StreamResponse(status: 200, headers: sse_headers([]), body: body))
end

# Sends an event with the id `after` and no data first, so that a client can resume from it; then the changes after
# `after` as they come, until the session ends or idles out, the client leaves, or another GET stream of the session
# takes over.
def pump(
  registry: Offer.Registry,
  options: HttpOptions,
  sessions: Sessions,
  id: String,
  number: Int,
  after: Int,
  body: Channel[Bytes],
) -> Void
  at = after
  _ = body.send("id: #{after}\ndata:\n\n".bytes, 60_000)

  while sessions.streams.get(id).unwrap_or(0) == number and not body.closed?
    if sessions.seen.get(id).unwrap_or(0) < Time.monotonic_ms() - options.idle_ms
      ended(sessions, id)
      break
    end

    for change in Offer.changes(registry, at)
      note = event_bytes(JsonRpc.notification(change.method))
      break if not body.send("id: #{change.number}\n".bytes + note, 60_000).ok?

      at = change.number
    end

    Task.sleep(POLL_MS)
  end

  body.close
end

def ended(sessions: Sessions, id: String) -> Void
  sessions.versions.delete(id)
  sessions.seen.delete(id)
  sessions.owners.delete(id)
  sessions.levels.delete(id)
  sessions.streams.delete(id)
  sessions.starts.delete(id)
  link = Dispatch.Link(send: ->(_note: Message) { nil }, running: sessions.running)
  for key in sessions.running.keys.select { |k| k.start_with?("#{id}|") }
    Dispatch.cancel_key(link, key)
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
