import Amqp from "../../src/amqp"
import Broker from "../support/broker"
import Frames from "../../src/protocol/frames"

# The heartbeat of a connection against the broker of the tests, with an interval of 1 second (the least there is). The
# rules (what to do at what time) are proven with a fake clock in heartbeat_test.agc; these tests prove the wiring: the
# frames that are written, the silence that is noticed, and the close that ends it all.
private

SETTLE_MS = 2_000
POLL_MS = 10
HEARTBEAT = "08000000000000ce"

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

def beat() -> Broker.Step = Broker.Step.Send(OpenSSL.Digest.hexdecode(HEARTBEAT).unwrap!)

def finish(setup: Setup) -> Result[Broker.Played]
  played = Task.await(setup.peer)
  deadline = Time.monotonic_ms() + SETTLE_MS
  while Task.pending_count() > setup.idle and Time.monotonic_ms() < deadline
    Task.sleep(POLL_MS)
  end

  try Test.eq(Task.pending_count(), setup.idle)
  played
end

def heartbeats(played: Broker.Played) -> List[Broker.Got]
  played.got.select { |got| got.frame.kind == Frames.FrameKind.Heartbeat }
end

def test_an_idle_connection_writes_a_heartbeat_every_half_interval() -> Result[Void]
  steps = (
    Broker.opening(heartbeat: 1) +
    [Broker.Step.Read(1_500), beat(), Broker.Step.Read(1_500), beat(), Broker.Step.AnswerClose(3_000)]
  )

  setup = broker(steps)
  connection = try Amqp.connect(setup.url, Amqp.Options(heartbeat_s: 1))
  Task.sleep(1_200)
  try Test.assert(connection.notices.empty?, "the connection ended while the broker was alive")
  try Amqp.close(connection)
  beats = heartbeats(try finish(setup))
  try Test.assert(beats.size >= 2 and beats.size <= 3, "#{beats.size} heartbeats in 1.2 s")
  try Test.assert(beats[0].at_ms >= 400 and beats[0].at_ms < 1_200, "the first heartbeat came at #{beats[0].at_ms} ms")
  gap = beats[1].at_ms - beats[0].at_ms
  Test.assert(gap >= 400 and gap < 1_200, "the heartbeats came #{gap} ms apart")
end

def test_a_broker_that_is_silent_for_two_intervals_is_dead() -> Result[Void]
  setup = broker(Broker.opening(heartbeat: 1) + [Broker.Step.Eof(5_000)])
  connection = try Amqp.connect(setup.url, Amqp.Options(heartbeat_s: 1))
  began = Time.monotonic_ms()
  case try connection.notices.recv(5_000)
    Amqp.Notice.Closed(e) -> try Test.eq(e.kind, "amqp.closed.connection")
    _ -> return error("the first notice is not Closed")
  end

  waited = Time.monotonic_ms() - began
  try Test.assert(waited >= 1_700 and waited < 4_500, "the silence was noticed after #{waited} ms")
  try Test.eq(connection.notices.recv(100).ok?, false)
  try Test.eq(Amqp.close(connection).ok?, true)
  played = try finish(setup)
  Test.eq(played.eof, true)
end

# Any frame is a sign of life, not only a heartbeat: a broker that talks about something else is not dead.
def test_any_frame_from_the_broker_keeps_the_connection_alive() -> Result[Void]
  blocked = Broker.Step.SendMethod(Frames.Method.ConnectionBlocked("x"))
  talk = (1..6).flat_map { |_| [Broker.Step.Sleep(400), blocked] }
  setup = broker(Broker.opening(heartbeat: 1) + talk + [Broker.Step.AnswerClose(3_000)])
  connection = try Amqp.connect(setup.url, Amqp.Options(heartbeat_s: 1))
  Task.sleep(2_600)
  try Test.eq(connection.notices.closed?, false)
  try Amqp.close(connection)
  _ = try finish(setup)
  ok()
