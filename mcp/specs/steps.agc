## The steps of the features. The client runs in `driver.agc`, which a step drives by JSON lines (`protocol.agc`); the
## servers are the Python peers of `fixtures/`, or `fixtures/server.agc`, whose Python client a step drives by lines. Each scenario has a folder of its own, where the stdio peer writes what
## it got (`seen`) and each of its starts (`starts`), and the HTTP peer each request (`requests.jsonl`).

import BDD from "std/bdd"
import Mcp from "../src/mcp"
import {Reply, Request} from "protocol"

private

STDIO_PEER = "specs/fixtures/stdio_peer.py"
STDIO_CLIENT = "specs/fixtures/stdio_client.py"
HTTP_CLIENT = "specs/fixtures/http_client.py"
MODERN_CLIENT = "specs/fixtures/modern_client.py"
SERVER_URL = "server_url"
LAST_HTTP = "last_http"
SPEC_SERVER = "specs/fixtures/server.agc"
PEER_MS = 30_000
ANSWER = "answer"
WELCOME = "welcome"
HTTP_PEER = "specs/fixtures/http_peer.py"
TOKEN = "peer-secret-token"
REPLY_MS = 60_000
DIR = "dir"
URL = "url"
REPLY = "reply"
STOPPED = "stopped"

struct Seen
  verb: String
  session: String
  version: String
  last_event_id: String
  body: JSON.Value
end

