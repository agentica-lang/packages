import Amqp from "../src/amqp"
import Env from "env"

# The channels, exchanges, queues and bindings of phase 5 on a real RabbitMQ, for what the scripted broker of the fast
# tier cannot show: what the broker answers. Each test uses names of its own (Env.unique), so the tests share a broker.
private

POLL_MS = 50
POLLS = 100
REFUSED = "amqp.closed.access_refused some(403)"

def connect() -> Result[Amqp.Connection] = Amqp.connect(Env.show(try Env.broker()))

# What a call says as one text, on a channel of its own: a refusal of the broker closes the channel that it met.
def on_new_channel(connection: Amqp.Connection, call: Fn[Amqp.Chan, String]) -> Result[String]
  chan = try Amqp.open(connection)
  ok(call.call(chan))
end

# `queue` holds `count` messages once the broker has routed them, which it does a moment after the publish.
def wait_for_messages(connection: Amqp.Connection, queue: String, count: Int) -> Result[Void]
  chan = try Amqp.open(connection)
  for _ in 1..POLLS
    state = try Amqp.declare_queue(chan, queue, passive: true)
    return ok() if state.messages == count

    Task.sleep(POLL_MS)
  end

  error("#{queue} did not get #{count} messages")
end

# A queue with one message in it, which the broker has confirmed (another connection sees the count a moment later).
def queue_with_a_message(connection: Amqp.Connection) -> Result[String]
  queue = Env.unique("q")
  chan = try Amqp.open(connection)
  try Amqp.confirm_select(chan)
  try Amqp.declare_queue(chan, queue)
  number = (try Amqp.publish(chan, "", queue, Amqp.Message(body: "hello".bytes))).unwrap!
  try Test.eq(try Amqp.await_confirm(chan, number, POLL_MS * POLLS), Amqp.Outcome.Acked)
  try Amqp.close_channel(chan)
  try wait_for_messages(connection, queue, 1)
  ok(queue)
end

def test_a_queue_declared_again_is_the_same_queue_and_a_server_named_one_is_found() -> Result[Void]
  connection = try connect()
  chan = try Amqp.open(connection)
  name = Env.unique("q")
  made = try Amqp.declare_queue(chan, name)
  try Test.eq(made, Amqp.QueueState(name: name, messages: 0, consumers: 0))
  try Test.eq(try Amqp.declare_queue(chan, name), made)

  named = try Amqp.declare_queue(chan, "", exclusive: true)
  try Test.assert(named.name.start_with?("amq.gen-"), "the broker named the queue #{named.name}")
  try Test.eq(try Amqp.declare_queue(chan, named.name, passive: true), named)
  Amqp.close(connection)
end

def test_a_passive_declare_of_a_missing_queue_closes_only_its_channel() -> Result[Void]
  connection = try connect()
  chan = try Amqp.open(connection)
  other = try Amqp.open(connection)
  missing = Env.unique("missing")
  try Test.eq(Env.outcome(Amqp.declare_queue(chan, missing, passive: true)), "amqp.closed.not_found some(404)")
  try Test.eq(Env.outcome(Amqp.declare_queue(chan, missing)), "amqp.closed.channel some(404)")
  try Test.eq(Env.outcome(Amqp.declare_queue(other, Env.unique("q"))), "ok")

  try Amqp.close_channel(chan)
  try Test.eq(Env.outcome(Amqp.declare_queue(try Amqp.open(connection), Env.unique("q"))), "ok")
  Amqp.close(connection)
end

def test_the_same_queue_with_other_arguments_is_a_precondition_failure_and_the_connection_goes_on() -> Result[Void]
  connection = try connect()
  chan = try Amqp.open(connection)
  name = Env.unique("q")
  try Amqp.declare_queue(chan, name)
  try Test.eq(Env.outcome(Amqp.declare_queue(chan, name, durable: true)), "amqp.closed.precondition_failed some(406)")
  try Test.eq(Env.outcome(Amqp.declare_queue(chan, name)), "amqp.closed.channel some(406)")
  try Test.eq(Env.outcome(Amqp.declare_queue(try Amqp.open(connection), name)), "ok")
  Amqp.close(connection)
end

def test_an_exclusive_queue_of_another_connection_is_resource_locked() -> Result[Void]
  owner = try connect()
  name = Env.unique("q")
  try Amqp.declare_queue(try Amqp.open(owner), name, exclusive: true)

  visitor = try connect()
  try Test.eq(Env.outcome(Amqp.declare_queue(try Amqp.open(visitor), name)), "amqp.closed.resource_locked some(405)")
  try Amqp.close(visitor)
  Amqp.close(owner)
end

