Feature: A server on Streamable HTTP
  The server of fixtures/server.agc on HTTP: the endpoint `/mcp` mounted in an app whose other paths answer `the rest`.
  Its client is fixtures/http_client.agc, which writes the requests by hand on std/http and shares nothing with the
  package;
  and the client of the package, end to end.

  Scenario: A session starts with initialize, carries its id, and ends with a DELETE
    Given the spec server on HTTP
    And an HTTP client of the spec server
    When the HTTP client initializes
    Then the HTTP status is 200
    And the HTTP answer has a session id and came as "application/json"
    When the HTTP client sends the notification "notifications/initialized"
    Then the HTTP status is 202
    When the HTTP client asks "tools/call" with:
      """
      {"name": "echo", "arguments": {"text": "hello"}}
      """
    Then the result is:
      """
      {"content": [{"type": "text", "text": "hello"}], "isError": false}
      """
    When the HTTP client sends the raw request:
      """
      {"verb": "DELETE"}
      """
    Then the HTTP status is 200
    When the HTTP client asks "tools/list"
    Then the HTTP status is 404

  Scenario Outline: A request outside its session, or that the endpoint does not take, is refused
    Given the spec server on HTTP
    And an HTTP client of the spec server
    When the HTTP client initializes
    And the HTTP client sends a ping as "<verb>" to "<path>" with the header "<header>" set to "<value>"
    Then the HTTP status is <status>

    Examples:
      | verb   | path   | header               | value            | status |
      | POST   | /mcp   | Mcp-Session-Id       |                  | 400    |
      | POST   | /mcp   | Mcp-Session-Id       | nope             | 404    |
      | POST   | /mcp   | MCP-Protocol-Version | 2025-03-26       | 400    |
      | POST   | /mcp   | Accept               | application/json | 406    |
      | POST   | /mcp   | Accept               | application/jsonx, text/event-stream | 406 |
      | POST   | /mcp   | Accept               | Application/JSON, text/event-stream;q=0.9 | 200 |
      | DELETE | /mcp   | Mcp-Session-Id       |                  | 400    |
      | DELETE | /mcp   | Mcp-Session-Id       | nope             | 404    |
      | GET    | /mcp   | X-None               |                  | 405    |
      | POST   | /mcp   | X-None               |                  | 200    |
      | GET    | /other | X-None               |                  | 200    |

  Scenario: A line that is no message is refused with its code
    Given the spec server on HTTP
    And an HTTP client of the spec server
    When the HTTP client sends the raw request:
      """
      {"verb": "POST", "body": "not json"}
      """
    Then the HTTP status is 400

  Scenario: With stream set, the answers come as SSE events
    Given the spec server on HTTP with:
      | setting | value |
      | stream  | 1     |
    And an HTTP client of the spec server
    When the HTTP client initializes
    Then the HTTP answer has a session id and came as "text/event-stream"
    When the HTTP client asks "tools/call" with:
      """
      {"name": "add", "arguments": {"a": 2, "b": 3}}
      """
    Then the result is:
      """
      {"content": [{"type": "text", "text": "{\"sum\":5}"}], "structuredContent": {"sum": 5}, "isError": false}
      """

  Scenario: On an SSE answer, the notifications of the handler come before the answer
    Given the spec server on HTTP with:
      | setting | value |
      | stream  | 1     |
    And an HTTP client of the spec server
    When the HTTP client initializes
    And the HTTP client asks "tools/call" with:
      """
      {"name": "count", "arguments": {"n": 1}, "_meta": {"progressToken": 7}}
      """
    Then the result is:
      """
      {"content": [{"type": "text", "text": "counted 1"}], "isError": false}
      """
    And the notifications are:
      """
      [{"jsonrpc": "2.0", "method": "notifications/progress",
        "params": {"progressToken": 7, "progress": 1.0, "total": 1.0, "message": "step 1"}},
       {"jsonrpc": "2.0", "method": "notifications/message", "params": {"level": "info", "data": "step 1"}}]
      """

  Scenario: On JSON answers, a handler that sends a notification turns its answer into an SSE stream
    Given the spec server on HTTP
    And an HTTP client of the spec server
    When the HTTP client initializes
    And the HTTP client asks "tools/call" with:
      """
      {"name": "count", "arguments": {"n": 1}, "_meta": {"progressToken": "a"}}
      """
    Then the HTTP answer came as "text/event-stream"
    And the result is:
      """
      {"content": [{"type": "text", "text": "counted 1"}], "isError": false}
      """
    And the notifications are:
      """
      [{"jsonrpc": "2.0", "method": "notifications/progress",
        "params": {"progressToken": "a", "progress": 1.0, "total": 1.0, "message": "step 1"}},
       {"jsonrpc": "2.0", "method": "notifications/message", "params": {"level": "info", "data": "step 1"}}]
      """
    When the HTTP client asks "tools/call" with:
      """
      {"name": "echo", "arguments": {"text": "hi"}}
      """
    Then the HTTP answer came as "application/json"

  Scenario Outline: A cancelled request, or one whose session ends, stops and gets no answer
    Given the spec server on HTTP
    And an HTTP client of the spec server
    When the HTTP client initializes
    And the HTTP client asks "tools/call", <how> after 300 ms, with:
      """
      {"name": "wait", "arguments": {}}
      """
    Then the HTTP status is 200
    And the HTTP answer came as "text/event-stream"
    And the notifications are:
      """
      [{"jsonrpc": "2.0", "method": "notifications/message", "params": {"level": "info", "data": "waiting"}},
       {"jsonrpc": "2.0", "method": "notifications/message", "params": {"level": "warning", "data": "stopped"}}]
      """
    And the result is:
      """
      null
      """

    Examples:
      | how                  |
      | cancelling it        |
      | deleting the session |

  Scenario Outline: A client that leaves an SSE answer cancels its request
    Given the spec server on HTTP with:
      | setting  | value      |
      | sessions | <sessions> |
    And an HTTP client of the spec server
    When the HTTP client initializes
    And the HTTP client asks "tools/call", leaving after the first event, with:
      """
      {"name": "wait", "arguments": {}}
      """
    And 1000 ms pass
    Then the server wrote "wait stopped" to stderr

    Examples:
      | sessions |
      | 1        |
      | 0        |

  Scenario: Without sessions, a notifications/cancelled cancels no request, as requests of many clients share ids
    Given the spec server on HTTP with:
      | setting  | value |
      | sessions | 0     |
    And an HTTP client of the spec server
    When the HTTP client initializes
    And the HTTP client asks "tools/call", cancelling it after 300 ms, with:
      """
      {"name": "wait", "arguments": {}}
      """
    Then the result is:
      """
      {"content": [{"type": "text", "text": "done"}], "isError": false}
      """

  Scenario: The GET stream tells the changes of a live registry, and resumes after Last-Event-ID
    Given the spec server on HTTP with:
      | setting | value |
      | live    | 1     |
    And an HTTP client of the spec server
    When the HTTP client initializes
    And the HTTP client opens the GET stream for 1 messages while it asks "tools/call" with:
      """
      {"name": "grow", "arguments": {}}
      """
    Then the event ids are "1"
    And the stream opened at "0"
    And the notifications are:
      """
      [{"jsonrpc": "2.0", "method": "notifications/tools/list_changed"}]
      """
    When the HTTP client opens the GET stream from "0" for 1 messages
    Then the event ids are "1"
    When the HTTP client opens the GET stream from "-5" for 1 messages
    Then the event ids are "1"
    When the HTTP client opens the GET stream from "1" for 1 messages
    Then the event ids are ""
    When the HTTP client opens the GET stream from "99" for 1 messages
    Then the event ids are ""
    When the HTTP client opens the GET stream from "99" for 1 messages while it asks "tools/call" with:
      """
      {"name": "grow", "arguments": {}}
      """
    Then the event ids are "2"

  Scenario: The first GET stream of a session starts at the session start, so a change before it is not lost
    Given the spec server on HTTP with:
      | setting | value |
      | live    | 1     |
    And an HTTP client of the spec server
    When the HTTP client initializes
    And the HTTP client asks "tools/call" with:
      """
      {"name": "grow", "arguments": {}}
      """
    And the HTTP client opens the GET stream from "" for 1 messages
    Then the stream opened at "0"
    And the event ids are "1"

  Scenario Outline: A session belongs to who opened it
    Given the spec server on HTTP with:
      | setting | value |
      | users   | 1     |
    And an HTTP client of the spec server with:
      | setting | value |
      | user    | ana   |
    When the HTTP client initializes
    And the HTTP client sends a ping as "POST" to "/mcp" with the header "X-User" set to "<user>"
    Then the HTTP status is <status>

    Examples:
      | user | status |
      | ana  | 200    |
      | bob  | 404    |

  Scenario: A tool knows who calls it, as the Auth of the endpoint tells
    Given the spec server on HTTP with:
      | setting | value |
      | users   | 1     |
    And an HTTP client of the spec server with:
      | setting | value |
      | user    | ana   |
    When the HTTP client initializes
    And the HTTP client asks "tools/call" with:
      """
      {"name": "whoami", "arguments": {}}
      """
    Then the result is:
      """
      {"content": [{"type": "text", "text": "ana"}], "isError": false}
      """

  Scenario: An identity past max_sessions_per_identity gets 429, and another identity goes on
    Given the spec server on HTTP with:
      | setting                   | value |
      | users                     | 1     |
      | max_sessions_per_identity | 2     |
    And an HTTP client of the spec server with:
      | setting | value |
      | user    | ana   |
    When the HTTP client initializes
    And the HTTP client sends the raw request:
      """
      {"verb": "POST", "headers": {"Mcp-Session-Id": ""}, "body": "{\"jsonrpc\": \"2.0\", \"id\": 7, \"method\": \"initialize\", \"params\": {\"protocolVersion\": \"2025-11-25\", \"capabilities\": {}, \"clientInfo\": {\"name\": \"c\", \"version\": \"1\"}}}"}
      """
    Then the HTTP status is 200
    When the HTTP client sends the raw request:
      """
      {"verb": "POST", "headers": {"Mcp-Session-Id": ""}, "body": "{\"jsonrpc\": \"2.0\", \"id\": 7, \"method\": \"initialize\", \"params\": {\"protocolVersion\": \"2025-11-25\", \"capabilities\": {}, \"clientInfo\": {\"name\": \"c\", \"version\": \"1\"}}}"}
      """
    Then the HTTP status is 429
    And the HTTP answer says to retry after 1 to 60 seconds
    When the HTTP client sends the raw request:
      """
      {"verb": "POST", "headers": {"Mcp-Session-Id": "", "X-User": "bob"}, "body": "{\"jsonrpc\": \"2.0\", \"id\": 7, \"method\": \"initialize\", \"params\": {\"protocolVersion\": \"2025-11-25\", \"capabilities\": {}, \"clientInfo\": {\"name\": \"c\", \"version\": \"1\"}}}"}
      """
    Then the HTTP status is 200

  Scenario: The idle sessions of an identity make room for its new one
    Given the spec server on HTTP with:
      | setting                   | value |
      | users                     | 1     |
      | max_sessions_per_identity | 1     |
      | idle_ms                   | 1000  |
    And an HTTP client of the spec server with:
      | setting | value |
      | user    | ana   |
    When the HTTP client initializes
    And 1500 ms pass
    And the HTTP client sends the raw request:
      """
      {"verb": "POST", "headers": {"Mcp-Session-Id": ""}, "body": "{\"jsonrpc\": \"2.0\", \"id\": 7, \"method\": \"initialize\", \"params\": {\"protocolVersion\": \"2025-11-25\", \"capabilities\": {}, \"clientInfo\": {\"name\": \"c\", \"version\": \"1\"}}}"}
      """
    Then the HTTP status is 200

  Scenario Outline: A bad Origin is 403 and a bad token 401
    Given the spec server on HTTP with:
      | setting | value                   |
      | origin  | https://app.example.com |
      | token   | secret                  |
    And an HTTP client of the spec server with:
      | setting | value    |
      | origin  | <origin> |
      | token   | <token>  |
    When the HTTP client initializes
    Then the HTTP status is <status>

    Examples:
      | origin                   | token  | status |
      | https://app.example.com  | secret | 200    |
      |                          | secret | 200    |
      | https://evil.example.com | secret | 403    |
      | https://app.example.com  | wrong  | 401    |
      | https://app.example.com  |        | 401    |

  Scenario: The scheme of the bearer token is read in any case
    Given the spec server on HTTP with:
      | setting | value  |
      | token   | secret |
    And an HTTP client of the spec server
    When the HTTP client sends a ping as "POST" to "/mcp" with the header "Authorization" set to "bearer secret"
    Then the HTTP status is 400
    When the HTTP client sends a ping as "POST" to "/mcp" with the header "Authorization" set to "Bearer secre"
    Then the HTTP status is 401

  Scenario: A session idle for idle_ms ends
    Given the spec server on HTTP with:
      | setting | value |
      | idle_ms | 1000  |
    And an HTTP client of the spec server
    When the HTTP client initializes
    And the HTTP client asks "tools/list"
    Then the HTTP status is 200
    When 1500 ms pass
    And the HTTP client asks "tools/list"
    Then the HTTP status is 404

  Scenario: Idle sessions make room for a new one
    Given the spec server on HTTP with:
      | setting      | value |
      | max_sessions | 1     |
      | idle_ms      | 1000  |
    And an HTTP client of the spec server
    When the HTTP client initializes
    And 1500 ms pass
    And the HTTP client sends the raw request:
      """
      {"verb": "POST", "headers": {"Mcp-Session-Id": ""}, "body": "{\"jsonrpc\": \"2.0\", \"id\": 7, \"method\": \"initialize\", \"params\": {\"protocolVersion\": \"2025-11-25\", \"capabilities\": {}, \"clientInfo\": {\"name\": \"c\", \"version\": \"1\"}}}"}
      """
    Then the HTTP status is 200
    When the HTTP client asks "tools/list"
    Then the HTTP status is 404

  Scenario: An initialize past max_sessions is 503
    Given the spec server on HTTP with:
      | setting      | value |
      | max_sessions | 1     |
    And an HTTP client of the spec server
    When the HTTP client initializes
    Then the HTTP status is 200
    When the HTTP client sends the raw request:
      """
      {"verb": "POST", "headers": {"Mcp-Session-Id": ""}, "body": "{\"jsonrpc\": \"2.0\", \"id\": 7, \"method\": \"initialize\", \"params\": {\"protocolVersion\": \"2025-11-25\", \"capabilities\": {}, \"clientInfo\": {\"name\": \"c\", \"version\": \"1\"}}}"}
      """
    Then the HTTP status is 503

  Scenario Outline: The client of the package uses the server of the package over HTTP
    Given the spec server on HTTP with:
      | setting  | value      |
      | token    | secret     |
      | stream   | <stream>   |
      | sessions | <sessions> |
    And a client of the spec server on HTTP with the token "secret"
    When I list the tools
    Then the tools are "echo, add, fail, shout, count, wait"
    When I call "echo" with "hello"
    Then the call gives "hello"
    When I call "fail"
    Then the call gives the tool error "the disk is full"

    Examples:
      | stream | sessions |
      | 0      | 1        |
      | 1      | 1        |
      | 0      | 0        |
      | 1      | 0        |
      | 0      | auto     |

  Scenario Outline: By default only a live registry has sessions, as only it has something to tell between requests
    Given the spec server on HTTP with:
      | setting  | value  |
      | sessions | auto   |
      | live     | <live> |
    And an HTTP client of the spec server
    When the HTTP client initializes
    And the HTTP client sends a ping as "DELETE" to "/mcp" with the header "X-None" set to ""
    Then the HTTP status is <status>

    Examples:
      | live | status |
      | 0    | 405    |
      | 1    | 200    |

  Scenario: Without sessions, initialize gives no session id, and no cap of sessions applies
    Given the spec server on HTTP with:
      | setting                   | value |
      | sessions                  | 0     |
      | users                     | 1     |
      | max_sessions              | 1     |
      | max_sessions_per_identity | 1     |
    And an HTTP client of the spec server with:
      | setting | value |
      | user    | ana   |
    When the HTTP client initializes
    Then the HTTP status is 200
    And the HTTP answer has no session id
    When the HTTP client sends the notification "notifications/initialized"
    Then the HTTP status is 202
    When the HTTP client initializes
    Then the HTTP status is 200
    When the HTTP client initializes
    Then the HTTP status is 200
    When the HTTP client asks "tools/list"
    Then the HTTP status is 200
    When the HTTP client asks "tools/call" with:
      """
      {"name": "whoami", "arguments": {}}
      """
    Then the result is:
      """
      {"content": [{"type": "text", "text": "ana"}], "isError": false}
      """

  Scenario Outline: Without sessions, a request is refused only for what it carries itself
    Given the spec server on HTTP with:
      | setting  | value |
      | sessions | 0     |
    And an HTTP client of the spec server
    When the HTTP client initializes
    And the HTTP client sends a ping as "<verb>" to "/mcp" with the header "<header>" set to "<value>"
    Then the HTTP status is <status>

    Examples:
      | verb   | header               | value      | status |
      | POST   | X-None               |            | 200    |
      | POST   | Mcp-Session-Id       | nope       | 200    |
      | POST   | MCP-Protocol-Version | 2025-11-25 | 200    |
      | POST   | MCP-Protocol-Version |            | 200    |
      | POST   | MCP-Protocol-Version | 2024-11-05 | 400    |
      | DELETE | X-None               |            | 405    |
      | GET    | X-None               |            | 405    |