def main() -> Void
  BDD.run([
    BDD.step("a stdio server") do |ctx, _args| stdio(ctx, {}, Mcp.Options()) end,
    BDD.step("a stdio server with the greeting {string}") do |ctx, args|
      stdio(ctx, {"PEER_GREETING": args[0]}, Mcp.Options())
    end,
    BDD.step("a stdio server in the mode {string}") do |ctx, args|
      stdio(ctx, {"PEER_MODE": args[0]}, Mcp.Options())
    end,
    BDD.step("a stdio server that speaks the version {string}") do |ctx, args|
      stdio(ctx, {"PEER_VERSION": args[0]}, Mcp.Options())
    end,
    BDD.step("a stdio server with a timeout of {int} ms") do |ctx, args|
      stdio(ctx, {}, Mcp.Options(timeout_ms: args[0].to_i!))
    end,
    BDD.step("a stdio server in the scenario folder", &in_folder),
    BDD.step("a stdio server that starts after {int} ms, with a timeout of {int} ms", &slow_start),
    BDD.step("a stdio server whose first start takes {int} ms, with a start_ms of {int} ms", &slow_first_start),
    BDD.step("a stdio server with the command {string}") do |ctx, args|
      start(ctx, Mcp.Server(name: "none", command: args[0]), Mcp.Options())
    end,
    BDD.step("a stdio server running the spec server") do |ctx, _args|
      server = Mcp.Server(name: "spec", command: "agentica", args: [Path.resolve(SPEC_SERVER).unwrap!])
      start(ctx, server, Mcp.Options())
    end,
    BDD.step("the Python client of the spec server") do |ctx, _args| python_client(ctx, {}) end,
    BDD.step("the Python client of the spec server, asking for the version {string}") do |ctx, args|
      python_client(ctx, {"PEER_VERSION": args[0]})
    end,
    BDD.step("the Python client of the spec server, with pages of {int}") do |ctx, args|
      python_client(ctx, {"PAGE_SIZE": args[0]})
    end,
    BDD.step("the Python client of the spec server, with the identity {string}") do |ctx, args|
      python_client(ctx, {"MCP_IDENTITY": args[0]})
    end,
    BDD.step("the Python client of the spec server, with a live registry") do |ctx, _args|
      python_client(ctx, {"MCP_LIVE": "1"})
    end,
    BDD.step("the Python client of the spec server, without initialize") do |ctx, _args|
      python_client(ctx, {"PEER_SKIP_INIT": "1"})
    end,
    BDD.step("the Python client of the spec server, keeping its stderr") do |ctx, _args|
      ready = with_folder(ctx)
      python_client(ready, {"PEER_STDERR": "#{folder(ready)}/server.err"})
    end,
    BDD.step("the server wrote {string} to stderr") do |ctx, args|
      written = File.read_text("#{folder(ctx)}/server.err").unwrap_or("")
      BDD.assert(ctx, written.include?(args[0]), "the server wrote #{written.inspect}")
    end,
    BDD.step("the answer has the id {int}") do |ctx, args|
      id = field(ctx, ANSWER, "id")
      BDD.assert(ctx, id == JSON.from(args[0].to_i!), "the answer has the id #{JSON.encode(id)}")
    end,
    BDD.step("the spec server on HTTP") do |ctx, _args| spec_on_http(ctx, [["setting", "value"]]) end,
    BDD.step("the spec server on HTTP with:") do |ctx, _args| spec_on_http(ctx, BDD.table(ctx)) end,
    BDD.step("the Python HTTP client") do |ctx, _args| python_http_client(ctx, [["setting", "value"]]) end,
    BDD.step("the Python HTTP client with:") do |ctx, _args| python_http_client(ctx, BDD.table(ctx)) end,
    BDD.step("the modern HTTP client") do |ctx, _args|
      modern_client(ctx, JSON.string(BDD.get(ctx, SERVER_URL).unwrap!).unwrap!, {})
    end,
    BDD.step("the modern HTTP client of the HTTP server") do |ctx, _args|
      modern_client(ctx, JSON.string(BDD.get(ctx, URL).unwrap!).unwrap!, {"PEER_TOKEN": TOKEN})
    end,
    BDD.step("the modern HTTP client asks {string}") do |ctx, args|
      http_step(ctx, JSON.object({"call": JSON.from(args[0])}))
    end,
    BDD.step("the modern HTTP client asks {string} with:") do |ctx, args|
      http_step(ctx, JSON.object({"call": JSON.from(args[0]), "params": JSON.parse(BDD.doc_string(ctx)).unwrap!}))
    end,
    BDD.step("the modern HTTP client asks {string} with the header {string} set to {string}, with:") do |ctx, args|
      modern_changed(ctx, args, "headers")
    end,
    BDD.step("the modern HTTP client asks {string} with the _meta {string} set to {string}, with:") do |ctx, args|
      modern_changed(ctx, args, "meta")
    end,
    BDD.step("the modern HTTP client sends:") do |ctx, _args|
      http_step(ctx, JSON.parse(BDD.doc_string(ctx)).unwrap!)
    end,
    BDD.step("the dual-era HTTP client asks {string} at the version {string} with:") do |ctx, args|
      step = {
        "dual": JSON.from(args[0]),
        "version": JSON.from(args[1]),
        "params": JSON.parse(BDD.doc_string(ctx)).unwrap!,
      }

      http_step(ctx, JSON.object(step))
    end,
    BDD.step("the era is {string}") do |ctx, args|
      era = JSON.string(field(ctx, LAST_HTTP, "era")).unwrap_or("")
      BDD.assert(ctx, era == args[0], "the era is #{era.inspect}")
    end,
    BDD.step("the answer is a result") do |ctx, _args|
      BDD.assert(
        ctx,
        JSON.get(field(ctx, ANSWER, "result"), "resultType").ok?,
        "the answer is #{BDD.get(ctx, ANSWER).unwrap!}",
      )
    end,
    BDD.step("the error data is:") do |ctx, _args|
      same_json(ctx, JSON.get(field(ctx, ANSWER, "error"), "data").unwrap_or(JSON.null()), BDD.doc_string(ctx))
    end,
    BDD.step("the answer came with {int} notifications") do |ctx, args|
      nothing: List[JSON.Value] = []
      notes = JSON.list(field(ctx, ANSWER, "notes")).unwrap_or(nothing)
      BDD.assert(ctx, notes.size == args[0].to_i!, "the notifications are #{JSON.encode(JSON.array(notes))}")
    end,
    BDD.step("a client of the spec server on HTTP with the token {string}") do |ctx, args|
      url = JSON.string(BDD.get(ctx, SERVER_URL).unwrap!).unwrap!
      start(ctx, Mcp.Server(name: "spec", url: url, headers: {"Authorization": "Bearer #{args[0]}"}), Mcp.Options())
    end,
    BDD.step("the HTTP client initializes") do |ctx, _args|
      hello = (
        "{\"protocolVersion\": \"2025-11-25\", \"capabilities\": {}, \"clientInfo\": {\"name\": \"c\", \"version\": \"1\"}}"
      )

      http_step(ctx, JSON.object({"method": JSON.from("initialize"), "params": JSON.parse(hello).unwrap!}))
    end,
    BDD.step("the HTTP client asks {string}") do |ctx, args|
      http_step(ctx, JSON.object({"method": JSON.from(args[0])}))
    end,
    BDD.step("the HTTP client asks {string} with:") do |ctx, args|
      params = JSON.parse(BDD.doc_string(ctx)).unwrap!
      http_step(ctx, JSON.object({"method": JSON.from(args[0]), "params": params}))
    end,
    BDD.step("the HTTP client sends the notification {string}") do |ctx, args|
      http_step(ctx, JSON.object({"notify": JSON.from(args[0])}))
    end,
    BDD.step(
      "the HTTP client sends a ping as {string} to {string} with the header {string} set to {string}",
      &ping_as,
    ),
    BDD.step("the HTTP client asks {string}, cancelling it after {int} ms, with:") do |ctx, args|
      http_step(ctx, asked_then(ctx, args, "cancel_after_ms"))
    end,
    BDD.step("the HTTP client asks {string}, deleting the session after {int} ms, with:") do |ctx, args|
      http_step(ctx, asked_then(ctx, args, "delete_after_ms"))
    end,
    BDD.step("the HTTP client asks {string}, leaving after the first event, with:") do |ctx, args|
      http_step(ctx, asked_then(ctx, [args[0], "1"], "leave_after_first"))
    end,
    BDD.step("the HTTP answer came as {string}") do |ctx, args|
      typed = JSON.string(field(ctx, LAST_HTTP, "type")).unwrap_or("")
      BDD.assert(ctx, typed == args[0], "the HTTP answer came as #{typed.inspect}")
    end,
    BDD.step("the HTTP client opens the GET stream from {string} for {int} messages") do |ctx, args|
      fields = {"get": JSON.from(true), "count": JSON.from(args[1].to_i!)}
      if not args[0].empty?
        fields = fields.put("last_event_id", JSON.from(args[0]))
      end

      http_step(ctx, JSON.object(fields))
    end,
    BDD.step("the HTTP client opens the GET stream for {int} messages while it asks {string} with:") do |ctx, args|
      streamed_while(ctx, ["", args[0], args[1]])
    end,
    BDD.step(
      "the HTTP client opens the GET stream from {string} for {int} messages while it asks {string} with:",
    ) do |ctx, args| streamed_while(ctx, args) end,
    BDD.step("the stream opened at {string}") do |ctx, args|
      primed = JSON.string(field(ctx, ANSWER, "primed")).unwrap_or("none")
      BDD.assert(ctx, primed == args[0], "the stream opened at #{primed.inspect}")
    end,
    BDD.step("the event ids are {string}") do |ctx, args|
      none_yet: List[JSON.Value] = []
      ids = JSON.list(field(ctx, ANSWER, "ids")).unwrap_or(none_yet).map { |id| JSON.string(id).unwrap_or("") }
      BDD.assert(ctx, ids.join(", ") == args[0], "the event ids are #{ids.inspect}")
    end,
    BDD.step("{int} ms pass") do |ctx, args|
      Task.sleep(args[0].to_i!)
      ctx
    end,
    BDD.step("the HTTP client sends the raw request:") do |ctx, _args|
      http_step(ctx, JSON.parse(BDD.doc_string(ctx)).unwrap!)
    end,
    BDD.step("the HTTP status is {int}") do |ctx, args|
      status = field(ctx, LAST_HTTP, "status")
      BDD.assert(
        ctx,
        status == JSON.from(args[0].to_i!),
        "the HTTP answer is #{JSON.string(BDD.get(ctx, LAST_HTTP).unwrap!).unwrap!}",
      )
    end,
    BDD.step("the HTTP answer has a session id and came as {string}", &session_answer),
    BDD.step("the HTTP answer has no session id") do |ctx, _args|
      session = field(ctx, LAST_HTTP, "session")
      BDD.assert(
        ctx,
        session == JSON.null(),
        "the HTTP answer is #{JSON.string(BDD.get(ctx, LAST_HTTP).unwrap!).unwrap!}",
      )
    end,
    BDD.step("the HTTP answer says to retry after {int} to {int} seconds") do |ctx, args|
      seconds = JSON.string(field(ctx, LAST_HTTP, "retry_after")).unwrap_or("").to_i.unwrap_or(0)
      BDD.assert(ctx, seconds >= args[0].to_i! and seconds <= args[1].to_i!, "Retry-After is #{seconds}")
    end,
    BDD.step("the client asks {string}") do |ctx, args| client_asks(ctx, args[0], none) end,
    BDD.step("the client asks {string} with:") do |ctx, args|
      client_asks(ctx, args[0], some(JSON.parse(BDD.doc_string(ctx)).unwrap!))
    end,
    BDD.step("the client asks for the next page of {string}", &next_page),
    BDD.step("the client asks {string} keeping the notifications, with:") do |ctx, args|
      fields = {
        "method": JSON.from(args[0]),
        "params": JSON.parse(BDD.doc_string(ctx)).unwrap!,
        "notes": JSON.from(true),
      }

      client_line(ctx, JSON.encode(JSON.object(fields)))
    end,
    BDD.step("the client sends, without waiting:") do |ctx, _args|
      client_line(ctx, JSON.encode(JSON.object({"send": JSON.parse(BDD.doc_string(ctx)).unwrap!})))
    end,
    BDD.step("the client reads for {int} ms") do |ctx, args|
      client_line(ctx, JSON.encode(JSON.object({"drain": JSON.from(args[0].to_i!)})))
    end,
    BDD.step("the notifications are:") do |ctx, _args|
      same_json(ctx, field(ctx, ANSWER, "notes"), BDD.doc_string(ctx))
    end,
    BDD.step("the client sends the line:") do |ctx, _args| client_line(ctx, "RAW #{BDD.doc_string(ctx)}") end,
    BDD.step("the welcome is:") do |ctx, _args| same_json(ctx, field(ctx, WELCOME, "result"), BDD.doc_string(ctx)) end,
    BDD.step("the server agreed on the version {string}", &agreed_version),
    BDD.step("the welcome says the tools may change") do |ctx, _args|
      tools = JSON.get(JSON.get(field(ctx, WELCOME, "result"), "capabilities").unwrap_or(JSON.null()), "tools")
      changes = JSON.get(tools.unwrap_or(JSON.null()), "listChanged").unwrap_or(JSON.null())
      BDD.assert(ctx, changes == JSON.from(true), "the tools are #{JSON.encode(tools.unwrap_or(JSON.null()))}")
    end,
    BDD.step("the result is:") do |ctx, _args| same_json(ctx, field(ctx, ANSWER, "result"), BDD.doc_string(ctx)) end,
    BDD.step("the result is a tool failure that starts with {string}", &tool_failure),
    BDD.step("the answer is the error {string}", &error_code),
    BDD.step("the names in the result are {string}", &result_names),
    BDD.step("the read gives {string}", &read_gives),
    BDD.step("the result has no next cursor", &no_cursor),
    BDD.step("an HTTP server", &http_server),
    BDD.step("a client of the HTTP server") do |ctx, _args| http_client(ctx, [["setting", "value"]]) end,
    BDD.step("a client of the HTTP server with:") do |ctx, _args| http_client(ctx, BDD.table(ctx)) end,
    BDD.step("a client of the URL {string}") do |ctx, args|
      start(ctx, Mcp.Server(name: "web", url: args[0]), Mcp.Options())
    end,
    BDD.step("I list the tools") do |ctx, _args| ask(ctx, Request(op: "tools")) end,
    BDD.step("I call {string}") do |ctx, args| ask(ctx, Request(op: "call", name: args[0])) end,
    BDD.step("I call {string} with {string}") do |ctx, args|
      ask(ctx, Request(op: "call", name: args[0], text: args[1]))
    end,
    BDD.step("I call {string}, cancelling it after {int} ms") do |ctx, args|
      ask(ctx, Request(op: "call", name: args[0], cancel_ms: args[1].to_i!))
    end,
    BDD.step("the notices are {string}") do |ctx, args|
      asked = ask(ctx, Request(op: "notices"))
      want = JSON.from(args[0].split(", ").sort)
      got = reply(asked).value
      BDD.assert(asked, got == want, "the notices are #{JSON.encode(got)}")
    end,
    BDD.step("the notices are closed") do |ctx, _args|
      asked = ask(ctx, Request(op: "closed"))
      BDD.assert(asked, reply(asked).value == JSON.from(true), "the notices are open")
    end,
    BDD.step("the server was told that the call of {string} was cancelled") do |ctx, args|
      told_cancelled(ctx, seen(ctx), args[0])
    end,
    BDD.step("the HTTP server was told that the call of {string} was cancelled") do |ctx, args|
      told_cancelled(ctx, http_seen(ctx).map { |r| r.body }, args[0])
    end,
    BDD.step("I stop the client") do |ctx, _args| ask(ctx, Request(op: "stop")) end,
    BDD.step("the tools are {string}") do |ctx, args| expect_value(ctx, JSON.from(args[0].split(", "))) end,
    BDD.step("there are {int} tools", &tool_count),
    BDD.step("the call gives {string}") do |ctx, args| expect_output(ctx, args[0], false) end,
    BDD.step("the call gives {string} and {string} on two lines") do |ctx, args|
      expect_output(ctx, "#{args[0]}\n#{args[1]}", false)
    end,
    BDD.step("the call gives the tool error {string}") do |ctx, args| expect_output(ctx, args[0], true) end,
    BDD.step("the call gives the scenario folder") do |ctx, _args| expect_output(ctx, folder(ctx), false) end,
    BDD.step("the call fails with {string}") do |ctx, args| expect_error(ctx, args[0], "") end,
    BDD.step("the call fails with {string} and the code {string}") do |ctx, args|
      expect_error(ctx, args[0], args[1])
    end,
    BDD.step("the call fails with {string} in under {int} ms", &fails_in_time),
    BDD.step("the call took at least {int} ms") do |ctx, args|
      took = reply(ctx).ms
      BDD.assert(ctx, took >= args[0].to_i!, "the call took #{took} ms")
    end,
    BDD.step("the error mentions {string}") do |ctx, args| mentions(ctx, args[0], true) end,
    BDD.step("the error does not mention {string}") do |ctx, args| mentions(ctx, args[0], false) end,
    BDD.step("the server started {int} time") do |ctx, args| expect_starts(ctx, args[0].to_i!) end,
    BDD.step("the server started {int} times") do |ctx, args| expect_starts(ctx, args[0].to_i!) end,
    BDD.step("the first messages to the server were {string}", &first_messages),
    BDD.step("the client asked for the protocol version {string}", &asked_version),
    BDD.step("the client answered the request {string} of the server with an empty result", &answered_empty),
    BDD.step("the client answered the request {string} of the server with the error code {string}", &answered_error),
    BDD.step("the server got {int} {string} requests", &request_count),
    BDD.step("the process the call named ends within {int} ms", &named_process_ends),
    BDD.step("the process of the slow start is gone", &slow_start_gone),
    BDD.step("the HTTP server got these requests:", &http_requests),
    BDD.step("the HTTP server got the calls on the sessions {string}", &call_sessions),
    BDD.step("the client answered the ping of the HTTP server with an empty result", &ping_answer),
    BDD.step("the HTTP server got {int} call of {string}", &calls_of),
    BDD.step("the resumes asked for the events after {string}", &resumes),
    BDD.step("the requests after the first carried the protocol version {string}", &versions),
  ])
