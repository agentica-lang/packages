## The `amqp://` and `amqps://` URLs of the RabbitMQ URI specification (https://www.rabbitmq.com/docs/uri-spec):
## `amqp://user:password@host:port/vhost?heartbeat=30`. Everything here is pure. A bad URL is an `amqp.argument`
## error, and no message holds the text of the URL, which has a password in it.

import Errors from "errors"
import URI from "std/uri"

AMQP_PORT = 5672
AMQPS_PORT = 5671
MAX_URL_BYTES = 2_048
MAX_PORT = 65_535
MAX_OPTION_DIGITS = 10
OPTIONS = ["heartbeat", "channel_max", "frame_max", "connection_timeout"]

## The parts of a URL. A part the URL leaves out has its default: `localhost`, the port of the scheme, `guest` and
## `guest`, and the vhost `/`. A user with no password has an empty password. The options are `None` when absent, and
## their range is checked when the connection opens, not here. The password is in a `Url`: do not print it.
struct Url
  tls: Bool
  host: String
  port: Int
  user: String
  password: String
  vhost: String
  heartbeat_s: Optional[Int]
  channel_max: Optional[Int]
  frame_max: Optional[Int]
  connect_timeout_ms: Optional[Int]
end

## The `Url` of a text. The query may hold `heartbeat` (seconds), `channel_max`, `frame_max` and `connection_timeout`
## (milliseconds), each at most once, with a number. A vhost is one segment, so `/` is written `%2F`; the user, the
## password, the host and the vhost are percent-decoded and must be UTF-8. An IPv6 host is written in brackets and
## stored without them. Other than that, a text with no `amqp://` or `amqps://`, a fragment, a port outside 1 to 65535,
## a bad `%` and an unknown option are errors.
def parse(text: String) -> Result[Url]
  if text.bytesize > MAX_URL_BYTES
    return Errors.argument("a URL has at most #{MAX_URL_BYTES} bytes, not #{text.bytesize}")
  end

  return Errors.argument("a URL has no fragment") if text.include?("#")

  scheme = split_at(text, "://")
  rest = try present(scheme.tail, "a URL starts with amqp:// or amqps://")
  tls = try tls_of(scheme.head.downcase)
  query = split_at(rest, "?")
  location = split_at(query.head, "/")
  login = try login_of(location.head)
  vhost = try vhost_of(location.tail)
  options = try options_of(query.tail)
  port = try port_of(login.port, tls)

  ok(
    Url(
      tls: tls,
      host: login.host,
      port: port,
      user: login.user,
      password: login.password,
      vhost: vhost,
      heartbeat_s: options.get("heartbeat"),
      channel_max: options.get("channel_max"),
      frame_max: options.get("frame_max"),
      connect_timeout_ms: options.get("connection_timeout"),
    ),
  )
end

private

ZERO = 48
NINE = 57
UPPER_A = 65
UPPER_F = 70
UPPER_Z = 90
LOWER_A = 97
LOWER_F = 102
LOWER_Z = 122
HYPHEN = 45
DOT = 46
COLON = 58
UNDERSCORE = 95

struct Split
  head: String
  tail: Optional[String]
end

struct Login
  user: String
  password: String
  host: String
  port: Optional[String]
end

def split_at(text: String, separator: String) -> Split
  case text.index_of(separator)
    some(i) ->
      start = i + separator.length
      Split(head: text.slice(0, i), tail: some(text.slice(start, text.length - start)))
    none -> Split(head: text, tail: none)
  end
end

def present[T](part: Optional[T], message: String) -> Result[T]
  case part
    some(text) -> ok(text)
    none -> Errors.argument(message)
  end
end

def tls_of(scheme: String) -> Result[Bool]
  return ok(false) if scheme == "amqp"
  return ok(true) if scheme == "amqps"

  Errors.argument("the scheme #{Errors.printable(scheme)} is not amqp or amqps")
end

def decode(text: String, what: String) -> Result[String]
  case URI.decode_uri_component(text)
    ok(decoded) -> ok(decoded)
    error(_) -> Errors.argument("the #{what} of the URL has a bad %-encoding or is not UTF-8")
  end
end

