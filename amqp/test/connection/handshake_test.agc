import Connect from "../../src/connect"
import Handshake from "../../src/connection/handshake"
import Hex from "../support/hex"
import Methods from "../../src/protocol/methods"
import Frames from "../../src/protocol/frames"
import Uri from "../../src/connection/uri"

# The rules are the ones of amqp0-9-1.xml (connection.start to open-ok) and of https://www.rabbitmq.com/docs/heartbeats
# (the heartbeat is the greater value when one side gives 0, else the smaller) and the errata of RabbitMQ, items on
# channel-max and frame-max (0 is no limit).
struct Case
  offered: Int
  asked: Int
  agreed: Int
end

private

OFFER = Frames.Tune(channel_max: 2047, frame_max: 131_072, heartbeat: 60)

def config() -> Handshake.Config
  Handshake.Config(user: "app", password: "pw", vhost: "/v", heartbeat_s: 30, connection_name: some("worker"))
end

def start(
  major: Int = 0,
  minor: Int = 9,
  mechanisms: String = "PLAIN AMQPLAIN",
  locales: String = "en_US",
) -> Frames.Method
  Frames.Method.ConnectionStart(
    Frames.Start(
      version_major: major,
      version_minor: minor,
      properties: {"product": Frames.Value.Text("RabbitMQ")},
      mechanisms: mechanisms.bytes,
      locales: locales.bytes,
    ),
  )
end

def state_of(config: Handshake.Config) -> Handshake.State = Handshake.begin(config).unwrap!

def step_ok(state: Handshake.State, method: Frames.Method) -> Handshake.Step = Handshake.step(state, method).unwrap!

def test_the_whole_opening_runs_in_memory() -> Result[Void]
  first = step_ok(state_of(config()), start())
  try Test.eq(first.send.size, 1)
  case first.send[0]
    Frames.Method.ConnectionStartOk(start_ok) ->
      try Test.eq(start_ok.mechanism, "PLAIN")
      try Test.eq(start_ok.locale, "en_US")
      try Test.eq(Hex.of(start_ok.response), "00 617070 00 7077".replace(" ", ""))
      try Test.eq(start_ok.properties["connection_name"], Frames.Value.Text("worker"))
      try Test.eq(start_ok.properties["capabilities"], Frames.Value.Table(capabilities()))
    _ -> return error("the answer to connection.start is not start-ok")
  end

  second = step_ok(first.state, Frames.Method.ConnectionTune(OFFER))
  agreed = Frames.Tune(channel_max: 2047, frame_max: 131_072, heartbeat: 30)
  try Test.eq(second.send, [Frames.Method.ConnectionTuneOk(agreed), Frames.Method.ConnectionOpen("/v")])
  try Test.eq(Handshake.ready(second.state), none)

  third = step_ok(second.state, Frames.Method.ConnectionOpenOk)
  try Test.eq(third.send, [])
  Test.eq(Handshake.ready(third.state), some(agreed))
end

def capabilities() -> Map[String, Frames.Value]
  {
    "publisher_confirms": Frames.Value.Flag(true),
    "consumer_cancel_notify": Frames.Value.Flag(true),
    "connection.blocked": Frames.Value.Flag(true),
    "authentication_failure_close": Frames.Value.Flag(true),
    "basic.nack": Frames.Value.Flag(true),
  }
end

# The bytes of the broker go through the decoder and the bytes of the client through the encoder.
def test_the_answers_are_methods_that_encode() -> Result[Void]
  first = step_ok(state_of(config()), start())
  for method in first.send
    try Test.ok?(Methods.encode(method))
  end

  second = step_ok(first.state, Frames.Method.ConnectionTune(OFFER))
  expected = "000a 001f 07ff 00020000 001e"
  try Test.eq(Hex.of(Methods.encode(second.send[0]).unwrap!), Hex.of(Hex.bytes_of(expected)))
  Test.eq(Hex.of(Methods.encode(second.send[1]).unwrap!), Hex.of(Hex.bytes_of("000a 0028 02 2f76 00 00")))
end

