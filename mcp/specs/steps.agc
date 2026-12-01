## The steps of the features. The client runs in `driver.agc`, which a step drives by JSON lines (`protocol.agc`); the
## servers are the Python peers of `fixtures/`. Each scenario has a folder of its own, where the stdio peer writes what
## it got (`seen`) and each of its starts (`starts`), and the HTTP peer each request (`requests.jsonl`).

import BDD from "std/bdd"
import Mcp from "../src/mcp"
import {Reply, Request} from "protocol"

private

STDIO_PEER = "specs/fixtures/stdio_peer.py"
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
