## An MCP server: what it offers is a registry of plain functions (`registry`, then `tool`, `resource`, `template`
## and `prompt`), served over stdio with `serve_stdio`, or over Streamable HTTP with `serve_http`, `http_app` and
## `mount` (`src/http_server.agc`).
##
## On stdio, stdout carries the messages and nothing else: a handler that logs writes to stderr (`IO.warn`), or to
## the client with `log`. `initialize`, `logging/setLevel` and the notifications are served in the order they come;
## the other requests run at once, each in a task, so that a cancellation can reach them.

import Handling from "context"
import Dispatch from "dispatch"
import HttpServer from "http_server"
import JsonRpc from "jsonrpc"
import Offer from "registry"
import {Message} from "jsonrpc"

export Handling.Context
export Handling.LEVELS
export Handling.cancelled?
export Handling.detached
export Handling.log
export Handling.progress
export HttpServer.Auth
export HttpServer.HttpOptions
export HttpServer.OPTIONS
export HttpServer.bearer
export HttpServer.http_app
export HttpServer.mount
export HttpServer.serve_http
export Offer.Argument
export Offer.Body
export Offer.Prompt
export Offer.PromptMessage
export Offer.Registry
export Offer.Resource
export Offer.Role
export Offer.Template
export Offer.ToolResult
export Offer.context_tool
export Offer.failure
export Offer.json
export Offer.prompt
export Offer.registry
export Offer.resource
export Offer.template
export Offer.text
export Offer.tool

## Serves `registry` on stdin and stdout until stdin ends. A registry that cannot be served (a bad tool name, a name
## or URI twice) is an `mcp.registry` error, before any message is read.
def serve_stdio(registry: Offer.Registry) -> Result[Void]
  ready = try Offer.check(registry)
  lines: Channel[String] = Channel.new(64)
  writer = Task.spawn(&write, lines)
  busy: ATS[String, Int] = ATS.new()
  link = Dispatch.Link(send: ->(message: Message) { send(lines, message) }, running: ATS.new())
  session = Dispatch.Session()
  line = IO.gets()
  while line.ok?
    text = line.unwrap!
    decoded = JsonRpc.decode(text)
    case decoded
      ok(message) ->
        if in_order?(message)
          handled = Dispatch.handle(ready, session, message, link)
          session = handled.session
          reply(lines, handled.reply)
        else
          busy.add("requests", 1)
          Dispatch.started(link, message)
          now = session
          Task.spawn do
            reply(lines, Dispatch.handle(ready, now, message, link).reply)
            busy.add("requests", -1)
          end
        end

      error(e) ->
        if not text.strip.empty?
          send(lines, Dispatch.refused(text, e))
        end
    end

    line = IO.gets()
  end

  while busy.get("requests").unwrap_or(0) > 0
    Task.sleep(10)
  end

  lines.close
  Task.await(writer)
  ok()
end

private

# The messages that change the session or must come before the next one.
def in_order?(message: Message) -> Bool
  case message
    Message.Request(call) -> call.method == "initialize" or call.method == "logging/setLevel"
    _ -> true
  end
end

def reply(lines: Channel[String], message: Optional[Message]) -> Void
  case message
    some(answer) -> send(lines, answer)
    none -> nil
  end
end

def send(lines: Channel[String], message: Message) -> Void
  _ = lines.send(JsonRpc.encode(message), 60_000)
end

# Writes each line of `lines` on stdout until it closes: one task writes, so lines never mix.
def write(lines: Channel[String]) -> Void
  while true
    case lines.recv(60_000)
      ok(line) ->
        puts(line)
        IO.flush()
      error(_) -> break if lines.closed?
    end
  end
end
