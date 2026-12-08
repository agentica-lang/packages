# `WebFetch.fetch` against a peer on 127.0.0.1 that records the paths it is asked for. The real settings reach public
# addresses only, so a listener on 127.0.0.1 never gets a connection. The tests that fetch from the peer turn the
# peer's address (127.0.0.1) into a public one in the code of the test (`public_address`); every other address stays
# refused. The cases are those of agc-agent's `web_fetch`, and a redirect to a private address.

import HTTP from "std/http"
import WebFetch from "../src/web_fetch"

private

## `gzip -9n` of a small page and Python's `zlib.compress` of `"one   two\n three"`, so the decoders are checked against
## encoders that are not Agentica's.
GZIP_PAGE = (
  "1f8b0800000000000203b3c928c9cdb1b349ca4fa9b4b3c930b473afca2c5028484c4fb5d107f26c0aec4232521540b20ac989b9a90ac9f9b90545a9c5c5a9297a36fa057636fa108dfa60530077936e9c4c000000"
)
DEFLATE_TEXT = "78dacbcf4b5550502829cfe75228c9284a4d05002b16053f"
## The same text as raw DEFLATE (`wbits=-15`), as some servers send `deflate`.
RAW_DEFLATE_TEXT = "cbcf4b5550502829cfe75228c9284a4d0500"

struct Peer
  server: HTTP.Server
  port: Int
  ## The path of each request that came.
  seen: Channel[String]
  ## `/slow` waits for it to close.
  gate: Channel[Bool]
end

def text_reply(type: String, body: String) -> HTTP.Response
  HTTP.Response(status: 200, headers: [HTTP.Header(name: "content-type", value: type)], body: body.bytes)
end

## A body in `coding` that nobody asked for, as a server that always compresses sends it.
def coded_reply(type: String, coding: String, body: Bytes) -> HTTP.Response
  headers = [HTTP.Header(name: "content-type", value: type), HTTP.Header(name: "content-encoding", value: coding)]
  HTTP.Response(status: 200, headers: headers, body: body)
end

## The count of tasks once it is back to `tasks`, or after a second: the peer and the client end their tasks of a
## cancelled body soon after the call, not at once.
def settled(tasks: Int) -> Int
  waits = 0
  while Task.pending_count() > tasks and waits < 20
    Task.sleep(50)
    waits += 1
  end

  Task.pending_count()
end

def unhex(text: String) -> Bytes = OpenSSL.Digest.hexdecode(text).unwrap!

## 8 MiB of one letter in about 8 KiB of gzip: decoded whole at once, it would pass any sane cap.
def bomb() -> Bytes
  letters = (1..8).to_a.map { |_| ("a" * 1_048_576).bytes }
  Bytes.concat(letters.lazy.gzip.to_a.unwrap!)
end