def test_channel_max_and_frame_max_take_the_smaller_number_and_zero_is_no_limit() -> Result[Void]
  cases = [
    Case(offered: 2047, asked: 100, agreed: 100),
    Case(offered: 100, asked: 2047, agreed: 100),
    Case(offered: 0, asked: 100, agreed: 100),
    Case(offered: 100, asked: 0, agreed: 100),
    Case(offered: 0, asked: 0, agreed: 65_535),
    Case(offered: 7, asked: 7, agreed: 7),
  ]

  for item in cases
    offer = Frames.Tune(channel_max: item.offered, frame_max: 131_072, heartbeat: 0)
    ask = config().with(channel_max: item.asked)
    try Test.eq(Handshake.negotiate(offer, ask).unwrap!.channel_max, item.agreed)
  end

  frames = [
    Case(offered: 131_072, asked: 4_096, agreed: 4_096),
    Case(offered: 4_096, asked: 131_072, agreed: 4_096),
    Case(offered: 0, asked: 8_192, agreed: 8_192),
    Case(offered: 8_192, asked: 0, agreed: 8_192),
    Case(offered: 0, asked: 0, agreed: Handshake.MAX_AGREED_FRAME_MAX),
    Case(offered: Frames.MAX_FRAME_MAX, asked: 0, agreed: Handshake.MAX_AGREED_FRAME_MAX),
    Case(offered: 0, asked: 100_000_000, agreed: Handshake.MAX_AGREED_FRAME_MAX),
  ]

  for item in frames
    offer = Frames.Tune(channel_max: 1, frame_max: item.offered, heartbeat: 0)
    try Test.eq(Handshake.negotiate(offer, config().with(frame_max: item.asked)).unwrap!.frame_max, item.agreed)
  end

  ok()
end

def test_the_heartbeat_is_the_greater_with_a_zero_and_else_the_smaller() -> Result[Void]
  cases = [
    Case(offered: 60, asked: 30, agreed: 30),
    Case(offered: 30, asked: 60, agreed: 30),
    Case(offered: 0, asked: 30, agreed: 30),
    Case(offered: 60, asked: 0, agreed: 60),
    Case(offered: 0, asked: 0, agreed: 0),
  ]

  for item in cases
    offer = Frames.Tune(channel_max: 1, frame_max: 131_072, heartbeat: item.offered)
    try Test.eq(Handshake.negotiate(offer, config().with(heartbeat_s: item.asked)).unwrap!.heartbeat, item.agreed)
  end

  ok()
end

def test_a_frame_max_under_4096_is_a_protocol_error() -> Result[Void]
  for offered in [1, 1_000, 4_095]
    offer = Frames.Tune(channel_max: 1, frame_max: offered, heartbeat: 0)
    try Test.eq(Hex.outcome(Handshake.negotiate(offer, config())), "amqp.protocol")
  end

  offer = Frames.Tune(channel_max: 1, frame_max: 4_096, heartbeat: 0)
  Test.eq(Handshake.negotiate(offer, config()).unwrap!.frame_max, 4_096)
end

def test_a_close_at_any_step_is_the_error_of_its_reply_code() -> Result[Void]
  first = step_ok(state_of(config()), start())
  second = step_ok(first.state, Frames.Method.ConnectionTune(OFFER))
  refused = Frames.Method.ConnectionClose(
    Frames.Close(code: 403, text: "ACCESS_REFUSED - no", class_id: 0, method_id: 0),
  )

  forced = Frames.Method.ConnectionClose(Frames.Close(code: 320, text: "CONNECTION_FORCED", class_id: 0, method_id: 0))
  for state in [state_of(config()), first.state, second.state]
    try Test.eq(Hex.outcome(Handshake.step(state, refused)), "amqp.auth")
    case Handshake.step(state, forced)
      error(e) ->
        try Test.eq(e.kind, "amqp.closed.connection")
        try Test.eq(e.code, some(320))
      ok(_) -> return error("a close did not fail the opening")
    end
  end

  ok()
end

def test_a_close_when_the_connection_is_open_is_not_a_refused_login() -> Result[Void]
  ready = step_ok(
    step_ok(step_ok(state_of(config()), start()).state, Frames.Method.ConnectionTune(OFFER)).state,
    Frames.Method.ConnectionOpenOk,
  ).state

  for code in [403, 320]
    close = Frames.Method.ConnectionClose(Frames.Close(code: code, text: "", class_id: 0, method_id: 0))
    case Handshake.step(ready, close)
      error(e) ->
        try Test.eq(e.kind, "amqp.closed.connection")
        try Test.eq(e.code, some(code))
      ok(_) -> return error("a close did not fail the connection")
    end
  end

  ok()
