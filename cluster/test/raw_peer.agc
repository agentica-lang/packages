## A peer written by hand for the tests: it shakes hands as the client with the cookie of the tests and then reads and
## writes frames as the test says, with no heartbeat of its own.

import Handshake from "../src/handshake"
import Types from "../src/types"
import Wire from "../src/wire"

## The cookie of the nodes of the tests.
COOKIE = "the-cookie-of-the-cluster"

## How long a read of the tests waits.
READ_MS = 2000

## Connects to the node on `port` as `name`, shakes hands and reads the address that the node tells first.
def connect(port: Int, name: String) -> Result[TCP.Socket]
  socket = try shake(port, name)
  case try read_frame(socket)
    Types.Message.Address(_) -> ok(socket)
    _ -> error("the node did not tell its address first")
  end
end

## Connects to the node on `port` as `name`, shakes hands, and opens the link as a node of this version does: it writes
## a `pong` (no groups) and reads the first frames of the node, its groups (or a `pong`) and a `ping`. The hello says
## the frame limit `limit` (none: as a node before 0.6.0).
def shake(port: Int, name: String, limit: Optional[Int] = none) -> Result[TCP.Socket]
  socket = try TCP.connect("127.0.0.1", port, READ_MS)
  nonce = try greet(socket, name, limit)
  _ = try finish_handshake(socket, name, nonce, "".bytes)
  try write(socket, Types.Message.Pong)
  _ = try read_frame(socket)
  _ = try read_frame(socket)
  ok(socket)
end

## Connects to the node on `port` as `name` and shakes hands, and writes nothing more, as a node of 0.3.0 does.
def shake_only(port: Int, name: String) -> Result[TCP.Socket]
  socket = try TCP.connect("127.0.0.1", port, READ_MS)
  nonce = try greet(socket, name)
  finish_handshake(socket, name, nonce, "".bytes)
end

## Writes the preamble and a hello as `name`, with the frame limit `limit`: with none, the hello of a node before
## 0.6.0.
def greet(socket: TCP.Socket, name: String, limit: Optional[Int] = none) -> Result[Bytes]
  nonce = Handshake.fresh_nonce()
  try TCP.send_bytes(socket, Wire.preamble() + try Wire.encode(Types.Message.Hello(name, nonce, limit)), READ_MS)
  ok(nonce)
end

def finish_handshake(socket: TCP.Socket, name: String, nonce: Bytes, preamble_prefix: Bytes) -> Result[TCP.Socket]
  rest = try read_exact(socket, 6 - preamble_prefix.size)
  try Wire.check_preamble(preamble_prefix + rest)
  case try read_frame(socket)
    Types.Message.Challenge(server, server_nonce, server_proof) ->
      session = try Handshake.session(name, server, nonce, server_nonce)
      proof = try Handshake.answer(COOKIE.bytes, session, server_proof)
      try TCP.send_bytes(socket, try Wire.encode(proof), READ_MS)
      _ = try read_frame(socket)
      ok(socket)

    _ -> error("the node did not challenge")
  end
end

## The next frame that the node wrote.
def read_frame(socket: TCP.Socket) -> Result[Types.Message]
  header = try read_exact(socket, 4)
  length = try Wire.frame_length(header, Types.MAX_FRAME_BYTES)
  Wire.decode(try read_exact(socket, length))
end

## Writes one frame.
def write(socket: TCP.Socket, message: Types.Message) -> Result[Void]
  TCP.send_bytes(socket, try Wire.encode(message), READ_MS)
end

## `count` bytes, from as many reads as it takes.
def read_exact(socket: TCP.Socket, count: Int) -> Result[Bytes]
  parts: List[Bytes] = []
  have = 0
  while have < count
    got = try TCP.recv_bytes(socket, count - have, READ_MS)
    parts = parts.push(got)
    have += got.size
  end

  ok(Bytes.concat(parts))
end
