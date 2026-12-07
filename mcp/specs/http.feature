Feature: A client of a server on Streamable HTTP
  Each message is a POST, answered with JSON or an SSE stream; `initialize` gives the session id that goes on every
  later request, a stream cut before its answer is resumed with a GET and `Last-Event-ID`, and the session ends with a
  DELETE. The server is fixtures/http_peer.py, written from the protocol in Python, which shares nothing with the
  package.

  Background:
    Given an HTTP server

  Scenario: The client lists and calls tools: JSON and SSE answers, a stream resumed, a session started again
    Given a client of the HTTP server
    When I list the tools
    Then the tools are "echo, cut, big, hang, expire, once"
    When I call "echo" with "hello"
    Then the call gives "hello"
    When I call "cut"
    Then the call gives "resumed"
    When I call "expire"
    Then the call gives "expired"
    When I call "echo" with "again"
    Then the call gives "again"
    When I stop the client
    Then the HTTP server got these requests:
      """
      POST initialize
      POST notifications/initialized session-1
      POST tools/list session-1
      POST session-1
      POST tools/call session-1
      POST tools/call session-1
      GET session-1
      POST tools/call session-1
      POST tools/call session-1
      POST initialize
      POST notifications/initialized session-2
      POST tools/call session-2
      DELETE session-2
      """
    And the client answered the ping of the HTTP server with an empty result
    And the resumes asked for the events after "session-1-cut-1"
    And the requests after the first carried the protocol version "2025-06-18"

  Scenario: A server that closes the stream after each event is polled until it answers
    Given a client of the HTTP server
    When I call "poll"
    Then the call gives "polled"
    And the call took at least 1000 ms
    And the resumes asked for the events after "session-1-poll-1, session-1-poll-2, session-1-poll-3, session-1-poll-4, session-1-poll-5, session-1-poll-6"

  Scenario Outline: The version the server answers is the one of the session
    Given a client of the HTTP server with:
      | setting               | value     |
      | header X-Peer-Version | <version> |
    When I call "echo" with "hello"
    Then the call gives "hello"
    And the requests after the first carried the protocol version "<version>"

    Examples:
      | version    |
      | 2025-03-26 |
      | 2024-11-05 |

  Scenario: A version that is not spoken at all is refused
    Given a client of the HTTP server with:
      | setting               | value      |
      | header X-Peer-Version | 2099-01-01 |
    When I call "echo" with "hello"
    Then the call fails with "mcp.unavailable"

  Scenario: A session started again gets at most the time left on its call
    Given a client of the HTTP server with:
      | setting                  | value |
      | header X-Peer-Init-Delay | 2:1.4 |
      | start_ms                 | 2500  |
      | timeout_ms               | 400   |
    When I call "expire"
    Then the call gives "expired"
    When I call "echo" with "late"
    Then the call fails with "mcp.unavailable" in under 1400 ms
    When I call "echo" with "back"
    Then the call gives "back"
    And the HTTP server got the calls on the sessions "session-1, session-1, session-3"

  Scenario: A session started again gets at most start_ms
    Given a client of the HTTP server with:
      | setting                  | value |
      | header X-Peer-Init-Delay | 2:1.4 |
      | start_ms                 | 300   |
      | timeout_ms               | 5000  |
    When I call "expire"
    Then the call gives "expired"
    When I call "echo" with "late"
    Then the call fails with "mcp.unavailable" in under 1400 ms

  Scenario: A start past start_ms is unavailable, and the next start is not slow
    Given a client of the HTTP server with:
      | setting                  | value |
      | header X-Peer-Init-Delay | 1:1.4 |
      | start_ms                 | 300   |
      | timeout_ms               | 5000  |
    When I call "echo" with "late"
    Then the call fails with "mcp.unavailable" in under 1400 ms
    When I call "echo" with "back"
    Then the call gives "back"

  Scenario: An answer over the limit and a server that answers nothing in time are unavailable
    Given a client of the HTTP server with:
      | setting           | value  |
      | timeout_ms        | 1000   |
      | max_message_bytes | 65536  |
    When I call "big"
    Then the call fails with "mcp.unavailable"
    When I call "hang"
    Then the call fails with "mcp.unavailable" in under 4000 ms
    And the HTTP server was told that the call of "hang" was cancelled
    When I call "echo" with "back"
    Then the call gives "back"

  Scenario: The notices of a call come from its stream, and the lists that changed from the GET stream
    Given a client of the HTTP server with:
      | setting            | value |
      | header X-Peer-Live | 1     |
    When I call "work"
    Then the call gives "done"
    And the notices are "progress 1.0/2.0 half way, log info peer \"working\", changed tools"
    And the client answered the ping of the HTTP server with an empty result

  Scenario: A call that the caller cancels fails at once, the server is told, and the session is kept
    Given a client of the HTTP server
    When I call "hang", cancelling it after 300 ms
    Then the call fails with "mcp.cancelled" in under 2000 ms
    When I call "echo" with "back"
    Then the call gives "back"
    And the HTTP server was told that the call of "hang" was cancelled
    And the HTTP server got the calls on the sessions "session-1, session-1"

  Scenario: A refused token is unavailable, and the token is in no error
    Given a client of the HTTP server with:
      | setting | value       |
      | token   | wrong-token |
    When I list the tools
    Then the call fails with "mcp.unavailable"
    And the error mentions "401"
    And the error does not mention "wrong-token"

  Scenario: A call that the server took is never sent twice
    Given a client of the HTTP server
    When I call "once"
    Then the call fails with "mcp.unavailable"
    When I call "echo" with "back"
    Then the call gives "back"
    When I stop the client
    Then the HTTP server got 1 call of "once"
    And the resumes asked for the events after "session-1-once-1"

  Scenario: A server that speaks another version is refused, and its session ended
    Given a client of the HTTP server with:
      | setting               | value      |
      | header X-Peer-Version | 2099-01-01 |
    When I list the tools
    Then the call fails with "mcp.unavailable"
    And the error mentions "2099-01-01"
    And the HTTP server got these requests:
      """
      POST initialize
      DELETE session-1
      """

  Scenario: The query of the URL, which can hold a key, is in no error
    Given a client of the URL "http://127.0.0.1:1/mcp?key=secret-key"
    When I list the tools
    Then the call fails with "mcp.unavailable"
    And the error does not mention "secret-key"
