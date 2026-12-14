## Nodes of `cluster` on 127.0.0.1 (port 0) in one program, with a raft member on each, for the tests of the transport.
## The ticks are manual and the network is real: a test gives ticks only where a test of the group needs time to pass,
## and waits for a condition, with a deadline, where a message has to cross a socket.

import Cluster from "pkg/cluster/cluster"
import Group from "group"
import Memstore from "../src/adapters/memstore"
import Net from "../src/adapters/net"
import Raft from "../src/raft"

COOKIE = "a-random-secret-of-16-bytes-or-more"
WAIT_MS = 20_000
POLL_MS = 2

## A node of the cluster, the transport on it for `peers`, and the member of the group that is its `name`.
struct Site
  name: String
  node: Cluster.Node
  net: Net.Net
  member: Raft.Ref[List[Int]]
end

## The sites that run, the log of each node by name (which outlives it) and the one clock that gives the ticks. Every
## member asks for a snapshot after `every` commands, and every node has frames of `frame_bytes`.
struct Sites
  names: List[String]
  every: Int
  frame_bytes: Int
  clock: Raft.Manual
  stores: Map[String, Memstore.Store]
  running: Map[String, Site]
end

## Calls `check` until it holds, for at most `ms`.
def eventually(what: String, check: Fn[Result[Bool]], ms: Int = WAIT_MS) -> Result[Void]
  deadline = Time.monotonic_ms() + ms
  while Time.monotonic_ms() < deadline
    done = try check.call()
    return ok() if done

    Task.sleep(POLL_MS)
  end

  error("gave up waiting for #{what}")
end

def kind_of[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> e.kind
  end
end

## A node that listens on a port of 127.0.0.1.
def node(name: String, max_frame_bytes: Int = Cluster.MAX_FRAME_BYTES) -> Result[Cluster.Node]
  Cluster.start(Cluster.Options(name: name, cookie: COOKIE, max_frame_bytes: max_frame_bytes))
end

## Waits until the tasks that the test started are gone.
def quiet(before: Int) -> Result[Void] = eventually("no task left", -> { ok(Task.pending_count() == before) })

def link(from: Cluster.Node, to: Cluster.Node) -> Result[Void]
  try Cluster.connect(from, "127.0.0.1:#{Cluster.port(to)}")
  ok()
end

## Sites for the members `names`, none running.
def new(names: List[String], every: Int = 4_096, frame_bytes: Int = Cluster.MAX_FRAME_BYTES) -> Sites
  stores: Map[String, Memstore.Store] = {}
  for name in names
    stores = stores.put(name, Memstore.new())
  end

  Sites(names: names, every: every, frame_bytes: frame_bytes, clock: Raft.manual(), stores: stores, running: {})
end

## Starts the node and the member `name`, on the log it had, and links its node to the nodes that run.
def boot(sites: Sites, name: String) -> Result[Sites]
  node = try node(name, sites.frame_bytes)
  net = try Net.start(node, sites.names)
  member = try Raft.start(
    Raft.Config(members: sites.names, snapshot_every: sites.every),
    Group.machine(),
    Net.transport(net, "raft"),
    Memstore.storage(sites.stores[name]),
    sites.clock.ticks,
  )

  for other in sites.running.keys
    try link(node, sites.running[other].node)
  end

  ok(sites.with(running: sites.running.put(name, Site(name: name, node: node, net: net, member: member))))
end

## The sites of all the members, running.
def start(names: List[String], every: Int = 4_096, frame_bytes: Int = Cluster.MAX_FRAME_BYTES) -> Result[Sites]
  sites = new(names, every, frame_bytes)
  for name in names
    sites = try boot(sites, name)
  end

  ok(sites)
end

## Stops the member, the transport and the node of `name`: the node goes away for the others.
def kill(sites: Sites, name: String) -> Result[Sites]
  site = sites.running[name]
  try Raft.stop(site.member)
  Net.stop(site.net)
  try Cluster.stop(site.node, 5_000)
  ok(sites.with(running: sites.running.delete(name)))
end

## Stops what runs.
def finish(sites: Sites) -> Result[Void]
  for name in sites.running.keys
    _ = try kill(sites, name)
  end

  ok()
end

def running(sites: Sites) -> List[String] = sites.names.select(->(name: String) { sites.running.has_key?(name) })

## The leader that every member that runs follows, once there is one.
def leader(sites: Sites) -> Result[Optional[String]]
  known: List[Optional[String]] = []
  for name in running(sites)
    known = known.push(try Raft.leader(sites.running[name].member))
  end

  first = known[0]
  if (
    first.some? and
    sites.running.has_key?(first.unwrap!) and
    known.all?(->(other: Optional[String]) { other == first })
  )
    ok(first)
  else
    ok(none)
  end
end

## Gives a tick and waits a moment for the messages that it caused, until the members agree on a leader other than
## `old`, and gives it.
def elect(sites: Sites, old: Optional[String] = none) -> Result[String]
  deadline = Time.monotonic_ms() + WAIT_MS
  while Time.monotonic_ms() < deadline
    case try leader(sites)
      some(name) -> return ok(name) if some(name) != old
      none -> nil
    end

    try sites.clock.advance.call(1)
    Task.sleep(POLL_MS)
  end

  error("no leader after #{WAIT_MS} ms")
end

def numbers(sites: Sites, name: String) -> Result[List[Int]]
  Raft.local_query(sites.running[name].member, ->(state: List[Int]) { state })
end

## Gives `number` to the member `name` and gives the sum that the group answers.
def add(sites: Sites, name: String, number: Int) -> Result[Int]
  ok(Group.sum_of(try Raft.command(sites.running[name].member, Group.command(number))))
end

## Gives ticks, which carry the commit index in the heartbeats, until the members that run all applied `want`.
def converge(sites: Sites, want: List[Int]) -> Result[Void]
  eventually(
    "the members to apply #{want}",
    -> {
      try sites.clock.advance.call(1)
      done = true
      for name in running(sites)
        done = done and try numbers(sites, name) == want
      end

      ok(done)
    },
  )
end
