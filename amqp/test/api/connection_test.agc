import Amqp from "../../src/amqp"
import Broker from "../support/broker"
import Hex from "../support/hex"
import Frames from "../../src/protocol/frames"

# `connect` and `close` against the broker of the tests (broker.agc). The rules are proven elsewhere (the opening in
# handshake_test.agc, the socket in link_test.agc); these tests prove the session: its states, its notices and that no
# task is left whatever the end.
struct Violation
  name: String
  step: Broker.Step
  code: Int
end

struct Hold
  url: String
  ready: Channel[Channel[Amqp.Notice]]
end

struct Call
  connection: Amqp.Connection
  timeout_ms: Int
end

struct Timed
  outcome: String
  ms: Int
end

private

NOTICE_MS = 3_000
SETTLE_MS = 2_000
POLL_MS = 10
HEARTBEAT_FRAME = "08000000000000ce"

struct Setup
  idle: Int
  peer: Task[Result[Broker.Played]]
  url: String
end

def broker(steps: List[Broker.Step]) -> Setup
  idle = Task.pending_count()
  listener = Broker.listen().unwrap!
  Setup(idle: idle, peer: Broker.spawn(listener, steps), url: Broker.url(listener))
end

def connect(setup: Setup, options: Amqp.Options = Amqp.Options()) -> Result[Amqp.Connection]
  Amqp.connect(setup.url, options)
end

# The broker has played its script and no task of the connection is left (the harness fails a test that leaves one).
def finish(setup: Setup) -> Result[Broker.Played]
  played = Task.await(setup.peer)
  try settle(setup.idle)
  played
end

def settle(idle: Int) -> Result[Void]
  deadline = Time.monotonic_ms() + SETTLE_MS
  while Task.pending_count() > idle and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  Test.eq(Task.pending_count(), idle)
end

def text_of(notice: Amqp.Notice) -> String
  case notice
    Amqp.Notice.Blocked(reason) -> "blocked #{reason}"
    Amqp.Notice.Unblocked -> "unblocked"
    Amqp.Notice.Closed(e) -> "closed #{e.kind} #{e.code}"
  end
end

# One notice, as text.
def next_notice(connection: Amqp.Connection) -> Result[String] = ok(text_of(try connection.notices.recv(NOTICE_MS)))

# The notices end with the connection: nothing more arrives, and the channel is closed.
def ended(connection: Amqp.Connection) -> Result[Void]
  try Test.assert(not connection.notices.recv(100).ok?, "a notice came after the end")
  Test.assert(connection.notices.closed?, "the channel of the notices is open after the end")
end

