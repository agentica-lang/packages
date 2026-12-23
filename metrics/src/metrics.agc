## Counters, gauges and histograms that the tasks of a program keep in memory, and their text for Prometheus.
##
## A metric is made once, and gives a handle; a write with a handle is one step in a shared table (two for a histogram, a
## few for `count_to`) and never fails, waits for a reader or stops the program. What cannot be written is counted in
## `metrics_problems_total`.
##
## Every number is kept as an integer, so the sums of many tasks are exact. `per_unit` says how many of what is written
## make one of the unit in the name: a time taken in milliseconds for `tick_seconds` has `per_unit: 1000`.

import Store from "registry"
import Text from "text"

## The `Content-Type` of `text`.
CONTENT_TYPE = "text/plain; version=0.0.4; charset=utf-8"

## The metrics of a program. Make one in `main` and pass it on.
struct Registry
  private

  store: Store.Registry
end

## A number that only goes up.
struct Counter
  private

  core: Core
end

## A number that goes up and down.
struct Gauge
  private

  core: Core
end

## How many observations were at most each of some limits, their count and their sum.
struct Histogram
  private

  core: Core
end

## A metric with labels: `series` gives the handle of one set of values.
struct Family[M]
  private

  store: Store.Registry
  definition: Store.Definition
  handle: Fn[Core, M]
end

## An empty registry. Each metric gets at most `max_series` sets of label values (at least 1).
def registry(max_series: Int = 1_000) -> Registry = Registry(store: Store.create([max_series, 1].max.unwrap!))

## Makes a counter, whose name ends in `_total`.
def counter(registry: Registry, name: String, help: String, per_unit: Int = 1) -> Result[Counter]
  family = try counters(registry, name, help, [], per_unit)
  ok(only(family))
end

## Makes a counter with labels.
def counters(
  registry: Registry,
  name: String,
  help: String,
  labels: List[String],
  per_unit: Int = 1,
) -> Result[Family[Counter]]
  definition = try define(registry, Store.Kind.Counter, name, help, labels, per_unit, [])
  ok(Family(store: registry.store, definition: definition, handle: ->(core) { Counter(core: core) }))
end

## Makes a gauge.
def gauge(registry: Registry, name: String, help: String, per_unit: Int = 1) -> Result[Gauge]
  family = try gauges(registry, name, help, [], per_unit)
  ok(only(family))
end

## Makes a gauge with labels.
def gauges(
  registry: Registry,
  name: String,
  help: String,
  labels: List[String],
  per_unit: Int = 1,
) -> Result[Family[Gauge]]
  definition = try define(registry, Store.Kind.Gauge, name, help, labels, per_unit, [])
  ok(Family(store: registry.store, definition: definition, handle: ->(core) { Gauge(core: core) }))
end

## Makes a histogram. The `limits` rise, and are in what is written, as the values are; `+Inf` is added.
def histogram(
  registry: Registry,
  name: String,
  help: String,
  limits: List[Int],
  per_unit: Int = 1,
) -> Result[Histogram]
  family = try histograms(registry, name, help, [], limits, per_unit)
  ok(only(family))
end

## Makes a histogram with labels.
def histograms(
  registry: Registry,
  name: String,
  help: String,
  labels: List[String],
  limits: List[Int],
  per_unit: Int = 1,
) -> Result[Family[Histogram]]
  definition = try define(registry, Store.Kind.Histogram, name, help, labels, per_unit, limits)
  ok(Family(store: registry.store, definition: definition, handle: ->(core) { Histogram(core: core) }))
end

## The handle of one set of label values, in the order of the labels. Keep it where the values are known before: this
## builds a text and looks it up. Past `max_series`, and for values that do not fit, it is the series whose values are
## all `other`.
def series[M](family: Family[M], values: List[String]) -> M
  family.handle.call(core(family, Store.slots(family.store, family.definition, values)))
end

## Adds to a counter. A `by` below 0 is refused.
def count(counter: Counter, by: Int = 1) -> Void
  core = counter.core
  return refuse(core) if by < 0 or by > Store.MAX_WRITE

  _ = add_within(core, core.first, by)
end

## Raises a counter to a total that something else keeps, for a write just before the page is read. A `total` below the
## counter changes nothing. Not for a counter that `count` writes to.
def count_to(counter: Counter, total: Int) -> Void
  core = counter.core
  return refuse(core) if not holds?(total)

  Store.raise_to(core.store, Store.Slots(table: core.table, first: core.first), total)
end

## Sets a gauge.
def set(gauge: Gauge, value: Int) -> Void
  core = gauge.core
  return refuse(core) if not holds?(value)

  core.table.put(core.first, value)
end

