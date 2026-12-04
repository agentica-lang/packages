## The steps of http2.feature. A step cannot leave tasks running, so the Given and When steps only note the peer and
## the call, and the Then step runs both and compares what the requests ended with against the step. Each peer of
## `fixtures/h2_peer.agc` serves one call, so a scenario that pairs a peer with another call fails.

import BDD from "std/bdd"
import H2Peer from "fixtures/h2_peer"
import HttpClient from "../../src/http_client"
import HTTP from "std/http"

def steps() -> List[BDD.Step]
  givens = cases().map do |item|
    BDD.step(item.peer) do |ctx, _args| BDD.set(ctx, "h2.peer", JSON.from(item.peer)) end
  end

  calls: List[String] = []
  for item in cases()
    if not calls.include?(item.call) and item.call != BUDGETS
      calls = calls.push(item.call)
    end
  end

  whens = calls.map do |text| BDD.step(text) do |ctx, _args| BDD.set(ctx, "h2.call", JSON.from(text)) end end

  (
    givens.concat(whens)
      .concat([
        BDD.step(
          "the client sends \"GET /\" with connect_timeout_ms and read_timeout_ms of {int}, and timeout_ms of {int}",
        ) do |ctx, args|
          noted = BDD.set(ctx, "h2.call", JSON.from(BUDGETS))
          BDD.set(BDD.set(noted, "h2.phase", JSON.from(args[0].to_i!)), "h2.total", JSON.from(args[1].to_i!))
        end,
        then_step(STREAM_THEN),
        then_step(REQUEST_THEN),
        then_step(PAIR_THEN),
        then_step(CLOSING_THEN),
        then_step(SEQUENCE_THEN),
        then_step(CLOSE_IDLE_THEN),
      ])
  )
end

private

BUDGETS = "with budgets"
STREAM_THEN = "the stream ends with {string}"
REQUEST_THEN = "the request ends with {string}"
PAIR_THEN = "the first ends with {string} and the second with {string}"
CLOSING_THEN = "the second ends with {string}, and the other two with {string}"
CLOSE_IDLE_THEN = "no task of the client is left"
SEQUENCE_THEN = (
  "each answer is 200 with the headers the peer sent, \"/third\" comes on a new connection, and a header value " +
  "with a leading space or a path with a space fails with \"argument\" before it is sent"
)

struct Case
  peer: String
  call: String
  run: Fn[BDD.Context, Result[List[String]]]
  then: String
end