end

# The scenario folder, made by the first step that needs it, and its real path, as a server's `cwd` gives it.
def with_folder(ctx: BDD.Context) -> BDD.Context
  return ctx if BDD.get(ctx, DIR).ok?

  tmp = System.env("TMPDIR").unwrap_or("/tmp")
  made = "#{tmp}/mcp-spec-#{System.pid()}-#{Time.now.to_us}"
  Dir.mkdir_private(made).unwrap!
  kept = BDD.after(ctx) do |_ctx| Path.remove(made) end
  BDD.set(kept, DIR, JSON.from(Path.real(made).unwrap!))
end

def folder(ctx: BDD.Context) -> String = JSON.string(BDD.get(ctx, DIR).unwrap!).unwrap!

def peer_server(ctx: BDD.Context, env: Map[String, String]) -> Mcp.Server
  dir = folder(ctx)
  Mcp.Server(
    name: "peer",
    command: "python3",
    args: [Path.resolve(STDIO_PEER).unwrap!],
    env: env.put("PEER_STARTS", "#{dir}/starts").put("PEER_SEEN", "#{dir}/seen"),
    log: "#{dir}/stderr.log",
  )
end

def stdio(ctx: BDD.Context, env: Map[String, String], options: Mcp.Options) -> BDD.Context
  ready = with_folder(ctx)
  start(ready, peer_server(ready, env), options)
