## A distributed key-value store on the cluster: each node keeps the whole map, applies a write and sends it to the
## group of the stores, and sends its whole map to each peer that comes up, so a node that joins (or comes back) gets the keys written
## before. A conflict goes to the write with the larger (stamp, node name): the stamp is the wall clock in ms, raised
## above every stamp the node has seen. Set by environment variables: `NODE_NAME`, `NODE_HOST`, `NODE_PORT`,
## `CLUSTER_COOKIE`, `JOIN` (a member to join through, `host:port`), `ADVERTISE`, `HTTP_PORT` (unset: no HTTP API) and
## `HTTP_HOST`. It reads commands on stdin (`set KEY VALUE`, `get KEY`, `del KEY`, `keys`, `members`) and leaves the
## cluster at the end of the input.
##
##   NODE_NAME=node1 NODE_PORT=7201 HTTP_PORT=8201 agentica examples/kv/kv.agc
##   NODE_NAME=node2 JOIN=127.0.0.1:7201 agentica examples/kv/kv.agc

import Actor from "std/actor"
import Cluster from "../../src/cluster"
import HTTP from "std/http"
import URI from "std/uri"

MAILBOX = "kv"
GROUP = "kv"
MAX_VALUE_BYTES = 65_536
MAX_KEY_BYTES = 1024
CALL_MS = 5000
HEARTBEAT_MS = 500
JOIN_RETRY_MS = 500
JOIN_RETRY_MAX_MS = 30_000
# The entries of one message: a frame of the cluster holds about 1 MiB, and a value is 64 KiB at most.
BATCH_BYTES = 524_288

# A value, or a deletion when `deleted`, with what orders it against other writes of its key.
struct Entry
  key: String
  value: String
  deleted: Bool
  stamp: Int
  node: String
end

# What a node sends a peer: one write, or all its entries when the peer comes up; `ask` asks for the peer's in return,
# so that both sides catch up even when only one of them saw the link come up.
struct Sync
  entries: List[Entry]
  ask: Bool
end

struct State
  node: Cluster.Node
  me: String
  data: Map[String, Entry]
  clock: Int
end

enum Msg
  Mail(Cluster.Delivery)
  Event(Cluster.Event)
  Write(String, String, Bool, Actor.Reply[Entry])
  Read(String, Actor.Reply[Optional[String]])
  Keys(Actor.Reply[List[String]])
end

struct Kv
  node: Cluster.Node
  me: String
  store: Address[Msg]
end

# Entries on their way to some peers, sent out of the store so that a slow peer does not hold it.
struct Outgoing
  node: Cluster.Node
  me: String
  peers: List[String]
  entries: List[Entry]
  ask: Bool
end

struct Joining
  node: Cluster.Node
  seed: String
end

def main() -> Void
  name = env("NODE_NAME", "node1")
  options = Cluster.Options(
    name: name,
    cookie: env("CLUSTER_COOKIE", "an-example-cookie-of-16-bytes-or-more"),
    host: env("NODE_HOST", "127.0.0.1"),
    port: env("NODE_PORT", "0").to_i.unwrap_or(0),
    advertise: env("ADVERTISE", ""),
    heartbeat_ms: HEARTBEAT_MS,
  )

  case Cluster.new(options)
    error(e) -> IO.warn("#{name}: #{e.message}")
    ok(node) -> run(node, name)
  end
end

private

def env(name: String, default: String) -> String = System.env(name).unwrap_or(default)

def run(node: Cluster.Node, name: String) -> Void
  behaviour: Actor.Behaviour[State, Msg] = Actor.Behaviour(
    init: -> { State(node: node, me: name, data: {}, clock: 0) },
    handle: &handle,
  )

  store = Actor.start(behaviour)
  kv = Kv(node: node, me: name, store: store.address)
  case live(node, store.address)
    ok(_) -> nil
    error(e) ->
      IO.warn("#{name}: #{e.message}")
      _ = Cluster.stop(node, CALL_MS)
      return
  end

  http = serve(kv)
  puts("* #{name} listens on #{Cluster.port(node)}#{http}")
  joining = join(node)
  commands(kv)
  case joining
    some(task) -> Task.cancel(task)
    none -> nil
  end

  case Cluster.leave(node)
    ok(_) -> nil
    error(e) -> IO.warn("#{name}: the leave failed: #{e.message}")
  end