def cases() -> List[Case]
  [
    Case(
      peer: "an HTTP/2 peer that sends \"first\", and \"second\" only once the client has \"first\"",
      call: "the client streams \"/stream\" and reads every piece",
      run: ->(_ctx) { streaming_case() },
      then: STREAM_THEN,
    ),
    Case(
      peer: "an HTTP/2 peer that sends \"first\" and waits",
      call: "the client streams \"/cancel\" and cancels it after the first piece, then gets \"/after\" on its slot",
      run: ->(_ctx) { streaming_cancel_case() },
      then: STREAM_THEN,
    ),
    Case(
      peer: "an HTTP/2 peer that sends \"first\" and stalls",
      call: "the client streams \"/idle\" and waits at most body_idle_ms 500 for a piece",
      run: ->(_ctx) { streaming_idle_case() },
      then: STREAM_THEN,
    ),
    Case(
      peer: "an HTTP/2 peer that sends four 4 KiB pieces, and the tail only after a window refill",
      call: "the client streams \"/flow\" and reads nothing until the peer saw that no refill comes",
      run: ->(_ctx) { streaming_flow_case() },
      then: STREAM_THEN,
    ),
    Case(
      peer: "an HTTP/2 peer that answers 500, and then 200 \"ok\" to the retry",
      call: "the client streams \"/retry\" and reads every piece, with max_retries 1",
      run: ->(_ctx) { streaming_retry_case() },
      then: STREAM_THEN,
    ),
    Case(
      peer: "an HTTP/2 peer with 8 byte windows that pings while idle and closes after the second answer",
      call: (
        "the client sends \"GET /first\", \"POST /second\" with 70 000 bytes each way, and \"HEAD /third\" with " +
        "\"X-Parity: café\""
      ),
      run: ->(_ctx) { sequence_case() },
      then: SEQUENCE_THEN,
    ),
    Case(
      peer: "an HTTP/2 peer that gives the POST no upload credit until the GET has its answer",
      call: "the client sends \"POST /blocked\" and, while it waits, \"GET /fast\"",
      run: ->(_ctx) { peer_case(&H2Peer.multiplex, &multiplex_calls, 1, 30_000) },
      then: PAIR_THEN,
    ),
    Case(
      peer: "an HTTP/2 peer that lets two uploads of 35 000 bytes share its window, then sends GOAWAY",
      call: "the client sends \"POST /one\" and, while it waits, \"POST /two\"",
      run: ->(_ctx) { peer_case(&H2Peer.shared_window, &shared_calls, 1, 30_000) },
      then: PAIR_THEN,
    ),
    Case(
      peer: "an HTTP/2 peer that allows no new stream until the first, which it never answers, is reset",
      call: "the client sends \"GET /cancelled\" and, while it waits, \"GET /queued\"",
      run: ->(_ctx) { peer_case(&H2Peer.cancelled, &cancelled_calls, 1, 30_000) },
      then: PAIR_THEN,
    ),
    malformed_case(0, "answers the first with a content-length that its body does not match", "/bad-length"),
    malformed_case(1, "answers the first with no status", "/no-status"),
    malformed_case(2, "sends the first a padded DATA frame before its head", "/data"),
    malformed_case(3, "answers the first 204 with a body", "/no-content"),
    Case(
      peer: "an HTTP/2 peer that completes the first and closes the connection before it answers the second",
      call: "the client sends \"GET /one\" and, while it waits, \"GET /two\"",
      run: ->(_ctx) { peer_case(&H2Peer.broken, &broken_calls, 1, 30_000) },
      then: PAIR_THEN,
    ),
    Case(
      peer: "an HTTP/2 peer that holds the first, and answers the second on a spare connection that goes idle",
      call: "the client sends \"GET /busy\" and, while it waits, \"GET /spare\"",
      run: ->(_ctx) { peer_case(&H2Peer.surplus, &surplus_calls, 2, 100) },
      then: PAIR_THEN,
    ),
    Case(
      peer: "an HTTP/2 peer that speaks TLS and offers h2 by ALPN",
      call: "the client sends \"POST /tls\"",
      run: ->(_ctx) { tls_case(true) },
      then: REQUEST_THEN,
    ),
    Case(
      peer: "an HTTP/2 peer that speaks TLS and offers only http/1.1 by ALPN",
      call: "the client sends \"POST /tls\"",
      run: ->(_ctx) { tls_case(false) },
      then: REQUEST_THEN,
    ),
    Case(
      peer: "an HTTP/2 peer that sends invalid settings",
      call: "the client sends \"GET /\"",
      run: ->(_ctx) { refused(hex("000200000001"), "".bytes) },
      then: REQUEST_THEN,
    ),
    Case(
      peer: "an HTTP/2 peer that sends GOAWAY right after its settings, on each connection",
      call: "the client sends \"GET /\"",
      run: ->(_ctx) { refused("".bytes, hex("0000080700000000007fffffff00000000")) },
      then: REQUEST_THEN,
    ),
    Case(
      peer: "an HTTP/2 peer that never sends its settings on the first address, and answers on the next",
      call: "the client sends \"GET /\"",
      run: ->(_ctx) { alternate_case() },
      then: REQUEST_THEN,
    ),
    Case(
      peer: (
        "an HTTP/2 peer that sends GOAWAY before the POST goes out, and answers 413 on a new connection before the " +
        "upload ends"
      ),
      call: "the client sends \"POST /early\"",
      run: ->(_ctx) { early_case() },
      then: REQUEST_THEN,
    ),
    Case(
      peer: "an HTTP/2 peer that never sends its settings",
      call: BUDGETS,
      run: ->(ctx) { deadline_case(ctx, true) },
      then: REQUEST_THEN,
    ),
    Case(
      peer: "an HTTP/2 peer that sends its settings and never answers",
      call: BUDGETS,
      run: ->(ctx) { deadline_case(ctx, false) },
      then: REQUEST_THEN,
    ),
    Case(
      peer: "an HTTP/2 peer that allows one stream and never answers it",
      call: (
        "the client with pool_timeout_ms 100 sends \"GET /\", a second request waits past pool_timeout_ms, and " +
        "\"GET /queued\" waits when the client is closed"
      ),
      run: ->(_ctx) { closing_case() },
      then: CLOSING_THEN,
    ),
    Case(
      peer: "an HTTP/2 peer that answers \"GET /\"",
      call: "the client sends \"GET /\" and is closed",
      run: ->(_ctx) { close_idle_case() },
      then: CLOSE_IDLE_THEN,
    ),
  ]
