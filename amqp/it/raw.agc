## To delete in phase 6: this hand-built `basic.publish` is replaced by the publish of the package.
## A publish on a plain socket, with the codec and the opening of the package and nothing else: the package has no
## publish before phase 6, and the cases of the queues that hold a message need one.

import Env from "env"
import Handshake from "../src/handshake"
import Methods from "../src/methods"
import Types from "../src/types"
import Wire from "../src/wire"

## Puts one message of `body` (under 256 bytes) in the queue `queue`, which must exist. It returns when the broker
## has answered the close that follows the publish, so the message has been read, not that the queue holds it yet.
def publish(queue: String, body: String) -> Result[Void]
  login = try Env.broker()
  socket = try TCP.connect(login.host, login.port, WAIT_MS)
  result = publish_on(socket, queue, body)
  TCP.close(socket)
  result
end

private

WAIT_MS = 5_000
BASIC_CLASS = 60
PUBLISH_METHOD = 40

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

def read_method(socket: TCP.Socket) -> Result[Types.Method]
  head = try read_exact(socket, Wire.HEAD_BYTES)
  rest = try Wire.rest_size(head, Types.MAX_FRAME_MAX)
  frame = try Wire.decode(head + try read_exact(socket, rest), Types.MAX_FRAME_MAX)
  Methods.decode(frame.payload)
end

def send_method(socket: TCP.Socket, channel: Int, method: Types.Method) -> Result[Void]
  TCP.send_bytes(socket, try Methods.frame(channel, method, Types.MAX_FRAME_MAX), WAIT_MS)
end

def open_connection(socket: TCP.Socket) -> Result[Void]
  login = try Env.broker()
  try TCP.send_bytes(socket, Wire.protocol_header(), WAIT_MS)
  state = try Handshake.begin(Handshake.Config(user: login.user, password: login.password, vhost: login.vhost))
  while not Handshake.ready(state).some?
    step = try Handshake.step(state, try read_method(socket))
    for method in step.send
      try send_method(socket, 0, method)
    end

    state = step.state
  end

  ok()
end

def octets(list: List[Int]) -> Bytes = Bytes.from_list(list).unwrap!

# basic.publish to the default exchange with the name of the queue as the key: the broker puts the message in
# the queue.
def publish_frames(queue: String, body: String) -> Result[Bytes]
  head = octets([0, BASIC_CLASS, 0, PUBLISH_METHOD, 0, 0, 0, queue.bytesize]) + queue.bytes + octets([0])
  properties = octets([0, BASIC_CLASS, 0, 0, 0, 0, 0, 0, 0, 0, 0, body.bytesize, 0, 0])
  frames = [
    Types.Frame(kind: Types.FrameKind.Method, channel: 1, payload: head),
    Types.Frame(kind: Types.FrameKind.Header, channel: 1, payload: properties),
    Types.Frame(kind: Types.FrameKind.Body, channel: 1, payload: body.bytes),
  ]

  parts: List[Bytes] = []
  for frame in frames
    parts = parts.push(try Wire.encode(frame, Types.MAX_FRAME_MAX))
  end

  ok(Bytes.concat(parts))
end

def publish_on(socket: TCP.Socket, queue: String, body: String) -> Result[Void]
  try open_connection(socket)
  try send_method(socket, 1, Types.Method.ChannelOpen)
  try expect(socket, Types.Method.ChannelOpenOk)
  try TCP.send_bytes(socket, try publish_frames(queue, body), WAIT_MS)
  try send_method(
    socket,
    0,
    Types.Method.ConnectionClose(Types.Close(code: 200, text: "bye", class_id: 0, method_id: 0)),
  )

  expect(socket, Types.Method.ConnectionCloseOk)
end

def expect(socket: TCP.Socket, wanted: Types.Method) -> Result[Void]
  got = try read_method(socket)
  return error("the broker sent #{got.name}, not #{wanted.name}") if got != wanted

  ok()
end
