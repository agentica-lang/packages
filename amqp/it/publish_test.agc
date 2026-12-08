import Messages from "../src/message"
import Amqp from "../src/amqp"
import Content from "../src/protocol/content"
import Env from "env"
import Session from "../src/session/session"
import Frames from "../src/protocol/frames"

# `publish` and its confirms on a real RabbitMQ, for what the scripted broker of the fast tier cannot show: that the
# broker keeps what is published, and that it returns a `mandatory` message with the header that joins the return to
# its publish. Each test uses names of its own (Env.unique), so the tests share a broker.
private

WAIT_MS = 10_000
SMALL_FRAME = 8_192
TASKS = 4
PER_TASK = 250

# A channel in confirm mode, and a queue of its own on it.
struct Setup
  connection: Amqp.Connection
  chan: Amqp.Chan
  queue: String
end

def connect(options: Amqp.Options = Amqp.Options()) -> Result[Amqp.Connection]
  Amqp.connect(Env.show(try Env.broker()), options)
end

def setup(options: Amqp.Options = Amqp.Options()) -> Result[Setup]
  connection = try connect(options)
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
  try Test.eq(Messages.message_of(got.content), message)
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

# The queue of `on` holds `count` messages once the broker has put them back (it does so a moment after a close).
def wait_for_messages(on: Setup, count: Int) -> Result[Void]
  for _ in 1..100
    state = try Amqp.declare_queue(on.chan, on.queue, passive: true)
    return ok() if state.messages == count

    Task.sleep(50)
  end

  error("#{on.queue} did not get #{count} messages")
end

# A body of `size` bytes with its two ends told apart, so a frame that is cut or repeated shows.
def body_of(size: Int) -> Bytes
  return "".bytes if size == 0

  ("a" * (size - 1) + "z").bytes
end

def round_trip(on: Setup, size: Int) -> Result[Void]
  message = Amqp.Message(
    body: body_of(size),
    content_type: some("application/octet-stream"),
    persistent: true,
    headers: {"size": Amqp.Value.Text("#{size}")},
    message_id: some("m#{size}"),
  )

  number = (try Amqp.publish(on.chan, "", on.queue, message)).unwrap!
  try Test.eq(text(try Amqp.await_confirm(on.chan, number, WAIT_MS)), "acked")
  got = (try Session.get(on.chan, on.queue)).unwrap!
  try Test.eq(got.content.body.size, size)
  Test.eq(Messages.message_of(got.content), message)
end

# A body of no bytes sends no body frame, one of a frame with the header (`frame_max - 8`) is one frame and one byte
# more is two, and a message of 3 MiB is many: each comes back with its properties unchanged.
def test_bodies_at_the_edges_of_a_frame_and_of_3_mib_come_back_with_their_properties() -> Result[Void]
  small = try setup(Amqp.Options(frame_max: SMALL_FRAME))
  for size in [0, 1, SMALL_FRAME - 8, SMALL_FRAME - 7, 3 * 1_048_576]
    try round_trip(small, size)
  end

  try finish(small)
  usual = try setup()
  for size in [131_072 - 8, 131_072 - 7, 3 * 1_048_576]
    try round_trip(usual, size)
  end

  try finish(usual)
  ok()
end

def publish_many(on: Setup, task: Int) -> Result[List[Int]]
  numbers: List[Int] = []
  for index in 1..PER_TASK
    message = Amqp.Message(body: "#{task}-#{index}".bytes)
    numbers = numbers.push((try Amqp.publish(on.chan, "", on.queue, message)).unwrap!)
  end

  ok(numbers)
end