def route(request: HTTP.Request, gate: Channel[Bool]) -> HTTP.Response
  case request.path
    "/html" ->
      text_reply(
        "text/html; charset=utf-8",
        "<html><head><style>p{}</style></head><body class=\"x\"><p>hello   world</p><a href=\"/next\">Next</a></body></html>",
      )
    # The shape of a real redirect stub: a script for browsers, then the refresh in `noscript` for clients that run
    # no scripts, as `fetch` is.
    "/stub" ->
      text_reply(
        "text/html",
        "<html><head><title>Redirecting to: /blog/next</title><script data-agy-redirect>if (1 < 2) { location.replace('/blog/next' + location.search); }</script><noscript><meta http-equiv=\"refresh\" content=\"0;url=/blog/next\"></noscript></head></html>",
      )
    "/bare-stub" -> text_reply("text/html", "<meta http-equiv=\"refresh\" content=\"0; URL='/bare'\">")
    "/meta-text" -> text_reply("text/plain", "<meta http-equiv=\"refresh\" content=\"0;url=/blog/next\">")
    "/text" -> text_reply("text/plain", "  one   two\n\n three  ")
    "/json" -> text_reply("application/json", "{\"a\":   1}")
    "/big" -> text_reply("text/plain", "x" * 40000)
    "/echo" ->
      type = HTTP.header_values(request.headers, "content-type").join(",")
      text_reply(
        "text/plain",
        "#{request.method}|#{type}|#{HTTP.header_values(request.headers, "x-test").join(",")}|#{request.body.scrub}",
      )
    "/headers" ->
      HTTP.Response(
        status: 200,
        headers: (1..12).to_a.map { |n| HTTP.Header(name: "x-h#{n}", value: "v#{n}") },
        body: "ok".bytes,
      )
    "/gzip" -> coded_reply("text/html", "gzip", unhex(GZIP_PAGE))
    "/deflate" -> coded_reply("text/plain", "deflate", unhex(DEFLATE_TEXT))
    "/raw-deflate" -> coded_reply("text/plain", "deflate", unhex(RAW_DEFLATE_TEXT))
    "/bomb" -> coded_reply("text/plain", "x-gzip", bomb())
    "/part" ->
      HTTP.Response(
        status: 206,
        headers: coded_reply("text/html", "gzip", "".bytes).headers,
        body: unhex(GZIP_PAGE).take(30),
      )
    "/cut-gzip" -> coded_reply("text/html", "gzip", unhex(GZIP_PAGE).take(40))
    "/brotli" -> coded_reply("text/html", "br", "not brotli either".bytes)
    "/twice" -> coded_reply("text/html", "gzip, gzip", unhex(GZIP_PAGE))
    "/accept" -> text_reply("text/plain", HTTP.header_values(request.headers, "accept-encoding").join(","))
    # 7 s is past the deadline of `local()`, so http-client does not wait to go again and the 429 comes back at once.
    "/busy" ->
      many = (1..12).to_a.map { |n| HTTP.Header(name: "x-h#{n}", value: "v#{n}") }
      HTTP.Response(status: 429, headers: many.push(HTTP.Header(name: "Retry-After", value: "7")), body: "".bytes)
    "/redirect" -> HTTP.Response(status: 302, headers: [HTTP.Header(name: "location", value: "/text")], body: "".bytes)
    "/to" ->
      location = request.target.split("?").drop(1).join("?")
      HTTP.Response(status: 302, headers: [HTTP.Header(name: "location", value: location)], body: "".bytes)
    "/to307" ->
      location = request.target.split("?").drop(1).join("?")
      HTTP.Response(status: 307, headers: [HTTP.Header(name: "location", value: location)], body: "".bytes)
    "/echo-headers" ->
      names = request.headers.map { |header| header.name.downcase }.select { |name| name.start_with?("x-") }
      text_reply("text/plain", names.join(","))
    "/loop" -> HTTP.Response(status: 302, headers: [HTTP.Header(name: "location", value: "/loop")], body: "".bytes)
    "/slow" ->
      _ = gate.recv(5000)
      text_reply("text/plain", "late")
    _ -> HTTP.Response(status: 404, headers: [], body: "".bytes)
  end
end

def start_peer() -> Result[Peer]
  seen: Channel[String] = Channel.new(100)
  gate: Channel[Bool] = Channel.new(1)
  handler = ->(request: HTTP.Request) {
    _ = seen.send(request.path, 0)
    ok(route(request, gate))
  }

  server = try HTTP.serve("127.0.0.1", 0, HTTP.app(handler))
  ok(Peer(server: server, port: HTTP.local_port(server), seen: seen, gate: gate))
end

def stop_peer(peer: Peer) -> Result[Void]
  peer.gate.close
  HTTP.close_server(peer.server)
  HTTP.wait(peer.server)
end

## The paths the peer was asked for so far.
def seen(peer: Peer) -> List[String]
  paths: List[String] = []
  while true
    case peer.seen.recv(0)
      ok(path) -> paths = paths.push(path)
      error(_) -> break
    end
  end

  paths
end

def untouched(peer: Peer) -> Result[Void]
  case peer.seen.recv(0)
    ok(path) -> error("the peer was contacted: #{path}")
    error(_) -> ok()
  end
end

## A listener that nobody serves: a connection to it, even one that sends nothing, waits in its queue to be accepted.
def silent() -> Result[TCP.Listener] = TCP.listen("127.0.0.1", 0)

def connected(listener: TCP.Listener) -> Result[Void]
  # A connect that has completed is in the queue at once; the wait only lets the loopback finish a late one.
  case TCP.accept(listener, 100)
    ok(socket) ->
      TCP.close(socket)
      error("something connected")
    error(_) -> ok()
  end
end

def args(url: String) -> WebFetch.FetchArgs = WebFetch.FetchArgs(url: url)

def get(settings: WebFetch.Settings, url: String) -> Result[WebFetch.Page] = WebFetch.get(url, settings)

def failure(settings: WebFetch.Settings, request: WebFetch.FetchArgs) -> Result[WebFetch.Failure]
  case WebFetch.fetch(settings, request)
    ok(page) -> error("expected a failure, got status #{page.status}")
    error(e) -> ok(WebFetch.failure(request, e))
  end
