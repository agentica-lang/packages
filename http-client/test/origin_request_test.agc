## `Origin.request` seen from its caller, on an origin actor that never answers: a request that the watcher gave up
## when the origin ended, and a send that fails at admission.

import Actor from "std/actor"
import Dial from "../src/dial"
import Connection from "../src/http2/connection"
import Messages from "../src/http2/messages"
import Origin from "../src/http2/origin"
import Url from "../src/url"
import HTTP from "std/http"

def test_a_request_that_waits_when_the_origin_ends_gives_up_at_once_with_the_closed_error() -> Result[Void]
  origin = silent(5_000, 8)
  started = Time.monotonic_ms()
  waiting = Task.spawn do request(origin, started + 3_000) end
  Task.sleep(100)
  Task.cancel(origin.ref.task)
  _ = Task.await(origin.ref.task)
  result = Task.await(waiting)
  try Test.eq(kind_of(result), "http_client.closed")
  Test.assert(Time.monotonic_ms() - started < 1_500, "the request waited for its deadline")
end

def test_a_send_that_fails_at_admission_is_a_pool_timeout_when_the_wait_is_shorter_than_the_request() -> Result[Void]
  origin = silent(100, 1)
  try fill(origin)
  result = request(origin, Time.monotonic_ms() + 3_000)
  stop(origin)
  Test.eq(kind_of(result), "http_client.timeout.pool")
end

def test_a_send_that_fails_at_admission_is_a_request_timeout_when_the_request_is_due_first() -> Result[Void]
  origin = silent(5_000, 1)
  try fill(origin)
  result = request(origin, Time.monotonic_ms() + 100)
  stop(origin)
  Test.eq(kind_of(result), "http_client.timeout.request")
end

private

# An origin that sleeps 3 s on each message and answers none, with room for `capacity` messages in its inbox.
def silent(wait_ms: Int, capacity: Int) -> Origin.Origin
  cache: ATS[String, Dial.Resolved] = ATS.new()
  dialer = Dial.Dialer(own: false, resolver: ->(_host) { ok([]) }, cache: cache, cache_ms: 0, public_only: false)
  config = Origin.Config(
    origin: "http://127.0.0.1:1",
    dialer: dialer,
    options: HTTP.ClientOptions(),
    size: 1,
    wait_ms: wait_ms,
    idle_ms: 1_000,
  )

  behaviour: Actor.Behaviour[Origin.State, Messages.Origin] = Actor.Behaviour(
    init: -> { Origin.State(config: config) },
    handle: &nap,
  )

  Origin.Origin(ref: Actor.start(behaviour, Actor.Options(capacity: capacity)), wait_ms: wait_ms)
end

def nap(state: Origin.State, _msg: Messages.Origin) -> Actor.Step[Origin.State]
  Task.sleep(3_000)
  Actor.continue(state)
end

# One message in the actor's hands and one in its inbox of capacity 1: the next send waits for room.
def fill(origin: Origin.Origin) -> Result[Void]
  try Actor.cast(origin.ref.address, Messages.Origin.Close(0), 100)
  Task.sleep(50)
  Actor.cast(origin.ref.address, Messages.Origin.Close(0), 100)
end

def stop(origin: Origin.Origin) -> Void
  Task.cancel(origin.ref.task)
  _ = Task.await(origin.ref.task)
end

def request(origin: Origin.Origin, deadline: Int) -> Result[Connection.Response]
  target = try Url.resolve("http://127.0.0.1:1", "/")
  req = Connection.Request(
    method: "GET",
    target: target,
    headers: [],
    body: "".bytes,
    read_timeout_ms: 1_000,
    body_idle_ms: 1_000,
    deadline: deadline,
    max_body_bytes: 1_024,
  )

  Origin.request(origin, req, 1_000)
end

def kind_of(result: Result[Connection.Response]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> e.kind
  end
end