end

def malformed_case(mode: Int, what: String, path: String) -> Case
  Case(
    peer: "an HTTP/2 peer that #{what}",
    call: "the client sends \"GET #{path}\" and, while it waits, \"GET /good\"",
    run: ->(_ctx) {
      peer_case(
        ->(listener, started) { H2Peer.malformed(listener, started, mode, path) },
        ->(client, started) { malformed_calls(client, started, path, mode != 2) },
        1,
        30_000,
      )
    },
    then: PAIR_THEN,
  )
end

# Runs the case of the noted peer, when the noted call is the one it serves, and compares its outcomes with `args`.
def then_step(pattern: String) -> BDD.Step = BDD.step(pattern) do |ctx, args| ended(ctx, pattern, args) end

def ended(ctx: BDD.Context, pattern: String, args: List[String]) -> BDD.Context
  noted_peer = noted(ctx, "h2.peer")
  noted_call = noted(ctx, "h2.call")
  found = cases().find do |item| item.peer == noted_peer and item.call == noted_call and item.then == pattern end
  return BDD.assert(ctx, false, "no case pairs this peer, this call and this outcome") if not found.ok?

  case found.unwrap!.run.call(ctx)
    ok(outcomes) -> BDD.assert(ctx, outcomes == args, "the requests ended with #{outcomes.join(", ")}")
    error(e) -> BDD.assert(ctx, false, e.message)
  end
end

def noted(ctx: BDD.Context, name: String) -> String
  case BDD.get(ctx, name)
    ok(value) -> value.string.unwrap_or("")
    error(_) -> ""
  end
end

# What a request ended with: its status, or the kind of its error.
def outcome(result: Result[HttpClient.Response]) -> String
  case result
    ok(response) -> "#{response.status}"
    error(e) -> e.kind
  end
end

# What a stream ended with after its last piece: `closed` when the body ended, else the kind of its error.
def stream_end(stream: HttpClient.Stream) -> String
  case stream.body.recv(5_000)
    error(e) if e.is_a?("channel.closed") -> "closed"
    error(e) -> e.kind
    ok(_) -> "an extra piece"
  end
end

def h2_client(
  port: Int,
  timeout_ms: Int,
  pool_size: Int = 10,
  pool_timeout_ms: Int = 5_000,
  idle_ms: Int = 30_000,
) -> Result[HttpClient.Client]
  HttpClient.new(
    base_url: "http://127.0.0.1:#{port}",
    protocol: HttpClient.Protocol.Http2,
    timeout_ms: timeout_ms,
    max_retries: 0,
    pool_size: pool_size,
    pool_timeout_ms: pool_timeout_ms,
    idle_ms: idle_ms,
  )
end

def streaming_case() -> Result[List[String]]
  listener = try TCP.listen("127.0.0.1", 0)
  resumed: Channel[Bool] = Channel.new(1)
  peer = Task.spawn do H2Peer.streaming(listener, resumed) end
  made = try h2_client(TCP.local_port(listener), 3_000)
  outcome = streamed_chunks(made.with(max_body_bytes: 5), resumed)
  HttpClient.close(made, 0)
  await_peer(listener, peer, outcome)
end

