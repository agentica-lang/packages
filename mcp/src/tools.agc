## The tools of a server as MCP lists and calls them: the params of `tools/list` and `tools/call` and the records read
## from their results. Pure.

## A tool a server offers.
struct Tool
  name: String
  description: String
  input_schema: JSON.Value
end

## What a tool call gave: its content as text, and whether the tool says it failed.
struct Output
  text: String
  is_error: Bool
end

## A tool list and the cursor of the next page, `""` on the last one.
struct Page
  tools: List[Tool]
  cursor: String
end

def list_params(cursor: String) -> JSON.Value
  return JSON.object({}) if cursor.empty?

  JSON.object({"cursor": JSON.from(cursor)})
end

def call_params(name: String, arguments: JSON.Value) -> JSON.Value
  JSON.object({"name": JSON.from(name), "arguments": arguments})
end

## A page of `tools/list`. A tool with no name is left out.
def page(result: JSON.Value) -> Page
  tools = list_at(result, "tools").map { |t| tool(t) }.select { |t| not t.name.empty? }
  Page(tools: tools, cursor: string_at(result, "nextCursor"))
end

## The result of `tools/call`: the text parts joined by lines, other parts named, and the structured content when there
## is no part.
def output(result: JSON.Value) -> Output
  parts = list_at(result, "content").map { |c| part_text(c) }
  text = parts.join("\n")
  if parts.empty?
    for structured in option_list(at(result, "structuredContent"))
      text = JSON.encode(structured)
    end
  end

  is_error = at(result, "isError").map { |b| JSON.bool(b).unwrap_or(false) }.unwrap_or(false)
  Output(text: text, is_error: is_error)
end

private

def option_list[T](value: Optional[T]) -> List[T]
  case value
    some(x) -> [x]
    none -> []
  end
end

def at(json: JSON.Value, key: String) -> Optional[JSON.Value]
  case JSON.get(json, key)
    ok(value) if not JSON.null?(value) -> some(value)
    _ -> none
  end
end

def string_at(json: JSON.Value, key: String) -> String
  at(json, key).map { |v| JSON.string(v).unwrap_or("") }.unwrap_or("")
end

def list_at(json: JSON.Value, key: String) -> List[JSON.Value]
  case at(json, key)
    some(value) -> JSON.list(value).unwrap_or([])
    none -> []
  end
end

def tool(json: JSON.Value) -> Tool
  schema = at(json, "inputSchema").unwrap_or(JSON.object({"type": JSON.from("object")}))
  Tool(name: string_at(json, "name"), description: string_at(json, "description"), input_schema: schema)
end

def part_text(part: JSON.Value) -> String
  case string_at(part, "type")
    "text" -> string_at(part, "text")
    "resource" ->
      resource = at(part, "resource").unwrap_or(JSON.object({}))
      text = string_at(resource, "text")
      return text if not text.empty?

      "[resource #{string_at(resource, "uri")}]"
    "resource_link" -> "[resource #{string_at(part, "uri")}]"
    _ -> "[#{string_at(part, "type")} #{string_at(part, "mimeType")}]".strip
  end
end
