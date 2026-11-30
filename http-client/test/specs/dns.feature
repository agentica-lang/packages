Feature: Resolving and filtering addresses
  By default std/http resolves the host. With a `resolver` or `public_only`, the client resolves it itself (with the
  system's resolver when none is given), keeps the answers `dns_cache_ms`, and with `public_only` refuses every
  address that is not public. The connection goes to the address it checked, and the URL host still names the server:
  in `Host`, and for TLS in the server name and the certificate check. The resolver of these scenarios knows only the
  names of its `resolve` rows. The TLS server has a certificate for `api.test` alone.

  Scenario: A name goes to the address its resolver gives, and Host names the host
    Given the server "a" listens
    And a client of "a" with:
      | setting | value              |
      | resolve | api.test=127.0.0.1 |
    When "r" sends "GET" to "http://api.test:{a:port}/host"
    Then "r" has the body "api.test:{a:port}"
    And the resolver was asked 1 times

  Scenario: An IPv4-mapped answer connects to its IPv4 address, which std/http would refuse as a mapped one
    Given the server "a" listens
    And a client of "a" with:
      | setting | value                     |
      | resolve | api.test=::ffff:127.0.0.1 |
    When "r" sends "GET" to "http://api.test:{a:port}/host"
    Then "r" has the body "api.test:{a:port}"

  Scenario: Without a resolver or public_only std/http resolves the host
    Given the server "a" listens
    And a client of "a" with:
      | setting | value |
    When "r" sends "GET" to "http://localhost:{a:port}/host"
    Then "r" has the body "localhost:{a:port}"

  Scenario: HTTPS checks the certificate against the host, not the address
    Given the TLS server "s" listens
    And a client of "s" with:
      | setting | value                |
      | resolve | api.test=127.0.0.1   |
      | resolve | other.test=127.0.0.1 |
      | ca      | fixtures/tls/ca.pem  |
    When "good" sends "GET" to "https://api.test:{s:port}/host"
    And "wrong" sends "GET" to "https://other.test:{s:port}/host"
    Then "good" has the body "api.test:{s:port}"
    And "wrong" fails with the kind "http_client.network"

  # Linux routes all of 127.0.0.0/8 to the loopback interface, where nobody listens on 127.0.0.2; on other systems
  # 127.0.0.2 may need an alias first.
  Scenario: The next address is tried when one refuses
    Given the server "a" listens
    And a client of "a" with:
      | setting | value                        |
      | resolve | api.test=127.0.0.2,127.0.0.1 |
    When "r" sends "GET" to "http://api.test:{a:port}/hello"
    Then "r" has the body "hello"

  Scenario: The answers of the resolver are kept for dns_cache_ms
    Given the raw peer "a" listens with the script:
      """
      close one
      close two
      """
    And a client of "a" with:
      | setting      | value              |
      | resolve      | api.test=127.0.0.1 |
      | dns_cache_ms | 10000              |
    When "r1" sends "GET" to "http://api.test:{a:port}/one"
    And "r2" sends "GET" to "http://api.test:{a:port}/two"
    Then "r2" came on connection 2
    And the resolver was asked 1 times

  Scenario: With dns_cache_ms 0 each connection asks the resolver
    Given the raw peer "a" listens with the script:
      """
      close one
      close two
      """
    And a client of "a" with:
      | setting      | value              |
      | resolve      | api.test=127.0.0.1 |
      | dns_cache_ms | 0                  |
    When "r1" sends "GET" to "http://api.test:{a:port}/one"
    And "r2" sends "GET" to "http://api.test:{a:port}/two"
    Then "r2" came on connection 2
    And the resolver was asked 2 times

  Scenario: A host the resolver does not know is a DNS error
    Given the server "a" listens
    And a client of "a" with:
      | setting | value              |
      | resolve | api.test=127.0.0.1 |
    When "r" sends "GET" to "http://nowhere.test:{a:port}/hello"
    Then "r" fails with the kind "http_client.dns"

  Scenario: public_only refuses a name that resolves to a loopback address, before any connection
    Given the raw peer "a" listens with the script:
      """
      ok one
      """
    And a client of "a" with:
      | setting     | value              |
      | resolve     | api.test=127.0.0.1 |
      | public_only | 1                  |
    When "r" sends "GET" to "http://api.test:{a:port}/one"
    Then "r" fails with the kind "http_client.address_denied"
    And the peer "a" has read only 0 requests

  Scenario: public_only refuses an IP literal that is not public
    Given the server "a" listens
    And a client of "a" with:
      | setting     | value |
      | public_only | 1     |
    When "r" sends "GET" to "{a}/hello"
    Then "r" fails with the kind "http_client.address_denied"

  Scenario: public_only alone resolves with the system resolver and refuses localhost
    Given the server "a" listens
    And a client of "a" with:
      | setting     | value |
      | public_only | 1     |
    When "r" sends "GET" to "http://localhost:{a:port}/hello"
    Then "r" fails with the kind "http_client.address_denied"

  Scenario: A resolver that never answers costs each request its connect timeout, not its connection slot
    Given the server "a" listens
    And a client of "a" with:
      | setting            | value              |
      | resolve            | slow.test=hang     |
      | resolve            | api.test=127.0.0.1 |
      | connect_timeout_ms | 500                |
      | pool_size          | 1                  |
    When "r1" sends "GET" to "http://slow.test:{a:port}/hello"
    And "r2" sends "GET" to "http://slow.test:{a:port}/hello"
    And "r3" sends "GET" to "http://slow.test:{a:port}/hello"
    And "other" sends "GET" to "http://api.test:{a:port}/hello"
    Then "r1" fails with the kind "http_client.timeout.connect"
    And "r1" ended within 900 ms
    And "r2" fails with the kind "http_client.timeout.connect"
    And "r2" ended within 900 ms
    And "r3" fails with the kind "http_client.timeout.connect"
    And "r3" ended within 900 ms
    And "other" has the body "hello"

  # The rule of public addresses is a seam (`public_address`) for these scenarios, which have only loopback addresses:
  # here 127.0.0.1 counts as public, and [::1] and 127.0.0.2 do not. A bare listener on [::1] proves that no
  # connection was made, so these two scenarios need IPv6 on the loopback (CI's Linux runners have it); without it
  # the listener step fails, it does not pass.
  Scenario: With public_only a redirect is checked at its hop, and one to an address that is not public gets no connection
    Given the server "a" listens
    And a bare listener "b" on "::1"
    And a client of "a" with:
      | setting        | value               |
      | public_only    | 1                   |
      | public_address | 127.0.0.1           |
      | resolve        | api.test=127.0.0.1  |
      | resolve        | near.test=127.0.0.2 |
    When "ok" sends "GET" to "/redirect/302?to=/hello"
    And "named" sends "GET" to "http://api.test:{a:port}/redirect/302?to=http://near.test:{a:port}/hello"
    And "v6" sends "GET" to "/redirect/302?to={b}/one"
    And "v4" sends "GET" to "/redirect/302?to=http://127.0.0.2:{a:port}/hello"
    Then "ok" has the body "hello"
    And "named" fails with the kind "http_client.address_denied"
    And "v6" fails with the kind "http_client.address_denied"
    And "v4" fails with the kind "http_client.address_denied"
    And the listener "b" got 0 connections

  Scenario: Without public_only the same redirect reaches the bare listener, so the listener sees a connection
    Given the server "a" listens
    And a bare listener "b" on "::1"
    And a client of "a" with:
      | setting            | value |
      | connect_timeout_ms | 500   |
      | timeout_ms         | 1000  |
    When "r" sends "GET" to "/redirect/302?to={b}/one"
    Then the listener "b" got 1 connections
