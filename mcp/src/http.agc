## MCP on Streamable HTTP: each message is a POST to the endpoint, answered with JSON or an SSE
## stream. The session id that `initialize` gives goes on every later request, a stream cut before its answer is
## resumed with a GET and `Last-Event-ID`, and the session ends with a DELETE. A server whose lists may change gets a
## GET stream of its own, read by `listen`.
##
## Header values are sent and never shown: no error names them.

import HTTP from "std/http"
import JsonRpc from "jsonrpc"
import Lifecycle from "lifecycle"
import Notices from "notices"
import SSE from "sse"
import {Answer, Id, Message} from "jsonrpc"

UNAVAILABLE = "mcp.unavailable"
## The server ended the session (404) before it took the request: a new one starts with `initialize`, and the request
## can be sent again.
EXPIRED = "mcp.expired"
MAX_RESUMES = 3
## The wait before a resume when the server gave no `retry`.
POLL_MS = 100
## The longest session id or event id taken.
MAX_ID = 1024
DELETE_MS = 2000
## How often a request in flight looks whether the caller cancelled it.
SLICE_MS = 50
## The longest wait for an event of the GET stream before it is opened again.
LISTEN_MS = 300_000
## The wait before the GET stream is opened again, when the server gave no `retry`.
RELISTEN_MS = 1000
MAX_RELISTEN_MS = 30_000

## A session with one server.
struct Link
  url: String
  headers: List[HTTP.Header]
  ## The largest JSON answer or SSE event.
  max_bytes: Int
  session: String = ""
  version: String = ""
  ## Whether the server says that a list may change, so that the GET stream is worth reading.
  changes: Bool = false
  watch: Optional[Notices.Watch] = none
end

## Sends `initialize` and `notifications/initialized`, and gives the session.
def open(
  url: String,
  headers: Map[String, String],
  max_bytes: Int,
  id: Int,
  params: JSON.Value,
  deadline: Int,
) -> Result[Link]
  given = headers.keys.sort.map { |name| HTTP.Header(name: name, value: headers[name]) }
  link = Link(url: url, headers: given, max_bytes: max_bytes)
  http = try post(link, JsonRpc.request(id, Lifecycle.INITIALIZE, params), Lifecycle.INITIALIZE, deadline)
  session = header(http, "mcp-session-id")
  if not session_id?(session)
    finish(http)
    return error("mcp: the server gave a bad session id", kind: UNAVAILABLE)
  end

  # From here the server holds a session: it is ended on any failure.
  opened = link.with(session: session)
  case welcomed(opened, http, id, deadline)
    ok(ready) -> ok(ready)
    error(e) ->
      close(opened)
      error(e.message, kind: UNAVAILABLE, cause: e)
  end
end

## Sends a request and gives its answer; one that times out or that the caller cancels is cancelled on the server.
def exchange(
  link: Link,
  watch: Notices.Watch,
  id: Int,
  method: String,
  params: JSON.Value,
  deadline: Int,
) -> Result[JSON.Value]
  watched = link.with(watch: some(watch))
  # In a task of its own, so that a cancel does not wait for the head of the answer.
  asked = Task.spawn do asked(watched, id, method, params, deadline) end
  while true
    case Task.await(asked, SLICE_MS)
      Await.Done(result) ->
        # Before the DELETE that follows a timeout.
        if timed_out?(result, deadline)
          tell_cancelled(link, id, "timed out")
        end

        return result
      Await.TimedOut ->
        if Notices.cancelled?(watch)
          Task.cancel(asked)
          # An answer that came in the same turn is kept.
          late = Task.await(asked)
          return late if late.ok?

          Task.spawn do tell_cancelled(link, id, "cancelled by the caller") end
          return error("mcp: #{method} was cancelled", kind: Notices.CANCELLED_KIND)
        end
    end
  end

  error("mcp: not reached", kind: UNAVAILABLE)
end