end

def peer_public(address: String) -> Bool = address == "127.0.0.1"

def local() -> WebFetch.Settings = WebFetch.Settings(public_address: some(&peer_public), timeout_ms: 2000)

# A redirect is checked at its hop: with only the peer's 127.0.0.1 public, a redirect to [::1] or to 127.0.0.2 is
# refused, and a bare listener on [::1] gets no connection. It needs IPv6 on the loopback; without it the test fails.
def test_a_redirect_to_a_private_address_is_refused() -> Result[Void]
  peer = try start_peer()
  listener = try TCP.listen("::1", 0)
  following = local().with(follow_redirects: true)
  base = "http://127.0.0.1:#{peer.port}"
  followed = try get(following, "#{base}/to?/text")
  try Test.eq(followed.body, "one two three")
  try Test.eq(followed.final_url, "#{base}/text")
  for target in ["http://[::1]:#{TCP.local_port(listener)}/text", "http://127.0.0.2:#{peer.port}/text"]
    failed = try failure(following, args("#{base}/to?#{target}"))
    try Test.eq("#{target} #{failed.error_code}", "#{target} #{WebFetch.PRIVATE_ADDRESS}")
  end

  try connected(listener)
  TCP.close_listener(listener)
  stop_peer(peer)
end

# The real settings: the peer on 127.0.0.1 is refused however the URL spells it, user info is a bad URL, and the peer
# never hears of any of it.
def test_the_real_settings_never_reach_a_local_peer() -> Result[Void]
  listener = try silent()
  settings = WebFetch.Settings()
  port = TCP.local_port(listener)
  private = WebFetch.PRIVATE_ADDRESS
  table = [
    ["http://127.0.0.1:#{port}/text", private],
    ["http://localhost:#{port}/text", private],
    ["http://127.1:#{port}/text", private],
    ["http://2130706433:#{port}/text", private],
    ["http://0x7f.0.0.1:#{port}/text", private],
    ["http://[::1]:#{port}/text", private],
    ["http://[::ffff:7f00:1]:#{port}/text", private],
    ["http://x.localhost:#{port}/text", private],
    ["http://user:pw@127.0.0.1:#{port}/text", WebFetch.INVALID_URL],
    ["ftp://127.0.0.1:#{port}/text", WebFetch.INVALID_URL],
  ]

  for row in table
    failed = try failure(settings, args(row[0]))
    try Test.eq("#{row[0]} #{failed.error_code}", "#{row[0]} #{row[1]}")
    try Test.assert(not failed.error.empty?, "an empty reason for #{row[0]}")
  end

  for method in ["HEAD", "POST", "OPTIONS"]
    sent = args("http://127.0.0.1:#{port}/x").with(method: some(method), body: some("b"))
    refused = try failure(settings, sent)
    try Test.eq(refused.error_code, WebFetch.PRIVATE_ADDRESS)
  end

  try connected(listener)
  TCP.close_listener(listener)
  ok()
end

# The instrument of the tests above: a bare connect is seen.
def test_a_bare_connect_is_seen_by_the_listener() -> Result[Void]
  listener = try silent()
  try connected(listener)
  socket = try TCP.connect("127.0.0.1", TCP.local_port(listener), 1000)
  try Test.assert(not connected(listener).ok?, "a connect was not seen")
  TCP.close(socket)
  TCP.close_listener(listener)
  ok()
end

# A name whose answer holds a private address never gets a connection, whatever the address (the peer listens on
# 127.0.0.1 and would be reached if the answer were taken as it is).
def test_a_host_that_resolves_to_a_private_address_is_refused() -> Result[Void]
  listener = try silent()
  answers = [
    ["10.0.0.1"],
    ["169.254.169.254"],
    ["127.0.0.1"],
    ["::1"],
    ["fe80::1"],
    ["::ffff:7f00:1"],
    ["::ffff:10.0.0.1"],
    ["127.0.0.1", "::1"],
  ]

  for answer in answers
    settings = WebFetch.Settings(resolver: some(->(_host: String) { ok(answer) }), timeout_ms: 2000)
    failed = try failure(settings, args("http://pinned.example:#{TCP.local_port(listener)}/text"))
    try Test.eq("#{answer} #{failed.error_code}", "#{answer} #{WebFetch.PRIVATE_ADDRESS}")
  end

  try connected(listener)
  TCP.close_listener(listener)
  ok()
end

