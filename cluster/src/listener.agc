## The task that owns the listener of a node: it accepts connections and gives each to a task of its own, which runs
## the handshake.

import Link from "link"
import Types from "types"

## What the task needs, the channel that gets the port that it listens on (or why it could not), and the one that
## tells it to accept.
struct Accept
  config: Types.Config
  host: String
  port: Int
  ready: Channel[Result[Int]]
  live: Channel[Bool]
end

## Listens, tells the port, waits to be live, and accepts until the task is cancelled or the listener fails. Until it
## is live, a peer that connects waits in the queue of the socket, with the deadline of its handshake.
def run(args: Accept) -> Void
  case TCP.listen(args.host, args.port)
    error(e) -> _ = args.ready.send(error("cluster: cannot listen: #{e.message}", kind: Types.ARGUMENT), 0)
    ok(listener) ->
      _ = args.ready.send(ok(TCP.local_port(listener)), 0)
      wait_until_live(args.live)
      accept_loop(listener, args.config)
  end
end

private

ACCEPT_MS = 1000
PAUSE_MS = 10

# A connection over the cap of handshakes in progress is closed at once, before it costs a task.
def admit(config: Types.Config, socket: TCP.Socket) -> Void
  if config.counts.add(Types.PENDING, 1) > config.max_pending
    _ = config.counts.add(Types.PENDING, -1)
    TCP.close(socket)
  else
    _ = Task.spawn_owning(&Link.serve, Link.Served(config: config, socket: socket))
  end
end

def wait_until_live(live: Channel[Bool]) -> Void
  while not live.recv(ACCEPT_MS).ok?
    nil
  end
end

def accept_loop(listener: TCP.Listener, config: Types.Config) -> Void
  running = true
  while running
    case TCP.accept(listener, ACCEPT_MS)
      ok(socket) -> admit(config, socket)
      error(e) ->
        if e.is_a?("net.closed")
          running = false
        else
          Task.sleep(PAUSE_MS)
        end
    end
  end
end
