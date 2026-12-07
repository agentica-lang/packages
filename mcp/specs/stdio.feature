Feature: A client of a server on stdio
  The client starts the server as a process on its first use and speaks JSON-RPC to it, one message per line. The
  server is fixtures/stdio_peer.py, written from the protocol in Python, which shares nothing with the package.

  Scenario: The client lists the tools over two pages and calls them
    Given a stdio server with the greeting "hi there"
    When I list the tools
    Then the tools are "echo, fail, greeting, image, grandchild, crash, hang, cwd"
    When I call "echo" with "hello"
    Then the call gives "hello"
    When I call "fail"
    Then the call gives the tool error "it failed"
    When I call "image"
    Then the call gives "a picture:" and "[image image/png]" on two lines
    When I call "greeting"
    Then the call gives "hi there"
    When I call "nope"
    Then the call fails with "mcp.rpc" and the code "-32602"
    And the server started 1 time
    And the first messages to the server were "initialize, notifications/initialized, tools/list"
    And the client asked for the protocol version "2025-11-25"
    And the client answered the request "srv-1" of the server with an empty result
    And the client answered the request "srv-2" of the server with the error code "-32601"

  Scenario: An answer with another id is not the answer of the call
    Given a stdio server in the mode "shuffle"
    When I call "echo" with "mine"
    Then the call gives "mine"

  Scenario: A cursor seen before ends the list
    Given a stdio server in the mode "loop"
    When I list the tools
    Then there are 2 tools
    And the server got 2 "tools/list" requests

  Scenario: The list stops after 100 pages
    Given a stdio server in the mode "endless"
    When I list the tools
    Then there are 100 tools
    And the server got 100 "tools/list" requests

  Scenario: The server starts in its folder, and a stop ends the programs it started
    Given a stdio server in the scenario folder
    When I call "cwd"
    Then the call gives the scenario folder
    When I call "grandchild"
    And I stop the client
    Then the process the call named ends within 5000 ms
    And the notices are closed

  Scenario: A server that crashed starts again on the next use
    Given a stdio server
    When I call "crash"
    Then the call fails with "mcp.unavailable"
    When I call "echo" with "back"
    Then the call gives "back"
    And the server started 2 times

  Scenario: A server that hangs is stopped and starts again
    Given a stdio server with a timeout of 1000 ms
    When I call "hang"
    Then the call fails with "mcp.unavailable" in under 5000 ms
    When I call "echo" with "back"
    Then the call gives "back"
    And the server started 2 times

  Scenario: The progress and log lines of a call, and the lists that changed, come as notices
    Given a stdio server
    When I call "work"
    Then the call gives "done"
    And the notices are "progress 1.0/2.0 half way, log info peer \"working\", changed tools"

  Scenario: A call that the caller cancels fails at once, the server is told, and it is kept
    Given a stdio server
    When I call "hang", cancelling it after 300 ms
    Then the call fails with "mcp.cancelled" in under 2000 ms
    When I call "echo" with "back"
    Then the call gives "back"
    And the server started 1 time
    And the server was told that the call of "hang" was cancelled

  Scenario: A call cancelled while the server starts is not sent
    Given a stdio server that starts after 1000 ms, with a timeout of 3000 ms
    When I call "hang", cancelling it after 200 ms
    Then the call fails with "mcp.cancelled" in under 2500 ms
    And the server got 0 "tools/call" requests
    When I call "echo" with "back"
    Then the call gives "back"
    And the server started 1 time

  Scenario: A broken answer to the call fails it at once
    Given a stdio server
    When I call "broken"
    Then the call fails with "mcp.unavailable" in under 5000 ms

  Scenario Outline: A slow start does not eat the time of the request
    Given a stdio server that starts after 600 ms, with a timeout of 300 ms
    When <request>
    Then <result>
    And the server started 1 time

    Examples:
      | request                    | result                 |
      | I call "echo" with "hello" | the call gives "hello" |
      | I list the tools           | there are 8 tools      |

  Scenario: A start past start_ms is unavailable and leaves no process
    Given a stdio server whose first start takes 1000 ms, with a start_ms of 300 ms
    When I call "echo" with "late"
    Then the call fails with "mcp.unavailable" in under 1000 ms
    And the process of the slow start is gone
    When I call "echo" with "back"
    Then the call gives "back"
    And the server started 1 time

  Scenario: A server that cannot start is unavailable
    Given a stdio server with the command "/nonexistent/mcp-server"
    When I list the tools
    Then the call fails with "mcp.unavailable"

  Scenario: A server that refuses initialize is unavailable, not a refused call
    Given a stdio server in the mode "refuse"
    When I call "echo" with "hello"
    Then the call fails with "mcp.unavailable"

  Scenario Outline: The protocol version of the server decides whether the client goes on
    Given a stdio server that speaks the version "<version>"
    When I call "echo" with "hello"
    Then the call <result>

    Examples:
      | version    | result                       |
      | 2025-11-25 | gives "hello"                |
      | 2025-06-18 | gives "hello"                |
      | 2025-03-26 | gives "hello"                |
      | 2024-11-05 | gives "hello"                |
      | 2099-01-01 | fails with "mcp.unavailable" |

  Scenario: A server of 2024-11-05 is listed, called, heard and cancelled like the others
    Given a stdio server that speaks the version "2024-11-05"
    When I call "work"
    Then the call gives "done"
    And the notices are "progress 1.0/2.0 half way, log info peer \"working\", changed tools"
    When I list the tools
    Then the tools are "echo, fail, greeting, image, grandchild, crash, hang, cwd"
    When I call "hang", cancelling it after 300 ms
    Then the call fails with "mcp.cancelled" in under 2000 ms
    And the server was told that the call of "hang" was cancelled
