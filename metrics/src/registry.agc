## Where the numbers are: the definitions of the metrics, their series, and one number for each slot of a series.
##
## A counter or a gauge has one slot. A histogram has a slot for each limit, one for what is above them all, and one
## for the sum. The slots are spread over `SHARDS` tables, so that writers of different series seldom wait for the
## lock of the same table. A series never goes away, so a handle to it stays right.

import Names from "names"

## The most limits of a histogram.
MAX_LIMITS = 100

## The most that a total may be, 2^62, and the least with a minus.
MAX_TOTAL = 4_611_686_018_427_387_904

## The most that one write may add or observe, 2^53: past it Prometheus, which reads every number as a Float, does not
## keep the last digits.
MAX_WRITE = 9_007_199_254_740_992

enum Kind
  Counter
  Gauge
  Histogram
end

struct Definition
  id: Int
  name: String
  kind: Kind
  help: String
  labels: List[String]
  per_unit: Int
  limits: List[Int]
end

struct Series
  definition: Int
  labels: String
  number: Int
end

struct Registry
  max_series: Int
  definitions: ATS[String, Definition]
  # By the id of the definition and the text of the labels.
  series: ATS[String, Series]
  # The labels that were asked for, by the id of the definition, in the order they came: see `room?`.
  asked: ATS[Int, List[String]]
  # The ids of the definitions with `max_series` series.
  full: ATS[Int, Bool]
  # The ids given so far.
  ids: ATS[Int, Int]
  # What `raise_to` was given.
  totals: ATS[String, Total]
  shards: List[ATS[Int, Int]]
end

struct Total
  first: Int
  value: Int
end

## What a handle writes to: the slots from `first` on in `table`.
struct Slots
  table: ATS[Int, Int]
  first: Int
end

enum Problem
  SeriesLimit
  Labels
  Value
end

def create(max_series: Int) -> Registry
  shards: List[ATS[Int, Int]] = []
  for _ in 1..SHARDS
    shards = shards.push(ATS.new())
  end

  registry = Registry(
    max_series: max_series,
    definitions: ATS.new(),
    series: ATS.new(),
    asked: ATS.new(),
    full: ATS.new(),
    ids: ATS.new(),
    totals: ATS.new(),
    shards: shards,
  )

  registry.definitions.put(PROBLEMS.name, PROBLEMS)
  registry
end

## Adds a metric. `definition.id` is set here.
def define(registry: Registry, definition: Definition) -> Result[Definition]
  try check(definition)
  try check_free(registry, definition)
  made = definition.with(id: registry.ids.add(LAST_ID, 1))
  return duplicate(made.name) if not registry.definitions.put_new(made.name, made)

  ok(made)
end

## The slots of the series with these values. A series that may not be made is the one of `OTHER`.
def slots(registry: Registry, definition: Definition, values: List[String]) -> Slots
  if values.size != definition.labels.size
    note(registry, definition, Problem.Labels)
    return other(registry, definition)
  end

  for value in values
    if value.size > Names.MAX_LABEL_LENGTH
      note(registry, definition, Problem.Labels)
      return other(registry, definition)
    end
  end

  labels = Names.pairs(definition.labels, values)
  case registry.series.get(key(definition, labels))
    ok(series) -> slots_of(registry, series)
    error(_) ->
      if not room?(registry, definition, labels)
        note(registry, definition, Problem.SeriesLimit)
        return other(registry, definition)
      end

      add_series(registry, definition, labels)
  end
end

## The slots of a metric without labels.
def only(registry: Registry, definition: Definition) -> Slots = add_series(registry, definition, "")

def slots_of(registry: Registry, series: Series) -> Slots
  Slots(table: registry.shards[series.number % SHARDS], first: series.number * SLOTS)
end

## Counts a write or a series that was refused, in `metrics_problems_total`.
def note(registry: Registry, definition: Definition, problem: Problem) -> Void
  slots = add_series(registry, PROBLEMS, Names.pairs(PROBLEMS.labels, [definition.name, label_of(problem)]))
  _ = slots.table.add(slots.first, 1)
end

## Raises the number in the first slot to `total`, or leaves it when it is there already.
##
## The number is the largest of the slot and of `totals` (`raised`), so a task that comes late with a lower total, or
## ends half way, takes nothing back. A total is only deleted when a larger one is in the table.
def raise_to(registry: Registry, slots: Slots, total: Int) -> Void
  before = slots.table.get(slots.first).unwrap_or(0)
  return if total <= before

  registry.totals.put(total_key(slots.first, total), Total(first: slots.first, value: total))
  slots.table.put(slots.first, total)
  registry.totals.delete(total_key(slots.first, before))
end

## The largest total of each first slot that `raise_to` was given. Deletes the others, which tasks that raised at the
## same time left.
def raised(registry: Registry) -> Map[Int, Int]
  largest: Map[Int, Int] = {}
  all = registry.totals.to_map.values
  for total in all
    if total.value > largest.get(total.first, 0)
      largest = largest.put(total.first, total.value)
    end
  end

  for total in all
    if total.value < largest.get(total.first, 0)
      registry.totals.delete(total_key(total.first, total.value))
    end
  end

  largest
