import Cluster from "../src/cluster"

private

COOKIE = "the-cookie-of-the-cluster"
RETRY_MS = 50
WAIT_MS = 2000
POLL_MS = 10

def node(name: String, cookie: String, peers: List[String]) -> Cluster.Node
  options = Cluster.Options(
    name: name,
    cookie: cookie,
    peers: peers,
    reconnect_ms: RETRY_MS,
    reconnect_max_ms: 4 * RETRY_MS,
  )

  Cluster.start(options).unwrap!
end

# The node stops while it waits to dial a peer that is down: nothing is left running.
def stop_during_a_wait() -> Result[Void]
  before = Task.pending_count()
  beta = node("beta", COOKIE, [])
  port = Cluster.port(beta)
  try Cluster.stop(beta, 1000)
  alpha = node("alpha", COOKIE, ["beta@127.0.0.1:#{port}"])
  Task.sleep(2 * RETRY_MS)
  try Cluster.stop(alpha, 1000)
  deadline = Time.monotonic_ms() + WAIT_MS
  while Task.pending_count() > before and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  Test.eq(Task.pending_count(), before)
end

def test_stopping_a_node_during_a_wait_leaves_no_task() -> Result[Void] = stop_during_a_wait()