## Reads the GET stream of the session for the notices it carries, until the server refuses it (a 4xx, such as the
## 404 of a session that ended). A stream that ends is opened again after its last event id; one that cannot be
## opened, gets a 5xx, 408 or 429, or has an event that cannot be read, is tried again after a wait that doubles, up
## to MAX_RELISTEN_MS.
def listen(link: Link, watch: Notices.Watch) -> Result[Void]
  last = ""
  pause = RELISTEN_MS
  while true
    headers = link.headers + own(link, "text/event-stream")
    if not last.empty?
      headers = headers.push(HTTP.Header(name: "Last-Event-ID", value: last))
    end

    opened = HTTP.open("GET", link.url, "".bytes, headers, options(LISTEN_MS))
    if opened.ok? and not retried?(opened.unwrap!.status)
      http = opened.unwrap!
      if http.status != 200 or not header(http, "content-type").downcase.start_with?("text/event-stream")
        finish(http)
        return ok()
      end

      stop = heard(link, http, watch, last)
      finish(http)
      last = stop.last
      if stop.broken
        pause = [pause * 2, MAX_RELISTEN_MS].min.unwrap!
      else
        pause = [[stop.retry_ms, RELISTEN_MS].max.unwrap!, MAX_RELISTEN_MS].min.unwrap!
      end
    else
      if opened.ok?
        finish(opened.unwrap!)
      end

      pause = [pause * 2, MAX_RELISTEN_MS].min.unwrap!
    end

    Task.sleep(pause)
  end

  ok()
end

## Ends the session, if the server gave one; a failure is ignored.
def close(link: Link) -> Void
  return if link.session.empty?

  case HTTP.open("DELETE", link.url, "".bytes, link.headers + own(link, "*/*"), options(DELETE_MS))
    ok(http) -> finish(http)
    error(_) -> nil
  end
end

private

# Where a stream ended: its last event id, and the `retry` it gave, -1 for none.
struct Stop
  last: String
  retry_ms: Int
  # The stream had an event that cannot be read.
  broken: Bool = false
end

enum Read
  Answer(Answer)
  # The stream ended; the last event id it gave.
  Ended(Stop)
end

def asked(link: Link, id: Int, method: String, params: JSON.Value, deadline: Int) -> Result[JSON.Value]
  answer(link, try post(link, JsonRpc.request(id, method, params), method, deadline, true), id, method, deadline)
end

def welcomed(opened: Link, http: HTTP.Stream, id: Int, deadline: Int) -> Result[Link]
  result = try answer(opened, http, id, Lifecycle.INITIALIZE, deadline)
  welcome = try Lifecycle.read_welcome(result)
  ready = opened.with(version: welcome.protocol_version, changes: changes?(welcome.capabilities))
  finish(try post(ready, JsonRpc.notification(Lifecycle.INITIALIZED), Lifecycle.INITIALIZED, deadline))
  ok(ready)
end

def own(link: Link, accept: String) -> List[HTTP.Header]
  headers = [HTTP.Header(name: "Accept", value: accept)]
  if not link.session.empty?
    headers = headers.push(HTTP.Header(name: "Mcp-Session-Id", value: link.session))
  end

  if not link.version.empty?
    headers = headers.push(HTTP.Header(name: "MCP-Protocol-Version", value: link.version))
  end

  headers
end

# `own_request`: the body is the request whose answer is awaited, so a 404 means that the server did not take it.
def post(link: Link, message: Message, method: String, deadline: Int, own_request: Bool = false) -> Result[HTTP.Stream]
  headers = link.headers + own(link, "application/json, text/event-stream")
  headers = headers.push(HTTP.Header(name: "Content-Type", value: "application/json"))
  opened(
    link,
    HTTP.open("POST", link.url, JsonRpc.encode(message).bytes, headers, options(try left(deadline, method))),
    method,
    own_request,
  )
end

# A GET that resumes the stream after the event `last`.
def resume(link: Link, last: String, method: String, deadline: Int) -> Result[HTTP.Stream]
  headers = link.headers + own(link, "text/event-stream")
  headers = headers.push(HTTP.Header(name: "Last-Event-ID", value: last))
  opened(link, HTTP.open("GET", link.url, "".bytes, headers, options(try left(deadline, method))), method, false)
end

def opened(link: Link, result: Result[HTTP.Stream], method: String, own_request: Bool) -> Result[HTTP.Stream]
  http = try down(link, result, method)
  status = http.status
  return ok(http) if status >= 200 and status < 300

  finish(http)
  if status == 404 and not link.session.empty?
    return error("mcp: the session ended (#{method})", kind: EXPIRED) if own_request

    return error("mcp: the session ended while #{method} ran", kind: UNAVAILABLE)
  end

  error("mcp: the server answered HTTP #{status} (#{method})", kind: UNAVAILABLE)
