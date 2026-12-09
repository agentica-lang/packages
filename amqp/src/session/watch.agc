## The reader of a consumer with `OnEnd.Link` falls with the session: a task of the reader watches the session and
## cancels the reader when the session ends with no word (a crash, or a cancel of the task that opened the connection).
## A link of tasks only carries a crash, and the session cannot cancel a task of the caller from its own end.

import Connect from "../connect"

## What the watcher is told: the session ended with no word (the monitor of the session sends it), or the reader ended.
enum Signal
  SessionEnded
  ReaderEnded
end

## The reader, the channel of the signals, and the monitor of the reader, which the watcher removes when it ends.
struct Watching
  reader: TaskRef
  signal: Channel[Signal]
  monitor: Ref
end

## Starts the watcher of the task that calls it. It ends when the reader does, when the session ends with no word (the
## reader is cancelled first), or when `signal` closes (the consumer is over, or the session ended with a word).
def start(signal: Channel[Signal]) -> Void
  reader = Task.current()
  monitor = Task.monitor(reader, signal) do |_| Signal.ReaderEnded end
  _ = Task.spawn(&run, Watching(reader: reader, signal: signal, monitor: monitor))
end

private

# The cancel of the reader also ends this task (it is a child of the reader), so the cleanup below does not run on that
# path: the monitor of the reader goes with the reader, and the session removes its own monitor when the consumer
# is over.
def run(watching: Watching) -> Void
  while true
    case watching.signal.recv(Connect.MAX_TIMEOUT_MS)
      ok(Signal.SessionEnded) ->
        Task.cancel(watching.reader)
        break
      ok(Signal.ReaderEnded) -> break
      error(_) -> break if watching.signal.closed?
    end
  end

  _ = Task.demonitor(watching.monitor)
  watching.signal.close
end