end

# The store hears every peer and every message: the node is live only once it watches, has its mailbox and is in the
# group.
def live(node: Cluster.Node, store: Address[Msg]) -> Result[Void]
  try Cluster.watch(node, store, ->(event) { Msg.Event(event) })
  try Cluster.register(node, MAILBOX, store, ->(delivery) { Msg.Mail(delivery) })
  try Cluster.group_join(node, GROUP, MAILBOX)
  Cluster.listen(node)
end

# Joins through `JOIN` in a task, and tries again with a wait that grows while the seed is not up. Once joined, the
# node dials the members again when a link drops (a node that was silent for a while), so one join is enough. A member
# that the join could not reach is not dialed. A node with no `JOIN` dials nobody.
def join(node: Cluster.Node) -> Optional[Task[Void]]
  seed = env("JOIN", "")
  return none if seed.empty?

  some(Task.spawn(&join_until_joined, Joining(node: node, seed: seed)))
end

def join_until_joined(joining: Joining) -> Void
  wait_ms = JOIN_RETRY_MS
  while true
    case Cluster.join(joining.node, joining.seed)
      ok(peers) ->
        puts("* joined, linked to #{peers.join(", ")}")
        return
      error(e) if e.is_a?(Cluster.ARGUMENT) or e.is_a?(Cluster.REFUSED) ->
        IO.warn("the join failed: #{e.message}")
        return
      error(e) -> IO.warn("the join failed: #{e.message}; again in #{wait_ms} ms")
    end

    Task.sleep(wait_ms)
    wait_ms = [wait_ms * 2, JOIN_RETRY_MAX_MS].min.unwrap!
  end
end

# The commands of stdin, until its end.
def commands(kv: Kv) -> Void
  while true
    case IO.gets()
      ok(line) ->
        text = command(kv, line.strip)
        if not text.empty?
          puts(text)
        end

      error(_) -> return
    end
  end
end

def command(kv: Kv, line: String) -> String
  words = line.split(" ").select { |word| not word.empty? }
  return "" if words.empty?

  n = words.size
  return "error: a key is 1024 bytes at most, with no spaces, control characters or /" if n >= 2 and not key?(words[1])

  case words[0]
    "set" if n >= 3 -> answer(write(kv, words[1], rest(line, words[1]), false))
    "del" if n == 2 -> answer(write(kv, words[1], "", true))
    "get" if n == 2 -> shown(read(kv, words[1]))
    "keys" if n == 1 -> listed_keys(keys(kv))
    "members" if n == 1 -> members(kv).join(" ")
    _ -> "usage: set KEY VALUE | get KEY | del KEY | keys | members"
  end
end

# The value of `set KEY VALUE` as it was typed, spaces and all.
def rest(line: String, key: String) -> String
  start = line.index_of(" #{key} ").unwrap_or(0) + key.length + 2
  line.slice(start, line.length - start).strip
end

def key?(key: String) -> Bool
  (
    not key.empty? and
    key.bytesize <= MAX_KEY_BYTES and
    key.split("").all? { |char| printable?(char) and char != " " and char != "/" }
  )
end

# A value over HTTP is one line too, so that each command answers with one line.
def value?(value: String) -> Bool = not value.empty? and value.split("").all? { |char| printable?(char) }

def printable?(char: String) -> Bool
  code = char.code
  code >= 32 and not (code >= 127 and code <= 159)
end

def answer(done: Result[Void]) -> String
  case done
    ok(_) -> "ok"
    error(e) -> "error: #{e.message}"
  end
end

def listed_keys(names: Result[List[String]]) -> String
  case names
    ok(list) -> list.join(" ")
    error(e) -> "error: #{e.message}"
  end
end

def shown(found: Result[Optional[String]]) -> String
  case found
    ok(some(text)) -> text
    ok(none) -> "(nil)"
    error(e) -> "error: #{e.message}"
  end
end

