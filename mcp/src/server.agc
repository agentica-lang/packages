## An MCP server: what it offers is a registry of plain functions (`registry`, then `tool`, `resource`, `template`
## and `prompt`), served over stdio with `serve_stdio`, or over Streamable HTTP with `serve_http`, `http_app` and
## `mount` (`src/http_server.agc`).
##
## On stdio, stdout carries the messages and nothing else: a handler that logs writes to stderr (`IO.warn`), or to
## the client with `log`. `initialize`, `logging/setLevel` and the notifications are served in the order they come;
## the other requests run at once, each in a task, so that a cancellation can reach them (at most MAX_RUNNING; the
## next line waits for one to end). A handler that crashes is the answer -32603. When stdin ends, the requests still
## running are cancelled, and the server waits for them at most STOP_MS.

import Handling from "context"
import Dispatch from "dispatch"
import HttpServer from "http_server"
import JsonRpc from "jsonrpc"
import Lifecycle from "lifecycle"
import Offer from "registry"
import {Message} from "jsonrpc"

export Handling.Context
export Handling.LEVELS
export Handling.cancelled?
export Handling.detached
export Handling.identity
export Handling.log
export Handling.progress
export HttpServer.Auth
export HttpServer.HttpOptions
export HttpServer.OPTIONS
export HttpServer.bearer
export HttpServer.http_app
export HttpServer.mount
export HttpServer.serve_http
export Offer.Live
export Offer.change
export Offer.close
export Offer.live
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

## The most requests that run at once on stdio. While that many run, no line is read, not even a cancellation.
MAX_RUNNING = 64
## How long `serve_stdio` waits for the requests still running when stdin ends.
STOP_MS = 5000
## How often `serve_stdio` looks for the changes of a live registry.
WATCH_MS = 100

## Serves `registry` on stdin and stdout until stdin ends; `identity` is who sends every request, for the context of
## a tool (`identity`). A registry that cannot be served (a bad tool name, a name or URI twice) is an `mcp.registry`
## error, before any message is read.
def serve_stdio(registry: Offer.Registry, identity: String = "") -> Result[Void]
  ready = try Offer.check(registry)
  lines: Channel[String] = Channel.new(64)
  writer = Task.spawn(&write, lines)
  busy: ATS[String, Int] = ATS.new()
  running: ATS[String, Bool] = ATS.new()
  link = Dispatch.Link(send: ->(message: Message) { send(lines, message) }, running: running)
  session = Dispatch.Session(identity: identity)
  watcher = Task.spawn do watch(ready, lines, busy) end
  line = IO.gets()
  while line.ok?
    text = line.unwrap!
    decoded = JsonRpc.decode(text)
    case decoded
      ok(message) ->
        if in_order?(message)
          handled = Dispatch.guarded(Offer.current(ready), session, message, link)
          session = handled.session.with(identity: identity)
          reply(lines, handled.reply)
          if not session.version.empty? and initialized?(message)
            busy.put("initialized", 1)
          end
        else
          while busy.get("requests").unwrap_or(0) >= MAX_RUNNING
            Task.sleep(5)
          end

          busy.add("requests", 1)
          if not session.version.empty?
            Dispatch.started(link, message)
          end

          now = session
          Task.spawn do
            reply(lines, Dispatch.guarded(Offer.current(ready), now, message, link).reply)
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

  running.keys.each do |key| running.put(key, true) end
  deadline = Time.monotonic_ms() + STOP_MS
  while busy.get("requests").unwrap_or(0) > 0 and Time.monotonic_ms() < deadline
    Task.sleep(10)
  end

  busy.put("stopped", 1)
  Task.await(watcher)
  lines.close
  Task.await(writer)
  ok()
end

private

# Tells the client each change of a live registry, once the client said `notifications/initialized`, until the server
# stops.
def watch(registry: Offer.Registry, lines: Channel[String], flags: ATS[String, Int]) -> Void
  return if registry.live.none?

  at = Offer.last_change(registry)
  while not flags.has_key?("stopped")
    if flags.has_key?("initialized")
      for change in Offer.changes(registry, at)
        send(lines, JsonRpc.notification(change.method))
        at = change.number
      end
    end

    Task.sleep(WATCH_MS)
  end
end

def initialized?(message: Message) -> Bool
  case message
    Message.Notification(note) -> note.method == Lifecycle.INITIALIZED
    _ -> false
  end
end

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
  sent = lines.send(JsonRpc.encode(message), 60_000)
  if not sent.ok?
    IO.warn("mcp: a message was not sent: #{sent.message}")
  end
end

# Writes each line of `lines` on stdout until it closes: one task writes, so lines never mix.
def write(lines: Channel[String]) -> Void
  while true
    case lines.recv(60_000)
      ok(line) ->
        puts(line)
        IO.flush()
      error(_) -> break if lines.closed? and lines.empty?
    end
  end
end
