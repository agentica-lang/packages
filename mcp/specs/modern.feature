Feature: MCP 2026-07-28 on Streamable HTTP
  The server of fixtures/server.agc on HTTP, called by fixtures/modern_client.py, written from the 2026-07-28 spec in
  Python, which shares nothing with the package: no session and no initialize, each request with its version and the
  capabilities of its client in `_meta`, mirrored in headers. The server also speaks the legacy versions, as the other
  HTTP features show. The client is also dual-era: it falls back to `initialize` on a legacy server.

  Scenario Outline: A modern client lists and calls the tools with no session and no initialize
    Given the spec server on HTTP with:
      | setting  | value      |
      | sessions | <sessions> |
      | stream   | <stream>   |
    And the modern HTTP client
    When the modern HTTP client asks "server/discover"
    Then the HTTP status is 200
    And the HTTP answer has no session id
    And the result is:
      """
      {"supportedVersions": ["2026-07-28"], "capabilities": {"tools": {}, "logging": {}}, "instructions": "Use echo to test.",
       "resultType": "complete", "ttlMs": 300000, "cacheScope": "private",
       "_meta": {"io.modelcontextprotocol/serverInfo": {"name": "spec-server", "version": "1.0.0"}}}
      """
    When the modern HTTP client asks "tools/list"
    Then the HTTP status is 200
    And the names in the result are "echo, add, fail, shout, count, wait"
    When the modern HTTP client asks "tools/call" with:
      """
      {"name": "echo", "arguments": {"text": "hello"}}
      """
    Then the HTTP status is 200
    And the HTTP answer has no session id
    And the result is:
      """
      {"content": [{"type": "text", "text": "hello"}], "isError": false, "resultType": "complete",
       "_meta": {"io.modelcontextprotocol/serverInfo": {"name": "spec-server", "version": "1.0.0"}}}
      """

    Examples:
      | sessions | stream |
      | 1        | 0      |
      | 0        | 0      |
      | 0        | 1      |

  Scenario: Many modern calls in a row never reach a limit of sessions
    Given the spec server on HTTP with:
      | setting                   | value |
      | max_sessions              | 1     |
      | max_sessions_per_identity | 1     |
    And the modern HTTP client
    When the modern HTTP client asks "tools/call" with:
      """
      {"name": "add", "arguments": {"a": 1, "b": 2}}
      """
    And the modern HTTP client asks "tools/call" with:
      """
      {"name": "add", "arguments": {"a": 1, "b": 2}}
      """
    And the modern HTTP client asks "tools/call" with:
      """
      {"name": "add", "arguments": {"a": 1, "b": 2}}
      """
    Then the HTTP status is 200
    And the answer is a result

  Scenario Outline: A modern request whose headers do not match its body is refused
    Given the spec server on HTTP
    And the modern HTTP client
    When the modern HTTP client asks "tools/call" with the header "<header>" set to "<value>", with:
      """
      {"name": "echo", "arguments": {"text": "hello"}}
      """
    Then the HTTP status is 400
    And the answer is the error "-32020"

    Examples:
      | header               | value      |
      | MCP-Protocol-Version | 2025-11-25 |
      | MCP-Protocol-Version | -          |
      | Mcp-Method           | tools/list |
      | Mcp-Method           | -          |
      | Mcp-Name             | add        |
      | Mcp-Name             | -          |
      | Mcp-Name             | =?base64?YWRk?= |
      | Mcp-Name             | =?base64?!!?=   |
      | Mcp-Name             | =?base64?=      |
      | Mcp-Name             | =?base64??=     |

  Scenario Outline: A modern request may encode its tool name in Base64, and carries no session
    Given the spec server on HTTP
    And the modern HTTP client
    When the modern HTTP client asks "tools/call" with the header "<header>" set to "<value>", with:
      """
      {"name": "echo", "arguments": {"text": "hello"}}
      """
    Then the HTTP status is 200
    And the answer is a result

    Examples:
      | header         | value                |
      | Mcp-Name       | =?base64?ZWNobw==?=  |
      | Mcp-Session-Id | nope                 |

  Scenario Outline: A modern request whose _meta is not whole, or names a version not spoken, is refused
    Given the spec server on HTTP
    And the modern HTTP client
    When the modern HTTP client asks "tools/call" with the _meta "<key>" set to "<value>", with:
      """
      {"name": "echo", "arguments": {"text": "hello"}}
      """
    Then the HTTP status is 400
    And the answer is the error "<code>"

    Examples:
      | key                                        | value        | code   |
      | io.modelcontextprotocol/protocolVersion    | 1900-01-01   | -32022 |
      | io.modelcontextprotocol/protocolVersion    | 7            | -32602 |
      | io.modelcontextprotocol/clientCapabilities | -            | -32602 |
      | io.modelcontextprotocol/clientCapabilities | []           | -32602 |
      | io.modelcontextprotocol/logLevel           | loud         | -32602 |

  Scenario: A version not spoken is refused with the versions that are
    Given the spec server on HTTP
    And the modern HTTP client
    When the modern HTTP client asks "tools/call" with the _meta "io.modelcontextprotocol/protocolVersion" set to "2099-01-01", with:
      """
      {"name": "echo", "arguments": {"text": "hello"}}
      """
    Then the HTTP status is 400
    And the error data is:
      """
      {"supported": ["2026-07-28", "2025-11-25", "2025-06-18", "2025-03-26"], "requested": "2099-01-01"}
      """

  Scenario: A version not spoken is refused before the other fields of _meta are read
    Given the spec server on HTTP
    And the modern HTTP client
    When the modern HTTP client sends:
      """
      {"call": "tools/call", "params": {"name": "echo", "arguments": {"text": "hello"}},
       "meta": {"io.modelcontextprotocol/protocolVersion": "2099-01-01", "io.modelcontextprotocol/clientCapabilities": null,
                "io.modelcontextprotocol/logLevel": "trace"}}
      """
    Then the HTTP status is 400
    And the answer is the error "-32022"

  Scenario: An initialize is always of the older protocol, whatever its _meta says
    Given the spec server on HTTP
    And the modern HTTP client
    When the modern HTTP client sends:
      """
      {"call": "initialize",
       "params": {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "c", "version": "1"}}}
      """
    Then the HTTP status is 200
    And the HTTP answer has a session id and came as "application/json"

  Scenario: A live registry tells modern clients not to keep its lists
    Given the spec server on HTTP with:
      | setting | value |
      | live    | 1     |
    And the modern HTTP client
    When the modern HTTP client asks "server/discover"
    Then the result is:
      """
      {"supportedVersions": ["2026-07-28"], "capabilities": {"tools": {}, "logging": {}}, "instructions": "Use echo to test.",
       "resultType": "complete", "ttlMs": 0, "cacheScope": "private",
       "_meta": {"io.modelcontextprotocol/serverInfo": {"name": "spec-server", "version": "1.0.0"}}}
      """

  Scenario Outline: A method that the modern era does not serve is 404
    Given the spec server on HTTP
    And the modern HTTP client
    When the modern HTTP client asks "<method>"
    Then the HTTP status is 404
    And the answer is the error "-32601"

    Examples:
      | method         |
      | ping           |
      | resources/list |

  Scenario Outline: A modern request gets log messages only at the level its _meta asks for
    Given the spec server on HTTP
    And the modern HTTP client
    When the modern HTTP client asks "tools/call" with the _meta "io.modelcontextprotocol/logLevel" set to "<level>", with:
      """
      {"name": "count", "arguments": {"n": 2}}
      """
    Then the HTTP status is 200
    And the answer is a result
    And the answer came with <notes> notifications

    Examples:
      | level   | notes |
      | -       | 0     |
      | info    | 2     |
      | debug   | 4     |

  Scenario: A dual-era client stays modern, after it learns the versions that are spoken
    Given the spec server on HTTP
    And the modern HTTP client
    When the dual-era HTTP client asks "tools/call" at the version "2099-01-01" with:
      """
      {"name": "echo", "arguments": {"text": "hello"}}
      """
    Then the era is "modern"
    And the HTTP status is 200
    And the answer is a result

  Scenario: A dual-era client falls back to initialize on a server that speaks only the legacy versions
    Given an HTTP server
    And the modern HTTP client of the HTTP server
    When the dual-era HTTP client asks "tools/call" at the version "2026-07-28" with:
      """
      {"name": "echo", "arguments": {"text": "hello"}}
      """
    Then the era is "legacy"
    And the HTTP status is 200
    And the result is:
      """
      {"content": [{"type": "text", "text": "hello"}], "isError": false}
      """
