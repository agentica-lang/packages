---
title: metrics
description: Counters, gauges and histograms that a program keeps in memory, cheap to write from many tasks, and their text for Prometheus.
category: Infrastructure
keywords: [metrics, prometheus, counter, gauge, histogram, observability]
---

`metrics` keeps the numbers of a running program: how many packets it read, how many players are online, how long a save takes. Tasks write to them, and `Metrics.text` gives them all as the text that Prometheus reads.

[`telemetry`](https://www.agentica-lang.com/packages/telemetry/) is for events: a library says that something happened, and an app decides what to do with it. `metrics` is for the totals. They work alone or [together](#with-telemetry).

It needs Agentica 0.48.0 or later. Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add metrics https://github.com/agentica-lang/packages --tag metrics-0.1.0 --subdir metrics
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
metrics = { git = "https://github.com/agentica-lang/packages", tag = "metrics-0.1.0", subdir = "metrics" }
```

## An example

Make the metrics once, in `main`, and keep their handles in a struct that you pass on.

```agentica
import Metrics from "pkg/metrics/metrics"

struct Numbers
  walks: Metrics.Counter
  online: Metrics.Gauge
  saves: Metrics.Histogram
end

def numbers(registry: Metrics.Registry) -> Result[Numbers]
  packets = try Metrics.counters(registry, "game_packets_total", "Packets read.", ["kind"])
  ok(
    Numbers(
      walks: Metrics.series(packets, ["walk"]),
      online: try Metrics.gauge(registry, "game_players", "Players online."),
      saves: try Metrics.histogram(registry, "game_save_seconds", "Time of a save.", [10, 100, 1_000], per_unit: 1_000),
    ),
  )
end

def main() -> Void
  registry = Metrics.registry()
  game = numbers(registry).unwrap!
  Metrics.count(game.walks)
  Metrics.count(game.walks, 2)
  Metrics.set(game.online, 41)
  Metrics.observe(game.saves, 35)
  print(Metrics.text(registry))
end
```

```output
# HELP game_packets_total Packets read.
# TYPE game_packets_total counter
game_packets_total{kind="walk"} 3
# HELP game_players Players online.
# TYPE game_players gauge
game_players 41
# HELP game_save_seconds Time of a save.
# TYPE game_save_seconds histogram
game_save_seconds_bucket{le="0.01"} 0
game_save_seconds_bucket{le="0.1"} 1
game_save_seconds_bucket{le="1"} 1
game_save_seconds_bucket{le="+Inf"} 1
game_save_seconds_sum 0.035
game_save_seconds_count 1
```

## Units

Prometheus wants seconds and bytes, and a program often has milliseconds. `per_unit` says how many of what you write make one of the unit in the name. The save above is written in milliseconds, its name says seconds, so it has `per_unit: 1_000`. The limits of a histogram are in what you write, too.

Every number is kept as an integer. That is why the sum of many tasks is exact: adding an integer to a table is one atomic step, and there is no such step for a Float.

For a Float, use `count_float`, `set_float` or `observe_float`. They take the value in the unit of the name and round it to a part of `per_unit`, so a ratio with `per_unit: 1_000_000` keeps six digits. A metric with the default `per_unit: 1` keeps whole numbers only.

## Labels

A label splits a metric: packets by kind, players by map. Each set of values is a series of its own, which stays in memory and on the page for the life of the program. So use values of a small fixed set, and never a user, an account or an address.

`Metrics.series` gives the handle of one set of values. It builds a text and looks it up, which takes some seven times as long as a `count`: where the values are known before, call it once and keep the handle.

The limit protects you when a value comes from outside. Each metric gets at most `max_series` sets of values, 1,000 unless `Metrics.registry` says another number. A set past the limit goes to one shared series, whose values are all `other`, so the total of the metric stays right. (For a gauge that shared series says little, as each `set` replaces the last.) A value of more than 128 characters, or a wrong number of values, goes there as well.

## What is refused while the program runs

A wrong name, label or limit is an error when the metric is made, before the program does its work. After that nothing here returns an error or stops the caller. What cannot be written is left out and counted in `metrics_problems_total`, which is on the page once there is something to tell. It has the name of the metric and a `problem`:

| `problem` | What happened |
|---|---|
| `series_limit` | `series` was asked for a new set of values past `max_series`, and gave the shared one |
| `labels` | `series` got a value that is too long, or a wrong number of values, and gave the shared one |
| `value` | a write was left out: a counter with a number below 0, `NaN`, an infinity, or more than 2^53 at once |

One thing can still stop a task: a total past the end of `Int` (about 9.2 * 10^18, in parts of `per_unit`). It takes more than a thousand writes of the largest value to get there.

## What a page shows

A page is read number by number while tasks go on writing; no writer waits for it. So:

- Each number is one that was true at some moment of the read, and a counter never goes back from one page to the next. Two metrics may be a few writes apart.
- In a histogram the buckets rise, and `_count` is always equal to the `+Inf` bucket, because it is added up from the buckets that were read.
- `_sum` has every observation that `_count` has. It may also have a few that were being written at that moment.

Metrics are in the order they were made, and the series of each by the text of their labels. A metric with labels is not on the page before its first series.

## Serve the page

Call `Metrics.text` in a handler, and answer with `Metrics.CONTENT_TYPE`. Do not leave the page open to everybody: it tells how the program is doing. Listen on `127.0.0.1` and let a proxy pass it on, or ask for a token, as here. Prometheus sends one with `authorization: { credentials_file: ... }`; take yours from the environment, not from the code.

```agentica
import HTTP from "std/http"
import Metrics from "pkg/metrics/metrics"

def answer(status: Int, text: String) -> HTTP.Response
  kind = HTTP.Header(name: "Content-Type", value: Metrics.CONTENT_TYPE)
  HTTP.Response(status: status, headers: [kind], body: text.bytes)
end

def allowed?(request: HTTP.Request, token: String) -> Bool
  given = request.headers.select { |header| header.name == "authorization" }
  return false if given.size != 1

  OpenSSL.HMAC.secure_compare(given[0].value.bytes, "Bearer #{token}".bytes)
end

def handle(registry: Metrics.Registry, token: String, request: HTTP.Request) -> Result[HTTP.Response]
  return ok(answer(404, "not found\n")) if request.method != "GET" or request.path != "/metrics"
  return ok(answer(401, "a token is needed\n")) if not allowed?(request, token)

  ok(answer(200, Metrics.text(registry)))
end

def main() -> Void
  registry = Metrics.registry()
  Metrics.count(Metrics.counter(registry, "starts_total", "Starts.").unwrap!)
  server = HTTP.serve("127.0.0.1", 0, HTTP.app(->(request) { handle(registry, "secret", request) })).unwrap!

  # What Prometheus does, without the token and with it.
  origin = "http://127.0.0.1:#{HTTP.local_port(server)}"
  puts(HTTP.get_response("#{origin}/metrics").unwrap!.status)
  client = HTTP.start(origin).unwrap!
  token = HTTP.Header(name: "Authorization", value: "Bearer secret")
  puts(HTTP.send_request(client, "GET", "/metrics", "".bytes, [token]).unwrap!.status)
  print(String.from_bytes(HTTP.read_body(client).unwrap!).unwrap!)
  HTTP.finish(client)
  HTTP.close_server(server)
end
```

```output
401
200
# HELP starts_total Starts.
# TYPE starts_total counter
starts_total 1
```

## Numbers read for the page

Some numbers are somewhere already: the players in a table, the waiting line of a pool. Give `Metrics.text` functions that read them; they run first, in the task that asked for the page.

```agentica
import Metrics from "pkg/metrics/metrics"

def main() -> Void
  players: ATS[String, Int] = ATS.new()
  players.put("ana", 1)
  registry = Metrics.registry()
  online = Metrics.gauge(registry, "game_players", "Players online.").unwrap!
  print(Metrics.text(registry, [-> { Metrics.set(online, players.size) }]))
end
```

```output
# HELP game_players Players online.
# TYPE game_players gauge
game_players 1
```

A function that waits makes the page wait, and one that crashes ends the task that asked for it; the writers do not notice either.

`Metrics.process` makes such a function for the numbers of the process itself.

## With telemetry

A handler of `telemetry` turns events into metrics. The package has no such bridge, so that nobody needs `telemetry` for `metrics`; it is these lines:

```agentica {mode="fragment"}
def follow(jobs: Metrics.Family[Metrics.Histogram]) -> Result[Void]
  Telemetry.attach("metrics", ["jobs.job.stop"]) do |event|
    Metrics.observe(Metrics.series(jobs, [event.metadata.get("queue", "")]), event.ints.get("duration_ns", 0))
    ok()
  end
end
```

With durations in nanoseconds the histogram has `per_unit: 1_000_000_000`. A handler has a queue that drops events when it is full: for a number that must be exact, or that changes thousands of times a second, write to the metric where the thing happens.

## The API

```text
Metrics.registry(max_series: Int = 1000) -> Metrics.Registry

Metrics.counter(registry, name: String, help: String, per_unit: Int = 1) -> Result[Metrics.Counter]
Metrics.gauge(registry, name: String, help: String, per_unit: Int = 1) -> Result[Metrics.Gauge]
Metrics.histogram(registry, name: String, help: String, limits: List[Int], per_unit: Int = 1)
  -> Result[Metrics.Histogram]

Metrics.counters(registry, name: String, help: String, labels: List[String], per_unit: Int = 1)
  -> Result[Metrics.Family[Metrics.Counter]]
Metrics.gauges(registry, name: String, help: String, labels: List[String], per_unit: Int = 1)
  -> Result[Metrics.Family[Metrics.Gauge]]
Metrics.histograms(registry, name: String, help: String, labels: List[String], limits: List[Int], per_unit: Int = 1)
  -> Result[Metrics.Family[Metrics.Histogram]]
Metrics.series(family: Metrics.Family[M], values: List[String]) -> M

Metrics.count(counter: Metrics.Counter, by: Int = 1) -> Void
Metrics.count_to(counter: Metrics.Counter, total: Int) -> Void
Metrics.set(gauge: Metrics.Gauge, value: Int) -> Void
Metrics.add(gauge: Metrics.Gauge, by: Int) -> Void
Metrics.observe(histogram: Metrics.Histogram, value: Int) -> Void
Metrics.count_float(counter: Metrics.Counter, by: Float) -> Void
Metrics.set_float(gauge: Metrics.Gauge, value: Float) -> Void
Metrics.observe_float(histogram: Metrics.Histogram, value: Float) -> Void

Metrics.text(registry, before: List[Fn[Void]] = []) -> String
Metrics.process(registry) -> Result[Fn[Void]]
Metrics.CONTENT_TYPE
```

### `registry(max_series)`

A registry holds the metrics of one page. Make one in `main` and pass it on; any task may use it. `max_series` below 1 counts as 1.

### `counter`, `gauge` and `histogram`

Each makes one metric without labels and gives its handle, which any task may write to. The metric is on the page at once, with 0.

They fail with a kind:

- `metrics.name`: the name is not letters, digits and `_` with no digit first, a counter does not end in `_total`, or another metric does;
- `metrics.duplicate`: the name is taken, also by the `_bucket`, `_sum` and `_count` of a histogram;
- `argument`: `per_unit` is below 1, or the limits are not 1 to 100 numbers that rise.

```agentica
import Metrics from "pkg/metrics/metrics"

def main() -> Void
  registry = Metrics.registry()
  puts(Metrics.counter(registry, "hits", "Hits.").ok?)
  puts(Metrics.counter(registry, "hits_total", "Hits.").ok?)
  puts(Metrics.counter(registry, "hits_total", "Hits.").ok?)
end
```

```output
false
true
false
```

### `counters`, `gauges` and `histograms`

The same with labels. They give a `Metrics.Family`, which `series` turns into handles. They also fail with `metrics.label`, for a label that is not a name, starts with `__`, is `le` or is there twice.

### `series(family, values)`

The handle of one set of label values, in the order of the labels. It never fails: see [Labels](#labels).

```agentica
import Metrics from "pkg/metrics/metrics"

def main() -> Void
  registry = Metrics.registry(max_series: 1)
  hits = Metrics.counters(registry, "hits_total", "Hits.", ["path"]).unwrap!
  for path in ["/", "/x1", "/x2"]
    Metrics.count(Metrics.series(hits, [path]))
  end

  print(Metrics.text(registry))
end
```

```output
# HELP hits_total Hits.
# TYPE hits_total counter
hits_total{path="/"} 1
hits_total{path="other"} 2
# HELP metrics_problems_total Series and writes that a metric refused.
# TYPE metrics_problems_total counter
metrics_problems_total{metric="hits_total",problem="series_limit"} 2
```

### `count(counter, by)` and `count_to(counter, total)`

`count` adds to a counter. `count_to` raises it to a total that something else keeps since the start, such as the refused connections of a server, and does nothing when the total is below. Use `count_to` in a function of `before`, and do not also `count` on the same counter.

### `set(gauge, value)` and `add(gauge, by)`

`set` puts a value in a gauge. `add` changes it, and takes away with a `by` below 0, so many tasks can keep one number together.

### `observe(histogram, value)`

Puts one value in a histogram. A limit holds the values up to it, itself included.

### `count_float`, `set_float` and `observe_float`

The same writes with a Float, in the unit of the name.

```agentica
import Metrics from "pkg/metrics/metrics"

def main() -> Void
  registry = Metrics.registry()
  busy = Metrics.counter(registry, "busy_seconds_total", "Time at work.", per_unit: 1_000).unwrap!
  for _ in 1..10
    Metrics.count_float(busy, 0.1)
  end

  print(Metrics.text(registry))
end
```

```output
# HELP busy_seconds_total Time at work.
# TYPE busy_seconds_total counter
busy_seconds_total 1
```

### `text(registry, before)`

The page, in the text format 0.0.4 of Prometheus, after the functions of `before` have run. Serve it with `Metrics.CONTENT_TYPE`.

### `process(registry)`

Makes four metrics of the process and gives the function that reads them, for `before`: `process_start_time_seconds`, `agentica_heap_bytes` (the heap that Agentica has from the system, not all the memory of the process), `agentica_gc_collections_total` and `agentica_tasks`.

```agentica
import Metrics from "pkg/metrics/metrics"

def main() -> Void
  registry = Metrics.registry()
  process = Metrics.process(registry).unwrap!
  page = Metrics.text(registry, [process])
  puts(page.include?("agentica_tasks 0"))
end
```

```output
true
```

## What it costs

Measured with `bench/cost.agc` on a machine with other work running, 2 schedulers and Agentica 0.48.0. Take the numbers as a size, not as a promise.

| What | Time |
|---|---|
| `count` with a handle | 0.2 µs |
| `observe`, 10 limits | 0.3 µs |
| `series` and `count` | 1.2 µs |
| `count`, 2 tasks at once on one series | 0.4 µs each |
| `count`, 2 tasks at once on a series each | 0.2 µs each |
| a page of 3,000 series (15,000 lines, 600 KiB) | 20 ms |
