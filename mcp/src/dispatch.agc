## The server side of a session: the answer to each message a client sends. Pure, but for the handlers of the
## registry, which it calls.
##
## Before `initialize` only `ping` is served. The lists come in pages of `page_size`, with the offset of the next page
## as its cursor. An unknown tool or prompt, a missing required argument and a cursor that is not one are
## `INVALID_PARAMS`, an unknown resource `RESOURCE_NOT_FOUND`,
## and a failed resource or prompt handler `INTERNAL_ERROR`; a failed tool is a tool result with `isError`.
##
## A tool handler gets the context of its request (`src/context.agc`), whose notifications go out through the `Link`
## of the transport. `notifications/cancelled` marks a request in flight, and a cancelled request gets no answer.

import Context from "context"
import JsonRpc from "jsonrpc"
import Lifecycle from "lifecycle"
import Registry from "registry"
import {Call, Id, Message} from "jsonrpc"

## The code of an unknown resource.
RESOURCE_NOT_FOUND = -32002

## Where a session is: the version agreed by `initialize`, `""` before it, and the lowest level of the log messages
## the client wants (`logging/setLevel`).
struct Session
  version: String = ""
  level: String = "info"
  ## Who sent the requests of the session, for the context of a tool.
  identity: String = ""
end

## How a session reaches its client while a request runs: `send` sends a notification, and `running` holds the
## requests in flight, by `prefix` and their id, true once cancelled.
struct Link
  send: Fn[Message, Void]
  running: ATS[String, Bool]
  prefix: String = ""
end

## The session after a message, and the answer to send, if any.
struct Handled
  session: Session
  reply: Optional[Message]
end

def handle(registry: Registry.Registry, session: Session, message: Message, link: Link) -> Handled
  case message
    Message.Request(call) -> request(registry, session, call, link)
    Message.Notification(note) ->
      if note.method == "notifications/cancelled"
        cancel(link, note.params.unwrap_or(JSON.object({})))
      end

      Handled(session: session, reply: none)
    Message.Response(_) -> Handled(session: session, reply: none)
  end
end

## Marks a request in flight before it runs in a task of its own, so that a cancellation read meanwhile reaches it.
def started(link: Link, message: Message) -> Void
  case message
    Message.Request(call) -> _ = link.running.put_new(running_key(link, call), false)
    _ -> nil
  end
end

## Marks the request of `message` cancelled, while it is in flight: as when the client that waits for its answer
## leaves.
def abandon(link: Link, message: Message) -> Void
  case message
    Message.Request(call) -> cancel_key(link, running_key(link, call))
    _ -> nil
  end
end

## Like `handle`, in a task of its own: a handler that crashes is the answer `INTERNAL_ERROR`, and the server goes on.
def guarded(registry: Registry.Registry, session: Session, message: Message, link: Link) -> Handled
  task = Task.spawn do ok(handle(registry, session, message, link)) end
  case Task.await(task)
    ok(handled) -> handled
    error(e) -> crashed(session, message, link, e)
  end
end

## The answer to the line `text` that is no message: the error of its reading, with the id of the line when it has
## one that can be read.
def refused(text: String, e: Error) -> Message
  code = e.code.unwrap_or(JsonRpc.INVALID_REQUEST)
  failed = JsonRpc.Outcome.Failed(JsonRpc.Failure(code: code, message: e.message))
  Message.Response(JsonRpc.Answer(id: id_of(text), outcome: failed))
end

## Marks the request of `key` cancelled while it is in flight. A cancel that races the end of its request may leave
## its row behind (ATS has no update of a present key only): one key, which a later request with the same id finds
## cancelled.
def cancel_key(link: Link, key: String) -> Void
  if link.running.has_key?(key)
    link.running.put(key, true)
  end
end

private