end

def in_folder(ctx: BDD.Context, args: List[String]) -> BDD.Context
  ready = with_folder(ctx)
  start(ready, peer_server(ready, {}).with(cwd: folder(ready)), Mcp.Options())
end

def slow_start(ctx: BDD.Context, args: List[String]) -> BDD.Context
  ready = with_folder(ctx)
  seconds = args[0].to_i!.to_f / 1000.0
  server = behind(peer_server(ready, {}), "sleep #{seconds}; exec \"$@\"")
  start(ready, server, Mcp.Options(timeout_ms: args[1].to_i!))
end

# The first start writes its pid to `slow` and sleeps; the starts after it find the file and do not.
def slow_first_start(ctx: BDD.Context, args: List[String]) -> BDD.Context
  ready = with_folder(ctx)
  slow = "#{folder(ready)}/slow"
  seconds = args[0].to_i!.to_f / 1000.0
  script = "if [ ! -e #{slow} ]; then echo $$ > #{slow}; sleep #{seconds}; fi; exec \"$@\""
  start(ready, behind(peer_server(ready, {}), script), Mcp.Options(start_ms: args[1].to_i!, timeout_ms: 5000))
end

# The same server, started by a shell that runs `script` first. `sh -c SCRIPT NAME ARGS...` puts NAME in `$0`, so a
# word of our own stands there and `$@` is the command with every one of its args.
def behind(server: Mcp.Server, script: String) -> Mcp.Server
  server.with(command: "/bin/sh", args: ["-c", script, "sh", server.command] + server.args)