end

# A heartbeat of 0 on both sides is off, and goes on the wire as two zero octets.
def test_a_tune_ok_with_the_heartbeat_off_has_its_exact_bytes() -> Result[Void]
  offer = Frames.Tune(channel_max: 2047, frame_max: 131_072, heartbeat: 0)
  step = step_ok(step_ok(state_of(config().with(heartbeat_s: 0)), start()).state, Frames.Method.ConnectionTune(offer))
  try Test.eq(Hex.of(Methods.encode(step.send[0]).unwrap!), Hex.of(Hex.bytes_of("000a 001f 07ff 00020000 0000")))
  try Test.eq(Handshake.ready(step_ok(step.state, Frames.Method.ConnectionOpenOk).state).unwrap!.heartbeat, 0)
  # The config's 0 takes the broker's value.
  taken = Frames.Tune(channel_max: 2047, frame_max: 131_072, heartbeat: 45)
  Test.eq(Handshake.negotiate(taken, config().with(heartbeat_s: 0)).unwrap!.heartbeat, 45)
end

def test_a_refused_opening_is_an_error() -> Result[Void]
  state = state_of(config())
  try Test.eq(Hex.outcome(Handshake.step(state, start(minor: 8))), "amqp.protocol")
  try Test.eq(Hex.outcome(Handshake.step(state, start(major: 1, minor: 0))), "amqp.protocol")
  try Test.eq(Hex.outcome(Handshake.step(state, start(mechanisms: "AMQPLAIN EXTERNAL"))), "amqp.auth")
  try Test.eq(Hex.outcome(Handshake.step(state, start(mechanisms: ""))), "amqp.auth")
  try Test.eq(Hex.outcome(Handshake.step(state, start(locales: ""))), "amqp.protocol")
  try Test.eq(Hex.outcome(Handshake.step(state, start(locales: "fr_FR de_DE"))), "ok")
  # A locale is a short string: a word over 255 bytes is skipped, and with no other word the opening is refused.
  long_word = "x" * 300
  try Test.eq(Hex.outcome(Handshake.step(state, start(locales: "#{long_word} fr_FR"))), "ok")
  try Test.eq(Hex.outcome(Handshake.step(state, start(locales: long_word))), "amqp.protocol")
  try Test.eq(Hex.outcome(Handshake.step(state, start(locales: "#{"y" * 255} #{long_word}"))), "ok")
  chosen = step_ok(state, start(locales: "#{long_word} fr_FR de_DE")).send[0]
  case chosen
    Frames.Method.ConnectionStartOk(start_ok) -> try Test.eq(start_ok.locale, "fr_FR")
    _ -> return error("the answer to connection.start is not start-ok")
  end

  not_text = Frames.Method.ConnectionStart(
    Frames.Start(
      version_major: 0,
      version_minor: 9,
      properties: {},
      mechanisms: Hex.bytes_of("ff fe"),
      locales: "en_US".bytes,
    ),
  )

  try Test.eq(Hex.outcome(Handshake.step(state, not_text)), "amqp.protocol")
  waiting = step_ok(state, start()).state
  Test.eq(Hex.outcome(Handshake.step(waiting, Frames.Method.ConnectionSecure("challenge".bytes))), "amqp.auth")
end

def test_a_method_out_of_turn_is_a_protocol_error() -> Result[Void]
  first = step_ok(state_of(config()), start())
  second = step_ok(first.state, Frames.Method.ConnectionTune(OFFER))
  third = step_ok(second.state, Frames.Method.ConnectionOpenOk)
  tune = Frames.Method.ConnectionTune(OFFER)
  try Test.eq(Hex.outcome(Handshake.step(state_of(config()), tune)), "amqp.protocol")
  try Test.eq(Hex.outcome(Handshake.step(state_of(config()), Frames.Method.ConnectionOpenOk)), "amqp.protocol")
  try Test.eq(Hex.outcome(Handshake.step(first.state, start())), "amqp.protocol")
  try Test.eq(Hex.outcome(Handshake.step(second.state, tune)), "amqp.protocol")
  try Test.eq(Hex.outcome(Handshake.step(third.state, Frames.Method.ConnectionOpenOk)), "amqp.protocol")
  Test.eq(Hex.outcome(Handshake.step(third.state, Frames.Method.ChannelFlow(true))), "amqp.protocol")
