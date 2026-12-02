import HTTP from "std/http"

# The key-value example, end to end: three node programs on 127.0.0.1 (port 0), driven through their stdin and stdout
# and their HTTP API.

private

WAIT_MS = 20_000
POLL_MS = 50

struct Node
  process: Process
  port: Int
  http: Int
end

struct Reply
  status: Int
  body: String
end

def test_writes_reach_every_node_and_a_node_that_comes_back_gets_the_writes_it_missed() -> Result[Void]
  first = try start("node1", "")
  rest = start_peers(first)
  outcome = replicate(first, rest)
  stop([first] + rest.unwrap_or([]))
  outcome
end

def test_the_http_api_reads_and_writes_the_same_store_as_the_commands() -> Result[Void]
  first = try start("node1", "")
  rest = start_peers(first)
  outcome = over_http(first, rest)
  stop([first] + rest.unwrap_or([]))
  outcome
end

def start_peers(first: Node) -> Result[List[Node]]
  second = try start("node2", "127.0.0.1:#{first.port}")
  third = try start("node3", "127.0.0.1:#{first.port}")
  ok([second, third])
end

def replicate(first: Node, rest: Result[List[Node]]) -> Result[Void]
  nodes = try rest
  second = nodes[0]
  third = nodes[1]
  try Test.eq(ask(first, "set color blue"), ok("ok"))
  try Test.eq(wait_value(third, "color", "blue"), ok())
  try Test.eq(ask(third, "members"), ok("node1 node2 node3"))

  Process.close(second.process)
  try saw(first, "* node2 is down")
  try Test.eq(ask(first, "set color green"), ok("ok"))
  try Test.eq(ask(first, "del missing"), ok("ok"))
  again = try start("node2", "127.0.0.1:#{first.port}")
  try Test.eq(wait_value(again, "color", "green"), ok())

  try say(first, "set race one")
  try say(third, "set race three")
  try Test.eq(answer(first), ok("ok"))
  try Test.eq(answer(third), ok("ok"))
  try Test.eq(agreed([first, again, third], "race"), ok())

  try Process.close_stdin(third.process, WAIT_MS)
  try saw(first, "* node3 left")
  Process.close(again.process)
  ok()
end

def over_http(first: Node, rest: Result[List[Node]]) -> Result[Void]
  nodes = try rest
  third = nodes[1]
  try Test.eq(request("PUT", first, "/kv/greeting", "hello there"), ok(Reply(status: 204, body: "")))
  try Test.eq(wait_value(third, "greeting", "hello there"), ok())
  try Test.eq(request("GET", third, "/kv/greeting", ""), ok(Reply(status: 200, body: "hello there")))
  try Test.eq(ask(third, "set mood calm"), ok("ok"))
  try Test.eq(wait_http(first, "/kv/mood", "calm"), ok())
  try Test.eq(request("GET", first, "/kv", ""), ok(Reply(status: 200, body: "[\"greeting\",\"mood\"]")))
  try Test.eq(request("GET", first, "/members", ""), ok(Reply(status: 200, body: "[\"node1\",\"node2\",\"node3\"]")))
  try Test.eq(request("DELETE", third, "/kv/mood", ""), ok(Reply(status: 204, body: "")))
  try Test.eq(wait_value(first, "mood", "(nil)"), ok())
  Test.eq(request("GET", first, "/kv/mood", ""), ok(Reply(status: 404, body: "")))
end

# A node with its HTTP API on a free port; it says its ports on its first line.
def start(name: String, join: String) -> Result[Node]
  env = {"NODE_NAME": name, "JOIN": join, "HTTP_PORT": "0"}
  options = Process.Options(timeout_ms: WAIT_MS * 6, env: env)
  process = try Process.spawn(System.env("CLUSTER_AGENTICA").unwrap_or("agentica"), ["examples/kv/kv.agc"], options)
  first = try Process.read_line(process, WAIT_MS)
  words = first.split(" ")
  port = try words[4].split(",")[0].to_i
  http = try words.last.to_i
  if not join.empty?
    try saw(Node(process: process, port: port, http: http), "* joined, linked to node1")
  end

  ok(Node(process: process, port: port, http: http))
end

def stop(nodes: List[Node]) -> Void
  for node in nodes
    Process.close(node.process)
  end
end

def say(node: Node, line: String) -> Result[Void] = Process.send(node.process, "#{line}\n", WAIT_MS)

# The next line that is not an event (`* ...`).
def answer(node: Node) -> Result[String]
  while true
    line = try Process.read_line(node.process, WAIT_MS)
    return ok(line) if not line.start_with?("* ")
  end

  error("unreachable")
end

def ask(node: Node, line: String) -> Result[String]
  try say(node, line)
  answer(node)
end

def saw(node: Node, expected: String) -> Result[Void]
  while true
    line = try Process.read_line(node.process, WAIT_MS)
    return ok() if line.start_with?(expected)
  end

  error("unreachable")
end

def wait_value(node: Node, key: String, expected: String) -> Result[Void]
  deadline = Time.monotonic_ms() + WAIT_MS
  last = ""
  while Time.monotonic_ms() < deadline
    last = try ask(node, "get #{key}")
    return ok() if last == expected

    Task.sleep(POLL_MS)
  end

  error("#{key} is #{last}, not #{expected}")
end

# The nodes end with one value for the key, one of the writes.
def agreed(nodes: List[Node], key: String) -> Result[Void]
  deadline = Time.monotonic_ms() + WAIT_MS
  values: List[String] = []
  while Time.monotonic_ms() < deadline
    values = []
    for node in nodes
      values = values.push(try ask(node, "get #{key}"))
    end

    return ok() if values.uniq.size == 1 and ["one", "three"].include?(values[0])

    Task.sleep(POLL_MS)
  end

  error("the nodes did not agree: #{values}")
end

def request(method: String, node: Node, path: String, body: String) -> Result[Reply]
  conn = try HTTP.start("http://127.0.0.1:#{node.http}")
  head = HTTP.send_request(conn, method, path, body.bytes)
  text = read_text(conn)
  HTTP.finish(conn)
  ok(Reply(status: (try head).status, body: try text))
end

def read_text(conn: HTTP.Connection) -> Result[String]
  bytes = "".bytes
  while true
    piece = try HTTP.read_body(conn)
    return String.from_bytes(bytes) if piece.empty?

    bytes = bytes + piece
  end

  error("unreachable")
end

def wait_http(node: Node, path: String, expected: String) -> Result[Void]
  deadline = Time.monotonic_ms() + WAIT_MS
  while Time.monotonic_ms() < deadline
    return ok() if request("GET", node, path, "") == ok(Reply(status: 200, body: expected))

    Task.sleep(POLL_MS)
  end

  error("#{path} is not #{expected}")
end
