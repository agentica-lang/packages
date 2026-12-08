import Stream from "../src/stream"

private

## Each item sends `+` when it starts and `-` when it ends into `events`, a mailbox that keeps the order of the sends.
def tracked(events: Channel[String], sleep_ms: Int) -> Fn[Int, Result[Int]]
  ->(n: Int) {
    _ = events.send("+", 0)
    Task.sleep(sleep_ms)
    _ = events.send("-", 0)
    ok(n * 10)
  }
end

def drain(events: Channel[String]) -> List[String]
  events.close
  events.lazy(0).to_a.unwrap_or([])
end

def most_running(events: List[String]) -> Int
  running = 0
  most = 0
  for event in events
    if event == "+"
      running = running + 1
    else
      running = running - 1
    end

    if running > most
      most = running
    end
  end

  most
end

def slow_first(n: Int) -> Result[Int]
  Task.sleep((5 - n) * 60)
  ok(n)
end

def risky(n: Int) -> Result[Int]
  return error("two is refused", kind: "test.refused") if n == 2

  if n == 3
    Task.sleep(5_000)
  end

  ok([10, 20, 30, 40][n * 10])
end

def double(n: Int) -> Result[Int] = ok(n * 2)

def test_no_more_than_max_concurrency_items_run_at_once() -> Result[Void]
  events: Channel[String] = Channel.new()
  results = try Stream.async_map((1..12).to_a, tracked(events, 20), max_concurrency: 3).to_a
  try Test.eq(results.map { |r| r.unwrap_or(0) }.sort, (1..12).to_a.map { |n| n * 10 })
  most = most_running(drain(events))
  Test.assert(most >= 2 and most <= 3, "#{most} items ran at once")
end

def test_a_consumer_that_takes_nothing_holds_the_producer_back() -> Result[Void]
  events: Channel[String] = Channel.new()
  stream = Stream.async_map((1..20).to_a, tracked(events, 1), max_concurrency: 2)
  Task.sleep(200)
  started = drain(events).count { |e| e == "+" }
  try Test.assert(started <= 4, "#{started} items started with nothing taken")
  Test.eq((try stream.to_a).size, 20)
end

def test_ordered_results_come_in_input_order_even_when_later_items_end_first() -> Result[Void]
  try Test.eq(
    try Stream.async_map([1, 2, 3, 4], &slow_first, max_concurrency: 4, ordered: true).to_a,
    [ok(1), ok(2), ok(3), ok(4)],
  )

  Test.eq(try Stream.async_map([1, 2, 3, 4], &slow_first, max_concurrency: 4).to_a, [ok(4), ok(3), ok(2), ok(1)])
end

def test_an_error_a_crash_or_a_timeout_stays_with_its_own_item() -> Result[Void]
  results = try Stream.async_map([0, 1, 2, 3], &risky, ordered: true, timeout_ms: 300).to_a
  try Test.eq(results[0], ok(10))
  try Test.eq(results.map { |r| r.ok? }, [true, false, false, false])
  kinds = results.drop(1).map do |r|
    case r
      ok(_) -> ""
      error(e) -> e.kind
    end
  end

  Test.eq(kinds, ["task.crashed", "test.refused", "stream.timeout"])
end

def test_no_items_give_an_empty_stream_and_a_bad_limit_an_error() -> Result[Void]
  empty: List[Int] = []
  try Test.eq(try Stream.async_map(empty, &double).to_a, [])
  try Test.error?(Stream.async_map([1], &double, max_concurrency: 0).to_a)
  try Test.error?(Stream.async_map([1], &double, max_concurrency: 1025).to_a)
  try Test.error?(Stream.async_map([1], &double, timeout_ms: 0).to_a)
  Test.error?(Stream.async_map([1], &double, timeout_ms: 86_400_001).to_a)
end

def test_a_reader_that_stops_ends_the_stream_and_its_tasks() -> Result[Void]
  events: Channel[String] = Channel.new()
  before = Task.pending_count()
  stream = Stream.async_map((1..10).to_a, tracked(events, 1), max_concurrency: 2, ordered: true, timeout_ms: 100)
  try Test.eq(try stream.first(1), [ok(10)])
  Task.sleep(1_600)
  try Test.eq(Task.pending_count(), before)
  try Test.assert(drain(events).count { |e| e == "+" } <= 5, "new items started after the reader stopped")
  started_ms = Time.monotonic_ms()
  late = stream.to_a
  try Test.assert(Time.monotonic_ms() - started_ms < 300, "the stream was not closed when its tasks gave up")
  case late
    ok(_) -> Test.assert(false, "a stream the reader left ended as complete")
    error(e) -> Test.eq(e.kind, "channel.timeout")
  end
end
