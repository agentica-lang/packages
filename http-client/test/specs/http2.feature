Feature: HTTP/2 requests
  A client made with `protocol: Http2` sends its requests as streams of one connection per origin. The peer
  (`fixtures/h2_peer.agc`) reads and writes the frames by hand, so each scenario names what the peer does. The internals
  of the scheduler (the writer queue, retiring stream slots) have unit tests in `test/h2_writer_test.agc`.

  Scenario Outline: A streamed body gives each piece as the peer sends it
    Given an HTTP/2 peer that <peer>
    When the client streams "<path>" and <reads>
    Then the stream ends with "<end>"

    Examples:
      | path    | peer                                                              | reads                                                          | end                      |
      | /stream | sends "first", and "second" only once the client has "first"      | reads every piece                                              | closed                   |
      | /cancel | sends "first" and waits                                           | cancels it after the first piece, then gets "/after" on its slot | http_client.cancelled    |
      | /idle   | sends "first" and stalls                                          | waits at most body_idle_ms 500 for a piece                     | http_client.timeout.read |
      | /flow   | sends four 4 KiB pieces, and the tail only after a window refill  | reads nothing until the peer saw that no refill comes          | closed                   |
      | /retry  | answers 500, and then 200 "ok" to the retry                       | reads every piece, with max_retries 1                          | closed                   |

  Scenario: Requests in turn share one connection within the windows of the peer
    Given an HTTP/2 peer with 8 byte windows that pings while idle and closes after the second answer
    When the client sends "GET /first", "POST /second" with 70 000 bytes each way, and "HEAD /third" with "X-Parity: café"
    Then each answer is 200 with the headers the peer sent, "/third" comes on a new connection, and a header value with a leading space or a path with a space fails with "argument" before it is sent

  Scenario Outline: A request that goes wrong on a shared connection leaves the other request alone
    Given an HTTP/2 peer that <peer>
    When the client sends "<first>" and, while it waits, "<second>"
    Then the first ends with "<one>" and the second with "<two>"

    Examples:
      | first          | second       | peer                                                                         | one                        | two                 |
      | POST /blocked  | GET /fast    | gives the POST no upload credit until the GET has its answer                 | 200                        | 200                 |
      | POST /one      | POST /two    | lets two uploads of 35 000 bytes share its window, then sends GOAWAY         | 200                        | 200                 |
      | GET /cancelled | GET /queued  | allows no new stream until the first, which it never answers, is reset       | http_client.timeout.read   | 200                 |
      | GET /bad-length | GET /good   | answers the first with a content-length that its body does not match         | http_client.http2.protocol | 200                 |
      | GET /no-status | GET /good    | answers the first with no status                                             | http_client.http2.protocol | 200                 |
      | GET /data      | GET /good    | sends the first a padded DATA frame before its head                          | http_client.http2.protocol | 200                 |
      | GET /no-content | GET /good   | answers the first 204 with a body                                            | http_client.http2.protocol | 200                 |
      | GET /one       | GET /two     | completes the first and closes the connection before it answers the second   | 200                        | http_client.network |
      | GET /busy      | GET /spare   | holds the first, and answers the second on a spare connection that goes idle | 200                        | 200                 |

  Scenario Outline: A connection that cannot start, or that the peer gives up, ends the request with its error
    Given an HTTP/2 peer that <peer>
    When the client sends "<request>"
    Then the request ends with "<outcome>"

    Examples:
      | request    | peer                                                                    | outcome                    |
      | POST /tls  | speaks TLS and offers h2 by ALPN                                        | 200                        |
      | POST /tls  | speaks TLS and offers only http/1.1 by ALPN                             | http_client.http2.alpn     |
      | GET /      | sends invalid settings                                                  | http_client.http2.protocol |
      | GET /      | sends GOAWAY right after its settings, on each connection               | http_client.network        |
      | GET /      | never sends its settings on the first address, and answers on the next  | 200                        |
      | POST /early | sends GOAWAY before the POST goes out, and answers 413 on a new connection before the upload ends | 413 |

  Scenario Outline: Each budget of a request ends it with its own error
    Given an HTTP/2 peer that <peer>
    When the client sends "GET /" with connect_timeout_ms and read_timeout_ms of <phase>, and timeout_ms of <total>
    Then the request ends with "<kind>"

    Examples:
      | peer                                 | phase | total | kind                        |
      | never sends its settings             | 200   | 750   | http_client.timeout.connect |
      | sends its settings and never answers | 200   | 750   | http_client.timeout.read    |
      | never sends its settings             | 2000  | 750   | http_client.timeout.request |
      | sends its settings and never answers | 2000  | 750   | http_client.timeout.request |

  Scenario: Closing the client ends the requests in flight and the ones that wait
    Given an HTTP/2 peer that allows one stream and never answers it
    When the client with pool_timeout_ms 100 sends "GET /", a second request waits past pool_timeout_ms, and "GET /queued" waits when the client is closed
    Then the second ends with "http_client.timeout.pool", and the other two with "http_client.closed"

  Scenario: Closing the client leaves no task behind
    Given an HTTP/2 peer that answers "GET /"
    When the client sends "GET /" and is closed
    Then no task of the client is left