# With the address rule off in the test only: HTML and text and JSON, the headers (the first ten, and `retry-after`
# wherever it is) and the content type.
def test_a_response_is_shaped_for_the_model() -> Result[Void]
  peer = try start_peer()
  settings = local()
  base = "http://127.0.0.1:#{peer.port}"
  html = try get(settings, "#{base}/html")
  try Test.eq(html.status, 200)
  try Test.eq([html.content_type, "#{html.truncated}"], ["text/html", "false"])
  try Test.eq([html.body, html.processor_used], ["p \"hello world\"\na \"Next\" /next", "html_compact"])
  plain = try get(settings, "#{base}/text")
  try Test.eq([plain.body, plain.processor_used, plain.content_type], ["one two three", "plain", "text/plain"])
  json = try get(settings, "#{base}/json")
  try Test.eq([json.body, json.processor_used], ["{\"a\":   1}", "none"])
  headers = try get(settings, "#{base}/headers")
  try Test.eq(headers.headers.size, WebFetch.MAX_HEADERS)
  busy = try get(settings, "#{base}/busy")
  try Test.eq([busy.status, busy.headers.size], [429, WebFetch.MAX_HEADERS + 1])
  try Test.eq(
    busy.headers.keys.select { |name| name.downcase == "retry-after" }.map { |name| busy.headers[name] },
    ["7"],
  )

  missing = try get(settings, "#{base}/missing")
  try Test.eq(missing.status, 404)
  stop_peer(peer)
end

def hanging(_html: String) -> String
  Task.sleep(60_000)
  "late"
end

def crashing(html: String) -> String = html.slice(0, html.length + 1)

# When the compaction fails, takes too long, finds nothing or is given too large a page, the page is its plain text.
def test_a_page_is_plain_text_when_the_compaction_cannot_be_used() -> Result[Void]
  peer = try start_peer()
  url = "http://127.0.0.1:#{peer.port}/html"
  hang = &hanging
  crash = &crashing
  empty = ->(_html: String) { "" }
  settings = local().with(compact_timeout_ms: 200)
  cases = [
    settings.with(compactor: some(hang)),
    settings.with(compactor: some(crash)),
    settings.with(compactor: some(empty)),
    settings.with(compact_chars: 20),
  ]

  for variant in cases
    started = Time.monotonic_ms()
    plain = try get(variant, url)
    try Test.assert(Time.monotonic_ms() - started < 3000, "the compaction held the call")
    try Test.eq(plain.processor_used, "plain")
    try Test.assert(plain.body.include?("hello world"), plain.body)
  end

  good = try get(settings, url)
  try Test.eq(good.processor_used, "html_compact")
  stop_peer(peer)
end

# A body over `max_bytes` is cut and says so. `max_chars` cuts the text.
def test_a_large_body_is_cut_and_says_so() -> Result[Void]
  peer = try start_peer()
  settings = local()
  big = try get(settings, "http://127.0.0.1:#{peer.port}/big")
  try Test.eq(big.body.length, 16384)
  try Test.eq([big.truncated, big.truncated_chars], [true, false])
  cut = try get(settings.with(max_chars: some(100)), "http://127.0.0.1:#{peer.port}/big")
  try Test.eq(cut.body.length, 100)
  try Test.eq([cut.truncated, cut.truncated_chars], [true, true])
  stop_peer(peer)
end

# The methods, the headers, and `body` or `json` as the peer got them.
def test_the_request_is_sent_as_asked() -> Result[Void]
  peer = try start_peer()
  settings = local()
  url = "http://127.0.0.1:#{peer.port}/echo"
  posted = try WebFetch.fetch(
    settings,
    args(url).with(method: some("post"), body: some("hi there"), headers: some({"x-test": "yes"})),
  )

  try Test.eq(posted.body, "POST||yes|hi there")
  sent = try WebFetch.fetch(settings, args(url).with(method: some("PUT"), json: some("{\"a\": 1}")))
  try Test.eq(sent.body, "PUT|application/json||{\"a\":1}")
  head = try WebFetch.fetch(settings, args(url).with(method: some("HEAD")))
  try Test.eq(head.status, 200)
  try Test.eq(head.body, "")
  stop_peer(peer)
end

