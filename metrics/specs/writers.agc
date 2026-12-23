## The program under test of `writers.feature`: many tasks write while `main` reads pages, and it prints what held.

import Metrics from "../src/metrics"

private

WRITERS = 8
WRITES = 5_000
KINDS = ["a", "b", "c"]
MAX_SERIES = 50

struct Shared
  registry: Metrics.Registry
  hits: Metrics.Family[Metrics.Counter]
  times: Metrics.Histogram
  seconds: Metrics.Counter
end

def main() -> Void
  done = case System.args()[0]
    "totals" -> totals()
    "limit" -> limit()
    _ -> error("no such run")
  end

  done.unwrap!
end

def shared() -> Result[Shared]
  registry = Metrics.registry()
  ok(
    Shared(
      registry: registry,
      hits: try Metrics.counters(registry, "hits_total", "Hits.", ["kind"]),
      times: try Metrics.histogram(registry, "time_seconds", "Times.", [1, 2, 3], per_unit: 10),
      seconds: try Metrics.counter(registry, "busy_seconds_total", "Busy.", per_unit: 1_000),
    ),
  )
end

# Asks for the handle each time, so that the tasks also race to make the series.
def write(shared: Shared) -> Result[Void]
  for i in 0...WRITES
    Metrics.count(Metrics.series(shared.hits, [KINDS[i % KINDS.size]]))
    Metrics.observe(shared.times, i % 5)
    Metrics.count_float(shared.seconds, 0.1)
  end

  ok()
end

def value(page: String, name: String) -> Result[Float]
  for line in page.split("\n")
    return line.slice(name.size + 1, line.size - name.size - 1).to_f if line.start_with?("#{name} ")
  end

  error("no #{name} in the page")
end

# The count of a page, after the checks that hold while others write: the buckets rise to the count, and the sum has
# at least what the counted observations need (each above `le="0.3"` is 0.4).
def count_of(page: String) -> Result[Float]
  last = 0.0
  for le in ["0.1", "0.2", "0.3", "+Inf"]
    bucket = try value(page, "time_seconds_bucket{le=\"#{le}\"}")
    return error("the buckets fall in #{page}") if bucket < last

    last = bucket
  end

  return error("the count is not that of +Inf in #{page}") if try value(page, "time_seconds_count") != last

  above = last - try value(page, "time_seconds_bucket{le=\"0.3\"}")
  return error("the sum is behind in #{page}") if try value(page, "time_seconds_sum") < above * 0.4 - 0.001

  ok(last)
end

def totals() -> Result[Void]
  all = try shared()
  Metrics.observe(all.times, 0)
  writers = (1..WRITERS).to_a.map { |_| Task.spawn(-> { write(all) }) }
  seen = 0.0
  between = 0
  while writers.any?(->(writer) { writer.alive? })
    now = try count_of(Metrics.text(all.registry))
    return error("the count went from #{seen} to #{now}") if now < seen

    if now > seen and now < (WRITERS * WRITES).to_f
      between += 1
    end

    seen = now
  end

  for writer in writers
    try Task.await(writer)
  end

  puts("pages in between: #{between > 1}")
  print(Metrics.text(all.registry))
  ok()
end

def limit() -> Result[Void]
  registry = Metrics.registry(max_series: MAX_SERIES)
  hits = try Metrics.counters(registry, "hits_total", "Hits.", ["kind"])
  for done in Task.map((1..WRITERS).to_a, WRITERS, 20_000, ->(task) { hit_many(hits, task) })
    try done
  end

  lines = Metrics.text(registry).split("\n").select { |line| line.start_with?("hits_total{") }
  total = 0
  for line in lines
    total += try line.split(" ").last.to_i
  end

  puts("no more than the limit and the shared one: #{lines.size <= MAX_SERIES + 1}")
  puts("hits: #{total}")
  ok()
end

def hit_many(hits: Metrics.Family[Metrics.Counter], task: Int) -> Result[Void]
  for i in 1..100
    Metrics.count(Metrics.series(hits, ["#{task}-#{i}"]))
  end

  ok()
end