# The request runs as `key` in `running`, from `started` or from here, and leaves it on every path; a request that
# was cancelled meanwhile gets no answer.
def request(registry: Registry.Registry, session: Session, call: Call, link: Link) -> Handled
  key = running_key(link, call)
  _ = link.running.put_new(key, false)
  handled = served(registry, session, call, link, key)
  cancelled = link.running.get(key).unwrap_or(false)
  link.running.delete(key)
  return handled.with(reply: none) if cancelled

  handled
end

def served(registry: Registry.Registry, session: Session, call: Call, link: Link, key: String) -> Handled
  return initialize(registry, call) if call.method == Lifecycle.INITIALIZE and session.version.empty?

  if call.method != Lifecycle.PING and session.version.empty?
    return answered(session, call.id, invalid("send initialize first"))
  end

  params = call.params.unwrap_or(JSON.object({}))
  return set_level(session, call.id, params) if call.method == "logging/setLevel"

  context = Context.context(token_of(params), session.level, key, link.running, link.send, session.identity)
  result = case call.method
    "ping" -> ok(JSON.object({}))
    "tools/list" -> listed(registry, params, "tools", registry.tools.map { |t| tool_json(t) })
    "tools/call" -> call_tool(registry, params, context)
    "resources/list" -> listed(registry, params, "resources", registry.resources.map { |r| resource_json(r) })
    "resources/read" -> read_resource(registry, params)
    "resources/templates/list" ->
      listed(registry, params, "resourceTemplates", registry.templates.map { |t| template_json(t) })
    "prompts/list" -> listed(registry, params, "prompts", registry.prompts.map { |p| prompt_json(p) })
    "prompts/get" -> get_prompt(registry, params)
    "initialize" -> invalid("the session is initialized already")
    _ -> error("method not found: #{call.method}", code: JsonRpc.METHOD_NOT_FOUND)
  end

  answered(session, call.id, result)
end

def crashed(session: Session, message: Message, link: Link, e: Error) -> Handled
  case message
    Message.Request(call) ->
      key = running_key(link, call)
      cancelled = link.running.get(key).unwrap_or(false)
      link.running.delete(key)
      IO.warn("mcp: the handler of #{call.method} failed: #{e.message}")
      return Handled(session: session, reply: none) if cancelled

      answered(session, call.id, error("the handler failed", code: JsonRpc.INTERNAL_ERROR))
    _ -> Handled(session: session, reply: none)
  end
end

def set_level(session: Session, id: Id, params: JSON.Value) -> Handled
  level = text_at(params, "level")
  return answered(session, id, bad_params("an unknown level #{level.inspect}")) if not Context.LEVELS.include?(level)

  answered(session.with(level: level), id, ok(JSON.object({})))
end

# Marks the request of `requestId` cancelled, when it is in flight.
def cancel(link: Link, params: JSON.Value) -> Void
  id = case JSON.get(params, "requestId")
    ok(value) if JSON.kind(value) == "string" -> some(Id.Text(JSON.string(value).unwrap!))
    ok(value) if JSON.kind(value) == "int" -> some(Id.Number(JSON.int(value).unwrap!))
    _ -> none
  end

  return if id.none?

  cancel_key(link, link.prefix + key_of(id.unwrap!))
end

def running_key(link: Link, call: Call) -> String = link.prefix + key_of(call.id)

def key_of(id: Id) -> String
  case id
    Id.Number(n) -> "n#{n}"
    Id.Text(text) -> "s#{text}"
  end
end

# The `progressToken` of `_meta`, a string or an integer.
def token_of(params: JSON.Value) -> Optional[JSON.Value]
  meta = JSON.get(params, "_meta").unwrap_or(JSON.null())
  case JSON.get(meta, "progressToken")
    ok(value) if JSON.kind(value) == "string" or JSON.kind(value) == "int" -> some(value)
    _ -> none
  end
end

def answered(session: Session, id: Id, result: Result[JSON.Value]) -> Handled
  reply = case result
    ok(value) -> JsonRpc.reply(id, value)
    error(e) -> JsonRpc.refuse(id, e.code.unwrap_or(JsonRpc.INTERNAL_ERROR), e.message)
  end

  Handled(session: session, reply: some(reply))