end

def answer(link: Link, http: HTTP.Stream, id: Int, method: String, deadline: Int) -> Result[JSON.Value]
  kind = header(http, "content-type").split(";")[0].strip.downcase
  case kind
    "application/json" -> json_answer(link, http, id, method, deadline)
    "text/event-stream" -> events_answer(link, http, id, method, deadline)
    _ ->
      finish(http)
      error("mcp: the server answered #{method} with #{kind.inspect}", kind: UNAVAILABLE)
  end
end

def json_answer(link: Link, http: HTTP.Stream, id: Int, method: String, deadline: Int) -> Result[JSON.Value]
  pieces: List[Bytes] = []
  size = 0
  while true
    next = next_piece(http, method, deadline)
    if not next.ok?
      finish(http)
      return error(next.message, kind: UNAVAILABLE)
    end

    case next.unwrap!
      some(piece) ->
        size = size + piece.size
        if size > link.max_bytes
          finish(http)
          return error("mcp: the answer to #{method} is over #{link.max_bytes} bytes", kind: UNAVAILABLE)
        end

        pieces = pieces.push(piece)
      none -> break
    end
  end

  finish(http)
  text = try protocol(String.from_bytes(Bytes.concat(pieces)), method)
  case try protocol(JsonRpc.decode(text), method)
    Message.Response(answer) if answer.id == some(Id.Number(id)) -> return JsonRpc.outcome(answer)
    _ -> nil
  end

  error("mcp: the server answered #{method} with another message", kind: UNAVAILABLE)
end

# Reads events up to the answer. A stream that ends first is resumed after its last event id, if it has one.
def events_answer(link: Link, http: HTTP.Stream, id: Int, method: String, deadline: Int) -> Result[JSON.Value]
  # Since 2025-11-25 a server may close a stream at will and let the client poll it: a stream that gave a new event
  # id is progress, and only MAX_RESUMES streams in a row without one end the call. The deadline bounds the rest.
  # Each resume waits the `retry` the server asked for, or POLL_MS.
  stream = http
  last = ""
  stalls = 0
  pause = POLL_MS
  while true
    read = read_events(link, stream, id, method, last, deadline)
    finish(stream)
    case try read
      Read.Answer(answer) -> return JsonRpc.outcome(answer)
      Read.Ended(stop) ->
        stalls = stalls + 1
        if stop.last != last
          stalls = 0
        end

        if stop.retry_ms >= 0
          pause = stop.retry_ms
        end

        last = stop.last
    end

    break if last.empty? or stalls >= MAX_RESUMES
    Task.sleep([pause, try left(deadline, method)].min.unwrap!)
    stream = try resume(link, last, method, deadline)
  end

  error("mcp: the stream of #{method} ended before its answer", kind: UNAVAILABLE)
end

# One stream up to the answer or its end: a request of the server gets its answer in a POST of its own, and a
# notification is passed on as a notice.
# `before` is the event id of the streams before, kept until an event gives another.
def read_events(link: Link, http: HTTP.Stream, id: Int, method: String, before: String, deadline: Int) -> Result[Read]
  parser = SSE.parser(link.max_bytes)
  last = before
  while true
    piece = try next_piece(http, method, deadline)
    return ok(Read.Ended(Stop(last: last, retry_ms: SSE.retry_ms(parser).unwrap_or(-1)))) if piece.none?

    fed = try protocol(SSE.feed(parser, piece.unwrap!), method)
    parser = fed.parser
    for event in fed.events
      if not event.id.empty? and event.id.bytesize <= MAX_ID
        last = event.id
      end

      case JsonRpc.decode(event.data)
        ok(Message.Response(answer)) if answer.id == some(Id.Number(id)) -> return ok(Read.Answer(answer))
        ok(Message.Request(call)) -> finish(try post(link, Lifecycle.answer(call), method, deadline))
        ok(Message.Notification(note)) ->
          for watch in option_list(link.watch)
            Notices.tell(watch, note, id)
          end

        error(e) if JsonRpc.claims?(event.data, id) ->
          return error("mcp: a bad answer to #{method}: #{e.message}", kind: UNAVAILABLE, cause: e)
        _ -> nil
      end
    end
  end

  ok(Read.Ended(Stop(last: last, retry_ms: -1)))
end

