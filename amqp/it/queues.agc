## What the tests of consuming share: a connection with a queue of its own, messages to publish, and waits on the state
## of the broker.

import Amqp from "../src/amqp"
import Env from "env"

WAIT_MS = 10_000

# A channel in confirm mode, and a queue of its own on it.
struct Setup
  connection: Amqp.Connection
  chan: Amqp.Chan
  queue: String
end

def setup(options: Amqp.Options = Amqp.Options()) -> Result[Setup]
  connection = try Amqp.connect(Env.show(try Env.broker()), options)
  chan = try Amqp.open(connection)
  try Amqp.confirm_select(chan)
  queue = Env.unique("amqp-consume")
  _ = try Amqp.declare_queue(chan, queue)
  ok(Setup(connection: connection, chan: chan, queue: queue))
end

def finish(on: Setup) -> Result[Void]
  other = try Amqp.open(on.connection)
  _ = try Amqp.delete_queue(other, on.queue)
  Amqp.close(on.connection)
end

## `count` messages with the bodies `m<first>`, `m<first + 1>`, ..., to the queue of `on`, all confirmed by the broker.
def publish(on: Setup, count: Int, first: Int = 1) -> Result[Void]
  for number in first..(first + count - 1)
    _ = try Amqp.publish(on.chan, "", on.queue, Amqp.Message(body: "m#{number}".bytes))
  end

  outcomes = try Amqp.await_confirms(on.chan, WAIT_MS)
  Test.eq(outcomes.size, count)
end

## The next event as a delivery, or an error that says what came.
def next(consumer: Amqp.Consumer, timeout_ms: Int = WAIT_MS) -> Result[Amqp.Delivery]
  case consumer.events.recv(timeout_ms)
    ok(Amqp.Event.Delivered(delivery)) -> ok(delivery)
    ok(Amqp.Event.Cancelled(tag)) -> error("the consumer #{tag} was cancelled")
    ok(Amqp.Event.Ended(e)) -> error("the consumer ended: #{e.kind}")
    error(e) -> error("no event: #{e.kind}")
  end
end

def body(delivery: Amqp.Delivery) -> String = String.from_bytes(delivery.message.body).unwrap_or("?")

## The queue holds `count` ready messages once the broker says so (a put-back comes a moment after its cause).
def wait_for_messages(on: Setup, count: Int) -> Result[Void] = wait_for_ready(on.connection, on.queue, count)

def wait_for_ready(connection: Amqp.Connection, queue: String, count: Int) -> Result[Void]
  other = try Amqp.open(connection)
  for _ in 1..400
    state = try Amqp.declare_queue(other, queue, passive: true)
    if state.messages == count
      try Amqp.close_channel(other)
      return ok()
    end

    Task.sleep(25)
  end

  error("#{queue} did not get #{count} messages")
end