end

def http_server(ctx: BDD.Context, args: List[String]) -> BDD.Context
  ready = with_folder(ctx)
  log = "#{folder(ready)}/requests.jsonl"
  options = Process.Options(env: {"PEER_TOKEN": TOKEN})
  peer = Process.spawn_captured("python3", [Path.resolve(HTTP_PEER).unwrap!, log], options).unwrap!
  port = Process.read_line(peer, 10_000).unwrap!.strip
  kept = BDD.keep(ready, "http peer") do |_request| ok(JSON.from(Process.pid(peer).unwrap_or(0))) end
  BDD.set(kept, URL, JSON.from("http://127.0.0.1:#{port}/mcp"))
end

# The settings of the table: `token` (the bearer token, the peer's by default), `header NAME` (a header sent), and
# `timeout_ms`, `start_ms` and `max_message_bytes` of the options.
def http_client(ctx: BDD.Context, table: List[List[String]]) -> BDD.Context
  headers = {"Authorization": "Bearer #{TOKEN}"}
  options = Mcp.Options()
  for row in table.drop(1)
    value = row[1]
    case row[0]
      "token" -> headers = headers.put("Authorization", "Bearer #{value}")
      "timeout_ms" -> options = options.with(timeout_ms: value.to_i!)
      "start_ms" -> options = options.with(start_ms: value.to_i!)
      "max_message_bytes" -> options = options.with(max_message_bytes: value.to_i!)
      _ -> headers = headers.put(row[0].replace("header ", ""), value)
    end
  end

  url = JSON.string(BDD.get(ctx, URL).unwrap!).unwrap!
  start(ctx, Mcp.Server(name: "web", url: url, headers: headers), options)
end

def start(ctx: BDD.Context, server: Mcp.Server, options: Mcp.Options) -> BDD.Context
  ask(BDD.given_program(ctx, "driver.agc"), Request(op: "start", server: some(server), options: some(options)))
end

# The reply of a stop is kept apart, so that a step after it still reads the call before it.
def ask(ctx: BDD.Context, request: Request) -> BDD.Context
  asked = BDD.when_line(ctx, JSON.encode(request))
  key = REPLY
  if request.op == "stop"
    key = STOPPED
  end

  BDD.set(asked, key, JSON.from(BDD.read_line(asked, REPLY_MS).unwrap_or("{}")))
end

def reply(ctx: BDD.Context) -> Reply
  text = JSON.string(BDD.get(ctx, REPLY).unwrap!).unwrap!
  json = JSON.parse(text).unwrap_or(JSON.object({"error": JSON.from("no reply from the driver")}))
  Reply(
    value: JSON.get(json, "value").unwrap_or(JSON.null()),
    error: text_at(json, "error"),
    code: text_at(json, "code"),
    message: text_at(json, "message"),
    ms: JSON.int(JSON.get(json, "ms").unwrap_or(JSON.from(0))).unwrap_or(0),
  )
end

def expect_value(ctx: BDD.Context, want: JSON.Value) -> BDD.Context
  got = reply(ctx)
  BDD.assert(ctx, got.error.empty? and got.value == want, "the reply is #{JSON.encode(got)}, not #{JSON.encode(want)}")
end

def expect_output(ctx: BDD.Context, text: String, is_error: Bool) -> BDD.Context
  expect_value(ctx, JSON.object({"text": JSON.from(text), "is_error": JSON.from(is_error)}))
end

def tool_count(ctx: BDD.Context, args: List[String]) -> BDD.Context
  got = reply(ctx)
  none_yet: List[JSON.Value] = []
  count = JSON.list(got.value).unwrap_or(none_yet).size
  BDD.assert(ctx, got.error.empty? and count == args[0].to_i!, "the reply is #{JSON.encode(got)}")
end

def expect_error(ctx: BDD.Context, kind: String, code: String) -> BDD.Context
  got = reply(ctx)
  wanted = got.error == kind and (code.empty? or got.code == code)
  BDD.assert(ctx, wanted, "the reply is #{JSON.encode(got)}, not the error #{kind} #{code}")
end

def fails_in_time(ctx: BDD.Context, args: List[String]) -> BDD.Context
  checked = expect_error(ctx, args[0], "")
  took = reply(ctx).ms
  BDD.assert(checked, took < args[1].to_i!, "the call took #{took} ms")
end

def mentions(ctx: BDD.Context, text: String, wanted: Bool) -> BDD.Context
  message = reply(ctx).message
  BDD.assert(ctx, message.include?(text) == wanted, "the error is #{message.inspect}")
end

def lines_of(ctx: BDD.Context, name: String) -> List[String]
  File.read_text("#{folder(ctx)}/#{name}").unwrap_or("").split("\n").select { |l| not l.empty? }
end

def expect_starts(ctx: BDD.Context, count: Int) -> BDD.Context
  starts = lines_of(ctx, "starts").size
  BDD.assert(ctx, starts == count, "the server started #{starts} times")
end

def seen(ctx: BDD.Context) -> List[JSON.Value] = lines_of(ctx, "seen").map { |l| JSON.parse(l).unwrap! }

def text_at(json: JSON.Value, key: String) -> String
  case JSON.get(json, key)
    ok(value) -> JSON.string(value).unwrap_or("")
    error(_) -> ""
  end
end

def first_messages(ctx: BDD.Context, args: List[String]) -> BDD.Context
  want = args[0].split(", ")
  methods = seen(ctx).map { |j| text_at(j, "method") }.take(want.size)
  BDD.assert(ctx, methods == want, "the first messages were #{methods.inspect}")
end

