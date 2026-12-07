import Amqp from "../src/amqp"
import Env from "env"

# The three things that a broken broker, a broken image or a broken `connect` shows first. They run before the others,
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
