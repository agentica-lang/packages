import Errors from "../../src/errors"
import Lifecycle from "../../src/connection/lifecycle"

# The phases of a connection, with numbers for the wires and text for the callers of `close`, so that a move shows
# as one
# line: the rules know nothing of an actor or a channel.
private

DEADLINE = 5_000

def opening() -> Lifecycle.Phase[Int, String] = Lifecycle.Phase.Opening

def open() -> Lifecycle.Phase[Int, String] = Lifecycle.Phase.Open(7)

def closing() -> Lifecycle.Phase[Int, String] = Lifecycle.closing(7, DEADLINE, "first")

def draining() -> Lifecycle.Phase[Int, String] = Lifecycle.draining(1_000, 500, ["first"])

# Runs `check` with an error that ended the connection (no code), and with a protocol error that has a reply code.
def lost(check: Fn[Error, Result[Void]]) -> Result[Void]
  broken: Result[Void] = Errors.closed("the socket ended")
  case broken
    error(e) -> check.call(e)
    ok(_) -> ok()
  end
end

def breach(check: Fn[Error, Result[Void]]) -> Result[Void]
  broken: Result[Void] = Errors.breach("a bad frame", 501)
  case broken
    error(e) -> check.call(e)
    ok(_) -> ok()
  end
end

def show(move: Lifecycle.Move[Int, String]) -> String
  case move
    Lifecycle.Move.Stay -> "stay"
    Lifecycle.Move.Start -> "start"
    Lifecycle.Move.Handle(wires) -> "handle #{wires}"
    Lifecycle.Move.Lose(e) -> "lose #{e.kind}"
    Lifecycle.Move.Tell(wires, e, code, text) -> "tell #{wires} #{e.kind} #{code} #{text}"
    Lifecycle.Move.Finish(closers) -> "finish #{closers.join(",")}"
    Lifecycle.Move.Cross(wires, closers) -> "cross #{wires} #{closers.join(",")}"
  end
end

def after(phase: Lifecycle.Phase[Int, String], event: Lifecycle.Event) -> String = show(Lifecycle.react(phase, event))

def test_a_connection_that_opens_starts_and_one_that_fails_or_ends_is_lost() -> Result[Void]
  try Test.eq(after(opening(), Lifecycle.Event.Opened), "start")
  try Test.eq(after(opening(), Lifecycle.Event.Traffic), "stay")
  try Test.eq(after(opening(), Lifecycle.Event.CloseOk), "stay")
  try Test.eq(after(opening(), Lifecycle.Event.BrokerClose), "stay")
  lost(
    ->(e: Error) {
      try Test.eq(after(opening(), Lifecycle.Event.Failed(e)), "lose amqp.closed.connection")
      Test.eq(after(opening(), Lifecycle.Event.Ended(e)), "lose amqp.closed.connection")
    },
  )
end

def test_an_open_connection_hands_every_frame_to_the_session_and_ends_with_a_verdict() -> Result[Void]
  try Test.eq(after(open(), Lifecycle.Event.Traffic), "handle 7")
  try Test.eq(after(open(), Lifecycle.Event.CloseOk), "handle 7")
  try Test.eq(after(open(), Lifecycle.Event.BrokerClose), "handle 7")
  try Test.eq(after(open(), Lifecycle.Event.Opened), "stay")
  try lost(
    ->(e: Error) {
      try Test.eq(after(open(), Lifecycle.Event.Failed(e)), "stay")
      Test.eq(after(open(), Lifecycle.Event.Ended(e)), "lose amqp.closed.connection")
    },
  )

  # A protocol error with a reply code is told to the broker with that code and its message.
  breach(
    ->(e: Error) {
      try Test.eq(after(open(), Lifecycle.Event.Ended(e)), "tell 7 amqp.protocol 501 amqp: a bad frame")
      case Lifecycle.verdict(e)
        Lifecycle.Verdict.Tell(code, _) -> Test.eq(code, 501)
        Lifecycle.Verdict.Lose -> error("a protocol error with a code was not told")
      end
    },
  )
end

def test_a_connection_that_closes_finishes_on_the_answer_or_the_end_and_answers_a_crossing_close() -> Result[Void]
  try Test.eq(after(closing(), Lifecycle.Event.CloseOk), "finish first")
  try Test.eq(after(closing(), Lifecycle.Event.BrokerClose), "cross 7 first")
  try Test.eq(after(closing(), Lifecycle.Event.Traffic), "stay")
  try Test.eq(after(closing(), Lifecycle.Event.Opened), "stay")
  lost(
    ->(e: Error) {
      try Test.eq(after(closing(), Lifecycle.Event.Ended(e)), "finish first")
      Test.eq(after(closing(), Lifecycle.Event.Failed(e)), "stay")
    },
  )