end

def test_a_config_that_cannot_be_sent_is_an_argument_error() -> Result[Void]
  nul = String.from_code(0)
  bad = [
    config().with(user: "a#{nul}b"),
    config().with(password: "a#{nul}b"),
    config().with(vhost: "v" * 128),
    config().with(vhost: ""),
    config().with(heartbeat_s: 65_536),
    config().with(heartbeat_s: -1),
    config().with(channel_max: 65_536),
    config().with(user: "u" * 2_049),
    config().with(user: "u" * 1_024, password: "p" * 1_025),
    config().with(connection_name: some("n" * 256)),
    config().with(frame_max: 4_095),
    config().with(frame_max: 4_294_967_296),
  ]

  for item in bad
    try Test.eq(Hex.outcome(Handshake.begin(item)), "amqp.argument")
  end

  try Test.ok?(Handshake.begin(config().with(frame_max: 0, channel_max: 0, heartbeat_s: 0)))
  try Test.ok?(Handshake.begin(config().with(vhost: "v" * 127)))

  # The biggest login that is allowed still fits the first frames, which are 4096 bytes before the tune.
  biggest = config().with(user: "u" * 1_024, password: "p" * 1_024, connection_name: some("n" * 255), vhost: "v" * 127)
  sent = step_ok(state_of(biggest), start()).send[0]
  Test.ok?(Methods.frame(0, sent, Frames.MIN_FRAME_MAX))
end

# The config of a connection takes the login and the vhost from the URL, and a limit in its query over the same option;
# with neither, the defaults of `Options`, which are those of `Config` too.
def test_the_config_takes_the_url_over_the_options() -> Result[Void]
  options = Connect.Options(heartbeat_s: 5, frame_max: 8192, channel_max: 7, connection_name: some("worker"))
  url = try Uri.parse("amqp://app:pw@h/v?heartbeat=30&channel_max=10")
  expected = Handshake.Config(
    user: "app",
    password: "pw",
    vhost: "v",
    heartbeat_s: 30,
    frame_max: 8192,
    channel_max: 10,
    connection_name: some("worker"),
  )

  try Test.eq(Handshake.config_of(url, Connect.with_url(options, url)), expected)
  plain = try Uri.parse("amqp://guest:guest@h")
  Test.eq(Handshake.config_of(plain, Connect.with_url(Connect.Options(), plain)), Handshake.Config())
end

# The broker says that it has `basic.nack` in the capabilities of its `connection.start`, as a true flag: a start with
# no `capabilities` key, with `capabilities` that is not a table, with the capability missing, off, or not a flag has
# none, and the state keeps what it said through the opening.
def test_basic_nack_is_there_only_when_the_broker_says_so() -> Result[Void]
  confirms = {"publisher_confirms": Frames.Value.Flag(true)}
  properties = [
    {"product": Frames.Value.Text("RabbitMQ")},
    {"capabilities": Frames.Value.Text("basic.nack")},
    {"capabilities": Frames.Value.Table(confirms)},
    {"capabilities": Frames.Value.Table(confirms.put("basic.nack", Frames.Value.Flag(false)))},
    {"capabilities": Frames.Value.Table(confirms.put("basic.nack", Frames.Value.Text("true")))},
  ]

  for found in properties
    method = Frames.Method.ConnectionStart(
      Frames.Start(
        version_major: 0,
        version_minor: 9,
        properties: found,
        mechanisms: "PLAIN".bytes,
        locales: "en_US".bytes,
      ),
    )

    try Test.eq(Handshake.nack?(step_ok(state_of(config()), method).state), false)
  end

  yes = {"capabilities": Frames.Value.Table(confirms.put("basic.nack", Frames.Value.Flag(true)))}
  method = Frames.Method.ConnectionStart(
    Frames.Start(
      version_major: 0,
      version_minor: 9,
      properties: yes,
      mechanisms: "PLAIN".bytes,
      locales: "en_US".bytes,
    ),
  )

  try Test.eq(Handshake.nack?(step_ok(state_of(config()), method).state), true)
  try Test.eq(Handshake.nack?(state_of(config())), false)
  ok()
end
