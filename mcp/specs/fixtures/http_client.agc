## The Streamable HTTP client of the specs: requests written by hand with std/http, with nothing of the package.
##
## Usage: agentica http_client.agc URL. Each line on its stdin is one step, and it prints one JSON line for it:
## - `{"method": M, "params": P}` POSTs a request with the next id and prints {"status", "session", "type", "message"}:
##   the answer, read from JSON or from the `message` events of an SSE body, with the other messages of the body as
##   its `notes`. With `"cancel_after_ms": N` it sends `notifications/cancelled` for the request N ms after it, and
##   with `"delete_after_ms": N` it ends the session then; with `"leave_after_first": 1` it closes the connection after
##   the first SSE event and prints {"status"};
## - `{"get": true, "last_event_id": L, "count": N, "during": STEP}` opens the GET stream (after L when given), runs
##   STEP once it is open, and prints {"status", "message": {"notes", "ids", "primed"}}: the first N messages and their
##   event ids, or those that came before a second without one, and the id of the first event, which has no data;
## - `{"notify": M}` POSTs a notification and prints {"status"};
## - `{"verb": V, "body": B, "headers": H, "path": P}` sends a raw request and prints {"status", "body",
##   "retry_after"};
## - `{"call": M, "params": P, "version": V, "meta": {K: V}, "headers": {H: V}}` sends M as a modern request (version
##   2026-07-28 unless V is given): `_meta` has the version, the client's capabilities and name, and the headers mirror
##   the version, the method and the tool name; `meta` and `headers` change those, and a null value leaves one out;
## - `{"dual": M, "params": P, "version": V}` is a dual-era client: a modern request first, then, on an
##   UnsupportedProtocolVersion error, again at a modern version it speaks; any other 4xx that is no modern error makes
##   it fall back to `initialize`, `notifications/initialized` and M. It also prints "era".
##
## It keeps the `Mcp-Session-Id` that the answer to `initialize` gives, and sends it with the agreed version on every
## later legacy request. PEER_TOKEN is sent as a bearer token, PEER_USER as `X-User` and PEER_ORIGIN as the Origin.

import HTTP from "std/http"

def main() -> Void
  url = System.args()[0]
  rest = url.split("://")[1]
  slash = rest.index_of("/").unwrap_or(rest.length)
  client = Client(origin: "http://" + rest.slice(0, slash), path: rest.slice(slash, rest.length - slash))
  while true
    case IO.gets()
      ok(line) ->
        ran = run(client, JSON.parse(line).unwrap!)
        client = ran.client
        puts(JSON.encode(ran.out))
      error(_) -> break
    end
  end
end

private

MODERN = "2026-07-28"
LEGACY = "2025-11-25"
# The errors that only a modern server sends: HeaderMismatch, MissingRequiredClientCapability and
# UnsupportedProtocolVersion.
MODERN_ERRORS = [-32020, -32021, -32022]
WAIT_MS = 30_000

struct Client
  origin: String
  path: String
  session: String = ""
  version: String = ""
  next_id: Int = 1
end

struct Ran
  client: Client
  out: JSON.Value
end

struct Reply
  status: Int
  headers: List[HTTP.Header]
  text: String
end

struct Event
  id: JSON.Value
  data: String
end

def run(client: Client, step: JSON.Value) -> Ran
  return stream(client, step) if has(step, "get")
  return request(client, step) if has(step, "method")
  return modern(client, step) if has(step, "call")
  return dual(client, step) if has(step, "dual")

  if has(step, "notify")
    note = obj({"jsonrpc": JSON.from("2.0"), "method": get(step, "notify")})
    reply = post(client, note, {})
    return Ran(client: client, out: obj({"status": JSON.from(reply.status)}))
  end

  path = JSON.string(get(step, "path")).unwrap_or(client.path)
  body = JSON.string(get(step, "body")).unwrap_or("")
  reply = exchange(client, text(step, "verb"), path, body, fields_of(get(step, "headers")))
  retry = HTTP.header_values(reply.headers, "retry-after").join(",")
  out = {"status": JSON.from(reply.status), "body": JSON.from(reply.text), "retry_after": JSON.from(retry)}
  Ran(client: client, out: obj(out))
end

def broken(why: String) -> Void
  puts(JSON.encode(JSON.object({"broken": JSON.from(why)})))
  System.exit(1)
end

def has(value: JSON.Value, name: String) -> Bool = JSON.get(value, name).ok?

def get(value: JSON.Value, name: String) -> JSON.Value = JSON.get(value, name).unwrap_or(JSON.null())

def text(value: JSON.Value, name: String) -> String = JSON.string(get(value, name)).unwrap_or("")

def obj(fields: Map[String, JSON.Value]) -> JSON.Value = JSON.object(fields)

