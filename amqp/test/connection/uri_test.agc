import Amqp from "../../src/amqp"
import Handshake from "../../src/connection/handshake"
import Hex from "../support/hex"

# The first rows are the table of examples of https://www.rabbitmq.com/docs/uri-spec (Appendix A); an empty cell is a
# part that is absent, which has its default here: localhost, 5672 (5671 for amqps), guest, guest and the vhost /. The
# one difference is the empty path: the table has the vhost "" for `amqp://host/`, and here it is /, see below.
struct Row
  text: String
  host: String
  port: Int
  user: String
  password: String
  vhost: String
end

private

def row(
  text: String,
  host: String = "localhost",
  port: Int = 5672,
  user: String = "guest",
  password: String = "guest",
  vhost: String = "/",
) -> Row
  Row(text: text, host: host, port: port, user: user, password: password, vhost: vhost)
end

def rows() -> List[Row]
  [
    row(
      "amqp://user:pass@host:10000/vhost",
      host: "host",
      port: 10000,
      user: "user",
      password: "pass",
      vhost: "vhost",
    ),
    row(
      "amqp://user:passw%23rd@host:10000/vhost",
      host: "host",
      port: 10000,
      user: "user",
      password: "passw#rd",
      vhost: "vhost",
    ),
    row(
      "amqp://user%61:%61pass@ho%61st:10000/v%2fhost",
      host: "hoast",
      port: 10000,
      user: "usera",
      password: "apass",
      vhost: "v/host",
    ),
    row("amqp://"),
    row("amqp://:@/", user: "", password: ""),
    row("amqp://user@", user: "user", password: ""),
    row("amqp://user:pass@", user: "user", password: "pass"),
    row("amqp://host", host: "host"),
    row("amqp://:10000", port: 10000),
    row("amqp:///vhost", vhost: "vhost"),
    row("amqp://host/", host: "host"),
    row("amqp://host/%2f", host: "host", vhost: "/"),
    row("amqp://[::1]", host: "::1"),
    row("amqp://[2001:db8::1]:5673/", host: "2001:db8::1", port: 5673),
    row("AMQP://Host.Example-1_a:1/%2F", host: "Host.Example-1_a", port: 1, vhost: "/"),
    row("amqp://u:p@ss@host", host: "host", user: "u", password: "p@ss"),
    row("amqp://u:p%40ss%25%3A%2F%3F%23+x@host", host: "host", user: "u", password: "p@ss%:/?#+x"),
    row("amqp://us%3Aer:pw@host", host: "host", user: "us:er", password: "pw"),
    row("amqp://host/v%C3%A9", host: "host", vhost: "vé"),
    row("amqp://host:65535", host: "host", port: 65535),
    row("amqp://host:", host: "host"),
  ]
end

def test_the_parts_of_a_url_are_the_ones_of_the_specification() -> Result[Void]
  for item in rows()
    url = Amqp.parse_url(item.text).unwrap!
    try Test.eq([url.host, url.user, url.password, url.vhost], [item.host, item.user, item.password, item.vhost])
    try Test.eq(url.port, item.port)
    try Test.eq(url.tls, false)
  end

  ok()
end

def test_amqps_is_tls_with_its_own_port() -> Result[Void]
  plain = Amqp.parse_url("amqps://u:p@h").unwrap!
  try Test.eq(plain.tls, true)
  try Test.eq(plain.port, 5671)
  try Test.eq([plain.host, plain.vhost, plain.user, plain.password], ["h", "/", "u", "p"])
  try Test.eq(Amqp.parse_url("amqps://h:5672").unwrap!.port, 5672)
  try Test.eq(Amqp.parse_url("AmQps://h").unwrap!.tls, true)
  Test.eq(Amqp.parse_url("amqp://h").unwrap!.port, 5672)
end

def test_the_query_options_are_numbers_and_optional() -> Result[Void]
  none_given = Amqp.parse_url("amqp://h/v").unwrap!
  try Test.eq([none_given.heartbeat_s, none_given.channel_max, none_given.frame_max], [none, none, none])
  try Test.eq(none_given.connect_timeout_ms, none)
  url = Amqp.parse_url("amqps://h/%2F?heartbeat=30&channel_max=10&frame_max=4096&connection_timeout=2500").unwrap!
  try Test.eq([url.heartbeat_s, url.channel_max, url.frame_max], [some(30), some(10), some(4096)])
  try Test.eq(url.connect_timeout_ms, some(2500))
  try Test.eq(Amqp.parse_url("amqp://h?heartbeat=0").unwrap!.heartbeat_s, some(0))
  try Test.eq(Amqp.parse_url("amqp://h/?").unwrap!.vhost, "/")
  Test.eq(Amqp.parse_url("amqp://h/v?heartbeat=%33%30").unwrap!.heartbeat_s, some(30))
