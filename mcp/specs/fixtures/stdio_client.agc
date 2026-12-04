## The stdio client of the specs: JSON-RPC lines written by hand, with nothing of the package.
##
## Usage: agentica stdio_client.agc COMMAND ARGS... It starts the server COMMAND, sends `initialize` (asking for
## PEER_VERSION, default 2025-11-25) and `notifications/initialized`, and prints the answer to `initialize`; with
## PEER_SKIP_INIT=1 it sends neither and prints {"skipped": true}. With PEER_STDERR, the stderr of the server goes to that
## file.
##
## Then each line on its stdin is one step, and it prints one line for it:
## - `{"method": M, "params": P}` is a request: it gets the next id, and the answer with that id is printed, with the
##   notifications that came before it as `notes` when the step has `"notes": true`;
## - `{"send": MESSAGE}` sends MESSAGE and prints {"sent": true}, without waiting for anything;
## - `{"drain": MS}` prints {"notes": [...]}: the notifications that came during requests without `notes`, then every
##   message the server sends in MS milliseconds;
## - `RAW TEXT` sends TEXT as it is, and the next line of the server is printed.
##
## Every line of the server must be one JSON-RPC 2.0 message, and an answer must carry the id of its request; else the
## client prints {"broken": WHY} and exits 1.

def main() -> Void
  args = System.args()
  stderr = System.env("PEER_STDERR").unwrap_or("")
  server = Process.spawn(args[0], args.drop(1), Process.Options(err: stderr, timeout_ms: WAIT_MS)).unwrap!
  client = Client(server: server)
  if System.env("PEER_SKIP_INIT").unwrap_or("") == "1"
    say(JSON.object({"skipped": JSON.from(true)}))
  else
    hello = JSON.object({
      "protocolVersion": JSON.from(System.env("PEER_VERSION").unwrap_or("2025-11-25")),
      "capabilities": JSON.object({}),
      "clientInfo": JSON.object({"name": JSON.from("stdio-client"), "version": JSON.from("1")}),
    })

    asked = request(client, "initialize", some(hello), false)
    client = asked.client
    say(asked.answer)
    send(client, JSON.object({"jsonrpc": JSON.from("2.0"), "method": JSON.from("notifications/initialized")}))
  end

  while true
    case IO.gets()
      ok(line) -> client = step(client, line)
      error(_) -> break
    end
  end

  _ = Process.close_stdin(server, WAIT_MS)
  _ = Process.wait(server, WAIT_MS)
end

private

WAIT_MS = 60_000

struct Client
  server: Process
  next_id: Int = 1
  pending: List[JSON.Value] = []
end

struct Asked
  client: Client
  answer: JSON.Value
end

def step(client: Client, line: String) -> Client
  if line.start_with?("RAW ")
    _ = Process.send(client.server, line.slice(4, line.length - 4) + "\n", WAIT_MS)
    say(read_message(client))
    return client
  end

  fields = JSON.parse(line).unwrap!
  case JSON.get(fields, "send")
    ok(message) ->
      send(client, message)
      say(JSON.object({"sent": JSON.from(true)}))
      return client
    error(_) -> nil
  end

  case JSON.get(fields, "drain")
    ok(ms) ->
      say(JSON.object({"notes": JSON.array(drain(client, JSON.int(ms).unwrap!))}))
      return client.with(pending: [])
    error(_) -> nil
  end

  method = JSON.string(JSON.get(fields, "method").unwrap!).unwrap!
  params = opt(JSON.get(fields, "params"))
  notes = JSON.get(fields, "notes").unwrap_or(JSON.null()) == JSON.from(true)
  asked = request(client, method, params, notes)
  say(asked.answer)
  asked.client
end

def opt[T](result: Result[T]) -> Optional[T]
  case result
    ok(value) -> some(value)
    error(_) -> none
  end
end

def say(value: JSON.Value) -> Void
  puts(JSON.encode(value))
end

def broken(why: String) -> Void
  say(JSON.object({"broken": JSON.from(why)}))
  System.exit(1)
end

def send(client: Client, message: JSON.Value) -> Void
  _ = Process.send(client.server, JSON.encode(message) + "\n", WAIT_MS)
end

# The next line of the server, which must be one JSON-RPC 2.0 message.
def read_message(client: Client) -> JSON.Value
  line = case Process.read_line(client.server, WAIT_MS)
    ok(text) -> text
    error(_) ->
      broken("the server closed its output")
      ""
  end

  checked(line)
end

def checked(line: String) -> JSON.Value
  message = case JSON.parse(line)
    ok(value) -> value
    error(_) ->
      broken("not JSON: #{line.inspect}")
      JSON.null()
  end

  if JSON.get(message, "jsonrpc").unwrap_or(JSON.null()) != JSON.from("2.0")
    broken("not a JSON-RPC 2.0 message: #{line.inspect}")
  end

  message
end

def request(client: Client, method: String, params: Optional[JSON.Value], with_notes: Bool) -> Asked
  id = client.next_id
  fields = {"jsonrpc": JSON.from("2.0"), "id": JSON.from(id), "method": JSON.from(method)}
  if params.some?
    fields = fields.put("params", params.unwrap!)
  end

  send(client, JSON.object(fields))
  pending = client.pending
  notes: List[JSON.Value] = []
  while true
    answer = read_message(client)
    if JSON.get(answer, "method").ok?
      if with_notes
        notes = notes.push(answer)
      else
        pending = pending.push(answer)
      end

      next
    end

    if JSON.get(answer, "id").unwrap_or(JSON.null()) != JSON.from(id)
      broken("an answer to #{JSON.encode(JSON.get(answer, "id").unwrap_or(JSON.null()))}, not to #{id}")
    end

    if JSON.get(answer, "result").ok? == JSON.get(answer, "error").ok?
      broken("an answer needs one of result and error")
    end

    if with_notes
      answer = with_field(answer, "notes", JSON.array(notes))
    end

    return Asked(client: client.with(next_id: id + 1, pending: pending), answer: answer)
  end

  Asked(client: client, answer: JSON.null())
end

def with_field(value: JSON.Value, name: String, field: JSON.Value) -> JSON.Value
  case JSON.node(value)
    JSON.Node.Object(fields) -> JSON.object(fields.put(name, field))
    _ -> value
  end
end

# The notifications kept from earlier requests, then every message the server sends in `ms` milliseconds.
def drain(client: Client, ms: Int) -> List[JSON.Value]
  messages = client.pending
  deadline = Time.monotonic_ms() + ms
  while true
    left = deadline - Time.monotonic_ms()
    break if left <= 0

    case Process.poll_line(client.server, left)
      ok(line) -> messages = messages.push(checked(line))
      error(_) -> break
    end
  end

  messages
end
