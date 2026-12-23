## The page: the metrics of a registry in the text format 0.0.4 of Prometheus.

import Names from "names"
import Registry from "registry"

## The metrics in the order they were made, the series of each by their labels.
def page(registry: Registry.Registry) -> String
  series = registry.series.to_map.values.group_by(->(one) { one.definition })
  raised = Registry.raised(registry)
  lines: List[String] = []
  for definition in Registry.definitions(registry)
    found = series.get(definition.id, [])
    next if found.empty?

    lines = lines.push("# HELP #{definition.name} #{Names.escape_help(definition.help)}")
    lines = lines.push("# TYPE #{definition.name} #{definition.kind.name.downcase}")
    bounds = definition.limits.map { |limit| number(limit, definition.per_unit) }
    for one in found.sort_by(->(each) { each.labels })
      slots = Registry.slots_of(registry, one)
      if definition.kind == Registry.Kind.Histogram
        lines = histogram(lines, definition, bounds, one.labels, slots)
      else
        value = [read(slots, 0), raised.get(slots.first, MIN)].max.unwrap!
        lines = lines.push("#{definition.name}#{braces(one.labels)} #{number(value, definition.per_unit)}")
      end
    end
  end

  return "" if lines.empty?

  lines.push("").join("\n")
end

private

MIN = -Registry.MAX_TOTAL

# A total past the most is about to be put back to the most (`Metrics.add_within`), so that is what is shown.
def read(slots: Registry.Slots, index: Int) -> Int
  slots.table.get(slots.first + index).unwrap_or(0).clamp(MIN, Registry.MAX_TOTAL)
end

def braces(labels: String) -> String
  return "" if labels == ""

  "{#{labels}}"
end

# A whole number is written with all its digits, which a Float would lose above 2^53.
def number(value: Int, per_unit: Int) -> String
  return "#{value / per_unit}" if value % per_unit == 0

  "#{value.to_f / per_unit.to_f}"
end

# `_count` is the sum of the buckets that were read, not a number of its own, so it is always that of `+Inf`. The sum
# is read last and written first (`Metrics.observe`), so it has every observation that is counted.
def histogram(
  before: List[String],
  definition: Registry.Definition,
  bounds: List[String],
  labels: String,
  slots: Registry.Slots,
) -> List[String]
  name = definition.name
  start = "#{name}_bucket{"
  if labels != ""
    start = "#{start}#{labels},"
  end

  lines = before
  count = 0
  for i in 0...bounds.size
    count += read(slots, i)
    lines = lines.push("#{start}le=\"#{bounds[i]}\"} #{count}")
  end

  count += read(slots, bounds.size)
  lines = lines.push("#{start}le=\"+Inf\"} #{count}")
  sum = number(read(slots, bounds.size + 1), definition.per_unit)
  lines = lines.push("#{name}_sum#{braces(labels)} #{sum}")
  lines.push("#{name}_count#{braces(labels)} #{count}")
end