def fields_of(value: JSON.Value) -> Map[String, JSON.Value]
  case JSON.node(value)
    JSON.Node.Object(fields) -> fields
    _ -> {}
  end
end

def merge(base: Map[String, JSON.Value], over: Map[String, JSON.Value]) -> Map[String, JSON.Value]
  merged = base
  for name in over.keys
    merged = merged.put(name, over[name])
  end

  merged
end

def present(fields: Map[String, JSON.Value]) -> Map[String, JSON.Value]
  fields.select { |_name, value| not JSON.null?(value) }
end

# The headers of every request, with `extra` over them; an extra header with the value null is left out.
def headers_of(client: Client, extra: Map[String, JSON.Value]) -> List[HTTP.Header]
  every = {"Accept": JSON.from("application/json, text/event-stream"), "Content-Type": JSON.from("application/json")}

  env = {"PEER_TOKEN": "Authorization", "PEER_USER": "X-User", "PEER_ORIGIN": "Origin"}
  for variable in env.keys
    given = System.env(variable).unwrap_or("")
    header = env[variable]
    if not given.empty?
      if header == "Authorization"
        given = "Bearer #{given}"
      end

      every = every.put(header, JSON.from(given))
    end
  end

  if not client.version.empty?
    every = every.put("MCP-Protocol-Version", JSON.from(client.version))
  end

  if not client.session.empty?
    every = every.put("Mcp-Session-Id", JSON.from(client.session))
  end

  merged = present(merge(every, extra))
  merged.keys.map { |name| HTTP.Header(name: name, value: JSON.string(merged[name]).unwrap!) }
end

# One request on a connection of its own, read to its end.
def exchange(client: Client, verb: String, path: String, body: String, extra: Map[String, JSON.Value]) -> Reply
  conn = HTTP.start(client.origin, HTTP.ClientOptions(timeout_ms: WAIT_MS)).unwrap!
  head = HTTP.send_request(conn, verb, path, body.bytes, headers_of(client, extra)).unwrap!
  data = "".bytes
  while true
    piece = HTTP.read_body(conn, 65_536).unwrap!
    break if piece.empty?

    data = data + piece
  end

  HTTP.finish(conn)
  Reply(status: head.status, headers: head.headers, text: data.decode("UTF-8").unwrap!)
end

def post(client: Client, message: JSON.Value, extra: Map[String, JSON.Value]) -> Reply
  exchange(client, "POST", client.path, JSON.encode(message), extra)
end

def kind_of(reply: Reply) -> String = HTTP.header_values(reply.headers, "content-type").join(",").split(";")[0].strip

def session_of(reply: Reply) -> JSON.Value
  found = HTTP.header_values(reply.headers, "mcp-session-id")
  return JSON.null() if found.empty?

  JSON.from(found[0])
end

# The `message` events of an SSE text that have data.
def events(data: String) -> List[Event]
  found: List[Event] = []
  for block in data.replace("\r\n", "\n").split("\n\n")
    name = "message"
    lines: List[String] = []
    id = JSON.null()
    for line in block.split("\n")
      parts = line.split(":")
      field = parts[0]
      value = parts.drop(1).join(":")
      if value.start_with?(" ")
        value = value.slice(1, value.length - 1)
      end

      case field
        "event" -> name = value
        "data" -> lines = lines.push(value)
        "id" -> id = JSON.from(value)
        _ -> nil
      end
    end

    if name == "message" and lines.any? { |l| not l.empty? }
      found = found.push(Event(id: id, data: lines.join("\n")))
    end
  end

  found
end

def message_id(message: JSON.Value) -> JSON.Value = get(message, "id")

def with_field(value: JSON.Value, name: String, field: JSON.Value) -> JSON.Value
  obj(fields_of(value).put(name, field))
end

# The answer to `id` in a reply, with the other messages of its body as its `notes`; null when it has none.
def answered(reply: Reply, id: Int) -> JSON.Value
  kind = kind_of(reply)
  found: List[JSON.Value] = []
  if kind == "application/json" and not reply.text.empty?
    found = [JSON.parse(reply.text).unwrap!]
  elsif kind == "text/event-stream"
    found = events(reply.text).map { |e| JSON.parse(e.data).unwrap! }
  end

  answers = found.select { |m| message_id(m) == JSON.from(id) }
  return JSON.null() if answers.empty?

  notes = found.select { |m| message_id(m) != JSON.from(id) }
  with_field(answers[0], "notes", JSON.array(notes))
end

def outcome(reply: Reply, message: JSON.Value) -> JSON.Value
  fields = {
    "status": JSON.from(reply.status),
    "session": session_of(reply),
    "type": JSON.from(kind_of(reply)),
    "message": message,
  }

  obj(fields)