def write(kv: Kv, key: String, value: String, deleted: Bool) -> Result[Void]
  return error("a value is #{MAX_VALUE_BYTES} bytes at most", kind: "kv.too_large") if value.bytesize > MAX_VALUE_BYTES

  done: Result[Entry] = Actor.call(kv.store, CALL_MS) do |reply| Msg.Write(key, value, deleted, reply) end

  case done
    # The write is applied; it is sent before the answer, so that `ok` means it is on its way to each peer.
    ok(entry) ->
      broadcast(kv, entry)
      ok()
    error(_) -> error("the store did not answer")
  end
end

def read(kv: Kv, key: String) -> Result[Optional[String]]
  found: Result[Optional[String]] = Actor.call(kv.store, CALL_MS) do |reply| Msg.Read(key, reply) end

  return error("the store did not answer") if not found.ok?

  found
end

def keys(kv: Kv) -> Result[List[String]]
  live: Result[List[String]] = Actor.call(kv.store, CALL_MS) do |reply| Msg.Keys(reply) end

  return error("the store did not answer") if not live.ok?

  live
end

def members(kv: Kv) -> List[String] = ([kv.me] + Cluster.nodes(kv.node)).sort

def handle(state: State, msg: Msg) -> Actor.Step[State]
  case msg
    Msg.Write(key, value, deleted, reply) ->
      stamp = [Time.now_ms(), state.clock + 1].max.unwrap!
      entry = Entry(key: key, value: value, deleted: deleted, stamp: stamp, node: state.me)
      _ = Actor.reply(reply, entry)
      Actor.continue(merge(state, [entry]))
    Msg.Read(key, reply) ->
      _ = Actor.reply(reply, value_of(state, key))
      Actor.continue(state)
    Msg.Keys(reply) ->
      live = state.data.values.select { |entry| not entry.deleted }.map { |entry| entry.key }
      _ = Actor.reply(reply, live.sort)
      Actor.continue(state)
    # A write of this node comes back through the group: it is applied already.
    Msg.Mail(delivery) if delivery.from == state.me -> Actor.continue(state)
    Msg.Mail(delivery) ->
      case Term.decode(delivery.body, Sync)
        ok(sync) ->
          if sync.ask
            send(state, [delivery.from], state.data.values, false)
          end

          Actor.continue(merge(state, sync.entries))
        error(_) -> Actor.continue(state)
      end

    Msg.Event(event) -> Actor.continue(on_event(state, event))
  end
end

def value_of(state: State, key: String) -> Optional[String]
  case state.data.get(key)
    some(entry) if not entry.deleted -> some(entry.value)
    _ -> none
  end
end

def on_event(state: State, event: Cluster.Event) -> State
  case event
    Cluster.Event.NodeUp(peer) ->
      puts("* #{peer} joined")
      send(state, [peer], state.data.values, true)
    Cluster.Event.NodeLeft(peer) -> puts("* #{peer} left")
    Cluster.Event.NodeDown(peer) -> puts("* #{peer} is down")
  end

  state
end

def send(state: State, peers: List[String], entries: List[Entry], ask: Bool) -> Void
  _ = Task.spawn(&deliver, Outgoing(node: state.node, me: state.me, peers: peers, entries: entries, ask: ask))
end

def deliver(out: Outgoing) -> Void
  return if out.peers.empty? or (out.entries.empty? and not out.ask)

  ask = out.ask
  for batch in batches(out.entries)
    body = Term.encode(Sync(entries: batch, ask: ask)).unwrap!
    ask = false
    for peer in out.peers
      case Cluster.send(out.node, peer, MAILBOX, body)
        ok(_) -> nil
        error(e) -> IO.warn("#{out.me}: the sync to #{peer} failed: #{e.message}")
      end
    end
  end
end

# One write to the group of the stores, this node's own included (it skips it). A peer that came up a moment ago is in
# the group already: its groups are known at its `node_up`, and a write made before the store heard that `node_up` is
# in the entries that the store sends it then. A peer whose link fails is not counted, and gets the write when the two
# link again.
def broadcast(kv: Kv, entry: Entry) -> Void
  body = Term.encode(Sync(entries: [entry], ask: false)).unwrap!
  case Cluster.group_send(kv.node, GROUP, body)
    ok(_) -> nil
    error(e) -> IO.warn("#{kv.me}: the write to the group failed: #{e.message}")
  end
end

