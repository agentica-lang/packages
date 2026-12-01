## The program under test of the features: it holds one client and runs the requests that `steps.agc` sends, one JSON
## line in and one line out (a step cannot keep the client's actor between steps).
##
## The requests and replies are those of `protocol.agc`.

import Mcp from "../src/mcp"
import {Reply, Request} from "protocol"

def main() -> Void
  client: Optional[Mcp.Client] = none
  line = IO.gets()
  while line.ok?
    request = JSON.decode(line.unwrap!, Request).unwrap!
    began = Time.monotonic_ms()
    reply = case request.op
      "start" ->
        client = some(Mcp.start(request.server.unwrap!, request.options.unwrap_or(Mcp.Options())))
        ok(JSON.from(true))
      "tools" -> names(Mcp.tools(client.unwrap!))
      "call" -> output(Mcp.call(client.unwrap!, request.name, arguments(request.text)))
      _ ->
        Mcp.stop(client.unwrap!)
        ok(JSON.from(true))
    end

    puts(JSON.encode(replied(reply, Time.monotonic_ms() - began)))
    IO.flush()
    line = IO.gets()
  end
end

private

def names(result: Result[List[Mcp.Tool]]) -> Result[JSON.Value]
  tools = try result
  ok(JSON.from(tools.map { |t| t.name }))
end

def output(result: Result[Mcp.Output]) -> Result[JSON.Value]
  out = try result
  ok(JSON.object({"text": JSON.from(out.text), "is_error": JSON.from(out.is_error)}))
end

def arguments(text: String) -> JSON.Value
  return JSON.object({}) if text.empty?

  JSON.object({"text": JSON.from(text)})
end

def replied(result: Result[JSON.Value], ms: Int) -> Reply
  case result
    ok(value) -> Reply(value: value, ms: ms)
    error(e) ->
      code = e.code.map { |c| c.to_s }.unwrap_or("")
      Reply(value: JSON.null(), error: e.kind, code: code, message: e.message, ms: ms)
  end
end
