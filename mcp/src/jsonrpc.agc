## JSON-RPC 2.0 messages as MCP sends them: one JSON object each, with a number or string id. Pure.
##
## `decode` reads any message and `encode` writes it back. A text that is not JSON is an error with the code
## `PARSE_ERROR`, and JSON that is no message one with `INVALID_REQUEST`, both of the kind `mcp.jsonrpc`.

PARSE_ERROR = -32700
INVALID_REQUEST = -32600
METHOD_NOT_FOUND = -32601
INVALID_PARAMS = -32602
INTERNAL_ERROR = -32603
## The kind of the error of a message that cannot be read.
INVALID = "mcp.jsonrpc"
## The kind of the error that a JSON-RPC error answer becomes, with its code as `code`.
RPC = "mcp.rpc"

## The id of a request.
enum Id
  Number(Int)
  Text(String)
end

## The error of an answer.
struct Failure
  code: Int
  message: String
  data: Optional[JSON.Value] = none
end

## A request: it waits for an answer with the same id. `params`, when given, is an object or an array.
struct Call
  id: Id
  method: String
  params: Optional[JSON.Value] = none
end

## A notification: no id, no answer. `params` as for `Call`.
struct Note
  method: String
  params: Optional[JSON.Value] = none
end

## What an answer carries.
enum Outcome
  Success(JSON.Value)
  Failed(Failure)
end

## An answer. A failure to read a request has no id.
struct Answer
  id: Optional[Id]
  outcome: Outcome
end

## One message.
enum Message
  Request(Call)
  Notification(Note)
  Response(Answer)
end

## A request message.
def request(id: Int, method: String, params: JSON.Value) -> Message
  Message.Request(Call(id: Id.Number(id), method: method, params: some(params)))
end

## A notification message with no params.
def notification(method: String) -> Message = Message.Notification(Note(method: method))

## The answer `result` to the request `id`.
def reply(id: Id, result: JSON.Value) -> Message
  Message.Response(Answer(id: some(id), outcome: Outcome.Success(result)))
end

## The failure `code` as the answer to the request `id`.
def refuse(id: Id, code: Int, message: String) -> Message
  Message.Response(Answer(id: some(id), outcome: Outcome.Failed(Failure(code: code, message: message))))
end

## The JSON text of a message, on one line.
def encode(message: Message) -> String
  fields: Map[String, JSON.Value] = {"jsonrpc": JSON.from("2.0")}
  case message
    Message.Request(call) ->
      fields = fields.put("id", id_json(call.id)).put("method", JSON.from(call.method))
      fields = with_field(fields, "params", call.params)
    Message.Notification(note) ->
      fields = with_field(fields.put("method", JSON.from(note.method)), "params", note.params)
    Message.Response(answer) ->
      fields = fields.put("id", answer.id.map { |id| id_json(id) }.unwrap_or(JSON.null()))
      case answer.outcome
        Outcome.Success(result) -> fields = fields.put("result", result)
        Outcome.Failed(failure) -> fields = fields.put("error", failure_json(failure))
      end
  end

  JSON.encode(JSON.object(fields))
end

## Reads one message.
def decode(text: String) -> Result[Message]
  parsed = JSON.parse(text)
  return error("jsonrpc: not JSON", kind: INVALID, code: PARSE_ERROR) if not parsed.ok?

  json = parsed.unwrap!
  return invalid("not an object") if JSON.kind(json) != "object"
  return invalid("no \"jsonrpc\": \"2.0\"") if string_at(json, "jsonrpc") != ok("2.0")

  method = at(json, "method")
  id = try id_at(json)
  case method
    some(name) ->
      method_name = try text_of(name, "method")
      params = try params_at(json)
      return invalid("a request with a null id") if id.none? and present(json, "id").some?
      return ok(Message.Notification(Note(method: method_name, params: params))) if id.none?

      ok(Message.Request(Call(id: id.unwrap!, method: method_name, params: params)))
    none -> answer(json, id)
  end