end

def initialize(registry: Registry.Registry, call: Call) -> Handled
  case Lifecycle.read_hello(call.params.unwrap_or(JSON.object({})))
    ok(hello) ->
      version = Lifecycle.negotiate(hello.protocol_version)
      welcome = Lifecycle.Welcome(
        protocol_version: version,
        capabilities: capabilities(registry),
        server: Lifecycle.Implementation(
          name: registry.server,
          version: registry.version,
          description: registry.description,
        ),
        instructions: registry.instructions,
      )

      Handled(session: Session(version: version), reply: some(JsonRpc.reply(call.id, Lifecycle.welcome_json(welcome))))
    error(e) -> answered(Session(), call.id, error(e.message, code: JsonRpc.INVALID_PARAMS))
  end
end

def capabilities(registry: Registry.Registry) -> JSON.Value
  fields: Map[String, JSON.Value] = {"logging": JSON.object({})}
  offers = JSON.object({})
  if registry.live.some?
    offers = JSON.object({"listChanged": JSON.from(true)})
  end

  if registry.live.some? or not registry.tools.empty?
    fields = fields.put("tools", offers)
  end

  if registry.live.some? or not registry.resources.empty? or not registry.templates.empty?
    fields = fields.put("resources", offers)
  end

  if registry.live.some? or not registry.prompts.empty?
    fields = fields.put("prompts", offers)
  end

  JSON.object(fields)
end

def invalid[T](message: String) -> Result[T] = error(message, code: JsonRpc.INVALID_REQUEST)

def bad_params[T](message: String) -> Result[T] = error(message, code: JsonRpc.INVALID_PARAMS)

# A page of `items` from the offset of the cursor, and the cursor of the next page while there is one.
def listed(registry: Registry.Registry, params: JSON.Value, key: String, items: List[JSON.Value]) -> Result[JSON.Value]
  given = JSON.get(params, "cursor").unwrap_or(JSON.null())
  return bad_params("a cursor that is not a string") if not JSON.null?(given) and JSON.kind(given) != "string"

  cursor = text_at(params, "cursor")
  start = cursor.to_i.unwrap_or(-1)
  if cursor.empty?
    start = 0
  end

  return bad_params("an unknown cursor #{cursor.inspect}") if start < 0 or start > items.size

  stop = start + registry.page_size
  page = {key: JSON.array(items.drop(start).take(registry.page_size))}
  return ok(JSON.object(page)) if stop >= items.size

  ok(JSON.object(page.put("nextCursor", JSON.from(stop.to_s))))
end

def call_tool(registry: Registry.Registry, params: JSON.Value, context: Context.Context) -> Result[JSON.Value]
  name = text_at(params, "name")
  found = registry.tools.find { |t| t.name == name }
  return bad_params("unknown tool #{name.inspect}") if not found.ok?

  arguments = JSON.get(params, "arguments").unwrap_or(JSON.object({}))
  result = case found.unwrap!.call.call(context, arguments)
    ok(value) -> value
    error(e) -> Registry.failure(e.message)
  end

  fields = {"content": JSON.array(result.content), "isError": JSON.from(result.is_error)}
  case result.structured
    some(value) -> ok(JSON.object(fields.put("structuredContent", value)))
    none -> ok(JSON.object(fields))
  end
end

def read_resource(registry: Registry.Registry, params: JSON.Value) -> Result[JSON.Value]
  uri = text_at(params, "uri")
  found = Registry.read(registry, uri)
  return error("unknown resource #{uri.inspect}", code: RESOURCE_NOT_FOUND) if found.none?

  read = found.unwrap!.body
  return error("cannot read #{uri}: #{read.message}", code: JsonRpc.INTERNAL_ERROR) if not read.ok?

  fields = with_text({"uri": JSON.from(uri)}, "mimeType", found.unwrap!.mime_type)
  contents = case read.unwrap!
    Registry.Body.Text(text) -> fields.put("text", JSON.from(text))
    Registry.Body.Binary(bytes) -> fields.put("blob", JSON.from(Base64.strict_encode64(bytes)))
  end

  ok(JSON.object({"contents": JSON.array([JSON.object(contents)])}))
