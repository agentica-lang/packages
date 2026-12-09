## The opening of a connection, seen from the client, as a pure state machine: `begin` gives the first state, and
## `step` takes the state and a method from the broker and gives the next state and the methods to send. The
## protocol header is the first thing the client writes (`Wire.protocol_header`), before the first `step`. The login
## is PLAIN: `connection.start` is answered with `start-ok`, `connection.tune` with `tune-ok` and `open`, and
## `open-ok` ends it. A `connection.close` at any step is an error with the reply code of the broker.

import Connect from "../connect"
import Errors from "../errors"
import Failure from "../protocol/failure"
import Frames from "../protocol/frames"
import Uri from "uri"

PRODUCT = "agentica-amqp"
VERSION = "0.1.0"
PLATFORM = "Agentica"
MECHANISM = "PLAIN"
LOCALE = "en_US"
MAX_VHOST_BYTES = 127
MAX_CHANNEL_MAX = 65_535
MAX_HEARTBEAT = 65_535
MAX_SHORT_BYTES = 255
## The most a connection agrees to read in one frame, whatever the broker offers and the config asks, "no limit"
## included: a frame is read into memory whole, so a broker must not be able to make the client read gigabytes.
## RabbitMQ and the usual clients stay far under it (131072 by default).
MAX_AGREED_FRAME_MAX = 16_777_216
# The specification makes a peer read `MIN_FRAME_MAX` bytes before the tune, and the `start-ok` is the biggest frame
# before it: its properties take about 300 bytes, so the user and the password have room for this much. RabbitMQ 4.2.9
# reads more (a payload of 8192 bytes; `initial_frame_max`), and the Docker tests send one of exactly 4096.
MAX_LOGIN_BYTES = 2_048

## What the client asks for. For `channel_max` and `frame_max`, 0 means "no limit"; for `heartbeat_s`, 0 takes the
## broker's value (off when it offers 0 too). The defaults are those of `Connect.Options`.
struct Config
  user: String = "guest"
  password: String = "guest"
  vhost: String = "/"
  heartbeat_s: Int = Connect.HEARTBEAT_S
  frame_max: Int = Connect.FRAME_MAX
  channel_max: Int = Connect.CHANNEL_MAX
  connection_name: Optional[String] = none
end

## Where the opening is, with what the next step needs: what the client asks for, and then what was agreed. The `Bool`
## is whether the broker said in its `connection.start` that it has `basic.nack` (its capabilities).
enum State
  AwaitStart(Config)
  AwaitTune(Config, Bool)
  AwaitOpenOk(Frames.Tune, Bool)
  Ready(Frames.Tune, Bool)
end

## The next state and the methods to send, in order.
struct Step
  state: State
  send: List[Frames.Method]
end

## What the client asks for: the login and the vhost of the URL, and the limits and the name of the options, which
## already have the query of the URL in them (`Connect.with_url`).
def config_of(url: Uri.Url, options: Connect.Options) -> Config
  Config(
    user: url.user,
    password: url.password,
    vhost: url.vhost,
    heartbeat_s: options.heartbeat_s,
    frame_max: options.frame_max,
    channel_max: options.channel_max,
    connection_name: options.connection_name,
  )
end

## The first state. A `Config` that cannot be sent is `amqp.argument`: a NUL in the user or the password (PLAIN
## separates them with it), a user and a password that together have over `MAX_LOGIN_BYTES`, a connection name over
## 255 bytes, a vhost over 127 bytes, a heartbeat or channel limit over 65535, and a `frame_max` that is neither 0 nor
## in `MIN_FRAME_MAX` to `MAX_FRAME_MAX`. The first frames of a connection have `MIN_FRAME_MAX` bytes, and the
## `start-ok` of the biggest config that is allowed fits in them.
def begin(config: Config) -> Result[State]
  try check(config)
  ok(State.AwaitStart(config))
end

## The agreed limits once the broker has answered `open`, else none.
def ready(state: State) -> Optional[Frames.Tune]
  case state
    State.Ready(tune, _) -> some(tune)
    State.AwaitStart(_) -> none
    State.AwaitTune(_, _) -> none
    State.AwaitOpenOk(_, _) -> none
  end
end

## Whether the broker said that it has `basic.nack`: only then may a client send one.
def nack?(state: State) -> Bool
  case state
    State.Ready(_, nack) -> nack
    State.AwaitOpenOk(_, nack) -> nack
    State.AwaitTune(_, nack) -> nack
    State.AwaitStart(_) -> false
  end
end

## True once the broker has tuned the connection: a heartbeat may come from then on.
def tuned?(state: State) -> Bool
  case state
    State.AwaitOpenOk(_, _) -> true
    State.Ready(_, _) -> true
    State.AwaitStart(_) -> false
    State.AwaitTune(_, _) -> false
  end
end

