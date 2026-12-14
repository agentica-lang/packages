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
## are not this machine, for a network that you trust; there is no TLS yet), `MEMBERS` (3, how many nodes the group
## has), `DATA_DIR` (`data`: the log, the vote and the snapshot of this node are in the folder `DATA_DIR/NODE_NAME`) and
## `SNAPSHOT_EVERY` (1000: how many commands pass between two snapshots of the state).
##
## A demo: there is no TLS between the nodes and the HTTP API has no authentication.
##
## The members of a group are fixed in this version, so each node waits until it has linked with the other `MEMBERS - 1`
## and starts the group with the sorted names of all of them: every node gets the same list. Start exactly `MEMBERS`
## nodes: a node that finds another number, or whose peers change while it forms the group, does not start, but an
## extra node that comes later can still break the nodes that are running. The log is on disk, so a node that stops and
## starts again, with the same name and the same `DATA_DIR`, comes back with its vote and its log; a node that comes
## back with a new name or an empty folder is a member that forgot what it promised, which the group cannot take.
##
## `docker-compose.yml` runs three of them, and `smoke.sh` tries the group on that stack.

import Cluster from "pkg/cluster/cluster"
import HTTP from "std/http"
import Logger from "std/logger"
import URI from "std/uri"
import Disk from "../../src/disk"
import Net from "../../src/net"
import Raft from "../../src/raft"

def main() -> Void
  case run()
    ok(_) -> nil
    error(e) ->
      IO.warn("kv: #{e.message}")
      System.exit(1)
  end
end

private

# The version of the machine of this program: a program that changes what a command does raises it, and keeps the old
# rules for the lower versions, which `apply` gets as its last argument (see the page on machine versions).
VERSION = 1
DEFAULT_COOKIE = "an-example-cookie-of-16-bytes-or-more"
WARN_MS = 5_000
SIGNAL_WAIT_MS = 3_600_000
TICK_MS = 50
MEET_MS = 60_000
POLL_MS = 100
MAX_KEY_BYTES = 256
CLUSTER_PORT_DEFAULT = 7000
SNAPSHOT_EVERY_DEFAULT = 1_000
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

# What a snapshot holds: `Term` takes a struct, not a map.
struct Dump
  data: Data
end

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
  data_dir: String
  snapshot_every: Int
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

# A variable that is set must be a number: a typo is an error, not the default.
def env_int(name: String, default: Int) -> Result[Int]
  text = env(name, "")
  return ok(default) if text.empty?

  case text.to_i
    ok(number) -> ok(number)
    error(_) -> error("#{name} is #{text}, which is not an integer")
  end
end

def read_settings() -> Result[Settings]
  host = System.hostname().unwrap_or(env("HOSTNAME", "kv")).downcase
  settings = Settings(
    name: env("NODE_NAME", "node-#{host}"),
    cookie: env("CLUSTER_COOKIE", DEFAULT_COOKIE),
    host: env("NODE_HOST", "0.0.0.0"),
    port: try env_int("NODE_PORT", CLUSTER_PORT_DEFAULT),
    http_port: try env_int("HTTP_PORT", HTTP_PORT_DEFAULT),
    discover: env("DISCOVER", ""),
    discover_ms: try env_int("DISCOVER_MS", 1000),
    insecure: env("INSECURE", "") == "1",
    members: try env_int("MEMBERS", 3),
    data_dir: env("DATA_DIR", "data"),
    snapshot_every: try env_int("SNAPSHOT_EVERY", SNAPSHOT_EVERY_DEFAULT),
  )

  return error("MEMBERS is #{settings.members}, and a group has at least 1 member") if settings.members < 1

  ok(settings)
end

def empty() -> Data = {}

# The state machine is a map. It must be deterministic and never crash: a command that does not decode is the one
# thing a client cannot make, so it changes nothing.
def apply(data: Data, command: Bytes, _version: Int) -> Raft.Applied[Data]
  case Term.decode(command, Op)
    ok(Op.Put(key, value)) -> Raft.Applied(state: data.put(key, value), reply: "".bytes)
    ok(Op.Delete(key)) -> Raft.Applied(state: data.delete(key), reply: "".bytes)
    error(_) -> Raft.Applied(state: data, reply: "".bytes)
  end
end

