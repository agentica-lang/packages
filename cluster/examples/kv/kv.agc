## A distributed key-value store on the cluster: each node keeps the whole map, applies a write and sends it to every
## peer, and sends its whole map to each peer that comes up, so a node that joins (or comes back) gets the keys written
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

MAILBOX = "kv"
MAX_VALUE_BYTES = 65_536
CALL_MS = 5000
HEARTBEAT_MS = 500

# A value, or a deletion when `deleted`, with what orders it against other writes of its key.
struct Entry
  key: String
  value: String
  deleted: Bool
  stamp: Int
  node: String
end

# What a node sends a peer: one write, or all its entries when the peer comes up.
struct Sync
  entries: List[Entry]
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
  Write(String, String, Bool, Channel[Bool])
  Read(String, Channel[Optional[String]])
  Keys(Channel[List[String]])
end

struct Kv
  node: Cluster.Node
  me: String
  store: Address[Msg]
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

  case Cluster.start(options)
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
  _ = Cluster.watch(node, store.address, ->(event) { Msg.Event(event) })
  _ = Cluster.register(node, MAILBOX, store.address, ->(delivery) { Msg.Mail(delivery) })
  http = serve(kv)
  puts("* #{name} listens on #{Cluster.port(node)}#{http}")
  join(node)
  commands(kv)
  case Cluster.leave(node)
    ok(_) -> nil
    error(e) -> IO.warn("#{name}: the leave failed: #{e.message}")
  end
end

def join(node: Cluster.Node) -> Void
  seed = env("JOIN", "")
  return if seed.empty?

  case Cluster.join(node, seed)
    ok(peers) -> puts("* joined, linked to #{peers.join(", ")}")
    error(e) -> IO.warn("the join failed: #{e.message}")
  end
end

# The commands of stdin, until its end.
def commands(kv: Kv) -> Void
  while true
    case IO.gets()
      ok(line) -> puts(command(kv, line.strip))
      error(_) -> return
    end
  end
end

def command(kv: Kv, line: String) -> String
  words = line.split(" ").select { |word| not word.empty? }
  return "" if words.empty?

  n = words.size
  case words[0]
    "set" if n >= 3 -> answer(write(kv, words[1], words.drop(2).join(" "), false), "ok")
    "del" if n == 2 -> answer(write(kv, words[1], "", true), "ok")
    "get" if n == 2 -> read(kv, words[1]).unwrap_or("(nil)")
    "keys" if n == 1 -> keys(kv).join(" ")
    "members" if n == 1 -> members(kv).join(" ")
    _ -> "usage: set KEY VALUE | get KEY | del KEY | keys | members"
  end
end

def answer(done: Bool, text: String) -> String
  return text if done

  "error: the store did not answer"
end

def write(kv: Kv, key: String, value: String, deleted: Bool) -> Bool
  done = Actor.call(kv.store, CALL_MS) do |reply| Msg.Write(key, value, deleted, reply) end

  done.unwrap_or(false)
end

def read(kv: Kv, key: String) -> Optional[String]
  found = Actor.call(kv.store, CALL_MS) do |reply| Msg.Read(key, reply) end

  found.unwrap_or(none)
end

def keys(kv: Kv) -> List[String]
  live = Actor.call(kv.store, CALL_MS) do |reply| Msg.Keys(reply) end

  live.unwrap_or([])
end

def members(kv: Kv) -> List[String] = ([kv.me] + Cluster.nodes(kv.node)).sort

def handle(state: State, msg: Msg) -> Actor.Step[State]
  case msg
    Msg.Write(key, value, deleted, reply) ->
      stamp = [Time.now_ms(), state.clock + 1].max.unwrap!
      entry = Entry(key: key, value: value, deleted: deleted, stamp: stamp, node: state.me)
      next = merge(state, [entry])
      for peer in Cluster.nodes(state.node)
        send(state, peer, [entry])
      end

      _ = Actor.reply(reply, true)
      Actor.continue(next)
    Msg.Read(key, reply) ->
      _ = Actor.reply(reply, value_of(state, key))
      Actor.continue(state)
    Msg.Keys(reply) ->
      live = state.data.values.select { |entry| not entry.deleted }.map { |entry| entry.key }
      _ = Actor.reply(reply, live.sort)
      Actor.continue(state)
    Msg.Mail(delivery) ->
      case Term.decode(delivery.body, Sync)
        ok(sync) -> Actor.continue(merge(state, sync.entries))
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
      send(state, peer, state.data.values)
    Cluster.Event.NodeLeft(peer) -> puts("* #{peer} left")
    Cluster.Event.NodeDown(peer) -> puts("* #{peer} is down")
  end

  state
end

def send(state: State, peer: String, entries: List[Entry]) -> Void
  return if entries.empty?

  body = Term.encode(Sync(entries: entries)).unwrap!
  case Cluster.send(state.node, peer, MAILBOX, body)
    ok(_) -> nil
    error(e) -> IO.warn("#{state.me}: the sync to #{peer} failed: #{e.message}")
  end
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
  key = key_of(request.path)
  case request.method
    "GET" if request.path == "/kv" -> ok(reply(200, JSON.encode(keys(kv)), "application/json"))
    "GET" if request.path == "/members" -> ok(reply(200, JSON.encode(members(kv)), "application/json"))
    "GET" if not key.empty? -> ok(found(read(kv, key)))
    "PUT" if not key.empty? ->
      value = try HTTP.text(request.body, request.headers)
      ok(stored(write(kv, key, value, false)))
    "DELETE" if not key.empty? -> ok(stored(write(kv, key, "", true)))
    _ -> ok(reply(404, "", ""))
  end
end

def key_of(path: String) -> String
  return "" if not path.start_with?("/kv/")

  path.slice(4, path.length - 4)
end

def found(value: Optional[String]) -> HTTP.Response
  case value
    some(text) -> reply(200, text, "text/plain; charset=utf-8")
    none -> reply(404, "", "")
  end
end

def stored(done: Bool) -> HTTP.Response
  return reply(204, "", "") if done

  reply(503, "", "")
end

def reply(status: Int, body: String, type: String) -> HTTP.Response
  headers: List[HTTP.Header] = []
  if not type.empty?
    headers = [HTTP.Header(name: "Content-Type", value: type)]
  end

  HTTP.Response(status: status, headers: headers, body: body.bytes)
end
