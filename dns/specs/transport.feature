Feature: Asking nameservers over TCP and TLS
  The resolver sends each query over a stream, with the 2-byte length in front (RFC 7766), and over TLS for DoT (RFC 7858).
  The peer is `fixtures/dns_tcp_peer.agc`, a program that does not use the codec of the package: it answers with the
  bytes of a script, so a scenario can send what no real server sends. A `{name}` in a script is an answer that the
  steps write out (`MESSAGES` in `steps.agc`). It listens on 127.0.0.1 and a free port; `CLOSED` in a table is a port
  that nobody listens at.

  Scenario: An A query over TCP is sent with its length and the answer is read
    Given the peer listens with the script "read / send {A 192.0.2.1}"
    And the nameservers are:
      | kind | port | name |
      | tcp  | PORT |      |
    When the resolver asks for the "A" addresses of "example.com"
    Then it gives "192.0.2.1/300"
    And the peer saw "query {query A example.com}"

  Scenario: A lookup asks for the IPv4 and the IPv6 addresses and gives the IPv4 ones first
    Given the peer listens with the script "read / send {A 192.0.2.1} / accept / read / send {AAAA 2001:db8::1}"
    And the nameservers are:
      | kind | port | name |
      | tcp  | PORT |      |
    When the resolver looks up "example.com"
    Then it gives "192.0.2.1,2001:db8::1"

  # A lookup asks for A, then AAAA. With no address of either it is `dns.no_address`; when one of them failed, that
  # failure; NXDOMAIN for A ends it before the AAAA.
  Scenario Outline: A lookup that finds no address
    Given the peer listens with the script "read / send {<a>} / accept / read / send {<aaaa>}"
    And the nameservers are:
      | kind | port | name |
      | tcp  | PORT |      |
    When the resolver looks up "example.com"
    Then it fails with "<kind>"

    Examples:
      | a         | aaaa             | kind           |
      | no answer | no answer        | dns.no_address |
      | no answer | SERVFAIL         | dns.servfail   |
      | NXDOMAIN  | AAAA 2001:db8::1 | dns.nxdomain   |

  Scenario: The query goes over TLS to a server with the certificate of a test CA
    Given the TLS peer listens with the script "read / send {A 192.0.2.1}"
    And the nameservers are:
      | kind | port | name     |
      | tls  | PORT | dns.test |
    And the client trusts the CA of the specs
    When the resolver asks for the "A" addresses of "example.com"
    Then it gives "192.0.2.1/300"
    And the peer saw "query {query A example.com}"

  Scenario: With no name the certificate is checked for the host, here an IP address that the certificate has
    Given the TLS peer listens with the script "read / send {A 192.0.2.1}"
    And the nameservers are:
      | kind | port | name |
      | tls  | PORT |      |
    And the client trusts the CA of the specs
    When the resolver asks for the "A" addresses of "example.com"
    Then it gives "192.0.2.1/300"

  Scenario Outline: A TLS server is refused when its certificate does not fit
    Given the TLS peer listens with the script "read / send {A 192.0.2.1}"
    And the nameservers are:
      | kind | port | name   |
      | tls  | PORT | <name> |
    And the client trusts the CA of the specs
    When the resolver asks for the "A" addresses of "example.com"
    Then it fails with "dns.network"

    Examples:
      | name       |
      | other.test |
      | localhost  |

  Scenario: A server that is not trusted by the system is refused
    Given the TLS peer listens with the script "read / send {A 192.0.2.1}"
    And the nameservers are:
      | kind | port | name     |
      | tls  | PORT | dns.test |
    When the resolver asks for the "A" addresses of "example.com"
    Then it fails with "dns.network"

  Scenario: An answer that comes one byte at a time is read
    Given the peer listens with the script "read / drip 3 {A 192.0.2.1}"
    And the nameservers are:
      | kind | port | name |
      | tcp  | PORT |      |
    When the resolver asks for the "A" addresses of "example.com"
    Then it gives "192.0.2.1/300"

  Scenario Outline: An answer that is not good is an error of its kind
    Given the peer listens with the script "read / <how> {<answer>}"
    And the nameservers are:
      | kind | port | name |
      | tcp  | PORT |      |
    When the resolver asks for the "A" addresses of "example.com"
    Then it fails with "<kind>"

    Examples:
      | how  | answer                     | kind          |
      | raw  | a length of 64 and 2 bytes | dns.network   |
      | raw  | a length of 0              | dns.malformed |
      | send | another id                 | dns.mismatch  |
      | send | a query                    | dns.mismatch  |
      | send | another question           | dns.mismatch  |
      | send | the question of an AAAA    | dns.mismatch  |
      | send | a cut answer               | dns.truncated |
      | send | SERVFAIL                   | dns.servfail  |
      | send | NOTIMP                     | dns.servfail  |
      | send | SERVFAIL with no question  | dns.servfail  |
      | send | REFUSED                    | dns.refused   |
      | send | NXDOMAIN                   | dns.nxdomain  |

  # The first server fails or is not there, and the second (the same peer, its next client) answers; NXDOMAIN with the
  # question ends the search, and when every server fails, the error of the last one is the result.
  Scenario Outline: A server that fails is followed by the next one
    Given the peer listens with the script "read / send {<first>} / accept / read / send {<second>}"
    And the nameservers are:
      | kind | port         | name |
      | tcp  | <first port> |      |
      | tcp  | PORT         |      |
    When the resolver asks for the "A" addresses of "example.com"
    Then <outcome>

    Examples:
      | first port | first                     | second      | outcome                     |
      | PORT       | SERVFAIL                  | A 192.0.2.1 | it gives "192.0.2.1/300"    |
      | PORT       | NXDOMAIN with no question | A 192.0.2.1 | it gives "192.0.2.1/300"    |
      | CLOSED     | A 192.0.2.1               | NXDOMAIN    | it gives "192.0.2.1/300"    |
      | PORT       | SERVFAIL                  | REFUSED     | it fails with "dns.refused" |
      | PORT       | NXDOMAIN                  | A 192.0.2.1 | it fails with "dns.nxdomain" |

  Scenario: A server that never answers is left after its own timeout
    Given the peer listens with the script "read / sleep 1500"
    And the nameservers are:
      | kind | port | name |
      | tcp  | PORT |      |
    And each nameserver has 300 milliseconds
    When the resolver asks for the "A" addresses of "example.com"
    Then it fails with "dns.timeout"

  # The TTL of a chain is its smallest. A CNAME or an address is followed only with the owner it names and the class IN.
  Scenario Outline: The answer of a CNAME
    Given the peer listens with the script "read / send {<answer>}"
    And the nameservers are:
      | kind | port | name |
      | tcp  | PORT |      |
    When the resolver asks for the "A" addresses of "example.com"
    Then <outcome>

    Examples:
      | answer                                               | outcome                         |
      | CNAME alias.example.net, A 192.0.2.2                 | it gives "192.0.2.2/60"         |
      | CNAME b.test, CNAME back                             | it fails with "dns.cname_limit" |
      | A 192.0.2.1 of other.test                            | it gives ""                     |
      | A 192.0.2.1 of the class CH                          | it gives ""                     |
      | CNAME alias.example.net of the class CH, A 192.0.2.2 | it gives ""                     |

  Scenario: A CNAME that leaves the answer is asked again
    Given the peer listens with the script "read / send {CNAME alias.example.net} / accept / read / send {A 192.0.2.3}"
    And the nameservers are:
      | kind | port | name |
      | tcp  | PORT |      |
    When the resolver asks for the "A" addresses of "example.com"
    Then it gives "192.0.2.3/60"
    And the peer saw "query {query A example.com}"
    And the peer saw "query {query A alias.example.net}"

  Scenario Outline: A chain of two CNAMEs is followed only when the limit allows it
    Given the peer listens with the script "read / send {CNAME b.test, CNAME c.test, A 192.0.2.4}"
    And the nameservers are:
      | kind | port | name |
      | tcp  | PORT |      |
    And the resolver allows <limit> CNAMEs
    When the resolver asks for the "A" addresses of "example.com"
    Then <outcome>

    Examples:
      | limit | outcome                         |
      | 2     | it gives "192.0.2.4/60"         |
      | 1     | it fails with "dns.cname_limit" |
      | 0     | it fails with "dns.cname_limit" |