def test_exchanges_queues_and_bindings_are_made_and_removed() -> Result[Void]
  connection = try connect()
  chan = try Amqp.open(connection)
  exchange = Env.unique("ex")
  queue = Env.unique("q")
  try Amqp.declare_exchange(chan, exchange, "topic")
  try Amqp.declare_queue(chan, queue)
  try Amqp.bind(chan, queue, exchange, "a.*")
  try Amqp.bind(chan, queue, exchange, "a.*")
  try Amqp.unbind(chan, queue, exchange, "a.*")
  try Test.eq(try Amqp.delete_queue(chan, queue), 0)
  try Amqp.delete_exchange(chan, exchange)

  try Test.eq(Env.outcome(Amqp.bind(chan, queue, exchange, "a.*")), "amqp.closed.not_found some(404)")
  Amqp.close(connection)
end

def test_what_is_not_there_is_ok_to_unbind_and_to_delete() -> Result[Void]
  connection = try connect()
  chan = try Amqp.open(connection)
  exchange = Env.unique("ex")
  queue = Env.unique("q")
  try Amqp.declare_exchange(chan, exchange, "direct")
  try Amqp.declare_queue(chan, queue)
  missing = Env.unique("missing")

  try Test.eq(Env.outcome(Amqp.unbind(chan, queue, exchange, "never-bound")), "ok")
  try Test.eq(Env.outcome(Amqp.unbind(chan, missing, exchange, "k")), "ok")
  try Test.eq(Env.outcome(Amqp.unbind(chan, queue, missing, "k")), "ok")
  try Test.eq(Env.outcome(Amqp.delete_exchange(chan, missing)), "ok")
  try Test.eq(Env.outcome(Amqp.delete_exchange(chan, missing, if_unused: true)), "ok")
  try Test.eq(try Amqp.delete_queue(chan, missing), 0)
  try Test.eq(try Amqp.delete_queue(chan, missing, if_empty: true), 0)
  try Test.eq(try Amqp.delete_queue(chan, missing, if_unused: true), 0)
  Amqp.close(connection)
end

def test_if_empty_refuses_a_queue_with_a_message_and_purge_empties_it() -> Result[Void]
  connection = try connect()
  queue = try queue_with_a_message(connection)
  try Test.eq(
    try on_new_channel(
      connection,
      ->(chan: Amqp.Chan) { Env.outcome(Amqp.delete_queue(chan, queue, if_empty: true)) },
    ),
    "amqp.closed.precondition_failed some(406)",
  )

  chan = try Amqp.open(connection)
  try Test.eq(
    try Amqp.declare_queue(chan, queue, passive: true),
    Amqp.QueueState(name: queue, messages: 1, consumers: 0),
  )

  try Test.eq(try Amqp.purge(chan, queue), 1)
  try Test.eq(try Amqp.purge(chan, queue), 0)
  try Test.eq(try Amqp.delete_queue(chan, queue, if_empty: true), 0)
  Amqp.close(connection)
end

# The two flags are two bits of one octet: if_unused alone must not be read as if_empty.
def test_if_unused_alone_deletes_a_queue_with_a_message_and_no_consumer() -> Result[Void]
  connection = try connect()
  queue = try queue_with_a_message(connection)
  chan = try Amqp.open(connection)
  try Test.eq(try Amqp.delete_queue(chan, queue, if_unused: true), 1)
  Amqp.close(connection)
end

def test_an_empty_queue_name_is_the_last_queue_declared_on_the_channel() -> Result[Void]
  connection = try connect()
  chan = try Amqp.open(connection)
  exchange = Env.unique("ex")
  try Amqp.declare_exchange(chan, exchange, "direct")
  first = try Amqp.declare_queue(chan, "", exclusive: true)
  second = try Amqp.declare_queue(chan, "", exclusive: true)
  try Test.eq(try Amqp.delete_queue(chan, ""), 0)
  try Test.eq(try Amqp.declare_queue(chan, first.name, passive: true), first)
  try Test.eq(Env.outcome(Amqp.declare_queue(chan, second.name, passive: true)), "amqp.closed.not_found some(404)")

  fresh = try Amqp.open(connection)
  try Test.eq(Env.outcome(Amqp.delete_queue(fresh, "")), "amqp.closed.not_found some(404)")
  Amqp.close(connection)
end