## True when the client sent its login and waits for the tune: a broker that closes the socket then refused the login
## (it does so when it is not told `authentication_failure_close`).
def refused_after?(state: State) -> Bool
  case state
    State.AwaitTune(_, _) -> true
    State.AwaitStart(_) -> false
    State.AwaitOpenOk(_, _) -> false
    State.Ready(_, _) -> false
  end
end

## What the broker sent, applied to the state. `connection.close` is the error of its reply code (403 is
## `amqp.auth`). A broker that offers no PLAIN, speaks another version, offers a `frame-max` under 4096, asks for
## a challenge, or sends a method out of turn is an error: `amqp.auth` for the first and the challenge, else
## `amqp.protocol`.
def step(state: State, method: Frames.Method) -> Result[Step]
  case method
    Frames.Method.ConnectionClose(close) -> Failure.of_close(close, scope_of(state))
    _ -> advance(state, method)
  end
end

## The limits of the connection from what the broker offers and what the client asks for. For `channel_max` and
## `frame_max`, 0 loses to a number and the smaller number wins, and 0 on both sides is "no limit": 65535 channels and
## `MAX_AGREED_FRAME_MAX`, which is also the most that the `frame_max` can be. For the heartbeat, if either side gives 0
## the greater wins, else the smaller; both 0 is off. A `frame_max` under `MIN_FRAME_MAX` is `amqp.protocol`.
def negotiate(offer: Frames.Tune, config: Config) -> Result[Frames.Tune]
  frame_max = lower(smaller_limit(offer.frame_max, config.frame_max, MAX_AGREED_FRAME_MAX), MAX_AGREED_FRAME_MAX)
  if frame_max < Frames.MIN_FRAME_MAX
    return Errors.protocol("the broker offers a frame-max of #{offer.frame_max}, under #{Frames.MIN_FRAME_MAX}")
  end

  ok(
    Frames.Tune(
      channel_max: smaller_limit(offer.channel_max, config.channel_max, MAX_CHANNEL_MAX),
      frame_max: frame_max,
      heartbeat: heartbeat_of(offer.heartbeat, config.heartbeat_s),
    ),
  )
end

private

# Once the connection is open, a close is the close of an open connection, and a 403 is not a refused login.
def scope_of(state: State) -> Failure.Scope
  case state
    State.Ready(_, _) -> Failure.Scope.Connection
    State.AwaitStart(_) -> Failure.Scope.Handshake
    State.AwaitTune(_, _) -> Failure.Scope.Handshake
    State.AwaitOpenOk(_, _) -> Failure.Scope.Handshake
  end
end

def advance(state: State, method: Frames.Method) -> Result[Step]
  case state
    State.AwaitStart(config) -> on_start(config, method)
    State.AwaitTune(config, nack) -> on_tune(config, nack, method)
    State.AwaitOpenOk(tune, nack) -> on_open_ok(tune, nack, method)
    State.Ready(_, _) -> out_of_turn(state, method)
  end
end

def on_start(config: Config, method: Frames.Method) -> Result[Step]
  case method
    Frames.Method.ConnectionStart(start) ->
      try check_version(start)
      locale = try pick_locale(start)
      try check_mechanism(start)
      start_ok = Frames.StartOk(
        properties: properties(config),
        mechanism: MECHANISM,
        response: Bytes.concat([nul(), config.user.bytes, nul(), config.password.bytes]),
        locale: locale,
      )

      ok(
        Step(
          state: State.AwaitTune(config, advertises?(start, "basic.nack")),
          send: [Frames.Method.ConnectionStartOk(start_ok)],
        ),
      )
    _ -> out_of_turn(State.AwaitStart(config), method)
  end
end

# Whether the broker lists the capability `name` as true in its properties.
def advertises?(start: Frames.Start, name: String) -> Bool
  case start.properties.get("capabilities")
    some(Frames.Value.Table(table)) -> table.get(name) == some(Frames.Value.Flag(true))
    _ -> false
  end
end

def on_tune(config: Config, nack: Bool, method: Frames.Method) -> Result[Step]
  case method
    Frames.Method.ConnectionTune(offer) ->
      tune = try negotiate(offer, config)
      send = [Frames.Method.ConnectionTuneOk(tune), Frames.Method.ConnectionOpen(config.vhost)]
      ok(Step(state: State.AwaitOpenOk(tune, nack), send: send))
    Frames.Method.ConnectionSecure(_) ->
      error("amqp: the broker asked for a challenge, which PLAIN does not have", kind: Errors.AUTH)
    _ -> out_of_turn(State.AwaitTune(config, nack), method)
  end
end

def on_open_ok(tune: Frames.Tune, nack: Bool, method: Frames.Method) -> Result[Step]
  case method
    Frames.Method.ConnectionOpenOk -> ok(Step(state: State.Ready(tune, nack), send: []))
    _ -> out_of_turn(State.AwaitOpenOk(tune, nack), method)
  end
