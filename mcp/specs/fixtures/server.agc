## The server of the specs: what each feature asks of a server, declared with the package. PAGE_SIZE sets the size of
## a page of the lists.
##
## Tools: `echo` (the `text` argument), `add` (the sum of `a` and `b`, as JSON), `fail` (a handler error) and
## `shout` (logs to stderr, then answers). Resources: `note://readme` (text), `note://logo` (bytes) and
## `note://broken` (a read error); the template `note://days/{day}/{part}.txt` reads `DAY PART`. Prompts: `greet`
## (`name` required, `tone`) and `broken` (a handler error).
##
## With MCP_HTTP set it serves Streamable HTTP on 127.0.0.1, port 0, prints the port and serves until stdin ends:
## `/mcp` is the endpoint and any other path answers `the rest` (a mount). PEER_TOKEN is the bearer token, MCP_ORIGIN
## the one allowed Origin, MCP_STREAM=1 answers with SSE, MCP_MAX_SESSIONS limits the sessions and MCP_IDLE_MS ends
## the idle ones.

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

def main() -> Void
  size = System.env("PAGE_SIZE").unwrap_or("100").to_i.unwrap_or(100)
  registry = Server.registry("spec-server", "1.0.0", instructions: "Use echo to test.")
    |> Server.tool("echo", "Gives the text back.", JSON.schema(Echo), Echo.codec, &echo)
    |> Server.tool("add", "Adds two integers.", JSON.schema(Sum), Sum.codec, &add)
    |> Server.tool("fail", "Always fails.", JSON.schema(Nothing), Nothing.codec, &fail)
    |> Server.tool("shout", "Logs, then answers.", JSON.schema(Echo), Echo.codec, &shout)
    |> Server.resource(Server.Resource(uri: "note://readme", name: "readme", mime_type: "text/plain", read: &readme))
    |> Server.resource(Server.Resource(uri: "note://logo", name: "logo", mime_type: "image/png", read: &logo))
    |> Server.resource(Server.Resource(uri: "note://broken", name: "broken", read: &broken_read))
    |> Server.template(Server.Template(uri_template: "note://days/{day}/{part}.txt", name: "day", read: &day))
    |> Server.prompt(
      Server.Prompt(name: "greet", description: "A greeting.", arguments: greet_arguments(), get: &greet),
    )
    |> Server.prompt(Server.Prompt(name: "broken", get: &broken_prompt))

  described = registry.with(page_size: size, description: "The server of the specs.")
  served = case System.env("MCP_HTTP")
    ok(_) -> serve_http(described)
    error(_) -> Server.serve_stdio(described)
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
    idle_ms: System.env("MCP_IDLE_MS").unwrap_or("60000").to_i.unwrap_or(60000),
  )

  token = System.env("PEER_TOKEN").unwrap_or("")
  auth: Optional[Server.Auth] = none
  if not token.empty?
    auth = some(Server.bearer(token))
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

def echo(args: Echo) -> Result[Server.ToolResult] = ok(Server.text(args.text))

def add(args: Sum) -> Result[Server.ToolResult] = ok(Server.json(JSON.object({"sum": JSON.from(args.a + args.b)})))

def fail(_args: Nothing) -> Result[Server.ToolResult] = error("the disk is full")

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