def batches(entries: List[Entry]) -> List[List[Entry]]
  done: List[List[Entry]] = []
  batch: List[Entry] = []
  size = 0
  for entry in entries
    bytes = entry.key.bytesize + entry.value.bytesize + entry.node.bytesize + 32
    if size + bytes > BATCH_BYTES and not batch.empty?
      done = done.push(batch)
      batch = []
      size = 0
    end

    batch = batch.push(entry)
    size += bytes
  end

  return done if batch.empty? and not done.empty?

  done.push(batch)
end

def merge(state: State, entries: List[Entry]) -> State
  data = state.data
  clock = state.clock
  for entry in entries
    clock = [clock, entry.stamp].max.unwrap!
    case data.get(entry.key)
      some(old) if not newer?(entry, old) -> nil
      _ -> data = data.put(entry.key, entry)
    end
  end

  state.with(data: data, clock: clock)
end

def newer?(entry: Entry, old: Entry) -> Bool
  entry.stamp > old.stamp or (entry.stamp == old.stamp and entry.node.compare(old.node) > 0)
end

# The HTTP API, when `HTTP_PORT` is set; what to print of it.
def serve(kv: Kv) -> String
  port = env("HTTP_PORT", "")
  return "" if port.empty?

  app = HTTP.app(->(request) { route(kv, request) }, max_body_bytes: MAX_VALUE_BYTES)
  case HTTP.serve(env("HTTP_HOST", "127.0.0.1"), port.to_i.unwrap_or(0), app)
    ok(server) -> ", http on #{HTTP.local_port(server)}"
    error(e) ->
      IO.warn("#{kv.me}: no HTTP API: #{e.message}")
      ""
  end
end

def route(kv: Kv, request: HTTP.Request) -> Result[HTTP.Response]
  path = request.path
  return ok(refused("GET")) if (path == "/kv" or path == "/members") and request.method != "GET"
  return ok(listed(keys(kv))) if path == "/kv"
  return ok(listed(ok(members(kv)))) if path == "/members"
  return ok(reply(404, "", "")) if not path.start_with?("/kv/")

  case key_of(path)
    ok(key) -> ok(on_key(kv, request, key))
    error(_) -> ok(reply(400, "a key is 1024 bytes at most, with no spaces, control characters or /\n", "text/plain"))
  end
end

def listed(names: Result[List[String]]) -> HTTP.Response
  case names
    ok(list) -> reply(200, JSON.encode(list), "application/json")
    error(_) -> reply(503, "", "")
  end
end

def on_key(kv: Kv, request: HTTP.Request, key: String) -> HTTP.Response
  case request.method
    "GET" -> found(read(kv, key))
    "PUT" ->
      case HTTP.text(request.body, request.headers)
        ok(value) if value?(value) -> stored(write(kv, key, value, false))
        ok(_) -> reply(400, "a value is one line of text, not empty\n", "text/plain")
        error(_) -> reply(400, "the value is not UTF-8 text\n", "text/plain")
      end

    "DELETE" -> stored(write(kv, key, "", true))
    _ -> refused("GET, PUT, DELETE")
  end
end

def refused(allow: String) -> HTTP.Response
  HTTP.Response(status: 405, headers: [HTTP.Header(name: "Allow", value: allow)], body: "".bytes)
end

# The key of `/kv/KEY`, percent-decoded, so that HTTP and the commands name the same keys.
def key_of(path: String) -> Result[String]
  key = try URI.decode_uri_component(path.slice(4, path.length - 4))
  return error("not a key") if not key?(key)

  ok(key)
end

def found(value: Result[Optional[String]]) -> HTTP.Response
  case value
    ok(some(text)) -> reply(200, text, "text/plain; charset=utf-8")
    ok(none) -> reply(404, "", "")
    error(_) -> reply(503, "", "")
  end
end

def stored(done: Result[Void]) -> HTTP.Response
  case done
    ok(_) -> reply(204, "", "")
    error(e) if e.kind == "kv.too_large" -> reply(413, "", "")
    error(_) -> reply(503, "", "")
  end
end

def reply(status: Int, body: String, type: String) -> HTTP.Response
  headers: List[HTTP.Header] = []
  if not type.empty?
    headers = [HTTP.Header(name: "Content-Type", value: type)]
  end

  HTTP.Response(status: status, headers: headers, body: body.bytes)
end
