## An MCP server: what it offers is a registry of plain functions (`registry`, then `tool`, `resource` and `prompt`),
## served over stdio with `serve_stdio`.
##
## On stdio, stdout carries the messages and nothing else: a handler that logs writes to stderr (`IO.warn`). The
## requests are served one at a time, in the order they come.

import Dispatch from "dispatch"
import JsonRpc from "jsonrpc"
import Offer from "registry"

export Offer.Argument
export Offer.Body
export Offer.Prompt
export Offer.PromptMessage
export Offer.Registry
export Offer.Resource
export Offer.Role
export Offer.ToolResult
export Offer.failure
export Offer.json
export Offer.prompt
export Offer.registry
export Offer.resource
export Offer.text
export Offer.tool

## Serves `registry` on stdin and stdout until stdin ends. A registry that cannot be served (a bad tool name, a name
## or URI twice) is an `mcp.registry` error, before any message is read.
def serve_stdio(registry: Offer.Registry) -> Result[Void]
  ready = try Offer.check(registry)
  session = Dispatch.Session()
  line = IO.gets()
  while line.ok?
    text = line.unwrap!
    if not text.strip.empty?
      case JsonRpc.decode(text)
        ok(message) ->
          handled = Dispatch.handle(ready, session, message)
          session = handled.session
          if handled.reply.some?
            send(handled.reply.unwrap!)
          end

        error(e) -> send(Dispatch.refused(text, e))
      end
    end

    line = IO.gets()
  end

  ok()
end

private

def send(message: JsonRpc.Message) -> Void
  puts(JsonRpc.encode(message))
  IO.flush()
end