end

def out_of_turn(state: State, method: Frames.Method) -> Result[Step]
  Errors.protocol("#{method.name} arrives while the connection is in #{state.name}")
end

def check(config: Config) -> Result[Void]
  nul_text = String.from_bytes(nul()).unwrap!
  if config.user.include?(nul_text) or config.password.include?(nul_text)
    return Errors.argument("the user and the password may not hold a NUL octet")
  end

  login = config.user.bytesize + config.password.bytesize
  if login > MAX_LOGIN_BYTES
    return Errors.argument("the user and the password have #{login} bytes, over #{MAX_LOGIN_BYTES}")
  end

  name_bytes = config.connection_name.map { |name| name.bytesize }.unwrap_or(0)
  if name_bytes > MAX_SHORT_BYTES
    return Errors.argument("the connection name has #{name_bytes} bytes, over #{MAX_SHORT_BYTES}")
  end

  return Errors.argument("the vhost is empty") if config.vhost.empty?
  if config.vhost.bytesize > MAX_VHOST_BYTES
    return Errors.argument("the vhost has #{config.vhost.bytesize} bytes, over #{MAX_VHOST_BYTES}")
  end

  if config.heartbeat_s < 0 or config.heartbeat_s > MAX_HEARTBEAT
    return Errors.argument("the heartbeat #{config.heartbeat_s} is not in 0 to #{MAX_HEARTBEAT}")
  end

  if config.channel_max < 0 or config.channel_max > MAX_CHANNEL_MAX
    return Errors.argument("the channel_max #{config.channel_max} is not in 0 to #{MAX_CHANNEL_MAX}")
  end

  if config.frame_max != 0 and (config.frame_max < Frames.MIN_FRAME_MAX or config.frame_max > Frames.MAX_FRAME_MAX)
    return Errors.argument(
      "the frame_max #{config.frame_max} is not 0 or in #{Frames.MIN_FRAME_MAX} to #{Frames.MAX_FRAME_MAX}",
    )
  end

  ok()
end

def check_version(start: Frames.Start) -> Result[Void]
  return ok() if start.version_major == 0 and start.version_minor == 9

  Errors.protocol("the broker speaks AMQP #{start.version_major}-#{start.version_minor}, not 0-9")
end

def check_mechanism(start: Frames.Start) -> Result[Void]
  offered = try words(start.mechanisms, "mechanisms")
  return ok() if offered.any? { |name| name == MECHANISM }

  error("amqp: the broker offers no PLAIN login: #{Failure.printable(offered.join(" "))}", kind: Errors.AUTH)
end

# The locale is one the broker offers: en_US when it does, else the first. A locale is a short string on the wire, so a
# longer word cannot be sent back and is skipped.
def pick_locale(start: Frames.Start) -> Result[String]
  offered = (try words(start.locales, "locales")).select { |name| name.bytesize <= MAX_SHORT_BYTES }
  return Errors.protocol("the broker offers no locale that can be sent back") if offered.empty?
  return ok(LOCALE) if offered.any? { |name| name == LOCALE }

  ok(offered[0])
end

def words(data: Bytes, what: String) -> Result[List[String]]
  text = String.from_bytes(data)
  case text
    ok(value) -> ok(value.split(" ").select { |word| not word.empty? })
    error(_) -> Errors.protocol("the #{what} of the broker are not UTF-8 text")
  end
end

def properties(config: Config) -> Map[String, Frames.Value]
  capabilities = {
    "publisher_confirms": Frames.Value.Flag(true),
    "consumer_cancel_notify": Frames.Value.Flag(true),
    "connection.blocked": Frames.Value.Flag(true),
    "authentication_failure_close": Frames.Value.Flag(true),
    "basic.nack": Frames.Value.Flag(true),
  }

  base = {
    "product": Frames.Value.Text(PRODUCT),
    "version": Frames.Value.Text(VERSION),
    "platform": Frames.Value.Text(PLATFORM),
    "capabilities": Frames.Value.Table(capabilities),
  }

  case config.connection_name
    some(name) -> base.put("connection_name", Frames.Value.Text(name))
    none -> base
  end
end

def smaller_limit(offered: Int, asked: Int, unlimited: Int) -> Int
  return unlimited if offered == 0 and asked == 0
  return asked if offered == 0
  return offered if asked == 0

  lower(offered, asked)
end

def heartbeat_of(offered: Int, asked: Int) -> Int
  return lower(offered, asked) if offered != 0 and asked != 0

  higher(offered, asked)
end

def lower(a: Int, b: Int) -> Int
  return a if a < b

  b
end

def higher(a: Int, b: Int) -> Int
  return a if a > b

  b
end

def nul() -> Bytes = Bytes.from_list([0]).unwrap!