# The empty name in `bind` and `unbind` is the last queue declared on the channel, which only a publish shows: with
# the binding a `mandatory` message is routed and acked, and after the unbind it is returned.
def test_bind_and_unbind_with_an_empty_queue_name_act_on_the_last_queue_declared() -> Result[Void]
  connection = try connect()
  chan = try Amqp.open(connection)
  try Amqp.confirm_select(chan)
  exchange = Env.unique("ex")
  try Amqp.declare_exchange(chan, exchange, "direct")
  queue = try Amqp.declare_queue(chan, "", exclusive: true)
  try Amqp.bind(chan, "", exchange, "k")
  number = (try Amqp.publish(chan, exchange, "k", Amqp.Message(body: "in".bytes), mandatory: true)).unwrap!
  try Test.eq(try Amqp.await_confirm(chan, number, 5_000), Amqp.Outcome.Acked)
  try wait_for_messages(connection, queue.name, 1)

  try Amqp.unbind(chan, "", exchange, "k")
  number = (try Amqp.publish(chan, exchange, "k", Amqp.Message(body: "out".bytes), mandatory: true)).unwrap!
  returned = try Amqp.await_confirm(chan, number, 5_000)
  try Test.eq(
    returned,
    Amqp.Outcome.Returned(Amqp.Return(code: 312, text: "NO_ROUTE", exchange: exchange, routing_key: "k")),
  )

  Amqp.close(connection)
end

def test_the_default_exchange_and_the_names_of_the_broker_are_refused_with_403() -> Result[Void]
  connection = try connect()
  queue = Env.unique("q")
  try Amqp.declare_queue(try Amqp.open(connection), queue)
  calls = [
    ->(chan: Amqp.Chan) { Env.outcome(Amqp.bind(chan, queue, "", "k")) },
    ->(chan: Amqp.Chan) { Env.outcome(Amqp.unbind(chan, queue, "", "k")) },
    ->(chan: Amqp.Chan) { Env.outcome(Amqp.delete_exchange(chan, "")) },
    ->(chan: Amqp.Chan) { Env.outcome(Amqp.delete_exchange(chan, "amq.direct")) },
    ->(chan: Amqp.Chan) { Env.outcome(Amqp.declare_exchange(chan, "amq.mine", "direct")) },
    ->(chan: Amqp.Chan) { Env.outcome(Amqp.declare_queue(chan, "amq.mine")) },
  ]

  for call in calls
    try Test.eq(try on_new_channel(connection, call), REFUSED)
  end

  Amqp.close(connection)
end

# The arguments that #254 needs, as the broker reads them: the table goes out typed and the broker finds the declare
# again the same (it would be a 406 otherwise).
def test_a_queue_with_ttl_and_dead_letter_arguments_is_accepted_and_declared_again() -> Result[Void]
  connection = try connect()
  chan = try Amqp.open(connection)
  exchange = Env.unique("dlx")
  try Amqp.declare_exchange(chan, exchange, "direct")
  name = Env.unique("q")
  arguments = {
    "x-message-ttl": Amqp.Value.Int32(60_000),
    "x-dead-letter-exchange": Amqp.Value.Text(exchange),
    "x-dead-letter-routing-key": Amqp.Value.Text("dead"),
    "x-queue-type": Amqp.Value.Text("classic"),
  }

  try Amqp.declare_queue(chan, name, arguments: arguments)
  try Amqp.declare_queue(chan, name, arguments: arguments)
  try Test.eq(try Amqp.delete_queue(chan, name), 0)
  Amqp.close(connection)
end

def test_channel_max_is_the_limit_and_a_closed_id_is_used_again() -> Result[Void]
  connection = try Amqp.connect(Env.show(try Env.broker()), Amqp.Options(channel_max: 2))
  first = try Amqp.open(connection)
  _ = try Amqp.open(connection)
  try Test.eq(Env.outcome(Amqp.open(connection)), "amqp.limit none")
  try Amqp.close_channel(first)
  again = try Amqp.open(connection)
  try Test.eq(Env.outcome(Amqp.declare_queue(first, Env.unique("q"))), "amqp.closed.channel none")
  try Test.eq(Env.outcome(Amqp.declare_queue(again, Env.unique("q"))), "ok")
  Amqp.close(connection)
end

def use_channel(connection: Amqp.Connection) -> Result[Void]
  chan = try Amqp.open(connection)
  queue = Env.unique("q")
  exchange = Env.unique("ex")
  try Amqp.declare_exchange(chan, exchange, "fanout")
  _ = try Amqp.declare_queue(chan, queue)
  try Amqp.bind(chan, queue, exchange, "")
  _ = try Amqp.purge(chan, queue)
  try Amqp.delete_exchange(chan, exchange)
  _ = try Amqp.delete_queue(chan, queue)
  Amqp.close_channel(chan)
end

def test_ten_tasks_work_on_ten_channels_of_one_connection() -> Result[Void]
  connection = try connect()
  results = Task.map((1..10).to_a, 10, 20_000, ->(_n: Int) { use_channel(connection) })
  try Test.eq(results.count { |result| result.ok? }, 10)
  Amqp.close(connection)
end