# The client asks for no compression; a server that compresses all the same has its gzip or deflate (zlib or raw) body
# decoded as it comes, and cut at `max_bytes` after decoding, with no task left behind. A coding that cannot
# be decoded,
# a part of a coded body, or a body that does not decode is a failure, never the coded bytes as text; with no body
# there is nothing to decode.
def test_a_compressed_body_is_decoded_or_refused() -> Result[Void]
  peer = try start_peer()
  settings = local()
  base = "http://127.0.0.1:#{peer.port}"
  asked = try get(settings, "#{base}/accept")
  try Test.eq(asked.body, "identity")
  own = try WebFetch.fetch(settings, args("#{base}/accept").with(headers: some({"Accept-Encoding": "gzip"})))
  try Test.eq(own.body, "gzip")
  page = try get(settings, "#{base}/gzip")
  try Test.eq([page.body, page.processor_used], ["h1 \"Gzip page\"\np \"The body came compressed.\"", "html_compact"])
  try Test.eq([page.headers.has_key?("content-encoding"), page.headers.has_key?("content-length")], [false, false])
  for path in ["/deflate", "/raw-deflate"]
    text = try get(settings, "#{base}#{path}")
    try Test.eq("#{path} #{text.body}", "#{path} one two three")
  end

  tasks = Task.pending_count()
  bomb = try get(settings, "#{base}/bomb")
  try Test.eq([bomb.body.length, settled(tasks)], [16384, tasks])
  try Test.assert(bomb.truncated, "not cut")
  for path in ["/brotli", "/twice"]
    failed = try failure(settings, args("#{base}#{path}"))
    try Test.eq("#{path} #{failed.error_code}", "#{path} #{WebFetch.FAILED}")
  end

  cut = try failure(settings, args("#{base}/cut-gzip"))
  try Test.assert(cut.error.include?("the gzip body does not decode"), cut.error)
  part = try failure(settings, args("#{base}/part"))
  try Test.assert(part.error.include?("a part (206)"), part.error)

  head = try WebFetch.fetch(settings, args("#{base}/brotli").with(method: some("HEAD")))
  try Test.eq([head.status, head.body.length], [200, 0])
  stop_peer(peer)
end

# The target of a meta refresh is given, as the page wrote it, and not followed, even when redirects are; a page with
# no other text has it too, and a page that is not HTML has none.
def test_a_meta_refresh_is_given_not_followed() -> Result[Void]
  peer = try start_peer()
  base = "http://127.0.0.1:#{peer.port}"
  stub = try get(local().with(follow_redirects: true), "#{base}/stub")
  try Test.eq(stub.status, 200)
  try Test.eq([stub.final_url, stub.refresh_url], ["#{base}/stub", "/blog/next"])
  try Test.eq(stub.body, "title \"Redirecting to: /blog/next\"")
  bare = try get(local(), "#{base}/bare-stub")
  try Test.eq([bare.processor_used, bare.refresh_url], ["plain", "/bare"])
  for path in ["/html", "/meta-text"]
    page = try get(local(), "#{base}#{path}")
    try Test.eq("#{path} #{page.refresh_url}", "#{path} ")
  end

  try Test.eq(seen(peer), ["/stub", "/bare-stub", "/html", "/meta-text"])
  stop_peer(peer)
end

# A redirect comes back as it is unless the settings follow it, `final_url` is the URL that answered, and a loop of
# redirects ends in a failure.
def test_redirects_are_followed_only_when_asked() -> Result[Void]
  peer = try start_peer()
  base = "http://127.0.0.1:#{peer.port}"
  plain = try get(local(), "#{base}/redirect")
  try Test.eq(plain.status, 302)
  try Test.eq(plain.headers["location"], "/text")
  try Test.eq(plain.final_url, "#{base}/redirect")
  following = local().with(follow_redirects: true, max_redirects: 3)
  followed = try get(following, "#{base}/redirect")
  try Test.eq(followed.status, 200)
  try Test.eq(followed.body, "one two three")
  try Test.eq(followed.final_url, "#{base}/text")
  looped = try failure(following, args("#{base}/loop"))
  try Test.eq(looped.error_code, WebFetch.FAILED)
  try Test.assert(not looped.error.empty?, "an empty reason")
  stop_peer(peer)
end

# A redirect to another origin (another port here) keeps only the headers that name no one: `X-Token` goes to the same
# origin and not to the other one.
def test_a_redirect_to_another_origin_drops_the_callers_own_headers() -> Result[Void]
  first = try start_peer()
  second = try start_peer()
  following = local().with(follow_redirects: true)
  headers = some({"X-Token": "secret"})
  home = "http://127.0.0.1:#{first.port}"
  across = try WebFetch.fetch(
    following,
    args("#{home}/to?http://127.0.0.1:#{second.port}/echo-headers").with(headers: headers),
  )

  within = try WebFetch.fetch(following, args("#{home}/to?#{home}/echo-headers").with(headers: headers))
  try Test.eq(across.body, "")
  try Test.eq(within.body, "x-token")
  try Test.eq(seen(first), ["/to", "/to", "/echo-headers"])
  try Test.eq(seen(second), ["/echo-headers"])
  try stop_peer(first)
  stop_peer(second)