def streamed_chunks(client: HttpClient.Client, resumed: Channel[Bool]) -> Result[List[String]]
  stream = try HttpClient.stream(client, "GET", "/stream")
  return error("unexpected HTTP/2 stream head") if stream.status != 200
  first = try stream.body.recv(1_000)
  return error("first HTTP/2 chunk did not arrive independently") if first != "first".bytes

  try resumed.send(true, 5_000)
  second = try stream.body.recv(1_000)
  return error("second HTTP/2 chunk did not arrive") if second != "second".bytes
  ok([stream_end(stream)])
end

def streaming_cancel_case() -> Result[List[String]]
  listener = try TCP.listen("127.0.0.1", 0)
  peer = Task.spawn do H2Peer.streaming_cancel(listener) end
  made = try h2_client(TCP.local_port(listener), 3_000)
  outcome = cancelled_stream(made)
  HttpClient.close(made, 0)
  await_peer(listener, peer, outcome)
end

def cancelled_stream(client: HttpClient.Client) -> Result[List[String]]
  stream = try HttpClient.stream(client, "GET", "/cancel")
  return error("unexpected HTTP/2 cancel head") if stream.status != 200
  first = try stream.body.recv(1_000)
  return error("cancelled stream missed its first chunk") if first != "first".bytes
  HttpClient.cancel(stream)
  ended = stream_end(stream)
  after = try HttpClient.get(client, "/after")
  return error("cancelled stream did not free its slot") if after.status != 200 or after.body != "after".bytes
  ok([ended])
end

def streaming_idle_case() -> Result[List[String]]
  listener = try TCP.listen("127.0.0.1", 0)
  peer = Task.spawn do H2Peer.streaming_idle(listener) end
  made = try h2_client(TCP.local_port(listener), 10_000)
  outcome = idle_stream(made.with(read_timeout_ms: 5_000, body_idle_ms: some(500)))
  HttpClient.close(made, 0)
  await_peer(listener, peer, outcome)
end

def idle_stream(client: HttpClient.Client) -> Result[List[String]]
  stream = try HttpClient.stream(client, "GET", "/idle")
  return error("unexpected HTTP/2 idle head") if stream.status != 200
  first = try stream.body.recv(1_000)
  return error("idle stream missed its first chunk") if first != "first".bytes
  ok([stream_end(stream)])
end

def streaming_flow_case() -> Result[List[String]]
  listener = try TCP.listen("127.0.0.1", 0)
  quiet: Channel[Bool] = Channel.new(1)
  peer = Task.spawn do H2Peer.streaming_flow(listener, quiet) end
  made = try h2_client(TCP.local_port(listener), 10_000)
  outcome = flow_stream(made, quiet)
  HttpClient.close(made, 0)
  await_peer(listener, peer, outcome)
end

def flow_stream(client: HttpClient.Client, quiet: Channel[Bool]) -> Result[List[String]]
  stream = try HttpClient.stream(client, "GET", "/flow")
  return error("unexpected HTTP/2 flow head") if stream.status != 200
  _ = try quiet.recv(5_000)
  for i in 0...4
    piece = try stream.body.recv(5_000)
    return error("wrong flow piece #{i + 1}") if piece.size != 4_096
  end

  tail = try stream.body.recv(5_000)
  return error("missing flow tail") if tail != "tail".bytes
  ok([stream_end(stream)])
end

def streaming_retry_case() -> Result[List[String]]
  listener = try TCP.listen("127.0.0.1", 0)
  peer = Task.spawn do H2Peer.streaming_retry(listener) end
  made = try h2_client(TCP.local_port(listener), 10_000)
  outcome = retry_stream(made.with(max_retries: 1, retry_delay_ms: 10, max_retry_delay_ms: 10))
  HttpClient.close(made, 0)
  await_peer(listener, peer, outcome)
end

def retry_stream(client: HttpClient.Client) -> Result[List[String]]
  stream = try HttpClient.stream(client, "GET", "/retry")
  return error("retried stream leaked its first head") if stream.status != 200
  piece = try stream.body.recv(5_000)
  return error("retried stream missed its body") if piece != "ok".bytes
  ok([stream_end(stream)])
