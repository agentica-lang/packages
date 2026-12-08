import Amqp from "../src/amqp"
import Env from "env"

# What `connect` does with the replies of a real broker, which the broker of the tests (test/support/broker.agc) plays
# from a
# recording.
private

def test_a_vhost_that_does_not_exist_is_a_closed_connection_with_the_code_530() -> Result[Void]
  login = try Env.broker()
  result = Amqp.connect(Env.show(login.with(vhost: Env.unique("missing"))))
  try Test.eq(Env.outcome(result), "amqp.closed.connection some(530)")
  case result
    error(e) -> Test.assert(e.is_a?("amqp.closed"), "a close of the broker is not under amqp.closed")
    ok(_) -> error("the connection opened")
  end
end

def test_amqps_is_still_refused_before_the_socket_is_opened() -> Result[Void]
  url = Env.show(try Env.broker()).replace("amqp://", "amqps://")
  Test.eq(Env.outcome(Amqp.connect(url)), "amqp.argument none")
end