end

def call_message(id: Int, method: String, params: JSON.Value) -> JSON.Value
  fields = {"jsonrpc": JSON.from("2.0"), "id": JSON.from(id), "method": JSON.from(method)}
  if not JSON.null?(params)
    fields = fields.put("params", params)
  end

  obj(fields)
end

def request(client: Client, step: JSON.Value) -> Ran
  id = client.next_id
  next = client.with(next_id: id + 1)
  method = text(step, "method")
  message = call_message(id, method, get(step, "params"))
  return Ran(client: next, out: leave_after_first(client, message)) if has(step, "leave_after_first")

  later = Task.spawn do
    if has(step, "cancel_after_ms")
      Task.sleep(JSON.int(get(step, "cancel_after_ms")).unwrap!)
      note = obj({
        "jsonrpc": JSON.from("2.0"),
        "method": JSON.from("notifications/cancelled"),
        "params": obj({"requestId": JSON.from(id)}),
      })

      _ = post(client, note, {})
    elsif has(step, "delete_after_ms")
      Task.sleep(JSON.int(get(step, "delete_after_ms")).unwrap!)
      _ = exchange(client, "DELETE", client.path, "", {})
    end
  end

  reply = post(client, message, {})
  Task.await(later)
  answer = answered(reply, id)
  stopped = has(step, "cancel_after_ms") or has(step, "delete_after_ms")
  if kind_of(reply) == "text/event-stream" and JSON.null?(answer) and not stopped
    broken("no answer in the stream: #{reply.text.inspect}")
  end

  if kind_of(reply) == "application/json"
    if reply.text.empty? and reply.status == 200 and not stopped
      broken("an empty answer to #{id}")
    elsif not reply.text.empty?
      whole = JSON.parse(reply.text).unwrap!
      if reply.status == 200 and (get(whole, "jsonrpc") != JSON.from("2.0") or get(whole, "id") != JSON.from(id))
        broken("not the answer to #{id}: #{reply.text}")
      end

      answer = with_field(whole, "notes", JSON.array([]))
    end
  end

  if has(answer, "id") and get(answer, "jsonrpc") != JSON.from("2.0")
    broken("not a JSON-RPC 2.0 answer: #{JSON.encode(answer)}")
  end

  if kind_of(reply) == "text/event-stream" and JSON.null?(answer)
    notes = events(reply.text).map { |e| JSON.parse(e.data).unwrap! }
    answer = obj({"notes": JSON.array(notes)})
  end

  if reply.status == 200 and method == "initialize" and has(answer, "result")
    version = text(get(answer, "result"), "protocolVersion")
    next = next.with(session: JSON.string(session_of(reply)).unwrap_or(""), version: version)
  end

  Ran(client: next, out: outcome(reply, answer))
end

# A request whose connection is closed after the head of the first SSE event.
def leave_after_first(client: Client, message: JSON.Value) -> JSON.Value
  conn = HTTP.start(client.origin, HTTP.ClientOptions(timeout_ms: WAIT_MS)).unwrap!
  head = HTTP.send_request(conn, "POST", client.path, JSON.encode(message).bytes, headers_of(client, {})).unwrap!
  seen = ""
  while not seen.include?("\n\n") and not seen.include?("\r\n\r\n")
    piece = HTTP.read_body(conn, 65_536).unwrap_or("".bytes)
    break if piece.empty?

    seen = seen + piece.decode("UTF-8").unwrap!
  end

  HTTP.finish(conn)
  obj({"status": JSON.from(head.status)})
end

# The GET stream: its first `count` messages, or those that came before a second of silence.
def stream(client: Client, step: JSON.Value) -> Ran
  extra = {"Accept": JSON.from("text/event-stream")}
  if has(step, "last_event_id")
    extra = extra.put("Last-Event-ID", JSON.from(text(step, "last_event_id")))
  end

  conn = HTTP.start(client.origin, HTTP.ClientOptions(timeout_ms: WAIT_MS, read_timeout_ms: 1000)).unwrap!
  head = HTTP.send_request(conn, "GET", client.path, "".bytes, headers_of(client, extra)).unwrap!
  if head.status != 200
    HTTP.finish(conn)
    return Ran(client: client, out: obj({"status": JSON.from(head.status)}))
  end

  during = Task.spawn do
    case JSON.get(step, "during")
      ok(inner) -> some(run(client, inner))
      error(_) -> none
    end
  end

  count = JSON.int(get(step, "count")).unwrap!
  found: List[Event] = []
  primed = JSON.null()
  buffer = ""
  while found.size < count or JSON.null?(primed)
    piece = case HTTP.read_body(conn, 65_536)
      ok(bytes) -> bytes
      error(_) -> "".bytes
    end

    break if piece.empty?

    buffer = buffer + piece.decode("UTF-8").unwrap!
    buffer = buffer.replace("\r\n", "\n")
    while buffer.include?("\n\n")
      at = buffer.index_of("\n\n").unwrap!
      block = buffer.slice(0, at + 2)
      buffer = buffer.slice(at + 2, buffer.length - at - 2)
      if JSON.null?(primed) and ("\n" + block).include?("\ndata:\n")
        primed = JSON.from(block.split("\n")[0].replace("id: ", ""))
      end

      found = found + events(block)
    end
  end

  HTTP.finish(conn)
  next = client
  case Task.await(during)
    some(ran) -> next = ran.client
    none -> nil
  end

  notes = found.map { |e| JSON.parse(e.data).unwrap! }
  message = obj({"notes": JSON.array(notes), "ids": JSON.array(found.map { |e| e.id }), "primed": primed})
  Ran(client: next, out: obj({"status": JSON.from(200), "message": message}))
