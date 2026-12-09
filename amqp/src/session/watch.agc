## The reader of a consumer with `OnEnd.Link` falls with the session: a task of the reader watches the session, and
## cancels the reader when the session ends in any way (a link of tasks only carries a crash, not a cancel).

import Connect from "../connect"

## The reader, the signal that the session sent into `signal` (a monitor of the session task puts it there), and the
## monitor, to remove when the consumer is over.
struct Watching
  reader: TaskRef
  signal: Channel[Bool]
  monitor: Ref
end

## Starts the watcher for the task that calls it: `session` is the task of the connection. The watcher ends when the
## reader does, when the session ends (the reader is cancelled first), or when `signal` closes (the consumer is over).
def start(session: Task[Result[Void]], signal: Channel[Bool]) -> Void
  monitor = Task.monitor(session, signal) do |_| true end
  _ = Task.spawn(&run, Watching(reader: Task.current(), signal: signal, monitor: monitor))
end

private

def run(watching: Watching) -> Void
  while true
    case watching.signal.recv(Connect.MAX_TIMEOUT_MS)
      ok(_) ->
        Task.cancel(watching.reader)
        break
      error(e) -> break if e.kind != "channel.timeout"
    end
  end

  _ = Task.demonitor(watching.monitor)
end
