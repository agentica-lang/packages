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
      "call" ->
        canceller: Optional[Mcp.Canceller] = none
        if request.cancel_ms > 0
          handle = Mcp.canceller()
          canceller = some(handle)
          ms = request.cancel_ms
          Task.spawn do
            Task.sleep(ms)
            Mcp.cancel(handle)
          end
        end

        output(Mcp.call(client.unwrap!, request.name, arguments(request.text), canceller))
      "notices" -> ok(JSON.from(notices(client.unwrap!)))
      "closed" -> ok(JSON.from(client.unwrap!.notices.closed?))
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

NOTICE_MS = 500

# The notices that came, until none comes for NOTICE_MS.
def notices(client: Mcp.Client) -> List[String]
  shown: List[String] = []
  received = client.notices.recv(NOTICE_MS)
  while received.ok?
    shown = shown.push(notice_text(received.unwrap!))
    received = client.notices.recv(NOTICE_MS)
  end

  shown.sort
end

def notice_text(notice: Mcp.Notice) -> String
  case notice
    Mcp.Notice.Progressed(p) -> "progress #{p.progress}/#{p.total.map { |t| t.to_s }.unwrap_or("?")} #{p.message}"
    Mcp.Notice.Logged(l) -> "log #{l.level} #{l.logger} #{JSON.encode(l.data)}"
    Mcp.Notice.Changed(list) -> "changed #{list}"
  end
end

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
