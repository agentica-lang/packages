import Amqp from "../src/amqp"
import Env from "env"

# The cost of consuming on a real broker: `TOTAL` messages are published to `channels` queues, and one task for each
# channel reads its consumer and acks every message. Run it with a broker (`AMQP_TEST_URL`, see docs/testing.md):
# `agentica run it/bench_consume.agc` for 1 channel and for 100.
private

TOTAL = 9_000
WAIT_MS = 20_000

def publish(chan: Amqp.Chan, queue: String, count: Int) -> Result[Void]
  for _ in 1..count
    _ = try Amqp.publish(chan, "", queue, Amqp.Message(body: "0123456789".bytes))
  end

  _ = try Amqp.await_confirms(chan, WAIT_MS)
  ok()
end

def drain(chan: Amqp.Chan, queue: String, count: Int) -> Result[Int]
  consumer = try Amqp.consume(chan, queue)
  seen = 0
  while seen < count
    case consumer.events.recv(WAIT_MS)
      ok(Amqp.Event.Delivered(delivery)) ->
        try Amqp.ack(chan, delivery)
        seen += 1
      ok(_) -> return error("the consumer ended")
      error(e) -> return error("no event: #{e.kind}")
    end
  end

  try Amqp.cancel(chan, consumer)
  ok(seen)
end

def run(channels: Int) -> Result[Void]
  connection = try Amqp.connect(Env.show(try Env.broker()))
  each = TOTAL / channels
  chans: List[Amqp.Chan] = []
  queues: List[String] = []
  for _ in 1..channels
    chan = try Amqp.open(connection)
    try Amqp.confirm_select(chan)
    queue = Env.unique("amqp-bench")
    _ = try Amqp.declare_queue(chan, queue)
    try publish(chan, queue, each)
    chans = chans.append(chan)
    queues = queues.append(queue)
  end

  started = Time.monotonic_ms()
  found = Task.map(
    (0..(channels - 1)).to_a,
    channels,
    120_000,
    ->(index: Int) { drain(chans[index], queues[index], each) },
  )

  for each_found in found
    _ = try each_found
  end

  elapsed = Time.monotonic_ms() - started
  puts(
    "#{channels} channels: #{each * channels} messages in #{elapsed} ms (#{each * channels * 1000 / elapsed} msg/s)",
  )

  for index in 0..(channels - 1)
    _ = try Amqp.delete_queue(chans[index], queues[index])
  end

  Amqp.close(connection)
end

def main() -> Void
  for channels in [1, 100]
    case run(channels)
      ok(_) -> nil
      error(e) -> puts("#{channels} channels failed: #{e.kind} #{e.message}")
    end
  end
end
