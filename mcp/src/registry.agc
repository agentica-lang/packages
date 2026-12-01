## What a server offers: its tools, resources, resource templates and prompts, each a plain function, gathered in a
## `Registry` that is built once with `tool`, `resource`, `template` and `prompt` and then served. Pure.

import URI from "std/uri"
import {Context} from "context"

## The kind of the error of a registry that cannot be served.
INVALID = "mcp.registry"
## The longest tool name; the names use letters, digits, `_`, `-` and `.` (2025-11-25).
MAX_NAME = 128

## What a tool gave: content parts, the structured content, and whether the tool failed (an error a model can read,
## not a protocol error).
struct ToolResult
  content: List[JSON.Value]
  structured: Optional[JSON.Value] = none
  is_error: Bool = false
end

## A tool: `input_schema` describes the arguments (`JSON.schema(Args)`), and `call` takes the context of the request
## and the arguments as JSON.
struct Tool
  name: String
  description: String
  input_schema: JSON.Value
  call: Fn[Context, JSON.Value, Result[ToolResult]]
end

## What a resource holds.
enum Body
  Text(String)
  Binary(Bytes)
end

## A resource: `read` gives its body when a client reads `uri`.
struct Resource
  uri: String
  name: String
  description: String = ""
  mime_type: String = ""
  read: Fn[String, Result[Body]]
end

## Resources named by a URI template of level 1 (RFC 6570), such as `note://days/{day}.txt`: each `{name}` (letters,
## digits and `_`) stands for one percent-encoded part of the URI, and `read` gets the parts by name, decoded. A part
## is never empty, `.` or `..`, and has no `/`, `\`, `?`, `#` or control character; it is still text from the
## client. Two names must have text between them, and a part ends at the first text that follows it.
struct Template
  uri_template: String
  name: String
  description: String = ""
  mime_type: String = ""
  read: Fn[Map[String, String], Result[Body]]
end

## A resource found for a URI: its MIME type and what its `read` gave.
struct Found
  mime_type: String
  body: Result[Body]
end

## An argument of a prompt.
struct Argument
  name: String
  description: String = ""
  required: Bool = false
end

## Who says a message of a prompt.
enum Role
  User
  Assistant
end

## A message of a prompt.
struct PromptMessage
  role: Role
  text: String
end

## A prompt: `get` gives its messages for the arguments a client passes.
struct Prompt
  name: String
  description: String = ""
  arguments: List[Argument] = []
  get: Fn[Map[String, String], Result[List[PromptMessage]]]
end

## A server: who it is (and a description for people), its instructions for a model, what it offers, and how many
## items a page of a list holds.
struct Registry
  server: String
  version: String
  description: String = ""
  instructions: String = ""
  tools: List[Tool] = []
  resources: List[Resource] = []
  templates: List[Template] = []
  prompts: List[Prompt] = []
  page_size: Int = 100
end

## A registry with nothing in it yet.
def registry(name: String, version: String, instructions: String = "") -> Registry
  Registry(server: name, version: version, instructions: instructions)
end

## Adds a tool whose arguments are a `T`, read with `codec` (`T.codec`), described by `schema` (`JSON.schema(T)`, of
## the same struct: a generic function cannot make it from `T`). Arguments that do not read as a `T` are a failed tool
## result that names the problem, so a model can correct them.
def tool[T](
  registry: Registry,
  name: String,
  description: String,
  schema: JSON.Value,
  codec: Codec[T],
  handler: Fn[T, Result[ToolResult]],
) -> Registry
  context_tool(registry, name, description, schema, codec, ->(_context: Context, args: T) { handler.call(args) })
end

## Like `tool`, for a handler that takes the context of the request too: to tell its progress, log to the client, or
## stop when the client cancels it.
def context_tool[T](
  registry: Registry,
  name: String,
  description: String,
  schema: JSON.Value,
  codec: Codec[T],
  handler: Fn[Context, T, Result[ToolResult]],
) -> Registry
  call = ->(context: Context, arguments: JSON.Value) {
    case codec.decode(arguments)
      ok(value) -> handler.call(context, value)
      error(e) -> ok(failure("invalid arguments for #{name}: #{e.message}"))
    end
  }

  registry.with(
    tools: registry.tools.push(Tool(name: name, description: description, input_schema: schema, call: call)),
  )
end

def resource(registry: Registry, resource: Resource) -> Registry
  registry.with(resources: registry.resources.push(resource))
end

def template(registry: Registry, template: Template) -> Registry
  registry.with(templates: registry.templates.push(template))
end

