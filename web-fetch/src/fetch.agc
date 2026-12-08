## An HTTP or HTTPS request for a model, as minibot's `http_request` makes it, for public addresses only (the
## `web_fetch` tool of agc-agent).
##
## The host is resolved and every address that is not public (loopback, private, link-local, reserved, and the IPv4
## forms inside IPv6) is dropped; the connection goes to an address that was checked, so a second DNS answer cannot
## lead elsewhere, and a redirect is dialed the same way, hop by hop. That is the `public_only` filter of the http
## client; `WebUrl` refuses beforehand what the system would read as this machine. A call that reaches no public
## address fails with `web_fetch_private_address`. There is no setting that allows private addresses: a local target
## goes elsewhere (in agc-agent, `bash`, with its own approval). The address rule is always on: `Settings.public_address`
## and `resolver` exist so that a test can count its peer on 127.0.0.1 as public or choose what a name resolves to;
## `compactor` lets it replace the compaction.
##
## A body is read up to `max(max_bytes, max_parse_bytes)` bytes and cut at `max_bytes` (a page of HTML is read up to
## `max_parse_bytes`); there is no file for the rest. HTML is given as compact text (`HtmlCompact`), plain text with its
## whitespace normalized, JSON as it is. The request asks for no compression (`accept-encoding: identity`, unless the
## call names its own); a body that is compressed all the same is decoded when it is `gzip`, `x-gzip` or `deflate` (the
## zlib format, or raw DEFLATE), and the limits count its decoded bytes; any other coding, or a part (206) of a coded
## body, is a failure, never its bytes as text. The compaction runs in a task of its own with a time limit and a cap on
## its input; a page that is cut by the cap, takes too long, fails or gives nothing is given as plain text
## (`processor_used` is `plain`), so one hostile page cannot hold the turn. The text is the page's, whatever it says.

import HttpClient from "pkg/http-client/http_client"
import HTTP from "std/http"
import HtmlCompact from "html_compact"
import Regex from "std/regex"
import WebUrl from "url"

METHODS = ["GET", "POST", "PUT", "DELETE", "PATCH", "HEAD", "OPTIONS"]
## The whole request, the body included, is given this many times `timeout_ms`.
TOTAL_TIMEOUT_FACTOR = 3
MAX_HEADERS = 10
INVALID_URL = "web_fetch_invalid_url"
INVALID_REQUEST = "web_fetch_invalid_request"
PRIVATE_ADDRESS = "web_fetch_private_address"
TIMEOUT = "web_fetch_timeout"
FAILED = "web_fetch_failed"
NO_CODING = ""
IDENTITY = HTTP.Header(name: "accept-encoding", value: "identity")

## The limits are minibot's defaults. Redirects are returned as they are unless `follow_redirects`.
struct Settings
  timeout_ms: Int = 10_000
  follow_redirects: Bool = false
  max_redirects: Int = 5
  max_bytes: Int = 16_384
  max_parse_bytes: Int = 2_000_000
  ## The compaction reads the first `compact_chars` characters of a page and runs for at most `compact_timeout_ms`; past
  ## either, the page is given as plain text.
  compact_chars: Int = 512_000
  compact_timeout_ms: Int = 5_000
  ## The longest text given back; none is `max_bytes`.
  max_chars: Optional[Int] = none
  ## Seams for tests, never read from a config or the model's input. `public_address` says which addresses count as
  ## public in place of the rule of http-client (none: that rule), so a test can reach its peer on 127.0.0.1 and still
  ## see every other address refused, at every hop.
  public_address: Optional[Fn[String, Bool]] = none
  resolver: Optional[Fn[String, Result[List[String]]]] = none
  compactor: Optional[Fn[String, String]] = none
end

## A request: the URL, and the method (`GET` when none), the headers and a body (`body` as text, or `json` as the text
## of a JSON value, not both).
struct FetchArgs
  url: String
  method: Optional[String] = none
  headers: Optional[Map[String, String]] = none
  body: Optional[String] = none
  json: Optional[String] = none
end

## What a good call gives. `final_url` is the URL that answered (the request URL, or the last hop of the redirects
## followed) in the form of `canonical_url`, so it compares with a URL put in that form; a URL that `canonical_url`
## refuses keeps the client's form (the port always written). `refresh_url` is the target of the page's `<meta
## http-equiv="refresh">` as it wrote it (`HtmlCompact.refresh_url`), "" when none; it is read with the compaction, so a
## page over `compact_chars`, or whose compaction fails or takes too long, has none. Following it is the caller's
## choice.
struct Page
  status: Int
  final_url: String
  headers: Map[String, String]
  body: String
  content_type: String
  truncated: Bool
  truncated_chars: Bool
  processor_used: String
  refresh_url: String = ""
