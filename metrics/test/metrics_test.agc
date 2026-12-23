## What a write costs the task that makes it, in steps (`System.Profile.steps`), the same on every run: a write that
## built a text or a list, or looked for its series, would be far past these. And the numbers of the process.

import Metrics from "../src/metrics"

private

COUNT_STEPS = 50
OBSERVE_STEPS = 140

def steps(body: Fn[Void]) -> Int
  before = System.Profile.steps()
  body.call()
  System.Profile.steps() - before
end

def wait() -> Result[Void]
  Task.sleep(10_000)
  ok()
end

def main() -> Void
  Test.run([
    Test.test("a write is a few steps, however many series there are") do
      registry = Metrics.registry()
      hits = try Metrics.counters(registry, "hits_total", "Hits.", ["kind"])
      times = try Metrics.histogram(registry, "time_seconds", "Times.", [1, 2, 5, 10, 20])
      hit = Metrics.series(hits, ["0"])
      few = steps(-> { Metrics.count(hit) })
      for i in 1..500
        Metrics.count(Metrics.series(hits, ["#{i}"]))
      end

      try Test.eq(steps(-> { Metrics.count(hit) }), few)
      try Test.assert(few <= COUNT_STEPS, "a count took #{few} steps")
      used = steps(-> { Metrics.observe(times, 15) })
      Test.assert(used <= OBSERVE_STEPS, "an observation took #{used} steps")
    end,
    Test.test("the numbers of the process are there from the start, and are read again for a page") do
      registry = Metrics.registry()
      read = try Metrics.process(registry)
      page = Metrics.text(registry)
      try Test.assert(page.include?("\nprocess_start_time_seconds 1"), page)
      try Test.assert(not page.include?("agentica_heap_bytes 0\n"), "the heap was not read when it was made")
      waiting = Task.spawn(&wait)
      now = Task.pending_count
      after = Metrics.text(registry, [read])
      Task.cancel(waiting)
      _ = Task.await(waiting)
      try Test.assert(not page.include?("agentica_tasks #{now}\n"), page)
      Test.assert(after.include?("agentica_tasks #{now}\n"), after)
    end,
  ])
end