end

def test_a_bad_url_is_an_argument_error() -> Result[Void]
  bad = [
    "",
    "host",
    "localhost:5672",
    "http://host",
    "amqp:/host",
    "amqpx://host",
    "://host",
    "amqp://host#frag",
    "amqp://host:0",
    "amqp://host:65536",
    "amqp://host:-1",
    "amqp://host:+1",
    "amqp://host:5x",
    "amqp://host:123456",
    "amqp://host:99999999999999999999999",
    "amqp://ho st",
    "amqp://ho%20st",
    "amqp://h:p:q",
    "amqp://::1",
    "amqp://[::1",
    "amqp://[]",
    "amqp://[host]",
    "amqp://[::1]x",
    "amqp://h/a/b",
    "amqp://h/a/",
    "amqp://u:pw%zz@h",
    "amqp://u%ff:pw@h",
    "amqp://h%/v",
    "amqp://h/%",
    "amqp://h/%f",
    "amqp://h/%ff",
    "amqp://h?heartbeat",
    "amqp://h?heartbeat=",
    "amqp://h?heartbeat=-1",
    "amqp://h?heartbeat=1.5",
    "amqp://h?heartbeat=1x",
    "amqp://h?heartbeat=12345678901",
    "amqp://h?heartbeat=1&heartbeat=2",
    "amqp://h?cacertfile=/x",
    "amqp://h?heartbeat=%zz",
    "amqp://h?%ff=1",
  ]

  for text in bad
    try Test.assert(Hex.outcome(Amqp.parse_url(text)) == "amqp.argument", "accepted: #{text}")
  end

  ok()
end

def test_a_url_over_the_size_limit_is_an_argument_error() -> Result[Void]
  # "amqp://h/" has 9 bytes: 2048 is the limit.
  try Test.ok?(Amqp.parse_url("amqp://h/" + "v" * 2_039))
  try Test.eq(Hex.outcome(Amqp.parse_url("amqp://h/" + "v" * 2_040)), "amqp.argument")
  try Test.eq(Hex.outcome(Amqp.parse_url("amqp://h/" + "v" * 2_100)), "amqp.argument")
  try Test.eq(Hex.outcome(Amqp.parse_url("amqp://" + "u" * 2_100 + "@h")), "amqp.argument")
  Test.ok?(Amqp.parse_url("amqp://h/" + "v" * 2_000))
end

# The URL has a password in it, and the message of a bad one is logged: it names the part that is wrong and never shows
# the text of the URL.
def test_no_message_shows_the_password_or_the_url() -> Result[Void]
  bad = [
    "amqp://app:s3cret@h:99999",
    "amqp://app:s3cret%zz@h",
    "amqp://app:s3cret@h/a/b",
    "amqp://app:s3cret@h#frag",
    "amqp://app:s3cret@[::1",
    "amqp://app:s3cret@h?heartbeat=x",
    "amqp://app:s3cret@h?cacertfile=y",
    "amqp://app:s3cret@h:80:90",
    "gopher://app:s3cret@h",
    "amqp://app:s3cret@h q",
    "app:s3cret@amqp://h",
    "amqp://h?s3cret",
    "amqp://h?s3cret=1",
  ]

  for text in bad
    case Amqp.parse_url(text)
      error(e) ->
        try Test.assert(not e.message.include?("s3cret"), "the message shows the password: #{e.message}")
        try Test.assert(not e.message.include?("app"), "the message shows the user: #{e.message}")
      ok(_) -> return error("a bad URL was accepted: #{text}")
    end
  end

  ok()
end

# The empty path is read as the vhost /, so that the URL of an app that writes `amqp://host/` opens a connection.
def test_a_parsed_url_is_one_that_the_opening_accepts() -> Result[Void]
  for text in ["amqp://", "amqp://host/", "amqp://:@/", "amqp://u:p@h:1/?heartbeat=0", "amqp://h/%2F", "amqp://h/v"]
    url = Amqp.parse_url(text).unwrap!
    config = Handshake.Config(user: url.user, password: url.password, vhost: url.vhost)
    try Test.ok?(Handshake.begin(config))
  end

  try Test.eq(Amqp.parse_url("amqp://host/").unwrap!.vhost, "/")
  try Test.eq(Amqp.parse_url("amqp://host/%2F").unwrap!.vhost, "/")
  # The parser decodes a NUL, which PLAIN cannot carry, and the opening refuses it.
  nul = Amqp.parse_url("amqp://a%00b:p@h").unwrap!
  Test.eq(Hex.outcome(Handshake.begin(Handshake.Config(user: nul.user, password: nul.password))), "amqp.argument")
end