end

## Whether `text` is an object with the id `id` and no method: the answer to that request, even one `decode` refuses.
def claims?(text: String, id: Int) -> Bool
  case JSON.parse(text)
    ok(json) -> JSON.get(json, "id") == ok(JSON.from(id)) and present(json, "method").none?
    error(_) -> false
  end
end

## The result of an answer, or its failure as an `RPC` error with its code.
def outcome(answer: Answer) -> Result[JSON.Value]
  case answer.outcome
    Outcome.Success(result) -> ok(result)
    Outcome.Failed(failure) -> error("mcp: #{failure.message}", kind: RPC, code: failure.code)
  end
end

private

def invalid[T](why: String) -> Result[T] = error("jsonrpc: #{why}", kind: INVALID, code: INVALID_REQUEST)

def answer(json: JSON.Value, id: Optional[Id]) -> Result[Message]
  # A null result is a result; a null error is no error.
  result = present(json, "result")
  err = at(json, "error")
  return invalid("neither a method nor one of result and error") if result.some? == err.some?

  case err
    some(value) -> ok(Message.Response(Answer(id: id, outcome: Outcome.Failed(try failure_at(value)))))
    none ->
      return invalid("an answer with no id") if id.none?

      ok(Message.Response(Answer(id: id, outcome: Outcome.Success(result.unwrap!))))
  end
end

def failure_at(json: JSON.Value) -> Result[Failure]
  code = case at(json, "code")
    some(value) -> JSON.int(value)
    none -> error("no code")
  end

  return invalid("an error with no integer code") if not code.ok?

  message = try text_of(at(json, "message").unwrap_or(JSON.from("")), "error message")
  ok(Failure(code: code.unwrap!, message: message, data: present(json, "data")))
end

# A null id is none: only an error answer to a request that could not be read has one.
def id_at(json: JSON.Value) -> Result[Optional[Id]]
  case at(json, "id")
    none -> ok(none)
    some(value) ->
      case JSON.kind(value)
        "string" -> ok(some(Id.Text(JSON.string(value).unwrap!)))
        "int" if JSON.int(value).ok? -> ok(some(Id.Number(JSON.int(value).unwrap!)))
        _ -> invalid("an id that is neither an integer nor a string")
      end
  end
end

def params_at(json: JSON.Value) -> Result[Optional[JSON.Value]]
  case at(json, "params")
    some(value) if JSON.kind(value) == "object" or JSON.kind(value) == "array" -> ok(some(value))
    some(_) -> invalid("params that are neither an object nor an array")
    none -> ok(none)
  end
end

def text_of(value: JSON.Value, what: String) -> Result[String]
  case JSON.string(value)
    ok(text) -> ok(text)
    error(_) -> invalid("a #{what} that is not a string")
  end
end

def string_at(json: JSON.Value, key: String) -> Result[String]
  case at(json, key)
    some(value) -> JSON.string(value)
    none -> error("no #{key}")
  end
end

def present(json: JSON.Value, key: String) -> Optional[JSON.Value]
  case JSON.get(json, key)
    ok(value) -> some(value)
    error(_) -> none
  end
end

def at(json: JSON.Value, key: String) -> Optional[JSON.Value]
  case JSON.get(json, key)
    ok(value) if not JSON.null?(value) -> some(value)
    _ -> none
  end
end

def id_json(id: Id) -> JSON.Value
  case id
    Id.Number(number) -> JSON.from(number)
    Id.Text(text) -> JSON.from(text)
  end
end

def failure_json(failure: Failure) -> JSON.Value
  fields = {"code": JSON.from(failure.code), "message": JSON.from(failure.message)}
  JSON.object(with_field(fields, "data", failure.data))
end

def with_field(fields: Map[String, JSON.Value], key: String, value: Optional[JSON.Value]) -> Map[String, JSON.Value]
  case value
    some(given) -> fields.put(key, given)
    none -> fields
  end
end
