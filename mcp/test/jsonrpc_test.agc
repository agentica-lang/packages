import JsonRpc from "../src/jsonrpc"
import Lifecycle from "../src/lifecycle"
import {Answer, Call, Failure, Id, Message, Note, Outcome} from "../src/jsonrpc"

def test_each_kind_of_message_reads_back_as_written() -> Result[Void]
  params = JSON.parse("{\"cursor\": \"c1\"}").unwrap!
  messages = [
    JsonRpc.request(7, "tools/list", params),
    Message.Request(Call(id: Id.Text("srv-1"), method: "ping")),
    JsonRpc.notification("notifications/initialized"),
    Message.Notification(Note(method: "notifications/progress", params: some(params))),
    JsonRpc.reply(Id.Number(7), params),
    JsonRpc.reply(Id.Number(8), JSON.null()),
    JsonRpc.refuse(Id.Text("srv-2"), JsonRpc.METHOD_NOT_FOUND, "no such method"),
    Message.Response(
      Answer(
        id: none,
        outcome: Outcome.Failed(Failure(code: JsonRpc.PARSE_ERROR, message: "?", data: some(JSON.null()))),
      ),
    ),
  ]

  for message in messages
    try Test.eq(JsonRpc.decode(JsonRpc.encode(message)), ok(message))
  end

  ok()
end

def test_the_wire_form_of_a_request_and_an_error() -> Result[Void]
  request = JsonRpc.encode(JsonRpc.request(1, "ping", JSON.object({})))
  try Test.eq(
    JSON.parse(request),
    JSON.parse("{\"jsonrpc\": \"2.0\", \"id\": 1, \"method\": \"ping\", \"params\": {}}"),
  )

  refused = JsonRpc.encode(JsonRpc.refuse(Id.Text("a"), JsonRpc.INVALID_PARAMS, "bad"))
  want = "{\"jsonrpc\": \"2.0\", \"id\": \"a\", \"error\": {\"code\": -32602, \"message\": \"bad\"}}"
  Test.eq(JSON.parse(refused), JSON.parse(want))
end

def test_an_error_answer_is_an_rpc_error_with_its_code() -> Result[Void]
  answer = Answer(id: some(Id.Number(1)), outcome: Outcome.Failed(Failure(code: -32001, message: "busy")))
  Test.eq(error_of(JsonRpc.outcome(answer)), [JsonRpc.RPC, "-32001"])
end

def test_what_is_not_a_message_is_refused_with_its_code() -> Result[Void]
  try Test.eq(error_of(JsonRpc.decode("not json")), [JsonRpc.INVALID, "-32700"])
  bad = [
    "[]",
    "{\"id\": 1, \"method\": \"ping\"}",
    "{\"jsonrpc\": \"1.0\", \"id\": 1, \"method\": \"ping\"}",
    "{\"jsonrpc\": \"2.0\", \"id\": 1.5, \"method\": \"ping\"}",
    "{\"jsonrpc\": \"2.0\", \"id\": true, \"method\": \"ping\"}",
    "{\"jsonrpc\": \"2.0\", \"id\": null, \"method\": \"ping\"}",
    "{\"jsonrpc\": \"2.0\", \"id\": 1, \"method\": 3}",
    "{\"jsonrpc\": \"2.0\", \"id\": 1, \"method\": \"ping\", \"params\": 3}",
    "{\"jsonrpc\": \"2.0\", \"id\": 1}",
    "{\"jsonrpc\": \"2.0\", \"id\": 1, \"result\": {}, \"error\": {\"code\": 1, \"message\": \"x\"}}",
    "{\"jsonrpc\": \"2.0\", \"result\": {}}",
    "{\"jsonrpc\": \"2.0\", \"id\": 1, \"error\": {\"message\": \"x\"}}",
  ]

  for text in bad
    try Test.eq([text] + error_of(JsonRpc.decode(text)), [text, JsonRpc.INVALID, "-32600"])
  end

  ok()
end

# A line that names the id of our request and no method is its answer, even when it is broken.
def test_an_answer_is_claimed_by_its_id_and_no_method() -> Result[Void]
  try Test.eq(JsonRpc.claims?("{\"id\": 2, \"result\": null}", 2), true)
  try Test.eq(
    JsonRpc.claims?("{\"jsonrpc\": \"2.0\", \"id\": 2, \"method\": \"roots/list\", \"params\": 1}", 2),
    false,
  )

  try Test.eq(JsonRpc.claims?("{\"id\": 3}", 2), false)
  Test.eq(JsonRpc.claims?("not json", 2), false)
end

def test_initialize_reads_back_as_written() -> Result[Void]
  capabilities = JSON.parse("{\"tools\": {\"listChanged\": true}}").unwrap!
  client = Lifecycle.Implementation(name: "c", version: "1", description: "a client")
  hello = Lifecycle.Hello(capabilities: capabilities, client: client)
  try Test.eq(Lifecycle.read_hello(Lifecycle.hello_json(hello)), ok(hello))
  server = Lifecycle.Implementation(name: "s", version: "2")
  for instructions in ["", "use the echo tool"]
    welcome = Lifecycle.Welcome(
      protocol_version: "2025-03-26",
      capabilities: capabilities,
      server: server,
      instructions: instructions,
    )

    try Test.eq(Lifecycle.read_welcome(Lifecycle.welcome_json(welcome)), ok(welcome))
  end

  ok()
end

def test_the_version_is_negotiated() -> Result[Void]
  try Test.eq(Lifecycle.negotiate("2025-03-26"), "2025-03-26")
  try Test.eq(Lifecycle.negotiate("2024-11-05"), Lifecycle.LATEST)
  try Test.eq(Lifecycle.accepted?("2024-11-05"), true)
  try Test.eq(Lifecycle.supported?("2024-11-05"), false)
  welcome = Lifecycle.Welcome(
    protocol_version: "2099-01-01",
    capabilities: JSON.object({}),
    server: Lifecycle.Implementation(name: "s", version: "2"),
  )

  read = Lifecycle.read_welcome(Lifecycle.welcome_json(welcome))
  try Test.eq(error_of(read), [Lifecycle.INVALID, ""])
  bare = Lifecycle.read_welcome(JSON.object({"protocolVersion": JSON.from("2025-06-18")}))
  Test.eq(
    bare,
    ok(welcome.with(protocol_version: "2025-06-18", server: Lifecycle.Implementation(name: "", version: ""))),
  )
end

private

def error_of[T](result: Result[T]) -> List[String]
  case result
    ok(_) -> ["ok", ""]
    error(e) -> [e.kind, e.code.map { |c| c.to_s }.unwrap_or("")]
  end
end
