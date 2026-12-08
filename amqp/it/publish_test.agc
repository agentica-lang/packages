import Amqp from "../src/amqp"
import Content from "../src/content"
import Env from "env"
import Session from "../src/session"

# `publish` and its confirms on a real RabbitMQ, for what the scripted broker of the fast tier cannot show: that the
# broker keeps what is published, and that it returns a `mandatory` message with the header that joins the return to
# its publish. Each test uses names of its own (Env.unique), so the tests share a broker.
private

WAIT_MS = 10_000

# A channel in confirm mode, and a queue of its own on it.
struct Setup
  connection: Amqp.Connection
  chan: Amqp.Chan
  queue: String
end

def connect() -> Result[Amqp.Connection] = Amqp.connect(Env.show(try Env.broker()))

def setup() -> Result[Setup]
  connection = try connect()
  chan = try Amqp.open(connection)
  try Amqp.confirm_select(chan)
  queue = Env.unique("amqp-publish")
  _ = try Amqp.declare_queue(chan, queue)
  ok(Setup(connection: connection, chan: chan, queue: queue))
end

def finish(setup: Setup) -> Result[Void]
  _ = try Amqp.delete_queue(setup.chan, setup.queue)
  try Amqp.close_channel(setup.chan)
  Amqp.close(setup.connection)
end

# What a confirm says as one text.
def text(outcome: Amqp.Outcome) -> String
  case outcome
    Amqp.Outcome.Acked -> "acked"
    Amqp.Outcome.Nacked -> "nacked"
    Amqp.Outcome.Returned(returned) ->
      "returned #{returned.code} #{returned.text} #{returned.exchange} #{returned.routing_key}"
  end
end

def test_a_published_message_is_read_back_with_its_properties_and_without_the_number_header() -> Result[Void]
  on = try setup()
  message = Amqp.Message(
    body: "hello".bytes,
    content_type: some("text/plain"),
    persistent: true,
    headers: {"k": Amqp.Value.Text("v")},
    message_id: some("m1"),
  )

  number = (try Amqp.publish(on.chan, "", on.queue, message, mandatory: true)).unwrap!
  try Test.eq(text(try Amqp.await_confirm(on.chan, number, WAIT_MS)), "acked")
  got = (try Session.get(on.chan, on.queue)).unwrap!
  try Test.eq(Content.message_of(got.content), message)
  try finish(on)
  ok()
end

def test_a_mandatory_message_that_no_queue_takes_is_returned_with_its_exchange_and_key() -> Result[Void]
  on = try setup()
  exchange = Env.unique("amqp-nowhere")
  try Amqp.declare_exchange(on.chan, exchange, "direct")
  number = (try Amqp.publish(on.chan, exchange, "nowhere", Amqp.Message(body: "lost".bytes), mandatory: true)).unwrap!
  try Test.eq(text(try Amqp.await_confirm(on.chan, number, WAIT_MS)), "returned 312 NO_ROUTE #{exchange} nowhere")

  try Amqp.delete_exchange(on.chan, exchange)
  try finish(on)
  ok()
end

def test_await_confirms_over_a_mix_of_acked_and_returned_gives_the_map() -> Result[Void]
  on = try setup()
  exchange = Env.unique("amqp-nowhere")
  try Amqp.declare_exchange(on.chan, exchange, "direct")
  one = Amqp.Message(body: "one".bytes)
  try Test.eq(try Amqp.publish(on.chan, "", on.queue, one, mandatory: true), some(1))
  try Test.eq(try Amqp.publish(on.chan, exchange, "nowhere", one, mandatory: true), some(2))
  try Test.eq(try Amqp.publish(on.chan, "", on.queue, one), some(3))
  found = try Amqp.await_confirms(on.chan, WAIT_MS)
  try Test.eq(found.keys, [1, 2, 3])
  try Test.eq(
    found.keys.map { |number| text(found.get(number).unwrap!) },
    ["acked", "returned 312 NO_ROUTE #{exchange} nowhere", "acked"],
  )

  try Amqp.delete_exchange(on.chan, exchange)
  try finish(on)
  ok()
end
