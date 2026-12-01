## A client for MCP servers on stdio (JSON-RPC 2.0 with one message per line) or Streamable HTTP (a POST per message,
## answered with JSON or SSE, with the session id, resume and DELETE): `initialize`, `tools/list` and `tools/call`.
## Each server is an actor that owns its process or HTTP session, started on the first use and again after it failed.
##
## Errors: `mcp.unavailable` (the server did not start, exited, could not be reached, answered nothing in time or
## broke the protocol: it is stopped, and the next use starts it again) and `mcp.rpc` (the server answered with a
## JSON-RPC error, its code as `code`), and `mcp.cancelled` (the caller cancelled the call with `cancel`). A tool
## that fails says so in `Output.is_error`, not as an error.
##
## What the server tells besides its answers (the progress of a call, its log lines, the lists that changed) comes on
## `client.notices`.

import Conn from "client"
import Notices from "notices"
import Tools from "tools"

VERSION = "0.1.0"

export Conn.Server
export Conn.Options
export Conn.Client
export Tools.Tool
export Tools.Output
export Notices.Notice
export Notices.Progress
export Notices.LogEntry
export Notices.Canceller

## The client of `server`; its process starts on the first use.
def start(server: Conn.Server, options: Conn.Options = Conn.Options()) -> Conn.Client
  Conn.start(server, VERSION, options)
end

## The tools of the server, every page.
def tools(client: Conn.Client) -> Result[List[Tools.Tool]] = Conn.tools(client)

## Calls the tool `name` with the JSON object `arguments`; `cancel` with `canceller`, from another task, cancels it.
def call(
  client: Conn.Client,
  name: String,
  arguments: JSON.Value,
  canceller: Optional[Notices.Canceller] = none,
) -> Result[Tools.Output]
  Conn.call(client, name, arguments, canceller)
end

## A handle that cancels the call it is given to.
def canceller() -> Notices.Canceller = Notices.canceller()

## Cancels the call that `canceller` was given to, from another task: it fails with `mcp.cancelled`, and the server
## is told once the call was sent. A call that has not started yet is not sent; one that ended is left as it is.
def cancel(canceller: Notices.Canceller) -> Void
  Notices.cancel(canceller)
end

## Stops the client and its server.
def stop(client: Conn.Client) -> Void
  Conn.stop(client)
end
