## What a task that ended half way leaves behind, put there by hand, so no test depends on a race.

import Registry from "../src/registry"
import Text from "../src/text"

private

def counter(registry: Registry.Registry, labels: List[String]) -> Result[Registry.Definition]
  Registry.define(
    registry,
    Registry.Definition(
      id: 0,
      name: "hits_total",
      kind: Registry.Kind.Counter,
      help: "Hits.",
      labels: labels,
      per_unit: 1,
      limits: [],
    ),
  )
end

def has(registry: Registry.Registry, line: String) -> Result[Void]
  page = Text.page(registry)
  Test.assert(page.include?("\n#{line}\n"), "no #{line} in #{page}")
end

def main() -> Void
  Test.run([
    Test.test("a total whose task never wrote the slot is on the page, and a late lower one does not hide it") do
      registry = Registry.create(10)
      slots = Registry.only(registry, try counter(registry, []))
      registry.totals.put("#{slots.first}:9", Registry.Total(first: slots.first, value: 9))
      try has(registry, "hits_total 9")
      Registry.raise_to(registry, slots, 7)
      try has(registry, "hits_total 9")
      Test.eq(registry.totals.to_map.values.map { |total| total.value }, [9])
    end,
    Test.test("a total past the most, whose task did not put it back, is the most on the page") do
      registry = Registry.create(10)
      slots = Registry.only(registry, try counter(registry, []))
      slots.table.put(slots.first, Registry.MAX_TOTAL + 5)
      has(registry, "hits_total #{Registry.MAX_TOTAL}")
    end,
    Test.test("raising a counter leaves one total, with or without a page") do
      registry = Registry.create(10)
      slots = Registry.only(registry, try counter(registry, []))
      for total in 1..20
        Registry.raise_to(registry, slots, total)
      end

      try Test.eq(registry.totals.size, 1)
      has(registry, "hits_total 20")
    end,
    Test.test("labels whose task never made the series keep their place, and it is made when the metric is full") do
      registry = Registry.create(2)
      hits = try counter(registry, ["kind"])
      _ = registry.asked.push(hits.id, "kind=\"a\"")
      for kind in ["b", "c", "a"]
        slots = Registry.slots(registry, hits, [kind])
        _ = slots.table.add(slots.first, 1)
      end

      for line in ["hits_total{kind=\"a\"} 1", "hits_total{kind=\"b\"} 1", "hits_total{kind=\"other\"} 1"]
        try has(registry, line)
      end

      ok()
    end,
  ])
end