end

def test_a_connection_that_drains_finishes_only_when_the_link_ends() -> Result[Void]
  try Test.eq(after(draining(), Lifecycle.Event.CloseOk), "stay")
  try Test.eq(after(draining(), Lifecycle.Event.BrokerClose), "stay")
  try Test.eq(after(draining(), Lifecycle.Event.Traffic), "stay")
  try Test.eq(Lifecycle.drained(draining()), some(["first"]))
  try Test.eq(Lifecycle.drained(open()), none)
  lost(->(e: Error) { Test.eq(after(draining(), Lifecycle.Event.Ended(e)), "finish first") })
end

def describe(close: Lifecycle.Close[Int, String]) -> String
  case close
    Lifecycle.Close.Answer -> "answer"
    Lifecycle.Close.Begin(wires) -> "begin #{wires}"
    Lifecycle.Close.Join(phase) ->
      case phase
        Lifecycle.Phase.Closing(wires, deadline, closers) -> "join #{wires} #{deadline} #{closers.join(",")}"
        _ -> "join elsewhere"
      end
  end
end

def test_a_call_to_close_begins_joins_with_the_latest_deadline_or_is_answered() -> Result[Void]
  try Test.eq(describe(Lifecycle.close(opening(), "late", 9_000)), "answer")
  try Test.eq(describe(Lifecycle.close(open(), "late", 9_000)), "begin 7")
  try Test.eq(describe(Lifecycle.close(draining(), "late", 9_000)), "answer")
  try Test.eq(describe(Lifecycle.close(closing(), "later", 9_000)), "join 7 9000 first,later")
  Test.eq(describe(Lifecycle.close(closing(), "sooner", 1_000)), "join 7 5000 first,sooner")
end

def told(conclusion: Lifecycle.Conclusion[Int, String]) -> String
  case conclusion
    Lifecycle.Conclusion.Refuse(e) -> "refuse #{e.kind}"
    Lifecycle.Conclusion.End(wires, e) -> "end #{wires} #{e.kind}"
    Lifecycle.Conclusion.Answered(closers, outcome) ->
      case outcome
        ok(_) -> "answered #{closers.join(",")} ok"
        error(e) -> "answered #{closers.join(",")} #{e.kind}"
      end
  end
end

def test_the_end_tells_the_call_to_connect_the_owner_or_the_callers_of_close() -> Result[Void]
  try lost(
    ->(e: Error) {
      try Test.eq(told(Lifecycle.conclude(opening(), e)), "refuse amqp.closed.connection")
      try Test.eq(told(Lifecycle.conclude(open(), e)), "end 7 amqp.closed.connection")

      # The callers of `close` asked for the end: a lost socket is no error for them, and a broker that did not
      # answer in
      # time is.
      try Test.eq(told(Lifecycle.conclude(closing(), e)), "answered first ok")
      Test.eq(told(Lifecycle.conclude(draining(), e)), "answered first ok")
    },
  )

  timed_out: Result[Void] = Errors.timeout("no answer")
  case timed_out
    error(e) ->
      try Test.eq(told(Lifecycle.conclude(closing(), e)), "answered first amqp.timeout")
      Test.eq(told(Lifecycle.conclude(draining(), e)), "answered first ok")
    ok(_) -> ok()
  end
end

def kind_of(result: Result[Void]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> e.kind
  end
end

def test_a_closing_or_draining_connection_is_over_its_time_at_the_deadline_and_not_before() -> Result[Void]
  try Test.eq(Lifecycle.deadline_ms(closing()), some(DEADLINE))
  try Test.eq(Lifecycle.deadline_ms(draining()), some(1_500))
  try Test.eq(Lifecycle.deadline_ms(open()), none)
  try Test.eq(Lifecycle.deadline_ms(opening()), none)
  try Test.eq(kind_of(Lifecycle.overdue(closing(), DEADLINE - 1)), "ok")
  try Test.eq(kind_of(Lifecycle.overdue(closing(), DEADLINE)), "amqp.timeout")
  try Test.eq(kind_of(Lifecycle.overdue(draining(), 1_499)), "ok")
  try Test.eq(kind_of(Lifecycle.overdue(draining(), 1_500)), "amqp.timeout")
  try Test.eq(kind_of(Lifecycle.overdue(open(), 1_000_000)), "ok")
  Test.eq(kind_of(Lifecycle.overdue(opening(), 1_000_000)), "ok")
end

def test_only_a_connection_that_can_be_written_has_wires_to_release() -> Result[Void]
  try Test.eq(Lifecycle.wired(open()), some(7))
  try Test.eq(Lifecycle.wired(closing()), some(7))
  try Test.eq(Lifecycle.wired(draining()), none)
  Test.eq(Lifecycle.wired(opening()), none)
end