def asked_version(ctx: BDD.Context, args: List[String]) -> BDD.Context
  params = JSON.get(seen(ctx)[0], "params").unwrap_or(JSON.object({}))
  BDD.assert(ctx, text_at(params, "protocolVersion") == args[0], "initialize had #{JSON.encode(params)}")
end

def answer_to(ctx: BDD.Context, id: String) -> JSON.Value
  seen(ctx).find { |j| text_at(j, "id") == id and text_at(j, "method").empty? }.unwrap_or(JSON.null())
end

def answered_empty(ctx: BDD.Context, args: List[String]) -> BDD.Context
  answer = answer_to(ctx, args[0])
  BDD.assert(ctx, JSON.get(answer, "result") == ok(JSON.object({})), "the answer was #{JSON.encode(answer)}")
end

def answered_error(ctx: BDD.Context, args: List[String]) -> BDD.Context
  answer = answer_to(ctx, args[0])
  code = JSON.get(JSON.get(answer, "error").unwrap_or(JSON.null()), "code")
  BDD.assert(ctx, code == ok(JSON.from(args[1].to_i!)), "the answer was #{JSON.encode(answer)}")
end

def request_count(ctx: BDD.Context, args: List[String]) -> BDD.Context
  count = seen(ctx).select { |j| text_at(j, "method") == args[1] }.size
  BDD.assert(ctx, count == args[0].to_i!, "the server got #{count}")
end

# A process that exited but was not reaped yet is a zombie: it counts as gone.
def alive?(pid: String) -> Bool
  case File.read_text("/proc/#{pid}/stat")
    ok(stat) -> not stat.include?(") Z ")
    error(_) -> false
  end
end

def named_process_ends(ctx: BDD.Context, args: List[String]) -> BDD.Context
  pid = text_at(reply(ctx).value, "text")
  deadline = Time.monotonic_ms() + args[0].to_i!
  while alive?(pid) and Time.monotonic_ms() < deadline
    Task.sleep(50)
  end

  BDD.assert(ctx, not pid.empty? and not alive?(pid), "the process #{pid.inspect} still runs")
end

def slow_start_gone(ctx: BDD.Context, args: List[String]) -> BDD.Context
  pid = File.read_text("#{folder(ctx)}/slow").unwrap_or("").strip
  BDD.assert(ctx, not pid.empty? and not alive?(pid), "the process #{pid.inspect} of the slow start still runs")
end

def http_seen(ctx: BDD.Context) -> List[Seen]
  lines_of(ctx, "requests.jsonl").map do |line|
    json = JSON.parse(line).unwrap!
    Seen(
      verb: text_at(json, "verb"),
      session: text_at(json, "session"),
      version: text_at(json, "version"),
      last_event_id: text_at(json, "last_event_id"),
      body: JSON.get(json, "body").unwrap_or(JSON.null()),
    )
  end
end

def method_of(seen: Seen) -> String = text_at(seen.body, "method")

def http_requests(ctx: BDD.Context, args: List[String]) -> BDD.Context
  want = BDD.doc_string(ctx).split("\n").map { |l| l.strip }
  got = http_seen(ctx).map { |r| "#{r.verb} #{method_of(r)} #{r.session}".replace("  ", " ").strip }
  BDD.assert(ctx, got == want, "the HTTP server got #{got.inspect}")
end

def call_sessions(ctx: BDD.Context, args: List[String]) -> BDD.Context
  got = http_seen(ctx).select { |r| method_of(r) == "tools/call" }.map { |r| r.session }
  BDD.assert(ctx, got == args[0].split(", "), "the calls went on #{got.inspect}")
end

def ping_answer(ctx: BDD.Context, args: List[String]) -> BDD.Context
  bodies = http_seen(ctx).map { |r| r.body }.select { |body| text_at(body, "id") == "srv-1" }
  want = JSON.parse("{\"jsonrpc\": \"2.0\", \"id\": \"srv-1\", \"result\": {}}")
  BDD.assert(ctx, bodies.size == 1 and ok(bodies[0]) == want, "the answers were #{bodies.inspect}")
end

# A `notifications/cancelled` names the request id of the call of `name`.
def told_cancelled(ctx: BDD.Context, bodies: List[JSON.Value], name: String) -> BDD.Context
  calls = bodies.select do |b|
    params = JSON.get(b, "params").unwrap_or(JSON.null())
    text_at(b, "method") == "tools/call" and text_at(params, "name") == name
  end

  ids = calls.map { |c| JSON.get(c, "id").unwrap_or(JSON.null()) }
  told = bodies.select { |b| text_at(b, "method") == "notifications/cancelled" }
    .map do |b| JSON.get(JSON.get(b, "params").unwrap_or(JSON.null()), "requestId").unwrap_or(JSON.null()) end

  BDD.assert(
    ctx,
    ids.size == 1 and told == ids,
    "the calls #{JSON.encode(JSON.array(ids))}, the cancels #{JSON.encode(JSON.array(told))}",
  )
end

def calls_of(ctx: BDD.Context, args: List[String]) -> BDD.Context
  name = JSON.encode(JSON.from(args[1]))
  count = http_seen(ctx).select { |r| method_of(r) == "tools/call" and JSON.encode(r.body).include?(name) }.size
  BDD.assert(ctx, count == args[0].to_i!, "the HTTP server got #{count} calls of #{args[1]}")
end

def resumes(ctx: BDD.Context, args: List[String]) -> BDD.Context
  got = http_seen(ctx).select { |r| r.verb == "GET" }.map { |r| r.last_event_id }
  BDD.assert(ctx, got == args[0].split(", "), "the resumes asked for #{got.inspect}")
end

