## How the tasks of a connection stop: the session and the link are tasks that are cancelled, and the connection is not
## over until they are, or a test that closes it sees them still running.

import Connect from "../connect"

## The channel of the notices belongs to this task, a child of the session, so that it closes when the session ends in
## any way (a cancel, a crash or its own end), and the reader of the notices is never left waiting.
def own(notices: Channel[Connect.Notice]) -> Void
  while true
    Task.sleep(Connect.MAX_TIMEOUT_MS)
  end
end

## A task that was cancelled ends a moment later: waits until it has, or `timeout_ms` is over. Awaiting a cancelled task
## would crash the waiter, so this polls.
def await_ended[T](task: Task[T], timeout_ms: Int) -> Void
  deadline = Time.monotonic_ms() + timeout_ms
  while Task.alive?(task) and Time.monotonic_ms() < deadline
    Task.sleep(1)
  end
end

## The link and the owner of the notices are cancelled, and ended when it returns (or after `timeout_ms` each).
def stop_tasks(link: Task[Void], keeper: Task[Void], timeout_ms: Int) -> Void
  Task.cancel(link)
  Task.cancel(keeper)
  await_ended(link, timeout_ms)
  await_ended(keeper, timeout_ms)
end

## The session ends: the notices close (the reader is told by it), and so does the outbox that is still open.
def release(notices: Channel[Connect.Notice], outbox: Optional[Channel[Bytes]]) -> Void
  notices.close
  case outbox
    some(open) -> open.close
    none -> nil
  end
end