## Adds to a gauge; a `by` below 0 takes away.
def add(gauge: Gauge, by: Int) -> Void
  core = gauge.core
  return refuse(core) if by < -Store.MAX_WRITE or by > Store.MAX_WRITE

  _ = add_within(core, core.first, by)
end

## Puts one value in a histogram.
def observe(histogram: Histogram, value: Int) -> Void
  core = histogram.core
  return refuse(core) if value < -Store.MAX_WRITE or value > Store.MAX_WRITE

  limits = core.definition.limits
  size = limits.size
  bucket = 0
  while bucket < size and value > limits[bucket]
    bucket += 1
  end

  # The sum first: `Text` reads it last.
  if add_within(core, core.first + size + 1, value)
    _ = core.table.add(core.first + bucket, 1)
  end
end

## `count` of a Float in the unit of the name, rounded to a part of `per_unit`.
def count_float(counter: Counter, by: Float) -> Void
  case parts(counter.core, by)
    some(whole) -> count(counter, whole)
    none -> refuse(counter.core)
  end
end

## `set` with a Float in the unit of the name, rounded to a part of `per_unit`.
def set_float(gauge: Gauge, value: Float) -> Void
  case parts(gauge.core, value)
    some(whole) -> set(gauge, whole)
    none -> refuse(gauge.core)
  end
end

## `observe` of a Float in the unit of the name, rounded to a part of `per_unit`.
def observe_float(histogram: Histogram, value: Float) -> Void
  case parts(histogram.core, value)
    some(whole) -> observe(histogram, whole)
    none -> refuse(histogram.core)
  end
end

## The page for Prometheus. The functions of `before` run first, in this task: they set the gauges that are only asked
## for now. Writers go on meanwhile.
def text(registry: Registry, before: List[Fn[Void]] = []) -> String
  for refresh in before
    refresh.call()
  end

  Text.page(registry.store)
end

## Makes the metrics of the process (its heap, its collections, its tasks, and the time of this call as its start), and
## gives the function that reads them again, for `before` of `text`.
def process(registry: Registry) -> Result[Fn[Void]]
  started = try gauge(
    registry,
    "process_start_time_seconds",
    "When the program made its metrics, in Unix time.",
    1_000,
  )

  heap = try gauge(registry, "agentica_heap_bytes", "Memory that the heap has from the system.")
  collections = try counter(registry, "agentica_gc_collections_total", "Collections of the heap.")
  tasks = try gauge(registry, "agentica_tasks", "Tasks that have not ended, without main.")
  set(started, Time.now_ms)
  read_process(heap, collections, tasks)
  read: Fn[Void] = -> { read_process(heap, collections, tasks) }
  ok(read)
end

private

struct Core
  table: ATS[Int, Int]
  first: Int
  store: Store.Registry
  definition: Store.Definition
end

def define(
  registry: Registry,
  kind: Store.Kind,
  name: String,
  help: String,
  labels: List[String],
  per_unit: Int,
  limits: List[Int],
) -> Result[Store.Definition]
  Store.define(
    registry.store,
    Store.Definition(id: 0, name: name, kind: kind, help: help, labels: labels, per_unit: per_unit, limits: limits),
  )
end

def core[M](family: Family[M], slots: Store.Slots) -> Core
  Core(table: slots.table, first: slots.first, store: family.store, definition: family.definition)
end

def only[M](family: Family[M]) -> M = family.handle.call(core(family, Store.only(family.store, family.definition)))

# False for a write that would pass the most: the total then stays at the most, so a counter that is full never goes
# back. The end of Int, where `ATS.add` halts, is far: 512 tasks would have to be between the two steps with
# the largest
# value. A `set`, or an `add` the other way, between them is lost, and a task cancelled there leaves the total to the
# next write: a page shows the most until then (`Text`).
def add_within(core: Core, slot: Int, by: Int) -> Bool
  total = core.table.add(slot, by)
  return true if total <= Store.MAX_TOTAL and total >= -Store.MAX_TOTAL

  core.table.put(slot, total.clamp(-Store.MAX_TOTAL, Store.MAX_TOTAL))
  refuse(core)
  false
end

def holds?(value: Int) -> Bool = value >= -Store.MAX_TOTAL and value <= Store.MAX_TOTAL

def refuse(core: Core) -> Void
  Store.note(core.store, core.definition, Store.Problem.Value)
end

# None for a value that no Int holds: `NaN` compares false.
def parts(core: Core, value: Float) -> Optional[Int]
  scaled = value * core.definition.per_unit.to_f
  return none if not (scaled.abs <= Store.MAX_TOTAL.to_f)

  some(scaled.round)
end

def read_process(heap: Gauge, collections: Counter, tasks: Gauge) -> Void
  stat = GC.stat
  set(heap, stat.heap_bytes)
  count_to(collections, stat.count)
  set(tasks, Task.pending_count)
end
