import Cluster from "../src/cluster"
import RawPeer from "raw_peer"
import Types from "../src/types"

private

READ_MS = 2000
POLL_MS = 10
# Long enough that no ping comes between the frames of the test.
HEARTBEAT_MS = 60_000
SEND_MS = 30_000
# A send that took no frame further for this long waits on a full socket, in the middle of a frame.
STUCK_MS = 300
MAX_FRAMES = 200
SENT = "sent"

struct Flood
  node: Cluster.Node
  body: Bytes
  counts: ATS[String, Int]
end

struct Late
  node: Cluster.Node
end

def node() -> Cluster.Node
  Cluster.start(Cluster.Options(name: "alpha", cookie: RawPeer.COOKIE, heartbeat_ms: HEARTBEAT_MS)).unwrap!
end

def big_body() -> Bytes
  chunk = Bytes.from_list((1..1000).map { |_| 7 }).unwrap!
  Bytes.concat((1..1000).map { |_| chunk })
end

# What a test did, and then the node stopped whatever happened, and no task is left.
def finished(before: Int, alpha: Cluster.Node, outcome: Result[Void]) -> Result[Void]
  _ = Cluster.stop(alpha, 1000)
  deadline = Time.monotonic_ms() + READ_MS
  while Task.pending_count() > before and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  try outcome
  Test.eq(Task.pending_count(), before)
end

def flood(args: Flood) -> Result[Void]
  while true
    try Cluster.send(args.node, "raw", "jobs", args.body, SEND_MS)
    _ = args.counts.add(SENT, 1)
  end

  ok()
end

def late(args: Late) -> Result[Void] = Cluster.send(args.node, "raw", "jobs", "after".bytes, SEND_MS)

# Waits until the flood has written no frame for `STUCK_MS`: its last send waits for room in the socket.
def stuck(counts: ATS[String, Int]) -> Void
  last = -1
  since = Time.monotonic_ms()
  while Time.monotonic_ms() - since < STUCK_MS
    now = counts.get(SENT).unwrap_or(0)
    if now != last
      last = now
      since = Time.monotonic_ms()
    end

    Task.sleep(POLL_MS)
  end
end

# How many mails the peer reads before the mail `after`, or why it could not.
def read_until_after(socket: TCP.Socket) -> Result[Int]
  mails = 0
  for _ in 1..MAX_FRAMES
    case try RawPeer.read_frame(socket)
      Types.Message.Mail(_, body) if body == "after".bytes -> return ok(mails)
      Types.Message.Mail(_, _) -> mails += 1
      _ -> nil
    end
  end

  error("no mail after")
end

# A send whose task is cancelled while it writes a frame must leave the link whole: either the frame is written to its
# end (what the runtime does: it finishes a write whose task is cancelled), or the link closes. A mail of another task
# after it is read as the frame that it is, or not at all. The cancelled frame arrives whole, one more than the flood
# counted, which also shows that the cancel came in the middle of its write and not between two sends.
def cancelled_mid_frame(alpha: Cluster.Node) -> Result[Void]
  peer = try RawPeer.connect(Cluster.port(alpha), "raw")
  counts: ATS[String, Int] = ATS.new()
  sending = Task.spawn(&flood, Flood(node: alpha, body: big_body(), counts: counts))
  stuck(counts)
  Task.cancel(sending)
  after = Task.spawn(&late, Late(node: alpha))
  read = read_until_after(peer)
  sent_after = Task.await(after)
  TCP.close(peer)
  case read
    ok(mails) ->
      try Test.assert(sent_after.ok?, "the peer read the mail after, and its send failed")
      Test.eq(mails, counts.get(SENT).unwrap_or(0) + 1)
    error(e) ->
      linked = Cluster.nodes(alpha)
      Test.assert(not sent_after.ok? and linked.empty?, "the peer could not read (#{e.kind}), peers #{linked}")
  end
end

def test_a_send_cancelled_in_the_middle_of_a_frame_leaves_no_broken_frame_on_the_link() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, alpha, cancelled_mid_frame(alpha))
end
