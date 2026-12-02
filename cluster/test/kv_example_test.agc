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

# Each test runs in a task of its own, which owns the node programs: when it ends, even on a failed check, they are
# closed.
def test_writes_reach_every_node_and_a_node_that_comes_back_gets_the_writes_it_missed() -> Result[Void]
  Task.await(Task.spawn(&replicate))
end

def test_a_node_that_was_cut_off_links_again_and_a_delete_made_meanwhile_wins() -> Result[Void]
  Task.await(Task.spawn(&split))
end

def test_the_http_api_reads_and_writes_the_same_store_as_the_commands() -> Result[Void]
  Task.await(Task.spawn(&over_http))
end

def test_a_node_started_before_its_seed_joins_once_the_seed_is_up() -> Result[Void]
  Task.await(Task.spawn(&seed_comes_later))
end

def three() -> Result[List[Node]]
  first = try start("node1", "")
  second = try start("node2", "127.0.0.1:#{first.port}")
  third = try start("node3", "127.0.0.1:#{first.port}")
  ok([first, second, third])
end

def replicate() -> Result[Void]
  nodes = try three()
  first = nodes[0]
  third = nodes[2]
  try Test.eq(ask(first, "set color blue"), ok("ok"))
  try Test.eq(wait_value(third, "color", "blue"), ok())
  try Test.eq(ask(third, "members"), ok("node1 node2 node3"))

  Process.close(nodes[1].process)
  try saw(first, "* node2 is down")
  try Test.eq(ask(first, "set color green"), ok("ok"))
  again = try start("node2", "127.0.0.1:#{first.port}")
  try Test.eq(wait_value(again, "color", "green"), ok())

  try say(first, "set race one")
  try say(third, "set race three")
  try Test.eq(answer(first), ok("ok"))
  try Test.eq(answer(third), ok("ok"))
  try Test.eq(agreed([first, again, third], "race"), ok())

  try Test.eq(ask(third, "set spaced a   b"), ok("ok"))
  try Test.eq(wait_value(first, "spaced", "a   b"), ok())
  try Test.eq(
    ask(first, "set a/b 1"),
    ok("error: a key is 1024 bytes at most, with no spaces, control characters or /"),
  )

  # A write right before the end of the input still reaches the others, and the node ends.
  try say(third, "set bye now")
  try Process.close_stdin(third.process, WAIT_MS)
  try saw(first, "* node3 left")
  try Test.eq(Process.wait(third.process, WAIT_MS), ok(0))
  wait_value(first, "bye", "now")
end

# node3 is stopped (SIGSTOP) until the others find it down; a delete on node1 then is newer than the value that node3
# keeps, and wins on both sides once node3 joins again.
def split() -> Result[Void]
  nodes = try three()
  first = nodes[0]
  third = nodes[2]
  try Test.eq(ask(first, "set fruit apple"), ok("ok"))
  try Test.eq(wait_value(third, "fruit", "apple"), ok())
  pid = try Process.pid(third.process)
  try signal("STOP", pid)
  try saw(first, "* node3 is down")
  try Test.eq(ask(first, "del fruit"), ok("ok"))
  try signal("CONT", pid)
  try saw(first, "* node3 joined")
  try Test.eq(wait_value(third, "fruit", "(nil)"), ok())
  try Test.eq(ask(first, "get fruit"), ok("(nil)"))
  Test.eq(wait_answer(third, "members", "node1 node2 node3"), ok())
end

def seed_comes_later() -> Result[Void]
  free = try TCP.listen("127.0.0.1", 0)
  port = TCP.local_port(free)
  # The port is free again until node1 takes it; another program could take it first, a rare failure that we accept.
  TCP.close_listener(free)
  second = try spawn("node2", "127.0.0.1:#{port}", 0)
  # Its first join fails at once: nothing listens there yet.
  Task.sleep(500)
  first = try spawn("node1", "", port)
  try saw(second, "* joined, linked to node1")
  try Test.eq(ask(first, "set color blue"), ok("ok"))
  Test.eq(wait_value(second, "color", "blue"), ok())
end

def signal(name: String, pid: Int) -> Result[Void]
  kill = try Process.spawn("kill", ["-#{name}", pid.to_s])
  code = try Process.wait(kill, WAIT_MS)
  Test.eq(code, 0)