end

def sequence_case() -> Result[List[String]]
  listener = try TCP.listen("127.0.0.1", 0)
  pinged: Channel[Bool] = Channel.new(1)
  peer = Task.spawn do H2Peer.serve(listener, pinged) end
  made = try h2_client(TCP.local_port(listener), 6_000, pool_size: 1)
  result = sequence(made, pinged)
  HttpClient.close(made, 0)
  await_peer(listener, peer, result)
end

def sequence(client: HttpClient.Client, pinged: Channel[Bool]) -> Result[List[String]]
  first = try HttpClient.get(client, "/first")
  if first.status != 200 or first.headers.size != 1 or first.headers[0].value != "one"
    return error("unexpected first response")
  end

  _ = try pinged.recv(5_000)
  invalid = HttpClient.get(client, "/invalid", headers: [HTTP.Header(name: "x-test", value: " untrimmed")])
  case invalid
    error(e) if e.is_a?("argument") -> nil
    _ -> return error("expected argument error before sending the request")
  end

  malformed = HttpClient.stream(client, "GET", "/invalid path")
  case malformed
    error(e) if e.is_a?("argument") -> nil
    _ -> return error("expected argument error before an HTTP/2 stream head")
  end

  second = try HttpClient.post(client, "/second", body: some(("u" * 70_000).bytes))
  if (
    second.status != 200 or
    second.headers.size != 1 or
    second.headers[0].value != "one" or
    second.body != ("d" * 70_000).bytes
  )
    return error("unexpected second response")
  end

  third = try HttpClient.request(client, "head", "/third", headers: [HTTP.Header(name: "X-Parity", value: "café")])
  return error("unexpected third response") if third.status != 200 or third.body != "extension".bytes
  return error("expected Latin-1 response header") if third.headers.size != 1 or third.headers[0].value != "café"
  ok([])
end

def tls_case(h2: Bool) -> Result[List[String]]
  alpn = "h2"
  if not h2
    alpn = "http/1.1"
  end

  server = try server_context(alpn)
  listener = try TLS.listen("127.0.0.1", 0, server)
  peer = Task.spawn do H2Peer.serve_tls(listener, h2) end
  result = tls_request(TCP.local_port(listener), alpn)
  await_peer(listener, peer, result)
end

def server_context(alpn: String) -> Result[TLS.Context]
  TLS.server_context(
    TLS.ServerOptions(
      cert_file: "test/specs/fixtures/tls/server.pem",
      key_file: "test/specs/fixtures/tls/server.key",
      alpn: [alpn],
    ),
  )
end

def tls_request(port: Int, alpn: String) -> Result[List[String]]
  context = try TLS.client_context(TLS.ClientOptions(ca_file: "test/specs/fixtures/tls/ca.pem", alpn: [alpn]))
  made = try HttpClient.new(
    base_url: "https://api.test:#{port}",
    protocol: HttpClient.Protocol.Http2,
    tls: some(context),
    resolver: some(->(_host) { ok(["127.0.0.1"]) }),
    max_retries: 0,
    timeout_ms: 6_000,
  )

  result = HttpClient.post(made, "/tls")
  HttpClient.close(made, 0)
  ok([outcome(result)])
end

def await_peer[T](listener: TCP.Listener, peer: Task[Result[Void]], result: Result[T]) -> Result[T]
  finished = Task.await(peer, 2_000)
  TCP.close_listener(listener)
  case finished
    Await.Done(outcome) ->
      case outcome
        error(e) if not result.ok? -> error("#{result.message}; the peer: #{e.message}")
        _ ->
          value = try result
          try outcome
          ok(value)
      end

    _ ->
      Task.cancel(peer)
      _ = Task.await(peer, 1_000)
      return error("#{result.message}; the peer did not finish") if not result.ok?
      error("HTTP/2 peer did not finish")
  end
end

