## The server of the specs: what each feature asks of a server, declared with the package. PAGE_SIZE sets the size of
## a page of the lists. With MCP_LIVE=1 the registry is live, with one more tool, `grow`, which adds the tool `extra`
## (an echo), or takes it away when it is there.
##
## Tools: `echo` (the `text` argument), `add` (the sum of `a` and `b`, as JSON), `fail` (a handler error) and `shout`
## (logs to stderr, then answers); with the context, `count` (`n` steps, each with its progress and a log message at
## info and at debug; a negative `n` crashes) and `wait` (logs `waiting` at info, waits until cancelled, for at most 5
## s, then logs `stopped` at warning). Resources: `note://readme` (text), `note://logo` (bytes) and `note://broken` (a
## read error); the template `note://days/{day}/{part}.txt` reads `DAY PART`. Prompts: `greet` (`name` required, `tone`)
## and `broken` (a handler error).
##
## With MCP_HTTP set it serves Streamable HTTP on 127.0.0.1, port 0, prints the port and serves until stdin ends:
## `/mcp` is the endpoint and any other path answers `the rest` (a mount). PEER_TOKEN is the bearer token, MCP_ORIGIN
## the one allowed Origin, MCP_STREAM=1 answers with SSE, MCP_MAX_SESSIONS limits the sessions, MCP_IDLE_MS ends the
## idle ones, and MCP_SESSIONS is 1 (sessions, unless given), 0 (none) or auto (the default of the package). With
## MCP_USERS=1 the `X-User` header is who sends a request, and MCP_PER_IDENTITY limits the sessions of each. On stdio
## MCP_IDENTITY is who sends every request. With MCP_USERS or MCP_IDENTITY there is one more tool, `whoami`, which
## gives the identity of its context.

import HTTP from "std/http"
import Server from "../../src/server"

struct Echo
  text: String
end

struct Sum
  a: Int
  b: Int
end

struct Nothing
end

struct Count
  n: Int
end

def main() -> Void
  size = System.env("PAGE_SIZE").unwrap_or("100").to_i.unwrap_or(100)
  registry = Server.registry("spec-server", "1.0.0", instructions: "Use echo to test.")
    |> Server.tool("echo", "Gives the text back.", JSON.schema(Echo), Echo.codec, &echo)
    |> Server.tool("add", "Adds two integers.", JSON.schema(Sum), Sum.codec, &add)
    |> Server.tool("fail", "Always fails.", JSON.schema(Nothing), Nothing.codec, &fail)
    |> Server.tool("shout", "Logs, then answers.", JSON.schema(Echo), Echo.codec, &shout)
    |> Server.context_tool("count", "Counts to n.", JSON.schema(Count), Count.codec, &count)
    |> Server.context_tool("wait", "Waits until cancelled.", JSON.schema(Nothing), Nothing.codec, &wait)
    |> Server.resource(Server.Resource(uri: "note://readme", name: "readme", mime_type: "text/plain", read: &readme))
    |> Server.resource(Server.Resource(uri: "note://logo", name: "logo", mime_type: "image/png", read: &logo))
    |> Server.resource(Server.Resource(uri: "note://broken", name: "broken", read: &broken_read))
    |> Server.template(Server.Template(uri_template: "note://days/{day}/{part}.txt", name: "day", read: &day))
    |> Server.prompt(
      Server.Prompt(name: "greet", description: "A greeting.", arguments: greet_arguments(), get: &greet),
    )
    |> Server.prompt(Server.Prompt(name: "broken", get: &broken_prompt))

  described = registry.with(page_size: size, description: "The server of the specs.")
  if System.env("MCP_USERS").ok? or System.env("MCP_IDENTITY").ok?
    described = Server.context_tool(described, "whoami", "Who calls.", JSON.schema(Nothing), Nothing.codec, &whoami)
  end

  if System.env("MCP_LIVE").unwrap_or("") == "1"
    described = living(described)
  end

  served = case System.env("MCP_HTTP")
    ok(_) -> serve_http(described)
    error(_) -> Server.serve_stdio(described, System.env("MCP_IDENTITY").unwrap_or(""))
  end

  case served
    ok(_) -> nil
    error(e) ->
      IO.warn(e.message)
      System.exit(1)
  end
end

private