def outcome[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> "#{e.kind} #{e.code}"
  end
end

def broker_close(code: Int) -> Frames.Method
  Frames.Method.ConnectionClose(
    Frames.Close(code: code, text: "CONNECTION_FORCED - shutdown", class_id: 0, method_id: 0),
  )
end

def test_connect_and_close_open_the_connection_and_leave_no_task() -> Result[Void]
  setup = broker(Broker.opening() + [Broker.Step.AnswerClose(2_000), Broker.Step.Eof(2_000)])
  connection = try connect(setup, Amqp.Options(heartbeat_s: 30, connection_name: some("jobs")))
  try Amqp.close(connection)
  # A second close is nothing to do.
  try Amqp.close(connection)
  try ended(connection)
  played = try finish(setup)
  methods = Broker.methods(played)
  try Test.eq(methods.size, 4)
  try Test.eq(
    methods[1],
    Frames.Method.ConnectionTuneOk(Frames.Tune(channel_max: 2047, frame_max: 131_072, heartbeat: 30)),
  )

  try Test.eq(
    methods[3],
    Frames.Method.ConnectionClose(Frames.Close(code: 200, text: "Goodbye", class_id: 0, method_id: 0)),
  )

  Test.eq(played.eof, true)
end

def test_a_close_from_the_broker_is_a_notice_with_its_reply_code_and_is_answered() -> Result[Void]
  steps = (
    Broker.opening() +
    [
      Broker.Step.Send(Hex.bytes_of(HEARTBEAT_FRAME)),
      Broker.Step.SendMethod(Frames.Method.ConnectionBlocked("low on memory")),
      Broker.Step.Send(Hex.bytes_of(HEARTBEAT_FRAME)),
      Broker.Step.SendMethod(Frames.Method.ConnectionUnblocked),
      Broker.Step.SendMethod(broker_close(320)),
      Broker.Step.Read(2_000),
      Broker.Step.Eof(2_000),
    ]
  )

  setup = broker(steps)
  connection = try connect(setup)
  try Test.eq(try next_notice(connection), "blocked low on memory")
  try Test.eq(try next_notice(connection), "unblocked")
  try Test.eq(try next_notice(connection), "closed amqp.closed.connection some(320)")
  try ended(connection)
  try Amqp.close(connection)
  played = try finish(setup)
  try Test.eq(Broker.methods(played)[3], Frames.Method.ConnectionCloseOk)
  Test.eq(played.eof, true)
end

# The close of the caller and the close of the broker cross, or happen at the same moment: the call ends, `ok`, and
# nothing is left, whoever wins.
def test_a_close_and_a_close_from_the_broker_at_the_same_time_end_cleanly() -> Result[Void]
  crossing = broker(
    Broker.opening() +
    [
      Broker.Step.Read(2_000),
      Broker.Step.SendMethod(broker_close(320)),
      Broker.Step.Read(2_000),
      Broker.Step.Eof(2_000),
    ],
  )

  try Amqp.close(try connect(crossing))
  crossed = try finish(crossing)
  try Test.eq(Broker.methods(crossed)[4], Frames.Method.ConnectionCloseOk)

  together = broker(Broker.opening() + [Broker.Step.SendMethod(broker_close(320)), Broker.Step.Eof(2_000)])
  connection = try connect(together)
  try Amqp.close(connection)
  _ = try finish(together)
  ok()
end

def test_a_broker_that_does_not_answer_close_is_a_timeout_and_the_connection_is_closed_all_the_same() -> Result[Void]
  setup = broker(Broker.opening() + [Broker.Step.Read(2_000), Broker.Step.Eof(3_000)])
  connection = try connect(setup)
  began = Time.monotonic_ms()
  try Test.eq(outcome(Amqp.close(connection, 300)), "amqp.timeout none")
  try Test.assert(Time.monotonic_ms() - began < 1_500, "the close waited for too long")
  # The call gave up at its time, and the session ends at the same time: a second call at that moment may find
  # it ending
  # (`ok`) or join it (`amqp.timeout` at its own time), and a call after the end is `ok`.
  second = outcome(Amqp.close(connection, 300))
  try Test.assert(second == "ok" or second == "amqp.timeout none", "the second close was #{second}")
  played = try finish(setup)
  try Test.eq(outcome(Amqp.close(connection)), "ok")
  Test.eq(played.eof, true)
end

def test_a_call_that_cannot_be_sent_is_an_argument_error_before_any_socket() -> Result[Void]
  idle = Task.pending_count()
  urls = [
    "amqps://localhost/",
    "amqp://a%00b@localhost/",
    "amqp://localhost/?heartbeat=70000",
    "amqp://localhost/?frame_max=100",
    "not a url",
  ]

  for url in urls
    try Test.eq(outcome(Amqp.connect(url)), "amqp.argument none")
  end

  options = [
    Amqp.Options(connect_timeout_ms: 0),
    Amqp.Options(connect_timeout_ms: 3_600_001),
    Amqp.Options(write_timeout_ms: -1),
    Amqp.Options(heartbeat_s: -1),
  ]

  for option in options
    try Test.eq(outcome(Amqp.connect("amqp://localhost/", option)), "amqp.argument none")
  end

  setup = broker(Broker.opening() + [Broker.Step.AnswerClose(2_000)])
  connection = try connect(setup)
  try Test.eq(outcome(Amqp.close(connection, 0)), "amqp.argument none")
  try Test.eq(outcome(Amqp.close(connection, 3_600_001)), "amqp.argument none")
  try Amqp.close(connection)
  _ = try finish(setup)
  settle(idle)
end

# A time in the query of the URL replaces the option, and is checked as the option is, before any socket.
def test_a_connection_timeout_of_the_url_outside_its_range_is_an_argument_error() -> Result[Void]
  idle = Task.pending_count()
  for url in ["amqp://localhost/?connection_timeout=0", "amqp://localhost/?connection_timeout=3600001"]
    try Test.eq(outcome(Amqp.connect(url)), "amqp.argument none")
  end

  settle(idle)
end

def test_a_connection_that_cannot_open_has_its_kind_and_leaves_no_task() -> Result[Void]
  refused = Frames.Close(code: 403, text: "ACCESS_REFUSED - Login was refused", class_id: 10, method_id: 11)
  silent = broker([Broker.Step.Sleep(1_500)])
  try Test.eq(outcome(connect(silent, Amqp.Options(connect_timeout_ms: 300))), "amqp.timeout none")
  _ = try finish(silent)

  login = broker([
    Broker.Step.SendMethod(Broker.start()),
    Broker.Step.Read(2_000),
    Broker.Step.SendMethod(Frames.Method.ConnectionClose(refused)),
    Broker.Step.Eof(2_000),
  ])

  try Test.eq(outcome(connect(login)), "amqp.auth some(403)")
  _ = try finish(login)

  idle = Task.pending_count()
  listener = Broker.listen().unwrap!
  url = Broker.url(listener)
  TCP.close_listener(listener)
  try Test.eq(outcome(Amqp.connect(url)), "amqp.connect none")
  settle(idle)
end

def test_what_breaks_the_protocol_is_told_to_the_broker_and_ends_the_connection() -> Result[Void]
  frame = Broker.frame_of(Frames.Method.ConnectionBlocked("x"))
  cases = [
    Violation(
      name: "bad frame-end",
      step: Broker.Step.Send(frame.slice(0, frame.size - 1) + Hex.bytes_of("cf")),
      code: 501,
    ),
    Violation(name: "frame over the frame-max", step: Broker.Step.Send(Hex.bytes_of("01 0000 00001388")), code: 501),
    Violation(
      name: "method that is not known",
      step: Broker.Step.Send(Hex.bytes_of("01 0000 00000004 00630001 ce")),
      code: 540,
    ),
    Violation(
      name: "method that is cut",
      step: Broker.Step.Send(Hex.bytes_of("01 0000 00000004 000a000b ce")),
      code: 502,
    ),
    Violation(name: "method out of turn", step: Broker.Step.SendMethod(Frames.Method.ChannelOpenOk), code: 503),
    Violation(
      name: "exchange method on the connection",
      step: Broker.Step.SendMethod(Frames.Method.ExchangeDeclareOk),
      code: 503,
    ),
    Violation(
      name: "queue method on the connection",
      step: Broker.Step.SendMethod(
        Frames.Method.QueueDeclareOk(Frames.QueueState(name: "q", messages: 0, consumers: 0)),
      ),
      code: 503,
    ),
    Violation(
      name: "frame of a closed channel",
      step: Broker.Step.SendMethodOn(1, Frames.Method.ChannelOpenOk),
      code: 504,
    ),
    Violation(name: "body on the connection", step: Broker.Step.Send(Hex.bytes_of("03 0000 00000000 ce")), code: 505),
  ]

  for item in cases
    setup = broker(Broker.opening() + [item.step, Broker.Step.Read(2_000), Broker.Step.Eof(2_000)])
    connection = try connect(setup, Amqp.Options(frame_max: Frames.MIN_FRAME_MAX))
    try Test.eq(try next_notice(connection), "closed amqp.protocol some(#{item.code})")
    try ended(connection)
    played = try finish(setup)
    case Broker.methods(played)[3]
      Frames.Method.ConnectionClose(close) ->
        try Test.eq(close.code, item.code)
        # The reason is a short phrase of one form: no prefix of ours, and it fits a short string.
        try Test.assert(not close.text.empty?, "#{item.name}: the reason is empty")
        try Test.assert(not close.text.start_with?("amqp:"), "#{item.name}: the reason is #{close.text}")
        try Test.assert(close.text.bytesize <= 255, "#{item.name}: the reason is too long")
      _ -> return error("#{item.name}: the broker was not told with connection.close")
    end
  end

  ok()
end

def test_a_socket_that_ends_is_a_notice_and_nothing_is_left() -> Result[Void]
  frame = Broker.frame_of(Frames.Method.ConnectionBlocked("x"))
  for step in [Broker.Step.Send(frame.slice(0, 5)), Broker.Step.Sleep(0)]
    setup = broker(Broker.opening() + [step, Broker.Step.Close])
    connection = try connect(setup)
    try Test.eq(try next_notice(connection), "closed amqp.closed.connection none")
    try ended(connection)
    try Amqp.close(connection)
    _ = try finish(setup)
  end

  ok()
end

# A reader that never reads cannot stop the session: the newest notices are kept and the end is the last.
def test_a_slow_reader_of_notices_loses_the_oldest_and_never_the_end() -> Result[Void]
  pair = [
    Broker.Step.SendMethod(Frames.Method.ConnectionBlocked("a")),
    Broker.Step.SendMethod(Frames.Method.ConnectionUnblocked),
  ]

  flood = (1..20).flat_map { |_| pair }
  setup = broker(
    Broker.opening() +
    flood +
    [Broker.Step.SendMethod(broker_close(320)), Broker.Step.Read(2_000), Broker.Step.Eof(2_000)],
  )

  connection = try connect(setup)
  _ = try finish(setup)
  seen: List[String] = []
  while true
    case connection.notices.recv(100)
      ok(notice) -> seen = seen.push(text_of(notice))
      error(_) -> break
    end
  end

  try Test.assert(seen.size <= 16, "the channel of the notices held #{seen.size}")
  try Test.assert(seen.size > 1, "the channel of the notices held #{seen.size}")
  try Test.eq(seen.last, "closed amqp.closed.connection some(320)")
  ended(connection)
end

def dial(url: String) -> Void
  _ = Amqp.connect(url)
end

def hold(args: Hold) -> Void
  connection = Amqp.connect(args.url).unwrap!
  _ = args.ready.send(connection.notices, 1_000)
  Task.sleep(30_000)
end

# The owner of the connection ends: the VM cancels the session, the link and the writer, and the socket closes.
def test_the_end_of_the_task_that_connected_ends_the_connection() -> Result[Void]
  setup = broker(Broker.opening() + [Broker.Step.Eof(3_000)])
  ready: Channel[Channel[Amqp.Notice]] = Channel.new(1)
  owner = Task.spawn(&hold, Hold(url: setup.url, ready: ready))
  notices = try ready.recv(NOTICE_MS)
  try Test.assert(not notices.closed?, "the channel of the notices was closed while the owner lived")
  Task.cancel(owner)
  played = try finish(setup)
  try Test.assert(notices.closed?, "the channel of the notices stayed open when the owner ended")
  Test.eq(played.eof, true)
end

# The owner ends while the connection is still opening, with a broker that has stopped answering.
def test_the_end_of_the_task_that_connects_ends_the_opening() -> Result[Void]
  setup = broker([Broker.Step.SendMethod(Broker.start()), Broker.Step.Read(2_000), Broker.Step.Eof(3_000)])
  owner = Task.spawn(&dial, setup.url)
  Task.sleep(200)
  Task.cancel(owner)
  played = try finish(setup)
  Test.eq(played.eof, true)
end

# A reason of the broker is shown as printable ASCII, cut at 100 bytes, as the messages are.
def test_the_reason_of_a_block_is_printable_and_short() -> Result[Void]
  reason = "caf#{String.from_code(233)} " + "x" * 200
  steps = (
    Broker.opening() +
    [
      Broker.Step.SendMethod(Frames.Method.ConnectionBlocked(reason)),
      Broker.Step.AnswerClose(2_000),
      Broker.Step.Eof(2_000),
    ]
  )

  setup = broker(steps)
  connection = try connect(setup)
  shown = try next_notice(connection)
  try Test.assert(shown.start_with?("blocked caf??"), "the reason shows as #{shown}")
  try Test.assert(shown.bytesize <= "blocked ".bytesize + 103, "the reason has #{shown.bytesize} bytes")
  try Amqp.close(connection, 300)
  _ = try finish(setup)
  ok()
end

# The options of the URL replace the same fields of the options.
def test_the_query_of_the_url_replaces_the_options() -> Result[Void]
  setup = broker(Broker.opening() + [Broker.Step.AnswerClose(2_000), Broker.Step.Eof(2_000)])
  query = "?heartbeat=30&frame_max=8192&channel_max=7"
  connection = try Amqp.connect(
    "#{setup.url}#{query}",
    Amqp.Options(heartbeat_s: 5, frame_max: 65_536, channel_max: 9),
  )

  try Amqp.close(connection)
  played = try finish(setup)
  try Test.eq(
    Broker.methods(played)[1],
    Frames.Method.ConnectionTuneOk(Frames.Tune(channel_max: 7, frame_max: 8_192, heartbeat: 30)),
  )

  silent = broker([Broker.Step.Sleep(1_500)])
  began = Time.monotonic_ms()
  try Test.eq(outcome(Amqp.connect("#{silent.url}?connection_timeout=300")), "amqp.timeout none")
  try Test.assert(Time.monotonic_ms() - began < 1_200, "the time of the URL did not replace the time of the options")
  _ = try finish(silent)
  ok()
end

def closer(call: Call) -> Timed
  began = Time.monotonic_ms()
  result = Amqp.close(call.connection, call.timeout_ms)
  Timed(outcome: outcome(result), ms: Time.monotonic_ms() - began)
end

# The broker answers `close-ok` after 1.8 s. The caller that waits 5 s gets `ok`; the one that gives up after 10 ms
# gets `amqp.timeout` in about that time, and does not stop the connection for the other.
def test_a_caller_that_gives_up_does_not_stop_the_close_of_another() -> Result[Void]
  steps = (
    Broker.opening() +
    [
      Broker.Step.Read(5_000),
      Broker.Step.Sleep(1_800),
      Broker.Step.SendMethod(Frames.Method.ConnectionCloseOk),
      Broker.Step.Eof(2_000),
    ]
  )

  setup = broker(steps)
  connection = try connect(setup)
  patient = Task.spawn(&closer, Call(connection: connection, timeout_ms: 5_000))
  Task.sleep(200)
  hasty = Task.spawn(&closer, Call(connection: connection, timeout_ms: 10))
  gave_up = Task.await(hasty)
  try Test.eq(gave_up.outcome, "amqp.timeout none")
  try Test.assert(gave_up.ms < 500, "the short close waited #{gave_up.ms} ms")
  waited = Task.await(patient)
  try Test.eq(waited.outcome, "ok")
  try Test.assert(waited.ms > 1_000, "the close ended in #{waited.ms} ms, before the broker answered")
  played = try finish(setup)
  try Test.eq(played.eof, true)
  try ended(connection)
  ok()
end

# A close that comes while the broker closes is answered whichever message the session takes first, and not by the
# time of the call: it is the call that is behind the message that ends the session (it is a race, so it runs at many
# moments).
def test_a_close_that_meets_the_end_of_the_connection_is_ok_at_once() -> Result[Void]
  for delay in [0, 3, 6, 9, 12, 15, 18, 21, 24, 27, 30]
    setup = broker(
      Broker.opening() + [Broker.Step.Sleep(20), Broker.Step.SendMethod(broker_close(320)), Broker.Step.Eof(1_500)],
    )

    connection = try connect(setup)
    Task.sleep(delay)
    began = Time.monotonic_ms()
    try Test.eq(outcome(Amqp.close(connection, 3_000)), "ok")
    try Test.assert(Time.monotonic_ms() - began < 800, "the close waited #{Time.monotonic_ms() - began} ms")
    _ = try finish(setup)
  end

  ok()
end
