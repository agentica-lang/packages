## The steps of the features (see the header of `fixtures/dns_tcp_peer.agc` for the words of a script). A `{name}` in a
## script or a line the peer saw stands for the hex of `MESSAGES`, so a scenario names the answer instead of its bytes.

import BDD from "std/bdd"
import DNS from "../src/dns"

def main() -> Void
  BDD.run([
    BDD.step("the peer listens with the script {string}", &peer_listens),
    BDD.step("the TLS peer listens with the script {string}", &tls_peer_listens),
    BDD.step("the HTTPS peer listens with the script {string}", &https_peer_listens),
    BDD.step("the nameservers are:", &nameservers_are),
    BDD.step("each nameserver has {int} milliseconds", &each_has),
    BDD.step("the client trusts the CA of the specs", &trusts_ca),
    BDD.step("the resolver asks for the {string} addresses of {string}", &asks_addresses),
    BDD.step("the resolver looks up {string}", &looks_up),
    BDD.step("the resolver allows {int} CNAMEs", &allows_cnames),
    BDD.step("it gives {string}", &it_gives),
    BDD.step("it fails with {string}", &it_fails_with),
    BDD.step("the peer saw {string}", &peer_saw),
  ])
end

private

PEER_PROGRAM = "fixtures/dns_tcp_peer.agc"
HTTPS_PROGRAM = "fixtures/doh_peer.agc"
PEER_CERTIFICATE = "fixtures/server.pem"
PEER_KEY = "fixtures/server.key"
CA = "specs/fixtures/ca.pem"
PORT = "port"
CLOSED = "closed"
SERVERS = "servers"
TIMEOUT = "timeout"
CNAMES = "cnames"
TRUSTS = "trusts"
OUTCOME = "outcome"
START_MS = 10_000
PEER_MS = 5_000
KINDS = [
  DNS.MALFORMED,
  DNS.NXDOMAIN,
  DNS.SERVFAIL,
  DNS.REFUSED,
  DNS.TRUNCATED,
  DNS.TIMEOUT,
  DNS.NETWORK,
  DNS.MISMATCH,
  DNS.CNAME_LIMIT,
  DNS.NO_ADDRESS,
]