def refused(settings: Bytes, following: Bytes) -> Result[List[String]]
  listener = try TCP.listen("127.0.0.1", 0)
  peer = Task.spawn do H2Peer.refuse_start(listener, settings, following) end
  made = try h2_client(TCP.local_port(listener), 60_000)
  result = HttpClient.get(made, "/")
  HttpClient.close(made, 0)
  await_peer(listener, peer, ok([outcome(result)]))
end

def alternate_case() -> Result[List[String]]
  listener = try TCP.listen("127.0.0.1", 0)
  peer = Task.spawn do H2Peer.failover(listener) end
  made = try HttpClient.new(
    base_url: "http://api.test:#{TCP.local_port(listener)}",
    protocol: HttpClient.Protocol.Http2,
    connect_timeout_ms: 1_000,
    max_retries: 0,
    resolver: some(->(_host) { ok(["127.0.0.1", "127.0.0.1"]) }),
  )

  result = HttpClient.get(made, "/")
  HttpClient.close(made, 0)
  await_peer(listener, peer, ok([outcome(result)]))
end

def early_case() -> Result[List[String]]
  listener = try TCP.listen("127.0.0.1", 0)
  peer = Task.spawn do H2Peer.early_post(listener) end
  made = try h2_client(TCP.local_port(listener), 60_000)
  result = HttpClient.post(made, "/early", body: some(("u" * 80_000).bytes))
  HttpClient.close(made, 0)
  if result.ok? and result.unwrap!.body != ("r" * 32_768 + "tail").bytes
    return await_peer(listener, peer, error("incomplete early response"))
  end

  await_peer(listener, peer, ok([outcome(result)]))
end

def deadline_case(ctx: BDD.Context, settings: Bool) -> Result[List[String]]
  phase = try (try BDD.get(ctx, "h2.phase")).int
  total = try (try BDD.get(ctx, "h2.total")).int
  listener = try TCP.listen("127.0.0.1", 0)
  peer = Task.spawn do H2Peer.stalled(listener, settings) end
  made = try h2_client(TCP.local_port(listener), total)
  bounded = made.with(connect_timeout_ms: phase, read_timeout_ms: phase)
  result = HttpClient.get(bounded, "/")
  HttpClient.close(bounded, 0)
  await_peer(listener, peer, ok([outcome(result)]))
end

def closing_case() -> Result[List[String]]
  listener = try TCP.listen("127.0.0.1", 0)
  started: Channel[Bool] = Channel.new(1)
  peer = Task.spawn do H2Peer.wait_for_close(listener, started) end
  made = try h2_client(TCP.local_port(listener), 30_000, pool_size: 1, pool_timeout_ms: 100)
  result = close_active(made, started)
  await_peer(listener, peer, result)
end

def close_active(client: HttpClient.Client, started: Channel[Bool]) -> Result[List[String]]
  request = Task.spawn do HttpClient.get(client, "/") end
  began = started.recv(2_000)
  expired = outcome(HttpClient.get(client, "/pool-timeout"))
  waiting = Task.spawn do HttpClient.get(client, "/queued") end
  HttpClient.close(client, 0)
  try began
  queued = try settled(waiting)
  first = try settled(request)
  return ok([expired, first]) if queued == first
  error("\"GET /\" ended with #{first}, and \"GET /queued\" with #{queued}")
end

def settled(request: Task[Result[HttpClient.Response]]) -> Result[String]
  case Task.await(request, 500)
    Await.Done(result) -> ok(outcome(result))
    Await.TimedOut ->
      Task.cancel(request)
      _ = Task.await(request)
      error("request did not finish after close")
  end
end

def close_idle_case() -> Result[List[String]]
  listener = try TCP.listen("127.0.0.1", 0)
  release: Channel[Bool] = Channel.new(1)
  peer = Task.spawn do H2Peer.idle_until_close(listener, release) end
  result = close_idle(TCP.local_port(listener))
  _ = release.send(true, 0)
  await_peer(listener, peer, result)
end

def close_idle(port: Int) -> Result[List[String]]
  before = Task.pending_count()
  made = try h2_client(port, 60_000)
  result = HttpClient.get(made, "/")
  HttpClient.close(made, 0)
  _ = try result
  return error("HTTP/2 close left tasks running") if Task.pending_count() != before
  ok([])