# `initialize` is sent before a version is agreed, so it carries none.
def versions(ctx: BDD.Context, args: List[String]) -> BDD.Context
  requests = http_seen(ctx)
  first = requests.take(1).all? { |r| r.version.empty? }
  rest = requests.drop(1).select { |r| method_of(r) != "initialize" }.all? { |r| r.version == args[0] }
  BDD.assert(ctx, first and rest, "the versions were #{requests.map { |r| r.version }.inspect}")
end

# The Python client starts the spec server and prints its welcome; a service then sends it a line and reads the line
# it prints back.
def python_client(ctx: BDD.Context, env: Map[String, String]) -> BDD.Context
  args = [Path.resolve(STDIO_CLIENT).unwrap!, "agentica", Path.resolve(SPEC_SERVER).unwrap!]
  peer = Process.spawn_captured("python3", args, Process.Options(env: env)).unwrap!
  welcome = Process.read_line(peer, PEER_MS).unwrap_or("{}")
  kept = BDD.keep(ctx, "python client") do |request|
    try Process.send(peer, "#{JSON.string(request).unwrap!}\n", PEER_MS)
    ok(JSON.from(try Process.read_line(peer, PEER_MS)))
  end

  BDD.set(kept, WELCOME, JSON.from(welcome))
end

def client_line(ctx: BDD.Context, line: String) -> BDD.Context
  answer = BDD.call(ctx, "python client", JSON.from(line)).unwrap_or(JSON.from("{}"))
  BDD.set(ctx, ANSWER, answer)
end

def client_asks(ctx: BDD.Context, method: String, params: Optional[JSON.Value]) -> BDD.Context
  fields = {"method": JSON.from(method)}
  if params.some?
    fields = fields.put("params", params.unwrap!)
  end

  client_line(ctx, JSON.encode(JSON.object(fields)))
end

def next_page(ctx: BDD.Context, args: List[String]) -> BDD.Context
  cursor = JSON.get(field(ctx, ANSWER, "result"), "nextCursor").unwrap_or(JSON.null())
  client_asks(ctx, args[0], some(JSON.object({"cursor": cursor})))
end

# A field of the line kept under `key`, null when it has none.
def field(ctx: BDD.Context, key: String, name: String) -> JSON.Value
  line = JSON.string(BDD.get(ctx, key).unwrap_or(JSON.from("{}"))).unwrap_or("{}")
  JSON.get(JSON.parse(line).unwrap_or(JSON.null()), name).unwrap_or(JSON.null())
end

def same_json(ctx: BDD.Context, got: JSON.Value, want: String) -> BDD.Context
  wanted = JSON.parse(want).unwrap!
  BDD.assert(ctx, got == wanted, "got #{JSON.encode(got)}, not #{JSON.encode(wanted)}")
end

def agreed_version(ctx: BDD.Context, args: List[String]) -> BDD.Context
  version = text_at(field(ctx, WELCOME, "result"), "protocolVersion")
  BDD.assert(ctx, version == args[0], "the server agreed on #{version.inspect}")
end

def tool_failure(ctx: BDD.Context, args: List[String]) -> BDD.Context
  result = field(ctx, ANSWER, "result")
  part = JSON.at(JSON.get(result, "content").unwrap_or(JSON.array([])), 0).unwrap_or(JSON.null())
  failed = JSON.get(result, "isError") == ok(JSON.from(true)) and text_at(part, "text").start_with?(args[0])
  BDD.assert(ctx, failed, "the result is #{JSON.encode(result)}")
end

def error_code(ctx: BDD.Context, args: List[String]) -> BDD.Context
  code = JSON.get(field(ctx, ANSWER, "error"), "code")
  BDD.assert(ctx, code == ok(JSON.from(args[0].to_i!)), "the answer is #{JSON.encode(BDD.get(ctx, ANSWER).unwrap!)}")
end

# The `name` of each item of the list in the result, whatever its key.
def result_names(ctx: BDD.Context, args: List[String]) -> BDD.Context
  result = field(ctx, ANSWER, "result")
  items: List[JSON.Value] = []
  for key in ["tools", "resources", "resourceTemplates", "prompts"]
    items = items + JSON.list(JSON.get(result, key).unwrap_or(JSON.array([]))).unwrap!
  end

  names = items.map { |item| text_at(item, "name") }
  BDD.assert(ctx, names == args[0].split(", "), "the names are #{names.inspect}")
end

def no_cursor(ctx: BDD.Context, args: List[String]) -> BDD.Context
  result = field(ctx, ANSWER, "result")
  BDD.assert(ctx, not JSON.get(result, "nextCursor").ok?, "the result is #{JSON.encode(result)}")
end

# The spec server on HTTP, its stderr in the folder of the scenario, from a table of settings (`token`, `origin`,
# `stream`, `max_sessions`, `sessions`); it prints its port.
def spec_on_http(ctx: BDD.Context, table: List[List[String]]) -> BDD.Context
  names = {
    "token": "PEER_TOKEN",
    "origin": "MCP_ORIGIN",
    "stream": "MCP_STREAM",
    "max_sessions": "MCP_MAX_SESSIONS",
    "idle_ms": "MCP_IDLE_MS",
    "users": "MCP_USERS",
    "max_sessions_per_identity": "MCP_PER_IDENTITY",
    "live": "MCP_LIVE",
    "sessions": "MCP_SESSIONS",
  }

  env = {"MCP_HTTP": "1"}
  for row in table.drop(1)
    env = env.put(names[row[0]], row[1])
  end

  ready = with_folder(ctx)
  script = "exec agentica \"$0\" 2>\"$1\""
  args = ["-c", script, Path.resolve(SPEC_SERVER).unwrap!, "#{folder(ready)}/server.err"]
  server = Process.spawn_captured("/bin/sh", args, Process.Options(env: env)).unwrap!
  port = Process.read_line(server, PEER_MS).unwrap!.strip
  kept = BDD.keep(ready, "spec server") do |_request| ok(JSON.from(Process.pid(server).unwrap_or(0))) end
  BDD.set(kept, SERVER_URL, JSON.from("http://127.0.0.1:#{port}/mcp"))