end

def test_with_heartbeats_off_a_silent_broker_stays_connected_and_close_still_ends_it() -> Result[Void]
  setup = broker(Broker.opening(heartbeat: 0) + [Broker.Step.AnswerClose(5_000)])
  connection = try Amqp.connect(setup.url, Amqp.Options(heartbeat_s: 0))
  Task.sleep(2_300)
  try Test.eq(connection.notices.closed?, false)
  try Amqp.close(connection)
  played = try finish(setup)
  Test.eq(heartbeats(played).size, 0)
end

# By design a chunk counts as a sign of life, so a peer that sends one byte in each half interval keeps the connection
# alive: here a heartbeat frame takes 5.6 s to arrive, with an interval of 1 s.
def test_a_peer_that_sends_a_byte_at_a_time_is_alive_while_the_bytes_come() -> Result[Void]
  frame = OpenSSL.Digest.hexdecode(HEARTBEAT).unwrap!
  trickle = (0...frame.size).flat_map { |at| [Broker.Step.Send(frame.slice(at, 1)), Broker.Step.Sleep(700)] }
  setup = broker(Broker.opening(heartbeat: 1) + trickle + [Broker.Step.AnswerClose(3_000)])
  connection = try Amqp.connect(setup.url, Amqp.Options(heartbeat_s: 1))
  Task.sleep(4_900)
  try Test.eq(connection.notices.closed?, false)
  try Amqp.close(connection, 3_000)
  _ = try finish(setup)
  ok()
end

# A close that waits for its answer writes no heartbeat: the broker is told with `connection.close` and the time of the
# close is the one that counts (the heartbeat of 1 s is due at 0.5 s, and the broker answers at 1.2 s).
def test_a_connection_that_is_closing_writes_no_heartbeat() -> Result[Void]
  steps = (
    Broker.opening(heartbeat: 1) +
    [
      Broker.Step.Read(3_000),
      Broker.Step.Sleep(1_200),
      beat(),
      Broker.Step.SendMethod(Frames.Method.ConnectionCloseOk),
    ] +
    [Broker.Step.Eof(2_000)]
  )

  setup = broker(steps)
  connection = try Amqp.connect(setup.url, Amqp.Options(heartbeat_s: 1))
  try Amqp.close(connection, 4_000)
  played = try finish(setup)
  try Test.eq(heartbeats(played).size, 0)
  try Test.eq(
    Broker.methods(played)[3],
    Frames.Method.ConnectionClose(Frames.Close(code: 200, text: "Goodbye", class_id: 0, method_id: 0)),
  )

  ok()
end

# The close of the broker that comes when a heartbeat is due is the end that the owner is told, not a failed write: the
# heartbeat is due at 0.5 s, and the close comes just before it, at it and after it.
def test_a_close_of_the_broker_that_meets_a_due_heartbeat_is_the_notice() -> Result[Void]
  refused = Frames.Close(code: 320, text: "CONNECTION_FORCED - shutdown", class_id: 0, method_id: 0)
  for delay in [350, 450, 500, 550, 650]
    steps = (
      Broker.opening(heartbeat: 1) +
      [
        Broker.Step.Sleep(delay),
        Broker.Step.SendMethod(Frames.Method.ConnectionClose(refused)),
        Broker.Step.Eof(2_000),
      ]
    )

    setup = broker(steps)
    connection = try Amqp.connect(setup.url, Amqp.Options(heartbeat_s: 1))
    case try connection.notices.recv(3_000)
      Amqp.Notice.Closed(e) ->
        try Test.eq(e.kind, "amqp.closed.connection")
        try Test.assert(e.code == some(320), "the close at #{delay} ms was told as #{e.kind} #{e.code}: #{e.message}")
      _ -> return error("the first notice is not Closed")
    end

    try Amqp.close(connection)
    _ = try finish(setup)
  end

  ok()
end
