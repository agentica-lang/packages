## A TCP proxy between a client and the broker of the tests, that can hold what the broker sends: for a test that needs
## an answer to come after the time that a call waits for it. It serves one client, and ends when either side closes.

import Amqp from "../src/amqp"

ACCEPT_MS = 10_000
CHUNK = 65_536
STEP_MS = 10_000

struct Proxy
  port: Int
  hold: Channel[Bool]
end

struct Route
  listener: TCP.Listener
  host: String
  port: Int
  hold: Channel[Bool]
end

struct Pipe
  from: TCP.Socket
  to: TCP.Socket
  hold: Channel[Bool]
  holds: Bool
end

## Listens on a free port of 127.0.0.1 and relays the first client to the broker of `url`.
def start(url: Amqp.Url) -> Result[Proxy]
  listener = try TCP.listen("127.0.0.1", 0)
  hold: Channel[Bool] = Channel.new(16)
  Task.spawn(&serve, Route(listener: listener, host: url.host, port: url.port, hold: hold))
  ok(Proxy(port: TCP.local_port(listener), hold: hold))
end

## From now on the proxy keeps the bytes of the broker, and sends them when `release` is called. The bytes that the
## broker sent before are not held.
def hold(proxy: Proxy) -> Result[Void] = proxy.hold.send(true, STEP_MS)

def release(proxy: Proxy) -> Result[Void] = proxy.hold.send(false, STEP_MS)

private

def serve(route: Route) -> Result[Void]
  client = try TCP.accept(route.listener, ACCEPT_MS)
  TCP.close_listener(route.listener)
  broker = try TCP.connect(route.host, route.port, ACCEPT_MS)
  Task.spawn(&relay, Pipe(from: client, to: broker, hold: route.hold, holds: false))
  relay(Pipe(from: broker, to: client, hold: route.hold, holds: true))
end

# Reads until the end of the socket, and writes everything to the other one. The pipe of the broker reads `hold`
# before each write: the last word decides, and while it is true the bytes wait for a false.
def relay(pipe: Pipe) -> Result[Void]
  while true
    bytes = try TCP.recv_bytes(pipe.from, CHUNK)
    if bytes.size == 0
      TCP.close(pipe.to)
      return ok()
    end

    if pipe.holds
      try wait_while_held(pipe.hold)
    end

    try TCP.send_bytes(pipe.to, bytes, STEP_MS)
  end

  ok()
end

# Takes what was said until now, and waits for the false while the last word is true.
def wait_while_held(hold: Channel[Bool]) -> Result[Void]
  held = false
  while true
    case hold.recv(0)
      ok(word) -> held = word
      error(_) -> break
    end
  end

  while held
    held = try hold.recv(STEP_MS)
  end

  ok()
end
