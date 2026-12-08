import Heartbeat from "../../src/connection/heartbeat"

# The rules of https://www.rabbitmq.com/docs/heartbeats: a heartbeat every half of the negotiated timeout when nothing
# was written, and a peer that was silent for two timeouts is dead. The clock is a number the test passes in.
struct Run
  sends: Int
  dead_at: Optional[Int]
end

private

def at(state: Heartbeat.State, now_ms: Int) -> Heartbeat.Action = Heartbeat.step(state, now_ms)

def test_a_quiet_connection_waits_and_then_sends_every_half_timeout() -> Result[Void]
  state = Heartbeat.start(1, 10_000)
  try Test.eq(at(state, 10_000), Heartbeat.Action.Wait(500))
  try Test.eq(at(state, 10_400), Heartbeat.Action.Wait(100))
  try Test.eq(at(state, 10_499), Heartbeat.Action.Wait(1))
  try Test.eq(at(state, 10_500), Heartbeat.Action.Send)
  after = Heartbeat.sent(state, 10_500)
  try Test.eq(at(after, 10_500), Heartbeat.Action.Wait(500))
  Test.eq(at(after, 11_000), Heartbeat.Action.Send)
end

def test_the_peer_is_dead_after_two_silent_timeouts_and_not_before() -> Result[Void]
  state = Heartbeat.start(1, 0)
  try Test.eq(at(state, 1_999), Heartbeat.Action.Send)
  try Test.eq(at(state, 2_000), Heartbeat.Action.Dead)
  try Test.eq(at(state, 60_000), Heartbeat.Action.Dead)
  # Sending does not keep a silent peer alive.
  try Test.eq(at(Heartbeat.sent(state, 1_999), 2_000), Heartbeat.Action.Dead)
  # The wait never goes past the time the peer would be dead.
  late = Heartbeat.sent(Heartbeat.received(state, 0), 1_800)
  Test.eq(at(late, 1_900), Heartbeat.Action.Wait(100))
end

def test_any_frame_counts_as_a_heartbeat() -> Result[Void]
  state = Heartbeat.start(1, 0)
  read = Heartbeat.received(state, 1_900)
  try Test.eq(at(read, 2_000), Heartbeat.Action.Send)
  try Test.eq(at(read, 3_899), Heartbeat.Action.Send)
  try Test.eq(at(read, 3_900), Heartbeat.Action.Dead)
  wrote = Heartbeat.sent(state, 400)
  try Test.eq(at(wrote, 899), Heartbeat.Action.Wait(1))
  Test.eq(at(wrote, 900), Heartbeat.Action.Send)
end

def test_a_heartbeat_of_zero_or_less_is_off() -> Result[Void]
  for seconds in [0, -1, -60]
    state = Heartbeat.start(seconds, 5)
    try Test.eq(at(state, 5), Heartbeat.Action.Off)
    try Test.eq(at(state, 999_999_999), Heartbeat.Action.Off)
  end

  ok()
end

def test_a_clock_that_goes_back_does_not_send_or_kill() -> Result[Void]
  state = Heartbeat.start(2, 10_000)
  try Test.eq(at(state, 9_000), Heartbeat.Action.Wait(1_000))
  Test.eq(at(state, 0), Heartbeat.Action.Wait(1_000))
end

# A caller that asks every 100 ms and writes a heartbeat when told to, with a peer that reads every `every_ms` ms.
def run(heartbeat_s: Int, every_ms: Int, until_ms: Int) -> Run
  state = Heartbeat.start(heartbeat_s, 0)
  sends = 0
  for now in 0...until_ms
    if now % 100 == 0
      if every_ms > 0 and now % every_ms == 0
        state = Heartbeat.received(state, now)
      end

      case at(state, now)
        Heartbeat.Action.Send ->
          sends = sends + 1
          state = Heartbeat.sent(state, now)
        Heartbeat.Action.Dead -> return Run(sends: sends, dead_at: some(now))
        Heartbeat.Action.Wait(_) -> next
        Heartbeat.Action.Off -> next
      end
    end
  end

  Run(sends: sends, dead_at: none)
end

def test_a_simulated_connection_is_kept_alive_by_a_peer_that_talks_and_given_up_when_it_is_silent() -> Result[Void]
  try Test.eq(run(1, 400, 10_000), Run(sends: 19, dead_at: none))
  try Test.eq(run(1, 0, 10_000), Run(sends: 3, dead_at: some(2_000)))
  Test.eq(run(0, 0, 10_000), Run(sends: 0, dead_at: none))
end
