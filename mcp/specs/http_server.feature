Feature: A server on Streamable HTTP
  The server of fixtures/server.agc on HTTP: the endpoint `/mcp` mounted in an app whose other paths answer `the rest`.
  Its client is fixtures/http_client.py, written from the protocol in Python, which shares nothing with the package;
  and the client of the package, end to end.

  Scenario: A session starts with initialize, carries its id, and ends with a DELETE
    Given the spec server on HTTP
    And the Python HTTP client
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
    And the Python HTTP client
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
    And the Python HTTP client
    When the HTTP client sends the raw request:
      """
      {"verb": "POST", "body": "not json"}
      """
    Then the HTTP status is 400

  Scenario: With stream set, the answers come as SSE events
    Given the spec server on HTTP with:
      | setting | value |
      | stream  | 1     |
    And the Python HTTP client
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

  Scenario Outline: A bad Origin is 403 and a bad token 401
    Given the spec server on HTTP with:
      | setting | value                   |
      | origin  | https://app.example.com |
      | token   | secret                  |
    And the Python HTTP client with:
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
    And the Python HTTP client
    When the HTTP client sends a ping as "POST" to "/mcp" with the header "Authorization" set to "bearer secret"
    Then the HTTP status is 400
    When the HTTP client sends a ping as "POST" to "/mcp" with the header "Authorization" set to "Bearer secre"
    Then the HTTP status is 401

  Scenario: A session idle for idle_ms ends
    Given the spec server on HTTP with:
      | setting | value |
      | idle_ms | 1000  |
    And the Python HTTP client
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
    And the Python HTTP client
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
    And the Python HTTP client
    When the HTTP client initializes
    Then the HTTP status is 200
    When the HTTP client sends the raw request:
      """
      {"verb": "POST", "headers": {"Mcp-Session-Id": ""}, "body": "{\"jsonrpc\": \"2.0\", \"id\": 7, \"method\": \"initialize\", \"params\": {\"protocolVersion\": \"2025-11-25\", \"capabilities\": {}, \"clientInfo\": {\"name\": \"c\", \"version\": \"1\"}}}"}
      """
    Then the HTTP status is 503

  Scenario Outline: The client of the package uses the server of the package over HTTP
    Given the spec server on HTTP with:
      | setting | value    |
      | token   | secret   |
      | stream  | <stream> |
    And a client of the spec server on HTTP with the token "secret"
    When I list the tools
    Then the tools are "echo, add, fail, shout"
    When I call "echo" with "hello"
    Then the call gives "hello"
    When I call "fail"
    Then the call gives the tool error "the disk is full"

    Examples:
      | stream |
      | 0      |
      | 1      |