end

## What a failed call gives, as the text of the error.
struct Failure
  ok: Bool
  error_code: String
  error: String
  url: String
end

## Fetches `args.url` (stripped) as `settings` allow: the page, shaped for a model, or an error whose kind
## `code_of` maps to one of the error codes.
def fetch(settings: Settings, args: FetchArgs) -> Result[Page] = fetch_url(settings, args.url.strip, args)

## A `GET` of `url` with `settings`.
def get(url: String, settings: Settings = Settings()) -> Result[Page] = fetch(settings, FetchArgs(url: url))

## What a failed call of `args` gives: its error code and a reason that names the method and the URL.
def failure(args: FetchArgs, e: Error) -> Failure = failure_of(args, args.url.strip, e)

## The error code of a failure: `web_fetch_private_address`, `web_fetch_invalid_url`, `web_fetch_timeout`,
## `web_fetch_invalid_request` or `web_fetch_failed`.
def code_of(e: Error) -> String
  return PRIVATE_ADDRESS if e.is_a?("web_fetch.private_address") or e.is_a?("http_client.address_denied")
  return INVALID_URL if e.is_a?("web_fetch.url")
  return TIMEOUT if e.is_a?("http_client.timeout") or e.is_a?("net.timeout") or e.is_a?("channel.timeout")
  return INVALID_REQUEST if e.is_a?("argument") or e.is_a?("web_fetch.request")

  FAILED
end

## The method of `args`, in upper case (`GET` when none).
def method_of(args: FetchArgs) -> String = args.method.unwrap_or("GET").upcase

private

struct RequestBody
  bytes: Optional[Bytes]
  json: Optional[JSON.Value]
end

struct Body
  bytes: Bytes
  ## The body came in a coding and was decoded.
  decoded: Bool
end

struct Processed
  text: String
  name: String
  refresh_url: String = ""
end

def failure_of(args: FetchArgs, url: String, e: Error) -> Failure
  method = method_of(args)
  detail = e.message.strip
  if detail.empty?
    detail = e.kind
  end

  code = code_of(e)
  if code == TIMEOUT and not detail.include?("timeout")
    detail = "timeout: #{detail}"
  end

  Failure(ok: false, error_code: code, error: "#{method} #{url} failed: #{detail}", url: url)
end

def fetch_url(settings: Settings, url: String, args: FetchArgs) -> Result[Page]
  checked = try WebUrl.check(url)
  method = method_of(args)
  return error("unsupported method #{method}", kind: "web_fetch.request") if not METHODS.include?(method)

  given = args.headers.unwrap_or({})
  for name in given.keys
    try header_ok(name, given[name])
  end

  headers = given.keys.map { |name| HTTP.Header(name: name, value: given[name]) }
  if not given.keys.any? { |name| name.downcase == IDENTITY.name }
    headers = headers.push(IDENTITY)
  end

  body = try request_body(args)
  client = try HttpClient.new(
    connect_timeout_ms: settings.timeout_ms,
    read_timeout_ms: settings.timeout_ms,
    timeout_ms: settings.timeout_ms,
    max_retries: 1,
    max_redirects: redirects(settings),
    max_body_bytes: settings.max_parse_bytes,
    dns_cache_ms: 0,
    resolver: settings.resolver,
    public_only: true,
    public_address: settings.public_address,
  )

  result = exchange(settings, client, method, checked, headers, body)
  HttpClient.close(client, 0)
  result
end