# Four tasks publish on one channel: the 1000 messages are all in the queue once, and the 1000 numbers are 1 to 1000,
# each acked.
def test_four_tasks_publish_1000_messages_with_confirms_and_none_is_lost_or_doubled() -> Result[Void]
  on = try setup()
  sent = Task.map((1..TASKS).to_a, TASKS, 60_000, ->(task: Int) { publish_many(on, task) })
  numbers: List[Int] = []
  for each in sent
    numbers = numbers + try each
  end

  try Test.eq(numbers.sort(), (1..(TASKS * PER_TASK)).to_a)
  found = try Amqp.await_confirms(on.chan, WAIT_MS)
  try Test.eq(found.size, TASKS * PER_TASK)
  try Test.eq(found.keys.count { |number| text(found.get(number).unwrap!) == "acked" }, TASKS * PER_TASK)
  try Test.eq((try Amqp.declare_queue(on.chan, on.queue, passive: true)).messages, TASKS * PER_TASK)
  bodies: List[String] = []
  for _ in 1..(TASKS * PER_TASK)
    got = (try Session.get(on.chan, on.queue)).unwrap!
    bodies = bodies.push(try String.from_bytes(got.content.body))
  end

  expected = (1..TASKS).flat_map { |task| (1..PER_TASK).map { |index| "#{task}-#{index}" } }
  try Test.eq(bodies.sort(), expected.sort())
  try Test.eq(Session.get(on.chan, on.queue).unwrap!, none)
  try finish(on)
  ok()
end

# Two publishes with the same exchange and key, a binding removed between them: the first is routed and acked, the
# second is returned, and each number settles with its own outcome (the key cannot tell them apart, the header can).
def test_two_publishes_on_one_key_routed_differently_settle_as_acked_and_returned() -> Result[Void]
  on = try setup()
  exchange = Env.unique("amqp-routed")
  try Amqp.declare_exchange(on.chan, exchange, "direct")
  try Amqp.bind(on.chan, on.queue, exchange, "k")
  one = Amqp.Message(body: "one".bytes)
  try Test.eq(try Amqp.publish(on.chan, exchange, "k", one, mandatory: true), some(1))
  try Amqp.unbind(on.chan, on.queue, exchange, "k")
  try Test.eq(try Amqp.publish(on.chan, exchange, "k", one, mandatory: true), some(2))
  found = try Amqp.await_confirms(on.chan, WAIT_MS)
  try Test.eq(text(found.get(1).unwrap!), "acked")
  try Test.eq(text(found.get(2).unwrap!), "returned 312 NO_ROUTE #{exchange} k")

  try Amqp.delete_exchange(on.chan, exchange)
  try finish(on)
  ok()
end

# What RabbitMQ does with an alternate exchange, as seen: a `mandatory` message that the exchange cannot route but its
# alternate exchange can is routed there and is not returned; one that the alternate exchange cannot route either is
# returned.
def test_a_mandatory_message_is_returned_only_when_the_alternate_exchange_cannot_route_it_either() -> Result[Void]
  on = try setup()
  spare = Env.unique("amqp-spare")
  main = Env.unique("amqp-main")
  try Amqp.declare_exchange(on.chan, spare, "fanout")
  try Amqp.declare_exchange(on.chan, main, "direct", arguments: {"alternate-exchange": Amqp.Value.Text(spare)})
  message = Amqp.Message(body: "x".bytes)
  empty = (try Amqp.publish(on.chan, main, "nowhere", message, mandatory: true)).unwrap!
  try Test.eq(text(try Amqp.await_confirm(on.chan, empty, WAIT_MS)), "returned 312 NO_ROUTE #{main} nowhere")

  try Amqp.bind(on.chan, on.queue, spare, "")
  taken = (try Amqp.publish(on.chan, main, "nowhere", message, mandatory: true)).unwrap!
  try Test.eq(text(try Amqp.await_confirm(on.chan, taken, WAIT_MS)), "acked")
  try Test.eq((try Amqp.declare_queue(on.chan, on.queue, passive: true)).messages, 1)
  try Amqp.delete_exchange(on.chan, main)
  try Amqp.delete_exchange(on.chan, spare)
  try finish(on)
  ok()
end

