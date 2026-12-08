## Concurrent work over a list, read as a lazy stream of results, on Task and Channel.

## Runs `fun` on each item in its own task, at most `max_concurrency` at a time, and gives the results as they end
## (in input order with `ordered: true`). An error, a crash or a timeout of one item is that item's result and the
## others go on. An item holds its place in `max_concurrency` until its result is in the stream's buffer, which holds
## `max_concurrency` results, so a reader that stops reading stops new work. An item that runs past `timeout_ms` is
## cancelled and gives a `stream.timeout` error. A reader that takes no result for `2 * timeout_ms + 1000` ms ends the
## stream with a `channel.timeout` error: no new item starts, and the items still running are cancelled.
def async_map[A, B](
  items: List[A],
  fun: Fn[A, Result[B]],
  max_concurrency: Int = 8,
  ordered: Bool = false,
  timeout_ms: Int = 60_000,
) -> Lazy[Result[B]]
  case validate(max_concurrency, timeout_ms)
    ok(_) -> start(items, fun, max_concurrency, ordered, timeout_ms)
    error(e) ->
      out: Channel[Result[B]] = Channel.new(1)
      out.close(e)
      out.lazy(0)
  end
end

private

## How long a task of the stream waits on another, past the timeout of an item.
GRACE_MS = 1_000
MAX_TIMEOUT_MS = 86_400_000

struct Done[B]
  index: Int
  result: Result[B]
end

def validate(max_concurrency: Int, timeout_ms: Int) -> Result[Void]
  if max_concurrency < 1 or max_concurrency > 1024 or timeout_ms < 1 or timeout_ms > MAX_TIMEOUT_MS
    return error("stream: max_concurrency is 1 to 1024 and timeout_ms 1 to #{MAX_TIMEOUT_MS}", kind: "argument")
  end

  ok()
end

def start[A, B](
  items: List[A],
  fun: Fn[A, Result[B]],
  max_concurrency: Int,
  ordered: Bool,
  timeout_ms: Int,
) -> Lazy[Result[B]]
  out: Channel[Result[B]] = Channel.new(max_concurrency)
  if items.empty?
    out.close
    return out.lazy(0)
  end

  tokens: Channel[Bool] = Channel.new(max_concurrency)
  done: Channel[Done[B]] = Channel.new()
  wait_ms = 2 * timeout_ms + GRACE_MS
  dispatcher = Task.spawn do dispatch(items, fun, tokens, done, timeout_ms, wait_ms) end

  _ = Task.spawn do collect(items.size, ordered, done, tokens, out, dispatcher, wait_ms) end

  out.lazy(wait_ms)
end

## Starts one task per item, each once a token is free: a token is taken here and given back when the
## result is in the buffer of the stream. It ends after its tasks, so cancelling it cancels the items still running;
## a token wait that times out closes `done` with that error and starts no more items, but still waits for them.
def dispatch[A, B](
  items: List[A],
  fun: Fn[A, Result[B]],
  tokens: Channel[Bool],
  done: Channel[Done[B]],
  timeout_ms: Int,
  wait_ms: Int,
) -> Void
  tasks: List[Task[Void]] = []
  for index in 0...items.size
    case tokens.send(true, wait_ms)
      ok(_) -> nil
      error(e) ->
        done.close(e)
        break
    end

    item = items[index]
    tasks = tasks.push(Task.spawn do _ = done.send(Done(index: index, result: run(fun, item, timeout_ms)), 0) end)
  end

  for task in tasks
    _ = Task.await(task, wait_ms)
  end
end

def run[A, B](fun: Fn[A, Result[B]], item: A, timeout_ms: Int) -> Result[B]
  task = Task.spawn(fun, item)
  case Task.await(task, timeout_ms)
    Await.Done(result) -> result
    Await.TimedOut ->
      Task.cancel(task)
      error("stream: an item took more than #{timeout_ms} ms", kind: "stream.timeout")
  end
end

## Hands the results to the reader, in input order when `ordered`, and gives back a token for each one.
def collect[B](
  total: Int,
  ordered: Bool,
  done: Channel[Done[B]],
  tokens: Channel[Bool],
  out: Channel[Result[B]],
  dispatcher: Task[Void],
  wait_ms: Int,
) -> Void
  case forward(total, ordered, done, tokens, out, wait_ms)
    ok(_) ->
      _ = Task.await(dispatcher, wait_ms)
      out.close
    error(e) ->
      Task.cancel(dispatcher)
      out.close(e)
  end
end

def forward[B](
  total: Int,
  ordered: Bool,
  done: Channel[Done[B]],
  tokens: Channel[Bool],
  out: Channel[Result[B]],
  wait_ms: Int,
) -> Result[Void]
  waiting: Map[Int, Result[B]] = {}
  emitted = 0
  while emitted < total
    item = try done.recv(wait_ms)
    waiting = waiting.put(slot(ordered, item.index, emitted), item.result)
    while waiting.key?(emitted)
      try out.send(waiting[emitted], wait_ms)
      try tokens.recv(0)
      waiting = waiting.delete(emitted)
      emitted = emitted + 1
    end
  end

  ok()
end

## The key of a result in the waiting map: its index, or the next free one when the order does not matter.
def slot(ordered: Bool, index: Int, emitted: Int) -> Int
  return index if ordered

  emitted
end
