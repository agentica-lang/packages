## A replicated key-value store: one node of a group of Raft members over `cluster`, with a small HTTP API.
##
##   PUT /kv/KEY       the body is the value; 204 once the group has committed it
##   GET /kv/KEY       the value (200), or 404; a linearizable read
##   DELETE /kv/KEY    204, also when there was no such key
##   GET /status       JSON: node, role, term, leader, commit and applied
##
## Every node answers every call: a follower forwards a write or a read to the leader. Set by environment variables:
## `NODE_NAME` (default `node-` and the host name, so the replicas of a service have a name each), `CLUSTER_COOKIE`,
## `NODE_HOST` (0.0.0.0), `NODE_PORT` (7000), `HTTP_PORT` (8080), `DISCOVER` (a `host:port` whose host answers with the
## address of each node, as a service name does), `DISCOVER_MS` (1000), `INSECURE` (`1`: plain TCP between hosts that
## are not this machine, for a network that you trust; there is no TLS yet) and `MEMBERS` (3, how many nodes the group
## has).
##
## The members of a group are fixed in this version, so each node waits until it has linked with the other `MEMBERS - 1`
## and starts the group with the sorted names of all of them: every node gets the same list. The log is in memory, so
## do not restart a node: it would come back empty, a member that forgot what it promised.
##
## `docker-compose.yml` runs three of them, and `smoke.sh` tries the group on that stack.

import Cluster from "pkg/cluster/cluster"
import HTTP from "std/http"
import Logger from "std/logger"
import URI from "std/uri"
import Memstore from "../../src/memstore"
import Net from "../../src/net"
import Raft from "../../src/raft"

def main() -> Void
  case serve(read_settings())
    ok(_) -> nil
    error(e) ->
      IO.warn("kv: #{e.message}")
      System.exit(1)
  end
end

private

TICK_MS = 50
MEET_MS = 60_000
POLL_MS = 100
MAX_KEY_BYTES = 256
CLUSTER_PORT_DEFAULT = 7000
HTTP_PORT_DEFAULT = 8080
STOP_MS = 5_000

# What each error of Raft is to a client. A kind that is not here is a bug of ours: 500.
STATUS_OF_KIND = {
  Raft.BUSY: 429,
  Raft.TOO_LARGE: 413,
  Raft.TIMEOUT: 504,
  Raft.UNKNOWN: 503,
  Raft.NOT_LEADER: 503,
  Raft.CLOSED: 503,
}

type Data = Map[String, String]

# A command of the state machine, as the log holds it.
enum Op
  Put(String, String)
  Delete(String)
end

struct Settings
  name: String
  cookie: String
  host: String
  port: Int
  http_port: Int
  discover: String
  discover_ms: Int
  insecure: Bool
  members: Int
end

struct Node
  name: String
  member: Raft.Ref[Data]
end

struct Report
  node: String
  role: String
  term: Int
  leader: Optional[String]
  commit: Int
  applied: Int
end

def env(name: String, default: String) -> String = System.env(name).unwrap_or(default)

def env_int(name: String, default: Int) -> Int = env(name, "").to_i.unwrap_or(default)

def read_settings() -> Settings
  host = System.hostname().unwrap_or(env("HOSTNAME", "kv")).downcase
  Settings(
    name: env("NODE_NAME", "node-#{host}"),
    cookie: env("CLUSTER_COOKIE", "an-example-cookie-of-16-bytes-or-more"),
    host: env("NODE_HOST", "0.0.0.0"),
    port: env_int("NODE_PORT", CLUSTER_PORT_DEFAULT),
    http_port: env_int("HTTP_PORT", HTTP_PORT_DEFAULT),
    discover: env("DISCOVER", ""),
    discover_ms: env_int("DISCOVER_MS", 1000),
    insecure: env("INSECURE", "") == "1",
    members: env_int("MEMBERS", 3),
  )
end

def empty() -> Data = {}

# The state machine is a map. It must be deterministic and never crash: a command that does not decode is the one
# thing a client cannot make, so it changes nothing.
def apply(data: Data, command: Bytes) -> Raft.Applied[Data]
  case Term.decode(command, Op)
    ok(Op.Put(key, value)) -> Raft.Applied(state: data.put(key, value), reply: "".bytes)
    ok(Op.Delete(key)) -> Raft.Applied(state: data.delete(key), reply: "".bytes)
    error(_) -> Raft.Applied(state: data, reply: "".bytes)
  end
end

