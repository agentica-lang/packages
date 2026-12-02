## What a tool handler can do while it runs: tell the client its progress, log to it, and see whether the client
## cancelled the request. A transport makes the context with `context`; a handler only uses it.

import {Message, Note} from "jsonrpc"

## The levels of a log message, from the lowest (RFC 5424).
LEVELS = ["debug", "info", "notice", "warning", "error", "critical", "alert", "emergency"]

## The context of one request.
struct Context
  private

  # The `progressToken` the client gave, which every progress notification carries.
  token: Optional[JSON.Value]
  # The lowest level the client wants.
  level: String
  # The key of the request in `running`: true once the client cancelled it.
  key: String
  running: ATS[String, Bool]
  send: Fn[Message, Void]
  # Who sent the request, as the transport tells it.
  identity: String = ""
end

## The context of a request whose client asked for `level` and up, gave `token` for progress, and runs as `key` in
## `running`; `send` sends a notification to the client, and `identity` is who sent it.
def context(
  token: Optional[JSON.Value],
  level: String,
  key: String,
  running: ATS[String, Bool],
  send: Fn[Message, Void],
  identity: String = "",
) -> Context
  Context(token: token, level: level, key: key, running: running, send: send, identity: identity)
end

## A context with no client, as for a test of a handler: it sends nothing, is never cancelled, and has `identity`.
def detached(identity: String = "") -> Context
  context(none, "emergency", "", ATS.new(), ->(_message: Message) { nil }, identity)
end

## Who sent the request: over HTTP what the `Auth` of the endpoint gave (`""` with no `Auth`, or with `bearer`), on
## stdio the identity that `serve_stdio` was given.
def identity(context: Context) -> String = context.identity

## Tells the client how far the request is: `done` of `total` (0 when it is not known), with a message for people.
## Nothing is sent when the client gave no progress token.
def progress(context: Context, done: Float, total: Float = 0.0, message: String = "") -> Void
  return if context.token.none?

  fields = {"progressToken": context.token.unwrap!, "progress": JSON.from(done)}
  if total > 0.0
    fields = fields.put("total", JSON.from(total))
  end

  if not message.empty?
    fields = fields.put("message", JSON.from(message))
  end

  context.send.call(Message.Notification(Note(method: "notifications/progress", params: some(JSON.object(fields)))))
end

## Sends a log message at `level` (one of `LEVELS`) when the client asked for that level or a lower one; `data` is
## any JSON, and `logger` names its source. A level that is not in `LEVELS` is not sent, and a client that asked
## for no level (`""`, a request of MCP 2026-07-28 without one) gets none.
def log(context: Context, level: String, data: JSON.Value, logger: String = "") -> Void
  rank = LEVELS.index(level).unwrap_or(-1)
  return if rank < LEVELS.index(context.level).unwrap_or(LEVELS.size)

  fields = {"level": JSON.from(level), "data": data}
  if not logger.empty?
    fields = fields.put("logger", JSON.from(logger))
  end

  context.send.call(Message.Notification(Note(method: "notifications/message", params: some(JSON.object(fields)))))
end

## Whether the client cancelled the request. A handler that sees it stops, and its result is not sent.
def cancelled?(context: Context) -> Bool = context.running.get(context.key).unwrap_or(false)
