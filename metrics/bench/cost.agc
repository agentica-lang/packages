## The time of a write, from one task and from several, and of a page: `agentica bench/cost.agc [TASKS]`, a few seconds.

import Metrics from "../src/metrics"

private

WRITES = 200_000
SERIES = 1_000
LIMITS = [1, 2, 5, 10, 20, 50, 100, 200, 500, 1_000]

def main() -> Void
  bench((System.args() + ["2"])[0].to_i.unwrap!).unwrap!
end

def bench(tasks: Int) -> Result[Void]
  registry = Metrics.registry(max_series: SERIES)
  hits = try Metrics.counters(registry, "hits_total", "Hits.", ["kind"])
  others = try Metrics.counters(registry, "others_total", "Others.", ["kind"])
  load = try Metrics.gauge(registry, "load", "Load.")
  times = try Metrics.histogram(registry, "time_seconds", "Times.", LIMITS, per_unit: 1_000)
  spreads = try Metrics.histograms(registry, "spread_seconds", "Spreads.", ["kind"], LIMITS, per_unit: 1_000)

  one = Metrics.series(hits, ["1"])
  report("an empty call", 1, ->(_, _) { nil })
  report("count", 1, ->(_, _) { Metrics.count(one) })
  report("set", 1, ->(_, i) { Metrics.set(load, i) })
  report("observe, 10 limits", 1, ->(_, i) { Metrics.observe(times, i % 100) })
  report("series and count", 1, ->(_, _) { Metrics.count(Metrics.series(hits, ["1"])) })
  report("count, #{tasks} tasks, one series", tasks, ->(_, _) { Metrics.count(one) })
  own = (0...tasks).to_a.map { |task| Metrics.series(hits, ["#{task}"]) }
  report("count, #{tasks} tasks, a series each", tasks, ->(task, _) { Metrics.count(own[task]) })
  report("observe, #{tasks} tasks, one series", tasks, ->(_, i) { Metrics.observe(times, i % 100) })

  for i in 1..SERIES
    Metrics.count(Metrics.series(hits, ["#{i}"]))
    Metrics.count(Metrics.series(others, ["#{i}"]))
    Metrics.observe(Metrics.series(spreads, ["#{i}"]), i)
  end

  for _ in 1..3
    started = Time.monotonic_ns
    page = Metrics.text(registry)
    ms = (Time.monotonic_ns - started).to_f / 1_000_000.0
    puts("page of #{page.split("\n").size - 1} lines, #{page.bytesize / 1_024} KiB: #{ms} ms")
  end

  ok()
end

# The time of the slowest task over the writes of one.
def report(name: String, tasks: Int, write: Fn[Int, Int, Void]) -> Void
  started = Time.monotonic_ns
  running = (0...tasks).to_a.map { |task| Task.spawn(-> { repeat(task, write) }) }
  for each in running
    _ = Task.await(each)
  end

  puts("#{name}: #{(Time.monotonic_ns - started) / WRITES} ns")
end

def repeat(task: Int, write: Fn[Int, Int, Void]) -> Int
  for i in 1..WRITES
    write.call(task, i)
  end

  WRITES
end