## Reads the resource of `uri`: the resource with that URI, else the first template that matches it.
def read(registry: Registry, uri: String) -> Optional[Found]
  case registry.resources.find { |r| r.uri == uri }
    ok(resource) -> return some(Found(mime_type: resource.mime_type, body: resource.read.call(uri)))
    error(_) -> nil
  end

  for template in registry.templates
    case matched(template.uri_template, uri)
      some(parts) -> return some(Found(mime_type: template.mime_type, body: template.read.call(parts)))
      none -> nil
    end
  end

  none
end

## The parts of `uri` named by `uri_template`, decoded, or none when it does not match.
def matched(uri_template: String, uri: String) -> Optional[Map[String, String]]
  parts: Map[String, String] = {}
  rest = uri
  pieces = uri_template.split("{")
  return none if not rest.start_with?(pieces[0])

  rest = rest.slice(pieces[0].length, rest.length - pieces[0].length)
  for piece in pieces.drop(1)
    halves = piece.split("}")
    return none if halves.size != 2 or halves[0].empty?

    literal = halves[1]
    stop = rest.length
    if not literal.empty?
      stop = rest.index_of(literal).unwrap_or(-1)
    end

    raw = rest.slice(0, [stop, 0].max.unwrap!)
    return none if stop <= 0 or raw.include?("?") or raw.include?("#")

    value = URI.decode_uri_component(raw).unwrap_or("")
    return none if value.empty? or value == "." or value == ".." or not value.split("").all? { |c| part_char?(c) }

    parts = parts.put(halves[0], value)
    rest = rest.slice(stop + literal.length, rest.length - stop - literal.length)
  end

  return none if not rest.empty?

  some(parts)
end

def prompt(registry: Registry, prompt: Prompt) -> Registry = registry.with(prompts: registry.prompts.push(prompt))

## A tool result of one text part.
def text(value: String) -> ToolResult = ToolResult(content: [text_part(value)])

## A tool result of a JSON value: the structured content, and the same value as text for a client that reads only
## text.
def json(value: JSON.Value) -> ToolResult
  ToolResult(content: [text_part(JSON.encode(value))], structured: some(value))
end

## A failed tool result that says why.
def failure(message: String) -> ToolResult = ToolResult(content: [text_part(message)], is_error: true)

## A registry that can be served: tool names that follow the rules, and no name or URI twice.
def check(registry: Registry) -> Result[Registry]
  for name in registry.tools.map { |t| t.name }
    return error("mcp: a bad tool name #{name.inspect}", kind: INVALID) if not tool_name?(name)
  end

  try unique("tool", registry.tools.map { |t| t.name })
  try unique("resource", registry.resources.map { |r| r.uri })
  try unique("resource template", registry.templates.map { |t| t.uri_template })
  for template in registry.templates.map { |t| t.uri_template }
    return error("mcp: a bad URI template #{template.inspect}", kind: INVALID) if not template?(template)
  end

  try unique("prompt", registry.prompts.map { |p| p.name })
  return error("mcp: page_size must be at least 1", kind: INVALID) if registry.page_size < 1

  ok(registry)
end

private

NAME_CHARS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-."
PART_CHARS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"

def text_part(value: String) -> JSON.Value = JSON.object({"type": JSON.from("text"), "text": JSON.from(value)})

# A template that `matched` reads: names of letters, digits and `_`, each once, with text between two of them.
def template?(uri_template: String) -> Bool
  pieces = uri_template.split("{")
  return false if pieces[0].include?("}")

  names: List[String] = []
  for piece in pieces.drop(1)
    halves = piece.split("}")
    return false if halves.size != 2 or halves[1].include?("}") or names.include?(halves[0])
    return false if halves[0].empty? or not halves[0].split("").all? { |c| PART_CHARS.include?(c) }

    names = names.push(halves[0])
  end

  pieces.drop(1).take(pieces.size - 2).all? { |piece| not piece.split("}")[1].empty? }
end

# Not `/` or `\`, and no control character (C0, C1, or a line or paragraph separator).
def part_char?(c: String) -> Bool
  code = c.code
  c != "/" and c != "\\" and code >= 32 and (code < 127 or code > 159) and code != 0x2028 and code != 0x2029
end

def tool_name?(name: String) -> Bool
  return false if name.empty? or name.length > MAX_NAME

  name.split("").all? { |c| NAME_CHARS.include?(c) }
end

def unique(what: String, names: List[String]) -> Result[Void]
  seen: Set[String] = Set.new([])
  for name in names
    return error("mcp: the #{what} #{name.inspect} is there twice", kind: INVALID) if seen.include?(name)

    seen = seen.add(name)
  end

  ok()
end