end

def get_prompt(registry: Registry.Registry, params: JSON.Value) -> Result[JSON.Value]
  name = text_at(params, "name")
  found = registry.prompts.find { |p| p.name == name }
  return bad_params("unknown prompt #{name.inspect}") if not found.ok?

  prompt = found.unwrap!
  given = try arguments_of(params)
  for argument in prompt.arguments
    if argument.required and not given.has_key?(argument.name)
      return bad_params("the argument #{argument.name} is missing")
    end
  end

  got = prompt.get.call(given)
  return error("cannot get #{name}: #{got.message}", code: JsonRpc.INTERNAL_ERROR) if not got.ok?

  messages = got.unwrap!

  ok(
    JSON.object(
      with_text({"messages": JSON.array(messages.map { |m| message_json(m) })}, "description", prompt.description),
    ),
  )
end

# The arguments of `prompts/get`, all strings.
def arguments_of(params: JSON.Value) -> Result[Map[String, String]]
  given: Map[String, String] = {}
  value = JSON.get(params, "arguments").unwrap_or(JSON.null())
  return ok(given) if JSON.null?(value)

  case JSON.decode(JSON.encode(value), Map[String, String])
    ok(map) -> ok(map)
    error(_) -> bad_params("the arguments are not an object of strings")
  end
end

def tool_json(tool: Registry.Tool) -> JSON.Value
  JSON.object({
    "name": JSON.from(tool.name),
    "description": JSON.from(tool.description),
    "inputSchema": tool.input_schema,
  })
end

def resource_json(resource: Registry.Resource) -> JSON.Value
  fields = {"uri": JSON.from(resource.uri), "name": JSON.from(resource.name)}
  JSON.object(with_text(with_text(fields, "description", resource.description), "mimeType", resource.mime_type))
end

def template_json(template: Registry.Template) -> JSON.Value
  fields = {"uriTemplate": JSON.from(template.uri_template), "name": JSON.from(template.name)}
  JSON.object(with_text(with_text(fields, "description", template.description), "mimeType", template.mime_type))
end

def prompt_json(prompt: Registry.Prompt) -> JSON.Value
  arguments = prompt.arguments.map do |a|
    JSON.object(
      with_text({"name": JSON.from(a.name), "required": JSON.from(a.required)}, "description", a.description),
    )
  end

  JSON.object(
    with_text({"name": JSON.from(prompt.name), "arguments": JSON.array(arguments)}, "description", prompt.description),
  )
end

def message_json(message: Registry.PromptMessage) -> JSON.Value
  role = case message.role
    Registry.Role.User -> "user"
    Registry.Role.Assistant -> "assistant"
  end

  content = JSON.object({"type": JSON.from("text"), "text": JSON.from(message.text)})
  JSON.object({"role": JSON.from(role), "content": content})
end

def with_text(fields: Map[String, JSON.Value], key: String, value: String) -> Map[String, JSON.Value]
  return fields if value.empty?

  fields.put(key, JSON.from(value))
end

def id_of(text: String) -> Optional[Id]
  json = JSON.parse(text).unwrap_or(JSON.null())
  case JSON.get(json, "id")
    ok(value) if JSON.kind(value) == "string" -> some(Id.Text(JSON.string(value).unwrap!))
    ok(value) if JSON.kind(value) == "int" and JSON.int(value).ok? -> some(Id.Number(JSON.int(value).unwrap!))
    _ -> none
  end
end

def text_at(json: JSON.Value, key: String) -> String
  case JSON.get(json, key)
    ok(value) -> JSON.string(value).unwrap_or("")
    error(_) -> ""
  end
end
