import Handshake from "../../src/connection/handshake"
import Hex from "../support/hex"
import Methods from "../../src/protocol/methods"
import Recorded from "../support/recorded"
import Frames from "../../src/protocol/frames"

# The frames that RabbitMQ 4.2.9 sent (recorded.agc) through the pure code. They are the proof that the layouts of the
# specification and the broker agree; the Docker tests check that a broker still sends them.
private

def config() -> Handshake.Config = Handshake.Config(user: "app", password: "pw", vhost: "/", heartbeat_s: 30)

def step_ok(state: Handshake.State, method: Frames.Method) -> Handshake.Step = Handshake.step(state, method).unwrap!

def failure(result: Result[Handshake.Step]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> "#{e.kind} #{e.code}"
  end
end

def capability(properties: Map[String, Frames.Value], name: String) -> Optional[Frames.Value]
  case properties.get("capabilities")
    some(Frames.Value.Table(table)) -> table.get(name)
    _ -> none
  end
end

def test_the_recorded_start_is_read_field_by_field_and_written_back() -> Result[Void]
  case Recorded.start()
    Frames.Method.ConnectionStart(start) ->
      try Test.eq(start.version_major, 0)
      try Test.eq(start.version_minor, 9)
      try Test.eq(start.properties["product"], Frames.Value.Text("RabbitMQ"))
      try Test.eq(start.properties["version"], Frames.Value.Text("4.2.9"))
      try Test.eq(start.mechanisms, "AMQPLAIN ANONYMOUS PLAIN".bytes)
      try Test.eq(start.locales, "en_US".bytes)
      for name in ["publisher_confirms", "basic.nack", "consumer_cancel_notify", "connection.blocked"]
        try Test.eq(capability(start.properties, name), some(Frames.Value.Flag(true)))
      end

      try Test.eq(capability(start.properties, "authentication_failure_close"), some(Frames.Value.Flag(true)))
    _ -> return error("the recorded frame is not a connection.start")
  end

  # What the codec reads it writes again, entry by entry in the order of the wire.
  written = try Methods.frame(0, Recorded.start(), Frames.DEFAULT_FRAME_MAX)
  Test.eq(Hex.of(written), Hex.of(Recorded.start_bytes()))
end

def test_the_recorded_opening_runs_through_the_handshake() -> Result[Void]
  first = step_ok(Handshake.begin(config()).unwrap!, Recorded.start())
  case first.send[0]
    Frames.Method.ConnectionStartOk(start_ok) ->
      try Test.eq(start_ok.mechanism, "PLAIN")
      try Test.eq(start_ok.locale, "en_US")
    _ -> return error("the answer to connection.start is not start-ok")
  end

  second = step_ok(first.state, Recorded.tune())
  agreed = Frames.Tune(channel_max: 2047, frame_max: 131_072, heartbeat: 30)
  try Test.eq(second.send, [Frames.Method.ConnectionTuneOk(agreed), Frames.Method.ConnectionOpen("/")])
  third = step_ok(second.state, Recorded.open_ok())
  try Test.eq(Handshake.ready(third.state), some(agreed))
  Test.eq(Handshake.nack?(third.state), true)
end

def test_the_recorded_closes_have_the_kind_and_the_code_of_the_broker() -> Result[Void]
  state = step_ok(Handshake.begin(config()).unwrap!, Recorded.start()).state
  try Test.eq(failure(Handshake.step(state, Recorded.close_refused())), "amqp.auth some(403)")

  opening = step_ok(state, Recorded.tune()).state
  try Test.eq(failure(Handshake.step(opening, Recorded.close_no_vhost())), "amqp.closed.connection some(530)")
  Test.eq(
    Recorded.close_no_vhost(),
    Frames.Method.ConnectionClose(
      Frames.Close(code: 530, text: "NOT_ALLOWED - vhost /nope not found", class_id: 10, method_id: 40),
    ),
  )
end