# The snapshot of a map is its `Term` bytes, which every replica reads back as the same map.
def snapshot(data: Data, _version: Int) -> Bytes = Term.encode(Dump(data: data)).unwrap!

def restore(bytes: Bytes, _version: Int) -> Result[Data]
  dump = try Term.decode(bytes, Dump)
  Logger.info("restored a snapshot", {"keys": "#{dump.data.size}"})
  ok(dump.data)
end

# The names of the members are the names of the nodes, which discovery finds, so the group starts once the links are
# there.
def run() -> Result[Void]
  settings = try read_settings()
  if settings.cookie == DEFAULT_COOKIE
    Logger.warning("the cookie is the example one, which is published: set CLUSTER_COOKIE", {"node": settings.name})
  end

  serve(settings)
end

def serve(settings: Settings) -> Result[Void]
  signals = try System.subscribe([System.Signal.Term, System.Signal.Int])
  # Opened first, so a folder that is locked or that cannot be written fails before the node touches its peers. The
  # folder is made with no fsync of its parent: enough for a kill and a start, not for a power loss.
  disk = try Disk.storage("#{settings.data_dir}/#{settings.name}")
  node = try Cluster.start(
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

  peers = try meet(node, settings)
  names = [settings.name].concat(peers).sort
  net = try Net.start(node, peers)
  member = try Raft.start(
    Raft.Config(members: names, snapshot_every: settings.snapshot_every),
    Raft.Machine(init: &empty, apply: &apply, snapshot: &snapshot, restore: &restore, version: VERSION),
    Net.transport(net, "raft"),
    disk,
    Raft.Ticks.Every(TICK_MS),
  )

  kv = Node(name: settings.name, member: member)
  server = try HTTP.serve(settings.host, settings.http_port, HTTP.app(->(request) { route(kv, request) }))
  Logger.info("serving", {"node": settings.name, "members": names.join(","), "http": "#{HTTP.local_port(server)}"})
  waiting = true
  while waiting
    waiting = not signals.recv(SIGNAL_WAIT_MS).ok?
  end

  HTTP.shutdown(server, STOP_MS)
  _ = Raft.stop(member)
  Net.stop(net)
  _ = Cluster.stop(node, STOP_MS)
  ok()
end

# Waits until discovery has linked the other nodes, and gives their names. The group is the nodes that are linked, so
# they must stay the same for one lookup of discovery: a stray node that is found in that time stops this one, instead
# of two nodes starting with different groups.
def meet(node: Cluster.Node, settings: Settings) -> Result[List[String]]
  peers = try find_peers(node, settings)
  try hold(node, settings, peers)
  ok(peers)
end

def find_peers(node: Cluster.Node, settings: Settings) -> Result[List[String]]
  started = Time.monotonic_ms()
  warned = false
  while Time.monotonic_ms() - started < MEET_MS
    peers = Cluster.nodes(node).sort
    if peers.size > settings.members - 1
      return error("#{peers.size + 1} nodes are linked (#{peers.join(",")}), and MEMBERS is #{settings.members}")
    end

    return ok(peers) if peers.size == settings.members - 1

    if not warned and Time.monotonic_ms() - started >= WARN_MS
      warned = true
      Logger.warning("still waiting for the other nodes: #{sight(node, settings, peers)}")
    end

    Task.sleep(POLL_MS)
  end

  error("did not find #{settings.members - 1} peers in #{MEET_MS} ms: #{sight(node, settings, Cluster.nodes(node))}")
end

def hold(node: Cluster.Node, settings: Settings, peers: List[String]) -> Result[Void]
  deadline = Time.monotonic_ms() + settings.discover_ms
  while Time.monotonic_ms() < deadline
    seen = Cluster.nodes(node).sort
    if seen != peers
      return error("the peers changed from #{peers.join(",")} to #{seen.join(",")} while the group formed")
    end

    Task.sleep(POLL_MS)
  end

  ok()
end

# What this node sees, to tell an operator why a group does not form: a name that two nodes share, or a cookie that
# differs, shows as handshakes that were refused.
def sight(node: Cluster.Node, settings: Settings, peers: List[String]) -> String
  refused = Cluster.refused(node)
  "node #{settings.name} sees peers [#{peers.join(",")}] of #{settings.members} members, #{refused} handshakes refused"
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
