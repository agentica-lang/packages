import Env from "env"
import Methods from "../src/protocol/methods"
import Recorded from "../test/support/recorded"
import Frames from "../src/protocol/frames"
import Wire from "../src/protocol/wire"

# The bytes of the broker, read from a plain socket with the codec and nothing else: what the recordings of the fast
# tier (test/support/recorded.agc) are made of, and what the broker does before the tune, which the opening of
# the client
# relies on.
private

WAIT_MS = 5_000

def dial() -> Result[TCP.Socket]
  login = try Env.broker()
  socket = try TCP.connect(login.host, login.port, WAIT_MS)
  try TCP.send_bytes(socket, Wire.protocol_header(), WAIT_MS)
  ok(socket)
end

def read_exact(socket: TCP.Socket, count: Int) -> Result[Bytes]
  parts: List[Bytes] = []
  have = 0
  while have < count
    got = try TCP.recv_bytes(socket, count - have, WAIT_MS)
    return error("the broker closed the connection after #{have} of #{count} bytes") if got.empty?

    parts = parts.push(got)
    have += got.size
  end

  ok(Bytes.concat(parts))
end

def read_method(socket: TCP.Socket) -> Result[Frames.Method]
  head = try read_exact(socket, Wire.HEAD_BYTES)
  rest = try Wire.rest_size(head, Frames.MAX_FRAME_MAX)
  frame = try Wire.decode(head + try read_exact(socket, rest), Frames.MAX_FRAME_MAX)
  Methods.decode(frame.payload)
end

# True when the broker ended the connection: a read gives no byte, or an error that is not a timeout (a reset). A
# broker that says nothing is not an end.
def ended?(socket: TCP.Socket) -> Bool
  case TCP.recv_bytes(socket, 1, WAIT_MS)
    ok(bytes) -> bytes.empty?
    error(e) -> not e.is_a?("net.timeout")
  end
end

def start_of(method: Frames.Method) -> Result[Frames.Start]
  case method
    Frames.Method.ConnectionStart(start) -> ok(start)
    _ -> error("the broker did not start with connection.start")
  end
end

# A start-ok with a password that is wrong, `padding` bytes of a property that the broker ignores, and, when asked, the
# capability that makes it say why the login failed.
def start_ok(padding: Int, tells_failure: Bool) -> Result[Frames.Method]
  login = try Env.broker()
  capabilities = {"authentication_failure_close": Frames.Value.Flag(true)}
  properties = {"product": Frames.Value.Text("amqp-it"), "padding": Frames.Value.Text("x" * padding)}
  if tells_failure
    properties = properties.put("capabilities", Frames.Value.Table(capabilities))
  end

  nul = Bytes.from_list([0]).unwrap!
  response = Bytes.concat([nul, login.user.bytes, nul, Env.unique("wrong").bytes])
  ok(
    Frames.Method.ConnectionStartOk(
      Frames.StartOk(properties: properties, mechanism: "PLAIN", response: response, locale: "en_US"),
    ),
  )
end

# What a broker sends in `connection.start` and does not change from run to run: not the name of the cluster (it has
# the id of the container) and not the order of the mechanisms (RabbitMQ lists them in the order of a hash that
# changes).
def stable(start: Frames.Start) -> Frames.Start
  mechanisms = String.from_bytes(start.mechanisms).unwrap!.split(" ").sort().join(" ")
  start.with(properties: start.properties.delete("cluster_name"), mechanisms: mechanisms.bytes)
end

def test_the_broker_still_sends_the_connection_start_that_was_recorded() -> Result[Void]
  socket = try dial()
  live = try start_of(try read_method(socket))
  TCP.close(socket)
  Test.eq(stable(live), stable(try start_of(Recorded.start())))
end

def test_a_broker_that_is_not_told_to_explain_closes_the_socket_after_a_wrong_login() -> Result[Void]
  socket = try dial()
  _ = try read_method(socket)
  try TCP.send_bytes(socket, try Methods.frame(0, try start_ok(0, false), Frames.MIN_FRAME_MAX), WAIT_MS)
  closed = ended?(socket)
  TCP.close(socket)
  Test.assert(closed, "the broker answered a login that it refused")
end

# 4096 bytes is the least frame that the specification makes a peer read before the tune.
def test_a_start_ok_of_4096_bytes_is_read_and_its_wrong_login_is_told() -> Result[Void]
  socket = try dial()
  _ = try read_method(socket)
  base = try Methods.frame(0, try start_ok(0, true), Frames.MIN_FRAME_MAX)
  frame = try Methods.frame(0, try start_ok(Frames.MIN_FRAME_MAX - base.size, true), Frames.MIN_FRAME_MAX)
  try Test.eq(frame.size, Frames.MIN_FRAME_MAX)
  try TCP.send_bytes(socket, frame, WAIT_MS)
  answer = try read_method(socket)
  TCP.close(socket)
  Test.eq(answer, Recorded.close_refused())
end
