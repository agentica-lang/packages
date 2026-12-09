import Cluster from "../src/cluster"
import Handshake from "../src/handshake"
import RawPeer from "raw_peer"
import Types from "../src/types"
import Wire from "../src/wire"

private

READ_MS = 2000
POLL_MS = 10
BODY_BYTES = 1000
SMALL_LIMIT = 300
FRAMES_TO_MAIL = 8

# A hello with a frame limit under the least one, which the encoder of the package refuses to write.
struct LowHello
  node: String
  nonce: Bytes
  max_frame_bytes: Int
end

def kind_of(result: Result[Void]) -> String
  case result
    ok(_) -> ""
    error(e) -> e.kind
  end
end

def node() -> Cluster.Node = Cluster.start(Cluster.Options(name: "alpha", cookie: RawPeer.COOKIE)).unwrap!

def body() -> Bytes = Bytes.from_list((1..BODY_BYTES).map { |_| 7 }).unwrap!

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

def linked(alpha: Cluster.Node, name: String) -> Result[Void]
  deadline = Time.monotonic_ms() + READ_MS
  while not Cluster.nodes(alpha).include?(name) and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  Test.eq(Cluster.nodes(alpha), [name])
end

# The next mail on the socket: the node writes its address and its heartbeat frames too.
def next_mail(socket: TCP.Socket) -> Result[Types.Message]
  for _ in 1..FRAMES_TO_MAIL
    message = try RawPeer.read_frame(socket)
    case message
      Types.Message.Mail(_, _) -> return ok(message)
      _ -> nil
    end
  end

  error("no mail came")
end

def mail_to_old_client(alpha: Cluster.Node) -> Result[Void]
  socket = try RawPeer.shake(Cluster.port(alpha), "old")
  try linked(alpha, "old")
  try Cluster.send(alpha, "old", "jobs", body())
  got = next_mail(socket)
  TCP.close(socket)
  Test.eq(try got, Types.Message.Mail("jobs", body()))
end

def mail_to_small_client(alpha: Cluster.Node) -> Result[Void]
  socket = try RawPeer.shake(Cluster.port(alpha), "small", some(SMALL_LIMIT))
  try linked(alpha, "small")
  sent = Cluster.send(alpha, "small", "jobs", body())
  try Cluster.send(alpha, "small", "jobs", "hi".bytes)
  got = next_mail(socket)
  TCP.close(socket)
  try Test.eq(kind_of(sent), Types.TOO_LARGE)
  Test.eq(try got, Types.Message.Mail("jobs", "hi".bytes))
end

def low_limit_refused(alpha: Cluster.Node) -> Result[Void]
  socket = try TCP.connect("127.0.0.1", Cluster.port(alpha), READ_MS)
  hello = LowHello(node: "low", nonce: Handshake.fresh_nonce(), max_frame_bytes: 100)
  payload = Bytes.from_list([1]).unwrap! + try Term.encode(hello)
  frame = Bytes.from_list([0, 0, 0, payload.size]).unwrap! + payload
  try TCP.send_bytes(socket, Wire.preamble() + frame, READ_MS)
  said = RawPeer.read_exact(socket, 6)
  more = TCP.recv_bytes(socket, 1, READ_MS)
  TCP.close(socket)
  try Test.eq(try said, Wire.preamble())
  Test.eq(more, ok("".bytes))
end

# A server as a node before 0.6.0 is: its welcome says no limit. It reads the first mail that the node sends.
def old_server(listener: TCP.Listener) -> Result[Types.Message]
  socket = try TCP.accept(listener, READ_MS)
  try Wire.check_preamble(try RawPeer.read_exact(socket, 6))
  case try RawPeer.read_frame(socket)
    Types.Message.Hello(client, nonce, _) ->
      session = try Handshake.session(client, "old", nonce, Handshake.fresh_nonce())
      try TCP.send_bytes(
        socket,
        Wire.preamble() + try Wire.encode(Handshake.challenge(RawPeer.COOKIE.bytes, session)),
        READ_MS,
      )

      _ = try RawPeer.read_frame(socket)
      try RawPeer.write(socket, Types.Message.Welcome(none))
      try RawPeer.write(socket, Types.Message.Pong)
      got = next_mail(socket)
      TCP.close(socket)
      got
    _ -> error("no hello came")
  end
end

def mail_to_old_server(alpha: Cluster.Node) -> Result[Void]
  listener = try TCP.listen("127.0.0.1", 0)
  server = Task.spawn(&old_server, listener)
  name = try Cluster.connect(alpha, "127.0.0.1:#{TCP.local_port(listener)}")
  try Cluster.send(alpha, "old", "jobs", body())
  got = Task.await(server)
  TCP.close_listener(listener)
  try Test.eq(name, "old")
  Test.eq(try got, Types.Message.Mail("jobs", body()))
end

def test_a_client_before_0_6_0_says_no_limit_and_gets_the_limit_of_the_node() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, alpha, mail_to_old_client(alpha))
end

def test_a_server_before_0_6_0_says_no_limit_and_gets_the_limit_of_the_node() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, alpha, mail_to_old_server(alpha))
end

def test_a_peer_with_a_smaller_limit_is_sent_nothing_over_it_and_the_link_stays() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, alpha, mail_to_small_client(alpha))
end

def test_a_hello_with_a_limit_under_the_least_is_closed_after_the_preamble() -> Result[Void]
  before = Task.pending_count()
  alpha = node()
  finished(before, alpha, low_limit_refused(alpha))
end