# The names of the members are the names of the nodes, which discovery finds, so this node listens first and the group
# starts once the links are there: the order of the page of the package turned around. A link that is there before
# `Net` watches gets no `NodeUp`, so the leader reaches that peer with its next heartbeat (100 ms) instead of at once.
def serve(settings: Settings) -> Result[Void]
  signals = try System.subscribe([System.Signal.Term, System.Signal.Int])
  node = try Cluster.new(
    Cluster.Options(
      name: settings.name,
      cookie: settings.cookie,
      host: settings.host,
      port: settings.port,
      insecure_plaintext: settings.insecure,
      discover: settings.discover,
      discover_ms: settings.discover_ms,
    ),
  )

  try Cluster.listen(node)
  peers = try meet(node, settings)
  names = [settings.name].concat(peers).sort
  net = try Net.start(node, peers)
  member = try Raft.start(
    Raft.Config(members: names),
    Raft.Machine(init: &empty, apply: &apply),
    Net.transport(net, "raft"),
    Memstore.storage(Memstore.new()),
    Raft.Ticks.Every(TICK_MS),
  )

  kv = Node(name: settings.name, member: member)
  server = try HTTP.serve(settings.host, settings.http_port, HTTP.app(->(request) { route(kv, request) }))
  Logger.info("serving", {"node": settings.name, "members": names.join(","), "http": "#{HTTP.local_port(server)}"})
  _ = signals.recv(3_600_000_000)
  HTTP.shutdown(server, STOP_MS)
  _ = Raft.stop(member)
  Net.stop(net)
  _ = Cluster.stop(node, STOP_MS)
  ok()
end

# Waits until discovery has linked the other nodes, and gives their names.
def meet(node: Cluster.Node, settings: Settings) -> Result[List[String]]
  deadline = Time.monotonic_ms() + MEET_MS
  while Time.monotonic_ms() < deadline
    peers = Cluster.nodes(node).sort
    if peers.size > settings.members - 1
      return error("#{peers.size + 1} nodes are linked, and MEMBERS is #{settings.members}: the members are fixed")
    end

    return ok(peers) if peers.size == settings.members - 1

    Task.sleep(POLL_MS)
  end

  error("did not find #{settings.members - 1} peers in #{MEET_MS} ms")
end

def route(kv: Node, request: HTTP.Request) -> Result[HTTP.Response]
  return ok(on_status(kv, request)) if request.path == "/status"

  if request.path.start_with?("/kv/")
    key = URI.decode_uri_component(request.path.slice(4, request.path.length - 4))
    return ok(on_key(kv, request, key))
  end

  ok(reply(404, "no such path\n"))
end

def on_status(kv: Node, request: HTTP.Request) -> HTTP.Response
  return refused("GET") if request.method != "GET"

  case Raft.status(kv.member)
    ok(status) ->
      report = Report(
        node: kv.name,
        role: status.role.name.downcase,
        term: status.term,
        leader: status.leader,
        commit: status.commit,
        applied: status.applied,
      )

      reply(200, JSON.encode(report), "application/json")

    error(e) -> failed(e)
  end
end

def on_key(kv: Node, request: HTTP.Request, key: Result[String]) -> HTTP.Response
  case key
    ok(name) if valid?(name) -> on_valid_key(kv, request, name)
    _ -> reply(400, "a key is 1 to #{MAX_KEY_BYTES} bytes of UTF-8 text\n")
  end
end

def on_valid_key(kv: Node, request: HTTP.Request, key: String) -> HTTP.Response
  case request.method
    "GET" -> read(kv, key)
    "PUT" ->
      case HTTP.text(request.body, request.headers)
        ok(value) -> write(kv, Op.Put(key, value))
        error(_) -> reply(400, "the value is not UTF-8 text\n")
      end

    "DELETE" -> write(kv, Op.Delete(key))
    _ -> refused("GET, PUT, DELETE")
  end
end

def valid?(key: String) -> Bool = not key.empty? and key.bytes.size <= MAX_KEY_BYTES

# A linearizable read, which a follower asks the leader for.
def read(kv: Node, key: String) -> HTTP.Response
  case Raft.query(kv.member, ->(data: Data) { data.get(key) })
    ok(some(value)) -> reply(200, value)
    ok(none) -> reply(404, "no such key\n")
    error(e) -> failed(e)
  end
end

def write(kv: Node, op: Op) -> HTTP.Response
  case propose(kv, op)
    ok(_) -> reply(204, "")
    error(e) -> failed(e)
  end
end

def propose(kv: Node, op: Op) -> Result[Bytes]
  command = try Term.encode(op)
  Raft.command(kv.member, command)
end

# A command that failed with `raft.unknown` or `raft.timeout` may still be applied: the body says so, and a client
# that repeats it must know that a repeat of a PUT or a DELETE does no harm.
def failed(e: Error) -> HTTP.Response
  status = STATUS_OF_KIND.get(e.kind, 500)
  reply(status, "#{e.kind}: #{e.message}\n")
end

def refused(allow: String) -> HTTP.Response
  HTTP.Response(status: 405, headers: [HTTP.Header(name: "Allow", value: allow)], body: "".bytes)
end

def reply(status: Int, body: String, type: String = "text/plain; charset=utf-8") -> HTTP.Response
  HTTP.Response(status: status, headers: [HTTP.Header(name: "Content-Type", value: type)], body: body.bytes)
end
