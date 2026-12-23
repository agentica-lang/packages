## The programs under test of `page.feature`: the argument says which page to print.

import Metrics from "../src/metrics"

private

NAN_BITS = 9_221_120_237_041_090_560
INFINITY_BITS = 9_218_868_437_227_405_312

def main() -> Void
  registry = Metrics.registry(max_series: 2)
  done = case System.args()[0]
    "kinds" -> kinds(registry)
    "escapes" -> escapes(registry)
    "limit" -> limit(registry)
    "refused" -> refused(registry)
    "writes" -> writes(registry)
    "full" -> full(registry)
    "largest" -> largest(registry)
    _ -> error("no such page")
  end

  done.unwrap!
end

def kinds(registry: Metrics.Registry) -> Result[Void]
  packets = try Metrics.counters(registry, "packets_total", "Packets read.", ["kind", "way"])
  bytes = try Metrics.counter(registry, "bytes_total", "Bytes read.")
  _unused = try Metrics.gauges(registry, "rooms", "Never written.", ["room"])
  players = try Metrics.gauge(registry, "players", "Players online.")
  load = try Metrics.gauge(registry, "load_ratio", "Load, 0 to 1.", per_unit: 1_000_000)
  limits = [5, 100, 2_000]
  ticks = try Metrics.histograms(registry, "tick_seconds", "Time of a tick.", ["map"], limits, per_unit: 1_000)
  walk = Metrics.series(packets, ["walk", "in"])
  Metrics.count(walk)
  Metrics.count(walk, 2)
  Metrics.count(Metrics.series(packets, ["chat", "in"]))
  for _ in 1..4
    Metrics.count(bytes, 9_007_199_254_740_991)
  end

  Metrics.set(players, 5)
  Metrics.add(players, -7)
  Metrics.set_float(load, 0.25)
  tick = Metrics.series(ticks, ["1"])
  for ms in [0, 5, 6, 100, 1_999, 2_001, 60_000]
    Metrics.observe(tick, ms)
  end

  Metrics.observe_float(tick, 0.0051)
  print(Metrics.text(registry, [-> { Metrics.add(players, 40) }]))
  ok()
end

def escapes(registry: Metrics.Registry) -> Result[Void]
  odd = try Metrics.gauges(registry, "odd", "A \\ and\na line.", ["value"])
  Metrics.set(Metrics.series(odd, ["say \"hi\"\\\nbye ñ }"]), 1)
  print(Metrics.text(registry))
  ok()
end

def limit(registry: Metrics.Registry) -> Result[Void]
  hits = try Metrics.counters(registry, "hits_total", "Hits.", ["path"])
  for path in ["/a", "/b", "/c", "/d", "/a", "/b"]
    Metrics.count(Metrics.series(hits, [path]))
  end

  long = List.repeat("x", 129).join("")
  Metrics.count(Metrics.series(hits, [long]))
  Metrics.count(Metrics.series(hits, ["/a", "/b"]))
  print(Metrics.text(registry))
  ok()
end

def writes(registry: Metrics.Registry) -> Result[Void]
  hits = try Metrics.counter(registry, "hits_total", "Hits.")
  load = try Metrics.gauge(registry, "load_ratio", "Load.", per_unit: 1_000)
  Metrics.count(hits, 3)
  Metrics.count(hits, -1)
  Metrics.count_to(hits, 9)
  Metrics.count_to(hits, 4)
  Metrics.set_float(load, 0.5)
  Metrics.set_float(load, Float.from_bits(NAN_BITS.to_uint64!))
  Metrics.set_float(load, Float.from_bits(INFINITY_BITS.to_uint64!))
  Metrics.add(load, 9_223_372_036_854_775_807)
  print(Metrics.text(registry))
  ok()
end

# 512 of these are 2^62, the most a total may be.
def full(registry: Metrics.Registry) -> Result[Void]
  most = 9_007_199_254_740_992
  hits = try Metrics.counter(registry, "hits_total", "Hits.")
  level = try Metrics.gauge(registry, "level", "Level.")
  depth = try Metrics.gauge(registry, "depth", "Depth.")
  times = try Metrics.histogram(registry, "time_seconds", "Times.", [1])
  for _ in 1..1_100
    Metrics.count(hits, most)
    Metrics.add(level, most)
    Metrics.add(depth, -most)
    Metrics.observe(times, most)
  end

  print(Metrics.text(registry))
  ok()
end

# The totals that are only just past 2^62 stay there, and `count_to` and `set` take all up to it.
def largest(registry: Metrics.Registry) -> Result[Void]
  near = 4_611_686_018_427_387_900
  hits = try Metrics.counter(registry, "hits_total", "Hits.")
  level = try Metrics.gauge(registry, "level", "Level.")
  busy = try Metrics.counter(registry, "busy_seconds_total", "Busy.", per_unit: 1_000_000_000)
  Metrics.count_to(busy, 9_007_199_254_740_993)
  Metrics.count_to(hits, near)
  Metrics.set(level, -near)
  Metrics.add(level, 1)
  for _ in 1..2
    Metrics.count(hits, 9)
    Metrics.add(level, -9)
    print(Metrics.text(registry))
  end

  Metrics.set(level, near + 5)
  Metrics.count_to(hits, near + 5)
  print(Metrics.text(registry))
  ok()
end

def refused(registry: Metrics.Registry) -> Result[Void]
  _ = try Metrics.histogram(registry, "tick_seconds", "Ticks.", [1])
  tell(Metrics.gauge(registry, "", ""))
  tell(Metrics.gauge(registry, "2nd", ""))
  tell(Metrics.gauge(registry, "map players", ""))
  tell(Metrics.gauge(registry, "tick_seconds", ""))
  tell(Metrics.gauge(registry, "tick_seconds_count", ""))
  tell(Metrics.counter(registry, "hits", ""))
  tell(Metrics.gauge(registry, "hits_total", ""))
  tell(Metrics.gauges(registry, "maps", "", ["map-id"]))
  tell(Metrics.gauges(registry, "maps", "", ["__map"]))
  tell(Metrics.gauges(registry, "maps", "", ["map", "map"]))
  tell(Metrics.histogram(registry, "waits", "", []))
  tell(Metrics.histogram(registry, "waits", "", [5, 5]))
  tell(Metrics.histogram(registry, "waits", "", [5], per_unit: 0))
  tell(Metrics.histogram(registry, "waits", "", [5, 9_007_199_254_740_993]))
  tell(Metrics.histogram(registry, "waits", "", [5]))
  ok()
end

def tell[T](made: Result[T]) -> Void
  case made
    ok(_) -> puts("made")
    error(e) -> puts(e.kind)
  end
end