## A header the client would refuse after it connected is refused here, so a bad call never opens a connection: a name
## that is no HTTP token, a value with a control character (a line break would add a header), and the headers that the
## client sets itself.
def header_ok(name: String, value: String) -> Result[Void]
  if not Regex.match?(name, /\A[!#$%&'*+.^_`|~0-9A-Za-z-]+\z/)
    return error("bad header name: #{name}", kind: "web_fetch.request")
  end

  if value.split("").any? { |char| (char.code < 32 and char != "\t") or char.code == 127 }
    return error("the header #{name} has a control character", kind: "web_fetch.request")
  end

  if ["host", "content-length", "transfer-encoding", "connection"].include?(name.downcase)
    return error("the header #{name} is set by the client", kind: "web_fetch.request")
  end

  ok()
end

def redirects(settings: Settings) -> Int
  return settings.max_redirects if settings.follow_redirects

  0
end

def request_body(args: FetchArgs) -> Result[RequestBody]
  if args.body.some? and args.json.some?
    return error("provide either json or body, not both", kind: "web_fetch.request")
  end

  case args.json
    some(text) ->
      case JSON.parse(text)
        ok(value) -> return ok(RequestBody(bytes: none, json: some(value)))
        error(_) -> return error("json must be a JSON string", kind: "web_fetch.request")
      end

    none -> nil
  end

  ok(RequestBody(bytes: args.body.map { |text| text.bytes }, json: none))
end

def exchange(
  settings: Settings,
  client: HttpClient.Client,
  method: String,
  url: String,
  headers: List[HTTP.Header],
  body: RequestBody,
) -> Result[Page]
  deadline = Time.monotonic_ms() + settings.timeout_ms * TOTAL_TIMEOUT_FACTOR
  stream = try HttpClient.stream(client, method, url, body: body.bytes, json: body.json, headers: headers)
  limit = read_limit(settings, content_type(stream.headers))
  coding = coding_of(stream.status, stream.headers)
  content = body_of(stream, coding, limit, deadline)
  HttpClient.cancel(stream)
  got = try content
  headers = stream.headers
  if got.decoded
    headers = headers.select { |header| not ["content-encoding", "content-length"].include?(header.name.downcase) }
  end

  ok(shaped(settings, stream.with(headers: headers), got.bytes))
end

## The body as it was sent, or decoded when the server compressed it although it was asked not to. A body that is
## empty has nothing to decode, whatever its `content-encoding` says (the answer to a `HEAD`).
def body_of(stream: HttpClient.Stream, coding: Result[String], limit: Int, deadline: Int) -> Result[Body]
  first = try next_piece(stream.body, deadline)
  case first
    some(piece) ->
      name = try coding
      return ok(Body(bytes: try read(stream.body, piece, limit, deadline), decoded: false)) if name == NO_CODING

      out: Channel[Bytes] = Channel.new(1)
      worker = Task.spawn do decode(stream.body, piece, name, deadline, out) end
      content = read(out, "".bytes, limit, deadline)
      Task.cancel(worker)
      ok(Body(bytes: try content, decoded: true))
    none -> ok(Body(bytes: "".bytes, decoded: false))
  end
end

## The coding of a body: `NO_CODING`, `gzip` or `deflate`. Another one, or more than one, is a failure, and so is any
## coding of a part (206): the coding applies to the whole body, so a range of it does not decode.
def coding_of(status: Int, headers: List[HTTP.Header]) -> Result[String]
  codings = HTTP.header_values(headers, "content-encoding")
    .flat_map { |value| value.split(",") }
    .map { |coding| coding.strip.downcase }
    .select { |coding| not coding.empty? and coding != "identity" }

  return ok(NO_CODING) if codings.empty?
  if status == 206
    return error(
      "a part (206) of a body in the content-encoding #{codings.join(", ")} cannot be decoded",
      kind: "web_fetch.encoding",
    )
  end

  return ok("gzip") if codings == ["gzip"] or codings == ["x-gzip"]
  return ok("deflate") if codings == ["deflate"]

  error(
    "the body is in the content-encoding #{codings.join(", ")}, which cannot be decoded",
    kind: "web_fetch.encoding",
  )
end

## Runs in a task of its own and sends the decoded pieces of `body`, whose first piece is `first`, into `out`, and closes
## it, with the error if any as the reason. The channel is not owned: a crash leaves it open and its reader times out,
## where a close would read as the end of the body.
def decode(body: Channel[Bytes], first: Bytes, coding: String, deadline: Int, out: Channel[Bytes]) -> Void
  seed: Result[Optional[Bytes]] = ok(some(first))
  received = Lazy.produce(seed) do |_| next_piece(body, deadline) end
  pieces = received.map { |got| try got }.take_while { |piece| piece.some? }.map { |piece| piece.unwrap_or("".bytes) }

  decoded = pieces.gunzip
  if coding == "deflate"
    decoded = pieces.inflate(not zlib_header?(first))
  end

  done = decoded.each { |chunk| out.send(chunk, left(deadline)) }
  case done
    error(e) if e.is_a?("zlib") -> close_undecoded(out, coding, e)
    error(e) -> out.close(e)
    ok(_) -> out.close
  end
end

def close_undecoded(out: Channel[Bytes], coding: String, e: Error) -> Void
  # An `Error` is made only by `error(...)`, which gives a `Result`: the `ok` arm is never taken.
  failed: Result[Void] = error("the #{coding} body does not decode: #{e.message}", kind: "web_fetch.encoding")
  case failed
    error(reason) -> out.close(reason)
    ok(_) -> out.close
  end
end

## HTML is read up to `max_parse_bytes`, which the compaction needs to see a whole page; any other type up to `max_bytes`
## (one byte more, which says that the body was cut).
def read_limit(settings: Settings, type: String) -> Int
  if html?(type)
    settings.max_parse_bytes + 1
  else
    settings.max_bytes + 1
  end
end

def html?(type: String) -> Bool = type == "text/html" or type == "application/xhtml+xml"

# `deflate` is the zlib format (RFC 9110), but some servers send raw DEFLATE, as browsers accept: a stream that does
# not start with a zlib header is read as raw.
def zlib_header?(start: Bytes) -> Bool
  return true if start.size < 2

  start[0] % 16 == 8 and (start[0] * 256 + start[1]) % 31 == 0
end

## `body` after its piece `first`, up to `limit` bytes.
def read(body: Channel[Bytes], first: Bytes, limit: Int, deadline: Int) -> Result[Bytes]
  pieces = [first]
  size = first.size
  while size < limit
    case try next_piece(body, deadline)
      some(piece) ->
        pieces = pieces.push(piece)
        size += piece.size
      none -> break
    end
  end

  ok(Bytes.concat(pieces).take(limit))
end

## The next piece of `body` that is not empty, or none at its end.
def next_piece(body: Channel[Bytes], deadline: Int) -> Result[Optional[Bytes]]
  wait = left(deadline)
  while wait > 0
    case body.recv(wait)
      ok(piece) -> return ok(some(piece)) if not piece.empty?
      error(e) if e.is_a?("channel.closed") -> return ok(none)
      error(e) -> return error(e)
    end

    wait = left(deadline)
  end

  error("timeout: the body did not arrive in time", kind: "net.timeout")
end

def left(deadline: Int) -> Int
  wait = deadline - Time.monotonic_ms()
  return 0 if wait < 0

  wait
end

def shaped(settings: Settings, stream: HttpClient.Stream, content: Bytes) -> Page
  type = content_type(stream.headers)
  processed = process(settings, content.take(read_limit(settings, type) - 1).scrub, type, html?(type))
  cap = settings.max_chars.unwrap_or(settings.max_bytes)
  cut = processed.text.length > cap
  text = processed.text
  if cut
    text = text.slice(0, cap)
  end

  Page(
    status: stream.status,
    final_url: WebUrl.canonical(stream.url).unwrap_or(stream.url),
    headers: first_headers(stream.headers),
    body: text,
    content_type: type,
    truncated: content.size > settings.max_bytes,
    truncated_chars: cut,
    processor_used: processed.name,
    refresh_url: processed.refresh_url,
  )
end

def process(settings: Settings, text: String, type: String, html: Bool) -> Processed
  if html
    reading = compacted(settings, text)
    return Processed(text: reading.text, name: "html_compact", refresh_url: reading.refresh_url) if reading.text != ""
    return Processed(text: plain(text), name: "plain", refresh_url: reading.refresh_url)
  end

  return Processed(text: text, name: "none") if type == "application/json" or type.end_with?("+json")

  Processed(text: plain(text), name: "plain")
end

def plain(text: String) -> String = Regex.split(text, /\s+/).select { |word| not word.empty? }.join(" ")

## The compact text of a page and its meta refresh; the text is "" when the page is over `compact_chars`, the
## compaction took more than `compact_timeout_ms` or failed, or it found no text, and the refresh is "" for all of
## these but the last.
def compacted(settings: Settings, text: String) -> HtmlCompact.Reading
  nothing = HtmlCompact.Reading(text: "", refresh_url: "")
  return nothing if text.length > settings.compact_chars

  work = Task.spawn(-> { ok(reading(settings, text)) })
  answered = Task.await(work, settings.compact_timeout_ms)
  Task.cancel(work)
  case answered
    Await.Done(ok(read)) -> read
    _ -> nothing
  end
end

## One reading of the page for both, unless a test replaced the compaction.
def reading(settings: Settings, html: String) -> HtmlCompact.Reading
  case settings.compactor
    some(compact) -> HtmlCompact.Reading(text: compact.call(html), refresh_url: HtmlCompact.refresh_url(html))
    none -> HtmlCompact.read(html)
  end
end

def content_type(headers: List[HTTP.Header]) -> String
  value = HTTP.header_values(headers, "content-type").join(",")
  value.split(";").take(1).join("").strip.downcase
end

## The first `MAX_HEADERS` headers, which keep a page short for a model, and `retry-after` wherever it is: a caller
## needs it to wait after a 429 or 503, and a host behind a CDN often sends it after ten others.
def first_headers(headers: List[HTTP.Header]) -> Map[String, String]
  kept = (
    headers.take(MAX_HEADERS) +
    headers.drop(MAX_HEADERS).select { |header| header.name.downcase == "retry-after" }
  )

  shown: Map[String, String] = {}
  for header in kept
    shown = shown.put(header.name, header.value)
  end

  shown
end
