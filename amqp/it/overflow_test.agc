import Amqp from "../src/amqp"
import Queues from "queues"

# A reader that does not read, on a real RabbitMQ. It is a file of its own because it moves 1003 messages, which takes
# 5 000 000 steps: `it/run.sh` gives this file more steps for a test than the others.
private

# With no limit of prefetch the events hold 1002 messages and the next one does not fit, so the consumer is cancelled.
# Every message that was sent goes back to the queue (rejected with `requeue`), the events close with `amqp.limit`, and
# nothing stays unacked. The reader does not read until the events are closed, and the test then waits for the broker
# to show all
# the messages ready again.
def test_a_reader_that_does_not_read_is_cancelled_and_every_message_goes_back_to_the_queue() -> Result[Void]
  on = try Queues.setup()
  total = 1_003
  try Queues.publish(on, total)
  try Amqp.qos(on.chan, 0)
  consumer = try Amqp.consume(on.chan, on.queue)
  for _ in 1..400
    break if consumer.events.closed?

    Task.sleep(25)
  end

  case consumer.events.recv(0)
    ok(_) -> return error("the events gave a message")
    error(e) -> try Test.eq(e.kind, "amqp.limit")
  end

  try Queues.wait_for_messages(on, total)
  try Queues.finish(on)
  ok()
end
