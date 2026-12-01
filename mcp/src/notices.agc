## What a server tells a client besides its answers: the progress of a call, its log lines and the lists that
## changed; and the `notifications/cancelled` a client sends.

import JsonRpc from "jsonrpc"
import {Message} from "jsonrpc"

CANCELLED = "notifications/cancelled"
## The kind of the error of a request that the caller cancelled.
CANCELLED_KIND = "mcp.cancelled"
## The longest text of a notice kept; a longer one is cut.
MAX_TEXT = 4096

## How far a call is: `total` is none when the server does not know it.
struct Progress
  progress: Float
  total: Optional[Float] = none
  message: String = ""
end

## A log line of the server: its level (`debug` to `emergency`), the logger, and the data, any JSON.
struct LogEntry
  level: String
  logger: String = ""
  data: JSON.Value
end

## A notice of the server. `Changed` names the list that changed: `tools`, `resources` or `prompts`.
enum Notice
  Progressed(Progress)
  Logged(LogEntry)
  Changed(String)
end

## A handle that cancels, from another task, the call it is given to.
struct Canceller
  private

  flag: ATS[String, Bool]
end

## Where the notices of a request go (a full channel drops them), and what cancels it.
struct Watch
  notices: Channel[Notice]
  canceller: Optional[Canceller] = none
end

def canceller() -> Canceller = Canceller(flag: ATS.new())

def cancel(canceller: Canceller) -> Void
  canceller.flag.put(CANCEL, true)
end

def cancelled?(watch: Watch) -> Bool
  case watch.canceller
    some(c) -> c.flag.get(CANCEL).unwrap_or(false)
    none -> false
  end
end

## Passes on the notice of `note`, if it is one; `token` is the request whose progress counts.
def tell(watch: Watch, note: JsonRpc.Note, token: Int) -> Void
  case notice(note, token)
    some(found) -> _ = watch.notices.send(found, 0)
    none -> nil
  end
end

## The notice of a notification, or none when it is no notice: progress counts only for the request `token`.
def notice(note: JsonRpc.Note, token: Int) -> Optional[Notice]
  params = note.params.unwrap_or(JSON.object({}))
  case note.method
    "notifications/progress" -> progress(params, token)
    "notifications/message" -> log_entry(params)
    "notifications/tools/list_changed" -> some(Notice.Changed("tools"))
    "notifications/resources/list_changed" -> some(Notice.Changed("resources"))
    "notifications/prompts/list_changed" -> some(Notice.Changed("prompts"))
    _ -> none
  end
end

## The `notifications/cancelled` of the request `id`.
def cancelled(id: Int, reason: String) -> Message
  params = JSON.object({"requestId": JSON.from(id), "reason": JSON.from(reason)})
  Message.Notification(JsonRpc.Note(method: CANCELLED, params: some(params)))
end

## The `_meta` that asks the server for the progress of the request `id`, added to `params`.
def with_token(params: JSON.Value, id: Int) -> JSON.Value
  meta = JSON.object({"progressToken": JSON.from(id)})
  case JSON.node(params)
    JSON.Node.Object(fields) -> JSON.object(fields.put("_meta", meta))
    _ -> params
  end
end

private

CANCEL = "cancel"

def progress(params: JSON.Value, token: Int) -> Optional[Notice]
  return none if JSON.get(params, "progressToken") != ok(JSON.from(token))

  done = number(params, "progress")
  return none if not done.ok?

  total: Optional[Float] = none
  if number(params, "total").ok?
    total = some(number(params, "total").unwrap!)
  end

  some(Notice.Progressed(Progress(progress: done.unwrap!, total: total, message: text(params, "message"))))
end

def log_entry(params: JSON.Value) -> Optional[Notice]
  level = text(params, "level")
  return none if level.empty?

  data = JSON.get(params, "data").unwrap_or(JSON.null())
  some(Notice.Logged(LogEntry(level: level, logger: text(params, "logger"), data: data)))
end

def text(params: JSON.Value, name: String) -> String
  value = JSON.string(JSON.get(params, name).unwrap_or(JSON.null())).unwrap_or("")
  return value if value.size <= MAX_TEXT

  value.slice(0, MAX_TEXT)
end

def number(params: JSON.Value, name: String) -> Result[Float] = JSON.float(try JSON.get(params, name))