# The user and password come before the last @, so a password may hold a bare @; the host comes after it.
def login_of(authority: String) -> Result[Login]
  parts = authority.split("@")
  hostport = parts[parts.size - 1]
  user = "guest"
  password = "guest"
  if parts.size > 1
    credentials = split_at(parts.take(parts.size - 1).join("@"), ":")
    user = try decode(credentials.head, "user")
    password = try decode(credentials.tail.unwrap_or(""), "password")
  end

  endpoint = try endpoint_of(hostport)
  ok(Login(user: user, password: password, host: endpoint.head, port: endpoint.tail))
end

def endpoint_of(hostport: String) -> Result[Split]
  if hostport.start_with?("[")
    closing = try present(hostport.index_of("]"), "an IPv6 host in a URL ends with ]")
    host = hostport.slice(1, closing - 1)
    after = hostport.slice(closing + 1, hostport.length - closing - 1)
    if host.empty? or not all_in(host, &ipv6_octet?)
      return Errors.argument("an IPv6 host has hexadecimal digits, : and .")
    end

    return ok(Split(head: host, tail: none)) if after.empty?
    return Errors.argument("a port follows the ] with a :") if not after.start_with?(":")

    return ok(Split(head: host, tail: some(after.slice(1, after.length - 1))))
  end

  parts = split_at(hostport, ":")
  host = try decode(parts.head, "host")
  return ok(Split(head: "localhost", tail: parts.tail)) if host.empty?
  return Errors.argument("the host of a URL has letters, digits, - . and _") if not all_in(host, &host_octet?)

  ok(Split(head: host, tail: parts.tail))
end

def port_of(port: Optional[String], tls: Bool) -> Result[Int]
  default = AMQP_PORT
  if tls
    default = AMQPS_PORT
  end

  text = port.unwrap_or("")
  return ok(default) if text.empty?
  return Errors.argument("the port of a URL is a number") if not (digits?(text) and text.length <= 5)

  number = try text.to_i
  return Errors.argument("the port #{number} is not in 1 to #{MAX_PORT}") if number < 1 or number > MAX_PORT

  ok(number)
end

# An absent path is the vhost /. An empty one (`host/`) is "" in the table of the URI specification, but a connection
# cannot open the empty vhost (`Handshake.begin` refuses it), so it is read as the default vhost /, too.
def vhost_of(path: Optional[String]) -> Result[String]
  case path
    some(segment) ->
      return Errors.argument("a vhost is one segment: write / as %2F") if segment.include?("/")

      return ok("/") if segment.empty?

      decode(segment, "vhost")
    none -> ok("/")
  end
end

def options_of(query: Optional[String]) -> Result[Map[String, Int]]
  options: Map[String, Int] = {}
  case query
    some(text) ->
      for pair in try pairs_of(text)
        if not OPTIONS.include?(pair.name)
          return Errors.argument("the option #{Errors.printable(pair.name)} is not known")
        end

        return Errors.argument("the option #{pair.name} is given twice") if options.key?(pair.name)

        options = options.put(pair.name, try number_of(pair))
      end

      ok(options)
    none -> ok(options)
  end
end

def pairs_of(text: String) -> Result[List[URI.Pair]]
  case URI.decode_www_form(text)
    ok(pairs) -> ok(pairs)
    error(_) -> Errors.argument("the query of the URL has a bad %-encoding or is not UTF-8")
  end
end

def number_of(pair: URI.Pair) -> Result[Int]
  if not (digits?(pair.value) and pair.value.length <= MAX_OPTION_DIGITS)
    return Errors.argument("the option #{pair.name} is a number")
  end

  pair.value.to_i
end

def digits?(text: String) -> Bool = not text.empty? and text.bytes.to_a.all? { |octet| digit?(octet) }

def all_in(text: String, allowed: Fn[Int, Bool]) -> Bool = text.bytes.to_a.all? { |octet| allowed.call(octet) }

def digit?(octet: Int) -> Bool = octet >= ZERO and octet <= NINE

def letter?(octet: Int) -> Bool = (octet >= UPPER_A and octet <= UPPER_Z) or (octet >= LOWER_A and octet <= LOWER_Z)

def host_octet?(octet: Int) -> Bool
  letter?(octet) or digit?(octet) or octet == HYPHEN or octet == DOT or octet == UNDERSCORE
end

def ipv6_octet?(octet: Int) -> Bool
  hex_letter = (octet >= UPPER_A and octet <= UPPER_F) or (octet >= LOWER_A and octet <= LOWER_F)
  hex_letter or digit?(octet) or octet == COLON or octet == DOT
end