def serve_http(registry: Server.Registry) -> Result[Void]
  options = Server.HttpOptions(
    origins: [System.env("MCP_ORIGIN").unwrap_or("")].select { |o| not o.empty? },
    stream: System.env("MCP_STREAM").unwrap_or("") == "1",
    max_sessions: System.env("MCP_MAX_SESSIONS").unwrap_or("1000").to_i.unwrap_or(1000),
    max_sessions_per_identity: System.env("MCP_PER_IDENTITY").unwrap_or("100").to_i.unwrap_or(100),
    idle_ms: System.env("MCP_IDLE_MS").unwrap_or("60000").to_i.unwrap_or(60000),
    sessions: sessions_of(System.env("MCP_SESSIONS").unwrap_or("1")),
  )

  token = System.env("PEER_TOKEN").unwrap_or("")
  auth: Optional[Server.Auth] = none
  if not token.empty?
    auth = some(Server.bearer(token))
  end

  if System.env("MCP_USERS").ok?
    auth = some(&user)
  end

  app = Server.mount(try Server.http_app(registry, options, auth), "/mcp", &rest)
  server = try HTTP.serve("127.0.0.1", 0, app)
  puts(HTTP.local_port(server))
  IO.flush()
  while IO.gets().ok?
    nil
  end

  HTTP.close_server(server)
  ok()
end

def rest(_request: HTTP.Request, _body: HTTP.RequestBody) -> Result[HTTP.Answer]
  ok(HTTP.Answer.Whole(HTTP.Response(status: 200, headers: [], body: "the rest".bytes)))
end

def whoami(context: Server.Context, _args: Nothing) -> Result[Server.ToolResult]
  ok(Server.text(Server.identity(context)))
end

def echo(args: Echo) -> Result[Server.ToolResult] = ok(Server.text(args.text))

def add(args: Sum) -> Result[Server.ToolResult] = ok(Server.json(JSON.object({"sum": JSON.from(args.a + args.b)})))

def fail(_args: Nothing) -> Result[Server.ToolResult] = error("the disk is full")

def living(registry: Server.Registry) -> Server.Registry
  box: Channel[Server.Registry] = Channel.new(1)
  grow = ->(_args: Nothing) { grown(box) }

  live = Server.live(Server.tool(registry, "grow", "Adds a tool.", JSON.schema(Nothing), Nothing.codec, grow)).unwrap!
  _ = box.send(live, 1000)
  live
end

def grown(box: Channel[Server.Registry]) -> Result[Server.ToolResult]
  held = try box.recv(1000)
  _ = box.send(held, 1000)
  try Server.change(held, &toggled)
  ok(Server.text("changed"))
end

def toggled(registry: Server.Registry) -> Server.Registry
  others = registry.tools.select { |t| t.name != "extra" }
  return registry.with(tools: others) if others.size < registry.tools.size

  Server.tool(registry, "extra", "Gives the text back.", JSON.schema(Echo), Echo.codec, &echo)
end

def user(request: HTTP.Request) -> Result[String]
  users = HTTP.header_values(request.headers, "x-user")
  return error("who are you?") if users.empty?

  ok(users[0])
end

def count(context: Server.Context, args: Count) -> Result[Server.ToolResult]
  none_yet: List[Int] = []
  if args.n < 0
    puts(none_yet[0])
  end

  for i in 1..args.n
    Server.progress(context, i.to_f, args.n.to_f, "step #{i}")
    Server.log(context, "info", JSON.from("step #{i}"))
    Server.log(context, "debug", JSON.from("detail #{i}"), logger: "count")
  end

  ok(Server.text("counted #{args.n}"))
end

def wait(context: Server.Context, _args: Nothing) -> Result[Server.ToolResult]
  Server.log(context, "info", JSON.from("waiting"))
  for _ in 1..100
    if Server.cancelled?(context)
      IO.warn("wait stopped")
      Server.log(context, "warning", JSON.from("stopped"))
      return ok(Server.text("stopped"))
    end

    Task.sleep(50)
  end

  ok(Server.text("done"))
end

def shout(args: Echo) -> Result[Server.ToolResult]
  IO.warn("shouting #{args.text}")
  ok(Server.text(args.text.upcase))
end

def readme(_uri: String) -> Result[Server.Body] = ok(Server.Body.Text("Read me first."))

def logo(_uri: String) -> Result[Server.Body] = ok(Server.Body.Binary(Bytes.from_list([137, 80, 78, 71]).unwrap!))

def day(parts: Map[String, String]) -> Result[Server.Body] = ok(Server.Body.Text("#{parts["day"]} #{parts["part"]}"))

def broken_read(_uri: String) -> Result[Server.Body] = error("the file is gone")

def greet_arguments() -> List[Server.Argument]
  [Server.Argument(name: "name", required: true), Server.Argument(name: "tone", description: "warm or dry")]
end

def greet(args: Map[String, String]) -> Result[List[Server.PromptMessage]]
  tone = args.get("tone").unwrap_or("warm")
  ok([Server.PromptMessage(role: Server.Role.User, text: "Greet #{args["name"]} in a #{tone} tone.")])
end

def broken_prompt(_args: Map[String, String]) -> Result[List[Server.PromptMessage]] = error("no template")

def sessions_of(given: String) -> Optional[Bool]
  return none if given == "auto"

  some(given == "1")
end
