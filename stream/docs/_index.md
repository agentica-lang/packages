---
title: stream
description: A bounded concurrent map over a list, like Elixir's Task.async_stream, that gives the results as a lazy stream, with per-item errors and timeouts.
category: Infrastructure
keywords: [stream, concurrency, async_map, task, backpressure]
---

`stream` is a bounded concurrent map over a list, like Elixir's `Task.async_stream`: `Stream.async_map` runs a function on each item in its own task, at most `max_concurrency` at a time, and gives the results as a `Lazy`. It is written in Agentica on `Task` and `Channel`, with no dependencies.

## Install

The released version (0.1.0) needs Agentica 0.41.0 or later, and the next release needs Agentica 0.42.0-beta.2 or later. Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add stream agentica-lang/packages --tag stream-0.1.0 --subdir stream
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
stream = { git = "https://github.com/agentica-lang/packages", tag = "stream-0.1.0", subdir = "stream" }
```

## Example

```agentica
import Stream from "pkg/stream/stream"

def page(url: String) -> Result[String]
  ok("fetched #{url}")
end

def main() -> Void
  urls = ["https://a.example/", "https://b.example/", "https://c.example/"]
  done = Stream.async_map(urls, &page, max_concurrency: 2, ordered: true).each do |result|
    puts(result)
    ok()
  end

  puts(done)
end
```


```output
ok("fetched https://a.example/")
ok("fetched https://b.example/")
ok("fetched https://c.example/")
ok()
```

## API

```text
Stream.async_map(items: List[A], fun: Fn[A, Result[B]], max_concurrency: Int = 8, ordered: Bool = false, timeout_ms: Int = 60000) -> Lazy[Result[B]]
```

- `fun` runs on each item in its own task, at most `max_concurrency` (1 to 1024) at a time; `timeout_ms` is 1 to
  86400000. The stream gives one `Result` per item: as each ends, or in input order with `ordered: true`.
- Backpressure: an item holds its place in `max_concurrency` until its result is in the stream's buffer, which holds
  `max_concurrency` results (with `ordered: true`, a result that waits for an earlier one holds its place too). So at
  most `2 * max_concurrency` items are started and not read, and a reader that stops reading stops new work.
- Errors stay with their item: an `error` of `fun`, a crash (`task.crashed`) or an item that runs past `timeout_ms`
  (cancelled, `stream.timeout`) is that item's result, and the others go on.
- The stream itself ends with an error, after the results already given, for a bad `max_concurrency` or `timeout_ms`
  (`argument`), and when the reader takes no result for `2 * timeout_ms + 1000` ms (`channel.timeout`): no new item
  starts, and the items still running are cancelled. A reader that stops early (`first`, `take`, an `each` that
  returns an error) leaves the tasks of the stream for that long, so read a stream to its end where you can.
- No items give an empty stream.

## Later

Ideas, not built:

- Demand: a consumer that asks for N items at a time instead of the fixed `max_concurrency` window.
- Per-key limits (one at a time per host) and rate limits.
- A choice of what a timeout does (cancel the item or end the stream), and a total deadline for the whole stream.

Typed dataflow pipelines (stages, key partitioning, windows) belong to [agentica-lang/rill](https://github.com/agentica-lang/rill), not here.

The current signature stays: these come as new functions or new optional arguments.