# The next piece of the body, or none at its end, whole or cut.
def next_piece(http: HTTP.Stream, method: String, deadline: Int) -> Result[Optional[Bytes]]
  while true
    wait = try left(deadline, method)
    case http.body.recv(wait)
      ok(piece) -> return ok(some(piece))
      error(_) if http.body.closed? and http.body.empty? -> return ok(none)
      error(_) -> nil
    end
  end

  ok(none)
end

def header(http: HTTP.Stream, name: String) -> String
  values = HTTP.header_values(http.headers, name)
  return "" if values.empty?

  values[0]
end

def finish(http: HTTP.Stream) -> Void
  http.body.close
  Task.cancel(http.done)
  _ = Task.await(http.done)
end

def left(deadline: Int, method: String) -> Result[Int]
  wait = deadline - Time.monotonic_ms()
  return error("mcp: no answer to #{method} in time", kind: UNAVAILABLE) if wait <= 0

  ok(wait)
end

def options(wait: Int) -> HTTP.ClientOptions
  HTTP.ClientOptions(timeout_ms: wait, read_timeout_ms: wait, idle_timeout_ms: wait)
end

# Visible ASCII only, as the spec asks, or none at all.
def session_id?(session: String) -> Bool
  return false if session.bytesize > MAX_ID

  session.bytes.to_a.all? { |b| b >= 33 and b <= 126 }
end

# The error of std/http, without the query of the url, which can hold a key.
def down[T](link: Link, result: Result[T], method: String) -> Result[T]
  case result
    ok(value) -> ok(value)
    error(e) ->
      message = e.message.replace(link.url, shown(link.url))
      error("mcp: the server cannot be reached (#{method}): #{message}", kind: UNAVAILABLE)
  end
end

def shown(url: String) -> String = url.split("#")[0].split("?")[0]

def protocol[T](result: Result[T], method: String) -> Result[T]
  case result
    ok(value) -> ok(value)
    error(e) -> error("mcp: a bad answer to #{method}: #{e.message}", kind: UNAVAILABLE, cause: e)
  end
end

# The events of a GET stream, passed on as notices, up to its end.
def heard(link: Link, http: HTTP.Stream, watch: Notices.Watch, before: String) -> Stop
  parser = SSE.parser(link.max_bytes)
  last = before
  while true
    piece = next_piece(http, "GET", Time.monotonic_ms() + LISTEN_MS)
    break if not piece.ok? or piece.unwrap!.none?

    fed = SSE.feed(parser, piece.unwrap!.unwrap!)
    return Stop(last: last, retry_ms: -1, broken: true) if not fed.ok?

    parser = fed.unwrap!.parser
    for event in fed.unwrap!.events
      if not event.id.empty? and event.id.bytesize <= MAX_ID
        last = event.id
      end

      case JsonRpc.decode(event.data)
        ok(Message.Notification(note)) -> Notices.tell(watch, note, 0)
        ok(Message.Request(call)) ->
          case post(link, Lifecycle.answer(call), "GET", Time.monotonic_ms() + DELETE_MS)
            ok(answered) -> finish(answered)
            error(_) -> nil
          end

        _ -> nil
      end
    end
  end

  Stop(last: last, retry_ms: SSE.retry_ms(parser).unwrap_or(-1))
end

# A status worth trying again: a server error, a timeout (408) or too many requests (429).
def retried?(status: Int) -> Bool = status >= 500 or status == 408 or status == 429

def timed_out?(result: Result[JSON.Value], deadline: Int) -> Bool
  case result
    error(e) -> e.kind == UNAVAILABLE and Time.monotonic_ms() >= deadline
    ok(_) -> false
  end
end

def tell_cancelled(link: Link, id: Int, reason: String) -> Void
  case post(link, Notices.cancelled(id, reason), Notices.CANCELLED, Time.monotonic_ms() + DELETE_MS)
    ok(http) -> finish(http)
    error(_) -> nil
  end
end

# Whether the capabilities say that the tools, resources or prompts may change.
def changes?(capabilities: JSON.Value) -> Bool
  ["tools", "resources", "prompts"].any? do |list|
    flag = JSON.get(JSON.get(capabilities, list).unwrap_or(JSON.null()), "listChanged")
    flag == ok(JSON.from(true))
  end
end

def option_list[T](value: Optional[T]) -> List[T]
  case value
    some(x) -> [x]
    none -> []
  end
end