end

def peer_case(
  serve: Fn[TCP.Listener, Channel[Bool], Result[Void]],
  calls: Fn[HttpClient.Client, Channel[Bool], Result[List[String]]],
  size: Int,
  idle_ms: Int,
) -> Result[List[String]]
  listener = try TCP.listen("127.0.0.1", 0)
  started: Channel[Bool] = Channel.new(1)
  peer = Task.spawn do serve.call(listener, started) end
  made = try h2_client(TCP.local_port(listener), 5_000, pool_size: size, idle_ms: idle_ms)
  result = calls.call(made, started)
  HttpClient.close(made, 0)
  await_peer(listener, peer, result)
end

def multiplex_calls(client: HttpClient.Client, started: Channel[Bool]) -> Result[List[String]]
  upload = Task.spawn do HttpClient.post(client, "/blocked", body: some("upload".bytes)) end
  _ = try started.recv(2_000)
  fast = HttpClient.get(client, "/fast")
  return error("wrong response to concurrent GET") if fast.ok? and fast.unwrap!.body != "fast".bytes

  try started.send(true, 0)
  slow = Task.await(upload)
  case slow
    ok(response) if response.body != "slow".bytes or response.headers.size != 1 or response.headers[0].value != "one" ->
      error("wrong POST response or shared HPACK state")
    _ -> ok([outcome(slow), outcome(fast)])
  end
end

def cancelled_calls(client: HttpClient.Client, started: Channel[Bool]) -> Result[List[String]]
  shorter = client.with(read_timeout_ms: 500)
  first = Task.spawn do HttpClient.get(shorter, "/cancelled") end
  _ = try started.recv(2_000)
  queued = HttpClient.get(client, "/queued")
  one = Task.await(first)
  case queued
    ok(response) if response.headers.size != 1 or response.headers[0].value != "one" ->
      error("the second stream did not use the HPACK entry from the cancelled stream")
    _ -> ok([outcome(one), outcome(queued)])
  end
end

def shared_calls(client: HttpClient.Client, started: Channel[Bool]) -> Result[List[String]]
  body = some(("u" * 35_000).bytes)
  first = Task.spawn do HttpClient.post(client, "/one", body: body) end
  _ = try started.recv(2_000)
  second = HttpClient.post(client, "/two", body: body)
  one = Task.await(first)
  replacement = try HttpClient.get(client, "/after-goaway")
  return error("expected a new connection after GOAWAY") if replacement.status != 200
  ok([outcome(one), outcome(second)])
end

def broken_calls(client: HttpClient.Client, started: Channel[Bool]) -> Result[List[String]]
  first = Task.spawn do HttpClient.get(client, "/one") end
  _ = try started.recv(2_000)
  second = HttpClient.get(client, "/two")
  complete = Task.await(first)
  return error("the complete response was lost at EOF") if complete.ok? and complete.unwrap!.body != "partdone".bytes

  replacement = try HttpClient.get(client, "/replacement")
  return error("the replacement connection failed") if replacement.status != 200
  ok([outcome(complete), outcome(second)])
end

def surplus_calls(client: HttpClient.Client, started: Channel[Bool]) -> Result[List[String]]
  busy = Task.spawn do HttpClient.get(client, "/busy") end
  _ = try started.recv(2_000)
  spare = HttpClient.get(client, "/spare")
  ok([outcome(Task.await(busy)), outcome(spare)])
end

def malformed_calls(
  client: HttpClient.Client,
  started: Channel[Bool],
  path: String,
  has_entry: Bool,
) -> Result[List[String]]
  first = Task.spawn do HttpClient.get(client, path) end
  _ = try started.recv(2_000)
  good = HttpClient.get(client, "/good")
  case good
    ok(response) if has_entry and (response.headers.size != 1 or response.headers[0].value != "one") ->
      error("the malformed response affected another stream or lost HPACK state")
    _ -> ok([outcome(Task.await(first)), outcome(good)])
  end
end

def hex(text: String) -> Bytes = OpenSSL.Digest.hexdecode(text).unwrap!