# A publish to an exchange that is not there is not refused at once: the broker closes the channel with 404, and the
# confirm of the number fails with that close.
def test_a_publish_to_a_missing_exchange_closes_the_channel_and_fails_its_confirm() -> Result[Void]
  on = try setup()
  number = (try Amqp.publish(on.chan, Env.unique("amqp-missing"), "k", Amqp.Message(body: "x".bytes))).unwrap!
  try Test.eq(Env.outcome(Amqp.await_confirm(on.chan, number, WAIT_MS)), "amqp.closed.channel some(404)")
  try Test.eq(
    Env.outcome(Amqp.publish(on.chan, "", on.queue, Amqp.Message(body: "x".bytes))),
    "amqp.closed.channel some(404)",
  )

  Amqp.close(on.connection)
end

# A message that `get` gives with `no_ack` false stays unacknowledged on the broker, and when the channel closes the
# broker puts it back in the queue. That is the broker's half of a `get` whose answer comes after its caller gave up
# (the client would have no ack to send). That the client drops such an answer, and that the message is lost with
# `no_ack` true, are not tested here.
def test_a_message_taken_with_get_and_not_acked_is_back_in_its_queue_when_the_channel_closes() -> Result[Void]
  on = try setup()
  number = (try Amqp.publish(on.chan, "", on.queue, Amqp.Message(body: "keep".bytes))).unwrap!
  try Test.eq(text(try Amqp.await_confirm(on.chan, number, WAIT_MS)), "acked")
  taken = try Amqp.open(on.connection)
  got = (try Session.get(taken, on.queue, false)).unwrap!
  try Test.eq(got.content.body, "keep".bytes)
  try Test.eq((try Amqp.declare_queue(on.chan, on.queue, passive: true)).messages, 0)
  try Amqp.close_channel(taken)
  try wait_for_messages(on, 1)
  other = try Amqp.open(on.connection)
  again = (try Session.get(other, on.queue)).unwrap!
  try Test.eq(again.content.body, "keep".bytes)
  try finish(on)
  ok()
end

# The most that a time to live can be, as RabbitMQ 4.2.9 takes it (found with the broker): 315360000000 ms, ten years
# of 365 days, is accepted and comes back as it was sent, and one more is a 406 that closes the channel (sent by hand,
# since `publish` refuses it), which is why `publish` refuses it. 4294967296 is taken, though it is over the limit of
# older brokers.
def test_the_expiration_that_rabbitmq_takes_ends_at_ten_years_of_milliseconds() -> Result[Void]
  on = try setup()
  most = Amqp.Message(body: "last".bytes, expiration_ms: some(Messages.MAX_EXPIRATION_MS))
  number = (try Amqp.publish(on.chan, "", on.queue, most)).unwrap!
  try Test.eq(text(try Amqp.await_confirm(on.chan, number, WAIT_MS)), "acked")
  got = (try Session.get(on.chan, on.queue)).unwrap!
  try Test.eq(Messages.message_of(got.content).expiration_ms, some(Messages.MAX_EXPIRATION_MS))
  older = Amqp.Message(body: "old".bytes, expiration_ms: some(4_294_967_296))
  number = (try Amqp.publish(on.chan, "", on.queue, older)).unwrap!
  try Test.eq(text(try Amqp.await_confirm(on.chan, number, WAIT_MS)), "acked")
  over = Amqp.Message(body: "late".bytes, expiration_ms: some(Messages.MAX_EXPIRATION_MS + 1))
  try Test.eq(Env.outcome(Amqp.publish(on.chan, "", on.queue, over)), "amqp.argument none")

  by_hand = Content.Content(body: "late".bytes, properties: Content.Properties(expiration: some("315360000001")))
  publication = Frames.Publication(exchange: "", routing_key: on.queue, mandatory: false)
  number = (try Session.publish(on.chan, publication, by_hand)).unwrap!
  try Test.eq(Env.outcome(Amqp.await_confirm(on.chan, number, WAIT_MS)), "amqp.closed.channel some(406)")
  Amqp.close(on.connection)
end