end

## The definitions in the order they were made, those of the program first.
def definitions(registry: Registry) -> List[Definition]
  registry.definitions.to_map.values.sort_by(->(definition) { definition.id })
end

private

SHARDS = 16
# More than the slots of a histogram with `MAX_LIMITS`.
SLOTS = 128
LAST_ID = -1
LAST_SERIES = -2
OTHER = "other"

PROBLEMS = Definition(
  id: 1_000_000_000,
  name: "metrics_problems_total",
  kind: Kind.Counter,
  help: "Series and writes that a metric refused.",
  labels: ["metric", "problem"],
  per_unit: 1,
  limits: [],
)

HISTOGRAM_ENDS = ["_bucket", "_sum", "_count"]

def label_of(problem: Problem) -> String
  case problem
    Problem.SeriesLimit -> "series_limit"
    Problem.Labels -> "labels"
    Problem.Value -> "value"
  end
end

def total_key(first: Int, value: Int) -> String = "#{first}:#{value}"

def key(definition: Definition, labels: String) -> String = "#{definition.id}:#{labels}"

def other(registry: Registry, definition: Definition) -> Slots
  add_series(registry, definition, Names.pairs(definition.labels, definition.labels.map { |_| OTHER }))
end

# The first `max_series` different labels in `asked` have a place. That list only grows, at its end, so every task that
# asks for the same labels gets the same answer, and one that ends half way holds up nobody. It stops growing when the
# metric is full: all with a place then have a series, and are found without coming here.
def room?(registry: Registry, definition: Definition, labels: String) -> Bool
  id = definition.id
  return registry.series.has_key?(key(definition, labels)) if registry.full.has_key?(id)
  return true if registry.asked.push(id, labels) < registry.max_series

  asked: List[String] = registry.asked.get(id).unwrap_or([])
  placed = asked.uniq.take(registry.max_series)
  if placed.size == registry.max_series
    for each in placed
      _ = add_series(registry, definition, each)
    end

    registry.full.put(id, true)
  end

  placed.include?(labels)
end

# `put_new` is the one step that makes a series. Of two tasks that make the same one, the second takes that of
# the first.
def add_series(registry: Registry, definition: Definition, labels: String) -> Slots
  name = key(definition, labels)
  case registry.series.get(name)
    ok(series) -> slots_of(registry, series)
    error(_) ->
      made = Series(definition: definition.id, labels: labels, number: registry.ids.add(LAST_SERIES, 1))
      _ = registry.series.put_new(name, made)
      slots_of(registry, registry.series.get(name).unwrap_or(made))
  end
end

def check(definition: Definition) -> Result[Void]
  try Names.check_metric(definition.name)
  try Names.check_labels(definition.labels)
  counter = definition.kind == Kind.Counter
  if counter != definition.name.end_with?("_total")
    return error("metrics: #{definition.name}: _total is the end of a counter, and only of one", kind: "metrics.name")
  end

  if definition.per_unit < 1
    return error("metrics: #{definition.name}: per_unit is #{definition.per_unit}, not 1 or more", kind: "argument")
  end

  return ok() if definition.kind != Kind.Histogram

  check_limits(definition)
end

def check_limits(definition: Definition) -> Result[Void]
  limits = definition.limits
  if limits.empty? or limits.size > MAX_LIMITS
    return error("metrics: #{definition.name}: #{limits.size} limits, not 1 to #{MAX_LIMITS}", kind: "argument")
  end

  for i in 1...limits.size
    if limits[i] <= limits[i - 1]
      return error("metrics: #{definition.name}: the limits #{limits} do not rise", kind: "argument")
    end
  end

  if limits[0] < -MAX_WRITE or limits[limits.size - 1] > MAX_WRITE
    return error("metrics: #{definition.name}: a limit of #{limits} is past 2^53", kind: "argument")
  end

  ok()
end

# The lines of a histogram `x` are named `x_bucket`, `x_sum` and `x_count`: no other metric may have such a name.
def check_free(registry: Registry, definition: Definition) -> Result[Void]
  name = definition.name
  return duplicate(name) if registry.definitions.has_key?(name)

  for ending in HISTOGRAM_ENDS
    if definition.kind == Kind.Histogram and registry.definitions.has_key?("#{name}#{ending}")
      return duplicate("#{name}#{ending}")
    end

    if name.end_with?(ending)
      case registry.definitions.get(name.slice(0, name.size - ending.size))
        ok(found) if found.kind == Kind.Histogram -> return duplicate(name)
        _ -> nil
      end
    end
  end

  ok()
end

def duplicate[T](name: String) -> Result[T] = error("metrics: #{name} is there already", kind: "metrics.duplicate")
