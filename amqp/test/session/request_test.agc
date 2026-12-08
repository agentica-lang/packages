import Actor from "std/actor"
import Errors from "../../src/errors"
import Request from "../../src/session/request"
import Connect from "../../src/connect"

# What a caller does to an actor that it asks, with a small actor of the tests: the time of the send and of the wait,
# an actor that is gone, and an answer that comes after the caller left.
private

struct Slow
  delay_ms: Int
  told: Channel[Bool]
end

def callee(address: Address[Actor.Reply[Int]], notices: Channel[Connect.Notice]) -> Request.Callee[Actor.Reply[Int]]
  Request.Callee(address: address, watch: notices, ended: ATS.new())
end

def notices() -> Channel[Connect.Notice] = Channel.new(1)

# The message is the reply itself.
def ask(who: Request.Callee[Actor.Reply[Int]], ms: Int) -> Result[Int]
  Request.ask(who, Time.monotonic_ms() + ms, ->(reply: Actor.Reply[Int]) { reply })
end

def kind_of(result: Result[Int]) -> String
  case result
    ok(n) -> "ok #{n}"
    error(e) -> "#{e.kind} #{e.code}"
  end
end

def echo(slow: Slow, reply: Actor.Reply[Int]) -> Actor.Step[Slow]
  Task.sleep(slow.delay_ms)
  _ = slow.told.send(Actor.reply(reply, 7), 0)
  Actor.continue(slow)
end

def start(slow: Slow) -> Actor.Ref[Slow, Actor.Reply[Int]]
  Actor.start(Actor.Behaviour(init: -> { slow }, handle: &echo))
end

def test_the_answer_of_the_actor_is_returned() -> Result[Void]
  told: Channel[Bool] = Channel.new(1)
  actor = start(Slow(delay_ms: 0, told: told))
  try Test.eq(kind_of(ask(callee(actor.address, notices()), 1_000)), "ok 7")
  try Test.eq(told.recv(1_000), ok(true))
  Actor.stop(actor, 1_000)
end

# An inbox that stays full is `amqp.timeout` in the time of the caller, and an inbox that is closed is the end of the
# connection.
def test_a_full_inbox_is_a_timeout_and_a_closed_inbox_is_gone() -> Result[Void]
  full: Channel[Actor.Reply[Int]] = Channel.new(1)
  who = callee(full.address, notices())
  try Test.eq(kind_of(ask(who, 100)), "amqp.timeout none")
  began = Time.monotonic_ms()
  try Test.eq(kind_of(ask(who, 150)), "amqp.timeout none")
  try Test.assert(Time.monotonic_ms() - began < 1_000, "the caller waited past its time")
  full.close
  Test.eq(kind_of(ask(who, 1_000)), "amqp.closed.connection none")
end

# The channel of the notices closes when the actor ends in any way: the caller does not wait for its time, and it gets
# the error that ended the actor.
def test_a_wait_ends_when_the_actor_does_with_the_error_of_its_end() -> Result[Void]
  quiet: Channel[Actor.Reply[Int]] = Channel.new(1)
  watch = notices()
  who = callee(quiet.address, watch)
  ended: Result[Void] = error("amqp: the broker closed", kind: Errors.CLOSED_CONNECTION, code: 320)
  case ended
    error(e) -> Request.record_end(who.ended, e)
    ok(_) -> nil
  end

  closer = Task.spawn do
    Task.sleep(100)
    watch.close
  end

  began = Time.monotonic_ms()
  try Test.eq(kind_of(ask(who, 5_000)), "amqp.closed.connection some(320)")
  try Test.assert(Time.monotonic_ms() - began < 2_000, "the caller waited for its time")
  _ = Task.await(closer, 1_000)
  ok()
end

# A caller that left tells the actor so: its answer is not taken.
def test_an_answer_that_comes_after_the_caller_left_is_not_taken() -> Result[Void]
  told: Channel[Bool] = Channel.new(1)
  actor = start(Slow(delay_ms: 300, told: told))
  try Test.eq(kind_of(ask(callee(actor.address, notices()), 100)), "amqp.timeout none")
  try Test.eq(told.recv(2_000), ok(false))
  Actor.stop(actor, 1_000)
end