# The answers of the scripts. A header is `ID`, the flags (8180 is a response with recursion; 8182 SERVFAIL, 8183
# NXDOMAIN, 8184 NOTIMP, 8185 REFUSED, 8380 cut, 0180 a query), then the counts of questions, answers, authorities
# and additionals. `c00c` is a pointer to the name of the question; a record is its owner, type, class, TTL, length and
# data: `c00c 0001 0001 0000012c 0004 c0000201` is the A 192.0.2.1 of the question's name with a TTL of 300.
MESSAGES = {
  "A 192.0.2.1": "ID 8180 0001 0001 0000 0000 QUESTION c00c 0001 0001 0000012c 0004 c0000201",
  "A 192.0.2.3": "ID 8180 0001 0001 0000 0000 QUESTION c00c 0001 0001 0000012c 0004 c0000203",
  "AAAA 2001:db8::1": (
    "ID 8180 0001 0001 0000 0000 QUESTION c00c 001c 0001 0000003c 0010 20010db8000000000000000000000001"
  ),
  "no answer": "ID 8180 0001 0000 0000 0000 QUESTION",
  "SERVFAIL": "ID 8182 0001 0000 0000 0000 QUESTION",
  "SERVFAIL with no question": "ID 8182 0000 0000 0000 0000",
  "NXDOMAIN": "ID 8183 0001 0000 0000 0000 QUESTION",
  "NXDOMAIN with no question": "ID 8183 0000 0000 0000 0000",
  "NOTIMP": "ID 8184 0001 0000 0000 0000 QUESTION",
  "REFUSED": "ID 8185 0001 0000 0000 0000 QUESTION",
  "a cut answer": "ID 8380 0001 0000 0000 0000 QUESTION",
  "a query": "ID 0180 0001 0000 0000 0000 QUESTION",
  "another id": "OTHERID 8180 0001 0000 0000 0000 QUESTION",
  "another question": "ID 8180 0001 0000 0000 0000 056f7468657204746573740000010001",
  "the question of an AAAA": "ID 8180 0001 0000 0000 0000 076578616d706c6503636f6d00 001c0001",
  # alias.example.net is at offset 41 (c029) of the answer.
  "CNAME alias.example.net": (
    "ID 8180 0001 0001 0000 0000 QUESTION c00c 0005 0001 0000003c 0013 05616c696173076578616d706c65036e657400"
  ),
  "CNAME alias.example.net, A 192.0.2.2": (
    "ID 8180 0001 0002 0000 0000 QUESTION c00c 0005 0001 0000003c 0013 05616c696173076578616d706c65036e657400 " +
    "c029 0001 0001 0000012c 0004 c0000202"
  ),
  "CNAME b.test, CNAME back": (
    "ID 8180 0001 0002 0000 0000 QUESTION c00c 0005 0001 0000003c 0008 01620474657374 00 " +
    "c029 0005 0001 0000003c 0002 c00c"
  ),
  "CNAME b.test, CNAME c.test, A 192.0.2.4": (
    "ID 8180 0001 0003 0000 0000 QUESTION c00c 0005 0001 0000003c 0008 0162 0474657374 00 " +
    "c029 0005 0001 0000003c 0008 0163 0474657374 00 c03d 0001 0001 0000012c 0004 c0000204"
  ),
  "A 192.0.2.1 of other.test": (
    "ID 8180 0001 0001 0000 0000 QUESTION 056f746865720474657374 00 0001 0001 0000012c 0004 c0000201"
  ),
  "A 192.0.2.1 of the class CH": "ID 8180 0001 0001 0000 0000 QUESTION c00c 0001 0003 0000012c 0004 c0000201",
  "CNAME alias.example.net of the class CH, A 192.0.2.2": (
    "ID 8180 0001 0002 0000 0000 QUESTION c00c 0005 0003 0000003c 0013 05616c696173076578616d706c65036e657400 " +
    "c029 0001 0001 0000012c 0004 c0000202"
  ),
  "a length of 64 and 2 bytes": "0040 ID",
  "a length of 0": "0000",
  "query A example.com": "ID01000001000000000000076578616d706c6503636f6d0000010001",
  "query A alias.example.net": "ID0100000100000000000005616c696173076578616d706c65036e65740000010001",
}

# What the client got: the text of the answer or of the error, and the kind of an error.
struct Outcome
  text: String = ""
  kind: String = ""
end

# The script with each `{name}` of MESSAGES put in; a name that MESSAGES lacks fails the step.
def expanded(text: String) -> String
  out = text
  for name in MESSAGES.keys
    out = out.replace("{#{name}}", MESSAGES[name])
  end

  checked(out).unwrap!
end

def checked(text: String) -> Result[String]
  return error("no message for a name in #{text}") if text.include?("{")

  ok(text)
end

def start_peer(ctx: BDD.Context, script: String, program: String, secure: Bool) -> BDD.Context
  armed = ctx
  if secure
    armed = BDD.given_env(BDD.given_env(armed, "TLS_CERT", PEER_CERTIFICATE), "TLS_KEY", PEER_KEY)
  end

  for line in expanded(script).split(" / ")
    armed = BDD.given_argument(armed, line.strip)
  end

  started = BDD.given_program(armed, program)
  port = BDD.read_line(started, START_MS).unwrap!.split(" ").last.to_i!
  listener = TCP.listen("127.0.0.1", 0).unwrap!
  closed = TCP.local_port(listener)
  TCP.close_listener(listener)
  BDD.set(BDD.set(started, PORT, JSON.from(port)), CLOSED, JSON.from(closed))
end

def peer_listens(ctx: BDD.Context, args: List[String]) -> BDD.Context = start_peer(ctx, args[0], PEER_PROGRAM, false)

def tls_peer_listens(ctx: BDD.Context, args: List[String]) -> BDD.Context
  start_peer(ctx, args[0], PEER_PROGRAM, true)
end

def https_peer_listens(ctx: BDD.Context, args: List[String]) -> BDD.Context
  start_peer(ctx, args[0], HTTPS_PROGRAM, true)
end

def number(ctx: BDD.Context, name: String, fallback: Int) -> Int
  case BDD.get(ctx, name)
    ok(value) -> JSON.int(value).unwrap_or(fallback)
    error(_) -> fallback
  end