end

# A header value: the text as it is when it is plain ASCII, else Base64 between `=?base64?` and `?=`.
def header_value(text: String) -> String
  plain = text.bytes.to_a.all? { |b| b >= 0x20 and b <= 0x7E } and text == text.strip
  return text if plain and not (text.start_with?("=?base64?") and text.end_with?("?="))

  "=?base64?" + Base64.strict_encode64(text.bytes) + "?="
end

# A modern request: no session, the version in `_meta` and in the headers.
def modern(client: Client, step: JSON.Value) -> Ran
  method = text(step, "call")
  version = JSON.string(get(step, "version")).unwrap_or(MODERN)
  meta = {
    "io.modelcontextprotocol/protocolVersion": JSON.from(version),
    "io.modelcontextprotocol/clientCapabilities": obj({}),
    "io.modelcontextprotocol/clientInfo": obj({"name": JSON.from("modern-peer"), "version": JSON.from("1")}),
  }

  params = fields_of(get(step, "params"))
  params = params.put("_meta", obj(present(merge(meta, fields_of(get(step, "meta"))))))
  headers = {"MCP-Protocol-Version": JSON.from(version), "Mcp-Method": JSON.from(method)}
  if method == "tools/call"
    headers = headers.put("Mcp-Name", JSON.from(header_value(JSON.string(get(obj(params), "name")).unwrap_or(""))))
  end

  id = client.next_id
  reply = post(client, call_message(id, method, obj(params)), merge(headers, fields_of(get(step, "headers"))))
  Ran(client: client.with(next_id: id + 1), out: outcome(reply, answered(reply, id)))
end

def legacy(client: Client, method: String, params: JSON.Value) -> Ran
  hello = obj({
    "protocolVersion": JSON.from(LEGACY),
    "capabilities": obj({}),
    "clientInfo": obj({"name": JSON.from("modern-peer"), "version": JSON.from("1")}),
  })

  id = client.next_id
  reply = post(client, call_message(id, "initialize", hello), {})
  opened = answered(reply, id)
  next = client.with(next_id: id + 2)
  return Ran(client: next, out: outcome(reply, opened)) if reply.status != 200 or not has(opened, "result")

  session = {
    "Mcp-Session-Id": session_of(reply),
    "MCP-Protocol-Version": get(get(opened, "result"), "protocolVersion"),
  }

  _ = post(client, obj({"jsonrpc": JSON.from("2.0"), "method": JSON.from("notifications/initialized")}), session)
  asked = post(client, call_message(id + 1, method, params), session)
  Ran(client: next, out: outcome(asked, answered(asked, id + 1)))
end

def dual(client: Client, step: JSON.Value) -> Ran
  method = text(step, "dual")
  params = get(step, "params")
  first = obj({"call": JSON.from(method), "params": params, "version": get(step, "version")})
  tried = modern(client, first)
  status = JSON.int(get(tried.out, "status")).unwrap!
  failure = get(get(tried.out, "message"), "error")
  code = JSON.int(get(failure, "code")).unwrap_or(0)
  if status < 400 or MODERN_ERRORS.include?(code) or (status == 404 and not JSON.null?(failure))
    if code == -32022
      nothing: List[JSON.Value] = []
      supported = JSON.list(get(get(failure, "data"), "supported")).unwrap_or(nothing)
      if supported.include?(JSON.from(MODERN))
        again = obj({"call": JSON.from(method), "params": params, "version": JSON.from(MODERN)})
        tried = modern(tried.client, again)
      end
    end

    return Ran(client: tried.client, out: with_field(tried.out, "era", JSON.from("modern")))
  end

  fallen = legacy(tried.client, method, params)
  Ran(client: fallen.client, out: with_field(fallen.out, "era", JSON.from("legacy")))
end