end

def over_http() -> Result[Void]
  nodes = try three()
  first = nodes[0]
  third = nodes[2]
  try Test.eq(request("PUT", first, "/kv/greeting", "hello there"), ok(Reply(status: 204, body: "")))
  try Test.eq(wait_value(third, "greeting", "hello there"), ok())
  try Test.eq(request("GET", third, "/kv/greeting", ""), ok(Reply(status: 200, body: "hello there")))
  try Test.eq(ask(third, "set mood calm"), ok("ok"))
  try Test.eq(wait_http(first, "/kv/mood", "calm"), ok())
  try Test.eq(request("GET", first, "/kv", ""), ok(Reply(status: 200, body: "[\"greeting\",\"mood\"]")))
  try Test.eq(request("GET", first, "/members", ""), ok(Reply(status: 200, body: "[\"node1\",\"node2\",\"node3\"]")))
  try Test.eq(request("DELETE", third, "/kv/mood", ""), ok(Reply(status: 204, body: "")))
  try Test.eq(wait_value(first, "mood", "(nil)"), ok())
  try Test.eq(request("GET", first, "/kv/mood", ""), ok(Reply(status: 404, body: "")))
  try Test.eq(request("PUT", first, "/kv/caf%C3%A9", "au lait"), ok(Reply(status: 204, body: "")))
  try Test.eq(ask(first, "get café"), ok("au lait"))
  try Test.eq(request("POST", first, "/kv/mood", ""), ok(Reply(status: 405, body: "")))
  try Test.eq((try request("PUT", first, "/kv/huge", "x" * 70_000)).status, 413)
  try Test.eq((try request("PUT", first, "/kv/a%2Fb", "1")).status, 400)
  try Test.eq((try request("PUT", first, "/kv/lines", "one\ntwo")).status, 400)
  try Test.eq(ask(first, "set huge #{"x" * 70_000}"), ok("error: a value is 65536 bytes at most"))
  big_then_join(first)
end

# More than a frame of entries before a node joins: the snapshot goes in several messages, and the last key arrives.
def big_then_join(first: Node) -> Result[Void]
  big = "x" * 60_000
  for n in 1..20
    try Test.eq(request("PUT", first, "/kv/big#{n}", big), ok(Reply(status: 204, body: "")))
  end

  try Test.eq(request("PUT", first, "/kv/last", "here"), ok(Reply(status: 204, body: "")))
  late = try start("node4", "127.0.0.1:#{first.port}")
  try Test.eq(wait_value(late, "last", "here"), ok())
  Test.eq(ask(late, "get big1"), ok(big))
end

# A node with its HTTP API on a free port; it says its ports on its first line.
def start(name: String, join: String) -> Result[Node]
  node = try spawn(name, join, 0)
  return ok(node) if join.empty?

  try saw(node, "* joined, linked to node1")
  ok(node)
end

def spawn(name: String, join: String, port: Int) -> Result[Node]
  env = {
    "NODE_NAME": name,
    "JOIN": join,
    "NODE_HOST": "127.0.0.1",
    "NODE_PORT": port.to_s,
    "ADVERTISE": "",
    "HTTP_HOST": "127.0.0.1",
    "HTTP_PORT": "0",
    "CLUSTER_COOKIE": "the-cookie-of-the-kv-example-test",
  }

  options = Process.Options(timeout_ms: WAIT_MS * 6, env: env)
  process = try Process.spawn("agentica", ["examples/kv/kv.agc"], options)
  first = try Process.read_line(process, WAIT_MS)
  words = first.split(" ")
  cluster = try words[4].split(",")[0].to_i
  http = try words.last.to_i
  ok(Node(process: process, port: cluster, http: http))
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

def wait_value(node: Node, key: String, expected: String) -> Result[Void] = wait_answer(node, "get #{key}", expected)

def wait_answer(node: Node, line: String, expected: String) -> Result[Void]
  deadline = Time.monotonic_ms() + WAIT_MS
  last = ""
  while Time.monotonic_ms() < deadline
    last = try ask(node, line)
    return ok() if last == expected

    Task.sleep(POLL_MS)
  end

  error("#{line} gives #{last}, not #{expected}")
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