end

def nameservers_are(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  rows = BDD.table(ctx).drop(1)
  BDD.set(ctx, SERVERS, JSON.from(rows))
end

def each_has(ctx: BDD.Context, args: List[String]) -> BDD.Context = BDD.set(ctx, TIMEOUT, JSON.from(args[0].to_i!))

def allows_cnames(ctx: BDD.Context, args: List[String]) -> BDD.Context = BDD.set(ctx, CNAMES, JSON.from(args[0].to_i!))

def trusts_ca(ctx: BDD.Context, _args: List[String]) -> BDD.Context = BDD.set(ctx, TRUSTS, JSON.from(true))

def server_of(ctx: BDD.Context, row: List[String]) -> DNS.Server
  port = number(ctx, PORT, 0)
  if row[1] == "CLOSED"
    port = number(ctx, CLOSED, 0)
  end

  return DNS.Server.Tls("127.0.0.1", port, row[2]) if row[0] == "tls"
  return DNS.Server.Https("https://127.0.0.1:#{port}#{row[2]}") if row[0] == "https"

  DNS.Server.Tcp("127.0.0.1", port)
end

def resolver_of(ctx: BDD.Context) -> DNS.Resolver
  rows = JSON.list(BDD.get(ctx, SERVERS).unwrap!).unwrap!
  servers = rows.map { |row| server_of(ctx, JSON.list(row).unwrap!.map { |cell| JSON.string(cell).unwrap! }) }
  context: Optional[TLS.Context] = none
  if number(ctx, TRUSTS, 0) != 0 or BDD.get(ctx, TRUSTS).ok?
    context = some(TLS.client_context(TLS.ClientOptions(ca_file: CA)).unwrap!)
  end

  options = DNS.Options(timeout_ms: number(ctx, TIMEOUT, 3000), max_cnames: number(ctx, CNAMES, 8), tls: context)
  DNS.resolver(servers, options).unwrap!
end

def kind_of(e: Error) -> String
  for kind in KINDS
    return kind if e.is_a?(kind)
  end

  "other"
end

def keep_outcome(ctx: BDD.Context, text: String, kind: String) -> BDD.Context
  outcome = Outcome(text: text, kind: kind)
  BDD.set(ctx, OUTCOME, JSON.from(outcome))
end

def kept(ctx: BDD.Context) -> Outcome
  value = BDD.get(ctx, OUTCOME).unwrap!
  Outcome(
    text: JSON.string(JSON.get(value, "text").unwrap!).unwrap!,
    kind: JSON.string(JSON.get(value, "kind").unwrap!).unwrap!,
  )
end

def asks_addresses(ctx: BDD.Context, args: List[String]) -> BDD.Context
  type = DNS.TYPE_A
  if args[0] == "AAAA"
    type = DNS.TYPE_AAAA
  end

  case DNS.addresses(resolver_of(ctx), args[1], type)
    ok(found) -> keep_outcome(ctx, found.map { |a| "#{a.address}/#{a.ttl}" }.join(","), "")
    error(e) -> keep_outcome(ctx, e.message, kind_of(e))
  end
end

def looks_up(ctx: BDD.Context, args: List[String]) -> BDD.Context
  case DNS.lookup(resolver_of(ctx), args[0])
    ok(found) -> keep_outcome(ctx, found.join(","), "")
    error(e) -> keep_outcome(ctx, e.message, kind_of(e))
  end
end

def it_gives(ctx: BDD.Context, args: List[String]) -> BDD.Context
  outcome = kept(ctx)
  BDD.assert(ctx, outcome.kind == "" and outcome.text == args[0], "it gave \"#{outcome.text}\" (#{outcome.kind})")
end

def it_fails_with(ctx: BDD.Context, args: List[String]) -> BDD.Context
  outcome = kept(ctx)
  BDD.assert(ctx, outcome.kind == args[0], "it ended with \"#{outcome.kind}\": #{outcome.text}")
end

def peer_saw(ctx: BDD.Context, args: List[String]) -> BDD.Context = BDD.then_line(ctx, expanded(args[0]), PEER_MS)