end

# A redirect that would send the body to another origin is a failure, and the other origin is never contacted.
def test_a_redirect_that_would_send_a_body_to_another_origin_fails() -> Result[Void]
  first = try start_peer()
  second = try start_peer()
  following = local().with(follow_redirects: true)
  target = "http://127.0.0.1:#{second.port}/text"
  call = args("http://127.0.0.1:#{first.port}/to307?#{target}").with(method: some("POST"), body: some("payload"))
  failed = try failure(following, call)
  try Test.eq(failed.error_code, WebFetch.FAILED)
  try Test.assert(failed.error.include?("would send the body to another origin"), failed.error)
  try Test.eq(seen(first), ["/to307"])
  try Test.eq(seen(second), [])
  try stop_peer(first)
  stop_peer(second)
end

# A body that the peer cuts short is the failure that closed the stream, not the end of the page.
def test_a_body_cut_by_the_peer_is_a_failure() -> Result[Void]
  listener = try silent()
  url = "http://127.0.0.1:#{TCP.local_port(listener)}/cut"
  call = Task.spawn do failure(local(), args(url)) end
  socket = try TCP.accept(listener, 5000)
  while try TCP.read_line(socket, 5000) != ""
  end

  head = "HTTP/1.1 200 OK\r\ncontent-type: text/plain\r\ncontent-length: 100\r\n\r\nshort"
  try TCP.send_bytes(socket, head.bytes, 2000)
  TCP.close(socket)
  case Task.await(call, 5000)
    Await.Done(done) ->
      TCP.close_listener(listener)
      Test.eq((try done).error_code, WebFetch.FAILED)
    Await.TimedOut -> error("the call did not end")
  end
end

# A peer that does not answer in time is a failure that says timeout, not an empty one.
def test_a_slow_reply_times_out() -> Result[Void]
  peer = try start_peer()
  failed = try failure(local().with(timeout_ms: 300), args("http://127.0.0.1:#{peer.port}/slow"))
  try Test.eq(failed.error_code, WebFetch.TIMEOUT)
  try Test.assert(failed.error.include?("timeout"), failed.error)
  stop_peer(peer)
end

# A call that is wrong never gets to the network.
def test_a_bad_call_is_refused_before_any_request() -> Result[Void]
  listener = try silent()
  settings = local()
  base = "http://127.0.0.1:#{TCP.local_port(listener)}"
  url = "#{base}/text"
  bad = [
    args(url).with(method: some("TRACE")),
    args(url).with(body: some("a"), json: some("{}")),
    args(url).with(json: some("{not json")),
    args(url).with(headers: some({"bad name": "x"})),
    args(url).with(headers: some({"x-a": "v\r\nInjected: 1"})),
    args(url).with(headers: some({"Host": "other.example"})),
    args("#{base}/a\r\nHost: other"),
    args("#{base}/a#{String.from_code(0)}b"),
  ]

  for request in bad
    try Test.assert(not WebFetch.fetch(settings, request).ok?, "#{request} was not refused")
    case connected(listener)
      ok(_) -> nil
      error(_) -> try Test.assert(false, "connected for #{request}")
    end
  end

  try connected(listener)
  TCP.close_listener(listener)
  ok()
end

# A cancelled call closes its connection: a caller that stops does not leave a client open on the peer.
def test_a_cancelled_call_closes_its_connection() -> Result[Void]
  listener = try silent()
  url = "http://127.0.0.1:#{TCP.local_port(listener)}/slow"
  call = Task.spawn do get(local().with(timeout_ms: 5000), url) end
  socket = try TCP.accept(listener, 5000)
  try Test.assert((try TCP.read_line(socket, 5000)).start_with?("GET /slow"), "no request")
  Task.cancel(call)
  # The rest of the request, then the end of the input: the client closed, it did not just stop talking.
  ended = "open"
  while ended == "open"
    case TCP.read_line(socket, 3000)
      ok(_) -> nil
      error(e) -> ended = e.kind
    end
  end

  try Test.eq(ended, "net.eof")
  _ = Task.await(call, 3000)
  TCP.close(socket)
  TCP.close_listener(listener)
  ok()
end
