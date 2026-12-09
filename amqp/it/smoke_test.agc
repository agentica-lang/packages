import Amqp from "../src/amqp"
import Env from "env"
import Client from "../src/session/client"

# The five things that a broken broker, a broken image or a broken `connect` shows first. They run before the others,
# so a run fails in seconds when the broker is the problem.
private

HEARTBEAT_S = 1
# More than two intervals of the heartbeat: a broker that hears nothing from the client closes the connection by then.
IDLE_MS = 3_500

def test_connect_and_close_a_connection_to_a_real_broker() -> Result[Void]
  url = Env.show(try Env.broker())
  connection = try Amqp.connect(url, Amqp.Options(connection_name: some(Env.unique("amqp-it"))))
  try Amqp.close(connection)
  # A second close is nothing to do.
  try Amqp.close(connection)
  try Test.assert(not connection.notices.recv(100).ok?, "a notice came after a close that the caller asked for")
  Test.assert(connection.notices.closed?, "the channel of the notices is open after the close")
end

def test_the_heartbeat_keeps_an_idle_connection_open_beyond_two_intervals() -> Result[Void]
  url = Env.show(try Env.broker())
  connection = try Amqp.connect(url, Amqp.Options(heartbeat_s: HEARTBEAT_S))
  # The broker would close it, and a notice would arrive at once, if the client did not send its heartbeats.
  try Test.assert(not connection.notices.recv(IDLE_MS).ok?, "the connection ended while it was idle")
  # A close that the broker answers shows that the socket is alive, which a close of a dead connection would not.
  Amqp.close(connection)
end

def test_a_wrong_password_is_an_auth_error_with_the_code_403() -> Result[Void]
  login = try Env.broker()
  wrong = login.with(password: Env.unique("wrong"))
  Test.eq(Env.outcome(Amqp.connect(Env.show(wrong))), "amqp.auth some(403)")
end

def test_open_a_channel_declare_a_queue_and_delete_it() -> Result[Void]
  connection = try Amqp.connect(Env.show(try Env.broker()))
  chan = try Amqp.open(connection)
  name = Env.unique("amqp-smoke")
  try Test.eq(try Amqp.declare_queue(chan, name), Amqp.QueueState(name: name, messages: 0, consumers: 0))
  try Test.eq(try Amqp.delete_queue(chan, name), 0)
  try Amqp.close_channel(chan)
  Amqp.close(connection)
end

def test_a_message_published_with_a_confirm_is_read_back_the_same() -> Result[Void]
  connection = try Amqp.connect(Env.show(try Env.broker()))
  chan = try Amqp.open(connection)
  try Amqp.confirm_select(chan)
  name = Env.unique("amqp-smoke")
  try Amqp.declare_queue(chan, name)
  message = Amqp.Message(body: "hello".bytes, content_type: some("text/plain"), message_id: some("m1"))
  number = (try Amqp.publish(chan, "", name, message)).unwrap!
  try Test.eq(try Amqp.await_confirm(chan, number, 5_000), Amqp.Outcome.Acked)
  got = (try Client.get(chan, name)).unwrap!
  try Test.eq(got.message, message)
  try Amqp.delete_queue(chan, name)
  Amqp.close(connection)
end

def test_declare_publish_consume_ack_cancel_and_close() -> Result[Void]
  connection = try Amqp.connect(Env.show(try Env.broker()))
  chan = try Amqp.open(connection)
  try Amqp.confirm_select(chan)
  name = Env.unique("amqp-smoke")
  try Amqp.declare_queue(chan, name)
  number = (try Amqp.publish(chan, "", name, Amqp.Message(body: "hello".bytes))).unwrap!
  try Test.eq(try Amqp.await_confirm(chan, number, 5_000), Amqp.Outcome.Acked)
  consumer = try Amqp.consume(chan, name)
  case try consumer.events.recv(5_000)
    Amqp.Event.Delivered(delivery) ->
      try Test.eq(delivery.message.body, "hello".bytes)
      try Amqp.ack(chan, delivery)
    _ -> return error("the first event is not a message")
  end

  try Amqp.cancel(chan, consumer)
  try Amqp.delete_queue(chan, name)
  Amqp.close(connection)
end
