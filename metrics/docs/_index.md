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

Make the metrics once, in `main`, and keep their handles in a struct that you pass on. Make them all from one task: of two that make a histogram `x` and a metric `x_count` at the same moment, neither may see that the names clash.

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

`Metrics.series` gives the handle of one set of values. It builds a text and looks it up, which [costs](#what-it-costs) several times a `count`: where the values are known before, call it once and keep the handle.

The limit protects you when a value comes from outside. Each metric gets at most `max_series` sets of values, 1,000 unless `Metrics.registry` says another number. A set past the limit goes to one shared series, whose values are all `other`, so the total of the metric stays right. (For a gauge that shared series says little, as each `set` replaces the last.) A value of more than 128 characters, or a wrong number of values, goes there as well.

## What is refused while the program runs

A wrong name, label or limit is an error when the metric is made, before the program does its work. After that nothing here returns an error or stops the caller. What cannot be written is left out and counted in `metrics_problems_total`, which is on the page once there is something to tell. It has the name of the metric and a `problem`:

| `problem` | What happened |
|---|---|
| `series_limit` | `series` was asked for a new set of values past `max_series`, and gave the shared one |
| `labels` | `series` got a value that is too long, or a wrong number of values, and gave the shared one |
| `value` | a write was left out: a counter with a number below 0, `NaN`, an infinity, or a number that is too large |

Too large, in parts of `per_unit`, is more than 2^53 for `count`, `add` and `observe`, and more than 2^62 for `count_to` and `set`. A total that would pass 2^62 stays there; for a histogram that is the sum, and the value is not counted.

## What a page shows

A page is read number by number while tasks go on writing; no writer waits for it. So:

- Each number is one that was true at some moment of the read, and a counter never goes back from one page to the next. Two metrics may be a few writes apart.
- In a histogram the buckets rise, and `_count` is always equal to the `+Inf` bucket, because it is added up from the buckets that were read.
- `_sum` has every observation that `_count` has. It may also have a few that were being written at that moment, and it keeps that of a task that was cancelled just then.

Metrics are in the order they were made, and the series of each by the text of their labels. A metric with labels is not on the page before its first series.

## Serve the page

Call `Metrics.text` in a handler, and answer with `Metrics.CONTENT_TYPE`. Do not leave the page open to everybody: it tells how the program is doing. Listen on `127.0.0.1` and let a proxy pass it on, or ask for a token, as here. The token comes from the environment, and without one the program does not start.

```agentica {mode="check"}
import HTTP from "std/http"
import Metrics from "pkg/metrics/metrics"

def page_token() -> Result[String]
  token = try System.env("METRICS_TOKEN")
  return error("METRICS_TOKEN is empty") if token.strip.empty?

  ok(token)
end

def answer(status: Int, text: String) -> HTTP.Response
  kind = HTTP.Header(name: "Content-Type", value: Metrics.CONTENT_TYPE)
  HTTP.Response(status: status, headers: [kind], body: text.bytes)
end

def allowed?(request: HTTP.Request, token: String) -> Bool
  given = HTTP.header_values(request.headers, "authorization")
  return false if token.empty? or given.size != 1

  OpenSSL.HMAC.secure_compare(given[0].bytes, "Bearer #{token}".bytes)
end

def handle(registry: Metrics.Registry, token: String, request: HTTP.Request) -> Result[HTTP.Response]
  return ok(answer(404, "not found\n")) if request.method != "GET" or request.path != "/metrics"
  return ok(answer(401, "a token is needed\n")) if not allowed?(request, token)

  ok(answer(200, Metrics.text(registry)))
end

def main() -> Void
  token = page_token().unwrap!
  registry = Metrics.registry()
  Metrics.count(Metrics.counter(registry, "starts_total", "Starts.").unwrap!)
  server = HTTP.serve("127.0.0.1", 9_464, HTTP.app(->(request) { handle(registry, token, request) })).unwrap!
  HTTP.wait(server).unwrap!
end
```

Prometheus sends the token with `authorization: { credentials_file: /path/to/token }` in its `scrape_configs`.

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

A `registry` below is a `Metrics.Registry`. A function that makes a metric fails with a kind:

- `metrics.name`: the name is not letters, digits and `_` with no digit first, a counter does not end in `_total`, or another metric does;
- `metrics.label`: a label is not such a name, starts with `__`, is `le` or is there twice;
- `metrics.duplicate`: the name is taken, also by the `_bucket`, `_sum` and `_count` of a histogram;
- `argument`: `per_unit` is below 1, or the limits are not 1 to 100 numbers that rise, up to 2^53.

The functions that write never fail and never wait for a page. What they leave out is in [the table above](#what-is-refused-while-the-program-runs).

### `Metrics.Registry`

The metrics of one page. Any task may use it.

### `Metrics.Counter`, `Metrics.Gauge` and `Metrics.Histogram`

The handle of one series, which any number of tasks may write to. A counter only goes up, a gauge goes up and down, and a histogram counts how many values were at most each of its limits.

### `Metrics.Family[M]`

A metric with labels, where `M` is `Metrics.Counter`, `Metrics.Gauge` or `Metrics.Histogram`. `Metrics.series` gives its handles.

### `Metrics.CONTENT_TYPE`

The `Content-Type` of the page: `text/plain; version=0.0.4; charset=utf-8`.

### `Metrics.registry(max_series: Int = 1000) -> Metrics.Registry`

Makes an empty registry. Each metric gets at most `max_series` sets of label values; a number below 1 counts as 1.

```agentica
import Metrics from "pkg/metrics/metrics"

def main() -> Void
  registry = Metrics.registry()
  puts(Metrics.text(registry) == "")
end
```

```output
true
```

### `Metrics.counter(registry, name: String, help: String, per_unit: Int = 1) -> Result[Metrics.Counter]`

Makes a counter without labels. It is on the page at once, with 0. Its name ends in `_total`.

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

### `Metrics.gauge(registry, name: String, help: String, per_unit: Int = 1) -> Result[Metrics.Gauge]`

Makes a gauge without labels. It is on the page at once, with 0.

```agentica
import Metrics from "pkg/metrics/metrics"

def main() -> Void
  registry = Metrics.registry()
  _ = Metrics.gauge(registry, "queue_size", "Jobs that wait.").unwrap!
  print(Metrics.text(registry))
end
```

```output
# HELP queue_size Jobs that wait.
# TYPE queue_size gauge
queue_size 0
```

### `Metrics.histogram(registry, name: String, help: String, limits: List[Int], per_unit: Int = 1) -> Result[Metrics.Histogram]`

Makes a histogram without labels. The `limits` rise, and are in what is written, not in the unit of the name; none is past 2^53; `+Inf` is added.

```agentica
import Metrics from "pkg/metrics/metrics"

def main() -> Void
  registry = Metrics.registry()
  _ = Metrics.histogram(registry, "tick_seconds", "Time of a tick.", [50, 500], per_unit: 1_000).unwrap!
  print(Metrics.text(registry))
end
```

```output
# HELP tick_seconds Time of a tick.
# TYPE tick_seconds histogram
tick_seconds_bucket{le="0.05"} 0
tick_seconds_bucket{le="0.5"} 0
tick_seconds_bucket{le="+Inf"} 0
tick_seconds_sum 0
tick_seconds_count 0
```

### `Metrics.counters(registry, name: String, help: String, labels: List[String], per_unit: Int = 1) -> Result[Metrics.Family[Metrics.Counter]]`

Makes a counter with labels. It is on the page from its first series on.

```agentica
import Metrics from "pkg/metrics/metrics"

def main() -> Void
  registry = Metrics.registry()
  packets = Metrics.counters(registry, "packets_total", "Packets.", ["kind", "way"]).unwrap!
  Metrics.count(Metrics.series(packets, ["walk", "in"]))
  print(Metrics.text(registry))
end
```

```output
# HELP packets_total Packets.
# TYPE packets_total counter
packets_total{kind="walk",way="in"} 1
```

### `Metrics.gauges(registry, name: String, help: String, labels: List[String], per_unit: Int = 1) -> Result[Metrics.Family[Metrics.Gauge]]`

Makes a gauge with labels.

```agentica
import Metrics from "pkg/metrics/metrics"

def main() -> Void
  registry = Metrics.registry()
  players = Metrics.gauges(registry, "players", "Players online.", ["map"]).unwrap!
  Metrics.set(Metrics.series(players, ["3"]), 12)
  print(Metrics.text(registry))
end
```

```output
# HELP players Players online.
# TYPE players gauge
players{map="3"} 12
```

### `Metrics.histograms(registry, name: String, help: String, labels: List[String], limits: List[Int], per_unit: Int = 1) -> Result[Metrics.Family[Metrics.Histogram]]`

Makes a histogram with labels. All its series have the same limits.

```agentica
import Metrics from "pkg/metrics/metrics"

def main() -> Void
  registry = Metrics.registry()
  sizes = Metrics.histograms(registry, "body_bytes", "Size of a body.", ["route"], [1_024]).unwrap!
  Metrics.observe(Metrics.series(sizes, ["/"]), 300)
  print(Metrics.text(registry))
end
```

```output
# HELP body_bytes Size of a body.
# TYPE body_bytes histogram
body_bytes_bucket{route="/",le="1024"} 1
body_bytes_bucket{route="/",le="+Inf"} 1
body_bytes_sum{route="/"} 300
body_bytes_count{route="/"} 1
```

### `Metrics.series(family: Metrics.Family[M], values: List[String]) -> M`

Gives the handle of one set of label values, in the order of the labels, and makes the series when it is new. It never fails: past `max_series`, and for values that do not fit, it gives the shared series ([Labels](#labels)).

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

### `Metrics.count(counter: Metrics.Counter, by: Int = 1) -> Void`

Adds to a counter. A `by` below 0 is left out.

```agentica
import Metrics from "pkg/metrics/metrics"

def main() -> Void
  registry = Metrics.registry()
  bytes = Metrics.counter(registry, "sent_bytes_total", "Bytes sent.").unwrap!
  Metrics.count(bytes, 512)
  Metrics.count(bytes, 88)
  print(Metrics.text(registry))
end
```

```output
# HELP sent_bytes_total Bytes sent.
# TYPE sent_bytes_total counter
sent_bytes_total 600
```

### `Metrics.count_to(counter: Metrics.Counter, total: Int) -> Void`

Raises a counter to a total that something else keeps since the start, such as the connections that a server refused. A `total` below the counter changes nothing, so pages that are asked for at the same time do not take it back. Call it in a function of `before`, and do not `count` on the same counter. It takes totals up to 2^62.

```agentica
import Metrics from "pkg/metrics/metrics"

def main() -> Void
  registry = Metrics.registry()
  refused: ATS[String, Int] = ATS.new()
  _ = refused.add("since the start", 7)
  counter = Metrics.counter(registry, "refused_total", "Connections refused.").unwrap!
  print(Metrics.text(registry, [-> { Metrics.count_to(counter, refused.add("since the start", 0)) }]))
end
```

```output
# HELP refused_total Connections refused.
# TYPE refused_total counter
refused_total 7
```

### `Metrics.set(gauge: Metrics.Gauge, value: Int) -> Void`

Puts a value in a gauge. It takes values up to 2^62, above and below 0.

```agentica
import Metrics from "pkg/metrics/metrics"

def main() -> Void
  registry = Metrics.registry()
  size = Metrics.gauge(registry, "queue_size", "Jobs that wait.").unwrap!
  Metrics.set(size, 9)
  Metrics.set(size, 4)
  print(Metrics.text(registry))
end
```

```output
# HELP queue_size Jobs that wait.
# TYPE queue_size gauge
queue_size 4
```

### `Metrics.add(gauge: Metrics.Gauge, by: Int) -> Void`

Changes a gauge, and takes away with a `by` below 0, so many tasks can keep one number together.

```agentica
import Metrics from "pkg/metrics/metrics"

def main() -> Void
  registry = Metrics.registry()
  open = Metrics.gauge(registry, "open_files", "Files that are open.").unwrap!
  Metrics.add(open, 3)
  Metrics.add(open, -1)
  print(Metrics.text(registry))
end
```

```output
# HELP open_files Files that are open.
# TYPE open_files gauge
open_files 2
```

### `Metrics.observe(histogram: Metrics.Histogram, value: Int) -> Void`

Puts one value in a histogram. A limit holds the values up to it, itself included.

```agentica
import Metrics from "pkg/metrics/metrics"

def main() -> Void
  registry = Metrics.registry()
  ticks = Metrics.histogram(registry, "tick_seconds", "Time of a tick.", [50, 500], per_unit: 1_000).unwrap!
  for ms in [50, 51, 700]
    Metrics.observe(ticks, ms)
  end

  print(Metrics.text(registry))
end
```

```output
# HELP tick_seconds Time of a tick.
# TYPE tick_seconds histogram
tick_seconds_bucket{le="0.05"} 1
tick_seconds_bucket{le="0.5"} 2
tick_seconds_bucket{le="+Inf"} 3
tick_seconds_sum 0.801
tick_seconds_count 3
```

### `Metrics.count_float(counter: Metrics.Counter, by: Float) -> Void`

`count` with a Float in the unit of the name, rounded to a part of `per_unit`.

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

### `Metrics.set_float(gauge: Metrics.Gauge, value: Float) -> Void`

`set` with a Float in the unit of the name, rounded to a part of `per_unit`.

```agentica
import Metrics from "pkg/metrics/metrics"

def main() -> Void
  registry = Metrics.registry()
  load = Metrics.gauge(registry, "load_ratio", "Load, 0 to 1.", per_unit: 100).unwrap!
  Metrics.set_float(load, 0.256)
  print(Metrics.text(registry))
end
```

```output
# HELP load_ratio Load, 0 to 1.
# TYPE load_ratio gauge
load_ratio 0.26
```

### `Metrics.observe_float(histogram: Metrics.Histogram, value: Float) -> Void`

`observe` with a Float in the unit of the name, rounded to a part of `per_unit`. The limits are still in parts.

```agentica
import Metrics from "pkg/metrics/metrics"

def main() -> Void
  registry = Metrics.registry()
  waits = Metrics.histogram(registry, "wait_seconds", "Time of a wait.", [250], per_unit: 1_000).unwrap!
  Metrics.observe_float(waits, 0.2)
  print(Metrics.text(registry))
end
```

```output
# HELP wait_seconds Time of a wait.
# TYPE wait_seconds histogram
wait_seconds_bucket{le="0.25"} 1
wait_seconds_bucket{le="+Inf"} 1
wait_seconds_sum 0.2
wait_seconds_count 1
```

### `Metrics.text(registry, before: List[Fn[Void]] = []) -> String`

Gives the page, in the text format 0.0.4 of Prometheus, after the functions of `before` have run in the task of the caller ([Numbers read for the page](#numbers-read-for-the-page)). An empty registry gives an empty text.

### `Metrics.process(registry) -> Result[Fn[Void]]`

Makes four metrics of the process, and gives the function that reads them again, for `before`. Call it first in `main`.

- `process_start_time_seconds` is the time of this call, as Agentica does not tell when the process started;
- `agentica_heap_bytes` is the heap that Agentica has from the system, not all the memory of the process;
- `agentica_gc_collections_total` and `agentica_tasks` are the collections of the heap, and the tasks that have not ended.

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
| `count` with a handle | 0.2 to 0.35 µs |
| `observe`, 10 limits | 0.4 to 0.75 µs |
| `series` and `count` | 1.5 to 1.8 µs |
| `count`, 2 tasks at once on one series | 0.4 µs each |
| `count`, 2 tasks at once on a series each | 0.3 to 0.4 µs each |
| a page of 3,000 series (15,000 lines, 600 KiB) | 22 ms |