end

# The modern Python client (fixtures/modern_client.py) of `url`, as the "http client" of the steps of the answer.
def modern_client(ctx: BDD.Context, url: String, env: Map[String, String]) -> BDD.Context
  peer = Process.spawn_captured(
    "python3",
    [Path.resolve(MODERN_CLIENT).unwrap!, url],
    Process.Options(env: env),
  ).unwrap!

  BDD.keep(ctx, "http client") do |request|
    try Process.send(peer, "#{JSON.encode(request)}\n", PEER_MS)
    ok(JSON.from(try Process.read_line(peer, PEER_MS)))
  end
end

# A modern request `args[0]` whose header or `_meta` key `args[1]` (`where`: "headers" or "meta") is `args[2]`: a
# header's text, or a `_meta` value as JSON (or as a string when it is not JSON); `-` leaves it out.
def modern_changed(ctx: BDD.Context, args: List[String], where: String) -> BDD.Context
  value = JSON.null()
  if args[2] != "-"
    value = JSON.from(args[2])
    if where == "meta"
      value = JSON.parse(args[2]).unwrap_or(value)
    end
  end

  fields = {
    "call": JSON.from(args[0]),
    "params": JSON.parse(BDD.doc_string(ctx)).unwrap!,
    where: JSON.object({args[1]: value}),
  }

  http_step(ctx, JSON.object(fields))
end

# The Python HTTP client of the spec server, from a table of settings (`token`, `origin`).
def python_http_client(ctx: BDD.Context, table: List[List[String]]) -> BDD.Context
  env: Map[String, String] = {}
  for row in table.drop(1)
    env = env.put("PEER_#{row[0].upcase}", row[1])
  end

  url = JSON.string(BDD.get(ctx, SERVER_URL).unwrap!).unwrap!
  peer = Process.spawn_captured("python3", [Path.resolve(HTTP_CLIENT).unwrap!, url], Process.Options(env: env)).unwrap!
  BDD.keep(ctx, "http client") do |request|
    try Process.send(peer, "#{JSON.encode(request)}\n", PEER_MS)
    ok(JSON.from(try Process.read_line(peer, PEER_MS)))
  end
end

# A step of the HTTP client: its line is kept, and the message it read, so that the steps of the answer apply.
def http_step(ctx: BDD.Context, step: JSON.Value) -> BDD.Context
  line = BDD.call(ctx, "http client", step).unwrap_or(JSON.from("{}"))
  kept = BDD.set(ctx, LAST_HTTP, line)
  message = JSON.get(JSON.parse(JSON.string(line).unwrap_or("{}")).unwrap_or(JSON.null()), "message")
  BDD.set(kept, ANSWER, JSON.from(JSON.encode(message.unwrap_or(JSON.null()))))
end

def session_answer(ctx: BDD.Context, args: List[String]) -> BDD.Context
  session = JSON.string(field(ctx, LAST_HTTP, "session")).unwrap_or("")
  typed = JSON.string(field(ctx, LAST_HTTP, "type")).unwrap_or("")
  line = JSON.string(BDD.get(ctx, LAST_HTTP).unwrap!).unwrap!
  BDD.assert(ctx, not session.empty? and typed == args[0], "the HTTP answer is #{line}")
end

# A raw request with the body of a `ping` (for a POST), one header set, on a path of the server.
def ping_as(ctx: BDD.Context, args: List[String]) -> BDD.Context
  fields = {
    "verb": JSON.from(args[0]),
    "path": JSON.from(args[1]),
    "headers": JSON.object({args[2]: JSON.from(args[3])}),
  }

  if args[0] == "POST"
    fields = fields.put("body", JSON.from("{\"jsonrpc\": \"2.0\", \"id\": 9, \"method\": \"ping\"}"))
  end

  http_step(ctx, JSON.object(fields))
end

# The text of a resource read, or the code of its error.
def read_gives(ctx: BDD.Context, args: List[String]) -> BDD.Context
  answer = JSON.parse(JSON.string(BDD.get(ctx, ANSWER).unwrap!).unwrap!).unwrap!
  failed = JSON.get(answer, "error")
  contents = JSON.get(JSON.get(answer, "result").unwrap_or(JSON.null()), "contents").unwrap_or(JSON.array([]))
  got = text_at(JSON.at(contents, 0).unwrap_or(JSON.null()), "text")
  if failed.ok?
    got = JSON.encode(JSON.get(failed.unwrap!, "code").unwrap_or(JSON.null()))
  end

  BDD.assert(ctx, got == args[0], "the read gave #{JSON.encode(answer)}")
end

# A request of the HTTP client, with what it does `args[1]` ms after it (`after`).
def asked_then(ctx: BDD.Context, args: List[String], after: String) -> JSON.Value
  params = JSON.parse(BDD.doc_string(ctx)).unwrap!
  JSON.object({"method": JSON.from(args[0]), "params": params, after: JSON.from(args[1].to_i!)})
end

# The GET stream from `args[0]` (from the next change when empty) for `args[1]` messages, while the request `args[2]`
# with the doc string as its params runs.
def streamed_while(ctx: BDD.Context, args: List[String]) -> BDD.Context
  during = JSON.object({"method": JSON.from(args[2]), "params": JSON.parse(BDD.doc_string(ctx)).unwrap!})
  fields = {"get": JSON.from(true), "count": JSON.from(args[1].to_i!), "during": during}
  if not args[0].empty?
    fields = fields.put("last_event_id", JSON.from(args[0]))
  end

  http_step(ctx, JSON.object(fields))
end
