Feature: A server on stdio
  The server of fixtures/server.agc is declared with the package and served with `serve_stdio`. Its client is
  fixtures/stdio_client.py, written from the protocol in Python, which shares nothing with the package and checks that
  every line is a JSON-RPC 2.0 message with the id of its request; and the client of the package, end to end.

  Scenario: The server agrees on the version the client asks for, and says what it offers
    Given the Python client of the spec server, asking for the version "2025-06-18"
    Then the welcome is:
      """
      {"protocolVersion": "2025-06-18", "capabilities": {"logging": {}, "tools": {}, "resources": {}, "prompts": {}},
       "serverInfo": {"name": "spec-server", "version": "1.0.0", "description": "The server of the specs."},
       "instructions": "Use echo to test."}
      """

  Scenario: A version the server does not speak gets its newest
    Given the Python client of the spec server, asking for the version "2024-11-05"
    Then the server agreed on the version "2025-11-25"

  Scenario: Before initialize only ping is served
    Given the Python client of the spec server, without initialize
    When the client asks "ping"
    Then the result is:
      """
      {}
      """
    When the client asks "tools/list"
    Then the answer is the error "-32600"

  Scenario: The tools are listed in pages, and a cursor that is not one is refused
    Given the Python client of the spec server, with pages of 3
    When the client asks "tools/list"
    Then the names in the result are "echo, add, fail"
    When the client asks for the next page of "tools/list"
    Then the names in the result are "shout, count, wait"
    And the result has no next cursor
    When the client asks "tools/list" with:
      """
      {"cursor": "nine"}
      """
    Then the answer is the error "-32602"
    When the client asks "tools/list" with:
      """
      {"cursor": 3}
      """
    Then the answer is the error "-32602"

  Scenario: A tool gives text, JSON, or a failure that a model can read
    Given the Python client of the spec server
    When the client asks "tools/call" with:
      """
      {"name": "add", "arguments": {"a": 2, "b": 3}}
      """
    Then the result is:
      """
      {"content": [{"type": "text", "text": "{\"sum\":5}"}], "structuredContent": {"sum": 5}, "isError": false}
      """
    When the client asks "tools/call" with:
      """
      {"name": "fail", "arguments": {}}
      """
    Then the result is:
      """
      {"content": [{"type": "text", "text": "the disk is full"}], "isError": true}
      """
    When the client asks "tools/call" with:
      """
      {"name": "add", "arguments": {"a": "two"}}
      """
    Then the result is a tool failure that starts with "invalid arguments for add"
    When the client asks "tools/call" with:
      """
      {"name": "nope", "arguments": {}}
      """
    Then the answer is the error "-32602"

  Scenario: A tool that logs writes to stderr, and stdout keeps only messages
    Given the Python client of the spec server, keeping its stderr
    When the client asks "tools/call" with:
      """
      {"name": "shout", "arguments": {"text": "hi"}}
      """
    Then the result is:
      """
      {"content": [{"type": "text", "text": "HI"}], "isError": false}
      """
    And the server wrote "shouting hi" to stderr

  Scenario: A tool tells its progress and logs at the level the client asked for
    Given the Python client of the spec server
    When the client asks "tools/call" keeping the notifications, with:
      """
      {"name": "count", "arguments": {"n": 2}, "_meta": {"progressToken": "t1"}}
      """
    Then the result is:
      """
      {"content": [{"type": "text", "text": "counted 2"}], "isError": false}
      """
    And the notifications are:
      """
      [{"jsonrpc": "2.0", "method": "notifications/progress",
        "params": {"progressToken": "t1", "progress": 1.0, "total": 2.0, "message": "step 1"}},
       {"jsonrpc": "2.0", "method": "notifications/message", "params": {"level": "info", "data": "step 1"}},
       {"jsonrpc": "2.0", "method": "notifications/progress",
        "params": {"progressToken": "t1", "progress": 2.0, "total": 2.0, "message": "step 2"}},
       {"jsonrpc": "2.0", "method": "notifications/message", "params": {"level": "info", "data": "step 2"}}]
      """
    When the client asks "logging/setLevel" with:
      """
      {"level": "debug"}
      """
    And the client asks "tools/call" keeping the notifications, with:
      """
      {"name": "count", "arguments": {"n": 1}}
      """
    Then the notifications are:
      """
      [{"jsonrpc": "2.0", "method": "notifications/message", "params": {"level": "info", "data": "step 1"}},
       {"jsonrpc": "2.0", "method": "notifications/message",
        "params": {"level": "debug", "data": "detail 1", "logger": "count"}}]
      """
    When the client asks "logging/setLevel" with:
      """
      {"level": "loud"}
      """
    Then the answer is the error "-32602"

  Scenario: A tool knows who calls it: the identity that serve_stdio was given
    Given the Python client of the spec server, with the identity "ana"
    When the client asks "tools/call" with:
      """
      {"name": "whoami", "arguments": {}}
      """
    Then the result is:
      """
      {"content": [{"type": "text", "text": "ana"}], "isError": false}
      """

  Scenario: A live registry changes while it is served, and the client is told
    Given the Python client of the spec server, with a live registry
    Then the welcome says the tools may change
    When the client asks "tools/call" with:
      """
      {"name": "grow", "arguments": {}}
      """
    And the client asks "tools/list"
    Then the names in the result are "echo, add, fail, shout, count, wait, grow, extra"
    When the client asks "tools/call" with:
      """
      {"name": "grow", "arguments": {}}
      """
    And the client asks "tools/list"
    Then the names in the result are "echo, add, fail, shout, count, wait, grow"
    When the client reads for 300 ms
    Then the notifications are:
      """
      [{"jsonrpc": "2.0", "method": "notifications/tools/list_changed"},
       {"jsonrpc": "2.0", "method": "notifications/tools/list_changed"}]
      """

  Scenario: A handler that crashes is an internal error, and the server goes on
    Given the Python client of the spec server, keeping its stderr
    When the client asks "tools/call" with:
      """
      {"name": "count", "arguments": {"n": -1}}
      """
    Then the answer is the error "-32603"
    And the server wrote "mcp: the handler of tools/call failed" to stderr
    When the client asks "ping"
    Then the result is:
      """
      {}
      """

  Scenario: A cancelled request stops, and gets no answer
    Given the Python client of the spec server
    When the client sends, without waiting:
      """
      {"jsonrpc": "2.0", "id": 99, "method": "tools/call", "params": {"name": "wait", "arguments": {}}}
      """
    And the client sends, without waiting:
      """
      {"jsonrpc": "2.0", "method": "notifications/cancelled", "params": {"requestId": 99, "reason": "no longer needed"}}
      """
    And the client reads for 1000 ms
    Then the notifications are:
      """
      [{"jsonrpc": "2.0", "method": "notifications/message", "params": {"level": "info", "data": "waiting"}},
       {"jsonrpc": "2.0", "method": "notifications/message", "params": {"level": "warning", "data": "stopped"}}]
      """

  Scenario: Resources are listed and read, as text or as base64
    Given the Python client of the spec server
    When the client asks "resources/list"
    Then the names in the result are "readme, logo, broken"
    When the client asks "resources/read" with:
      """
      {"uri": "note://readme"}
      """
    Then the result is:
      """
      {"contents": [{"uri": "note://readme", "mimeType": "text/plain", "text": "Read me first."}]}
      """
    When the client asks "resources/read" with:
      """
      {"uri": "note://logo"}
      """
    Then the result is:
      """
      {"contents": [{"uri": "note://logo", "mimeType": "image/png", "blob": "iVBORw=="}]}
      """
    When the client asks "resources/read" with:
      """
      {"uri": "note://missing"}
      """
    Then the answer is the error "-32002"
    When the client asks "resources/read" with:
      """
      {"uri": "note://broken"}
      """
    Then the answer is the error "-32603"

  Scenario Outline: A resource template is listed, and reads the URIs that match it
    Given the Python client of the spec server
    When the client asks "resources/templates/list"
    Then the names in the result are "day"
    When the client asks "resources/read" with:
      """
      {"uri": "<uri>"}
      """
    Then the read gives "<text>"

    Examples:
      | uri                                | text           |
      | note://days/monday/morning.txt     | monday morning |
      | note://days/mon-1/x.txt            | mon-1 x        |
      | note://days/monday/morning.txt.bak | -32002         |
      | note://days/monday.txt             | -32002         |
      | note://days/a/b/c.txt              | -32002         |
      | note://days//morning.txt           | -32002         |
      | note://day/monday/morning.txt      | -32002         |
      | note://days/%41b/c%20d.txt         | Ab c d         |
      | note://days/a%2Fb/c.txt            | -32002         |
      | note://days/../c.txt               | -32002         |
      | note://days/a?x/c.txt              | -32002         |

  Scenario: Prompts are listed and got with their arguments
    Given the Python client of the spec server
    When the client asks "prompts/list"
    Then the result is:
      """
      {"prompts": [
        {"name": "greet", "description": "A greeting.", "arguments": [
          {"name": "name", "required": true}, {"name": "tone", "description": "warm or dry", "required": false}]},
        {"name": "broken", "arguments": []}]}
      """
    When the client asks "prompts/get" with:
      """
      {"name": "greet", "arguments": {"name": "Ana", "tone": "dry"}}
      """
    Then the result is:
      """
      {"description": "A greeting.",
       "messages": [{"role": "user", "content": {"type": "text", "text": "Greet Ana in a dry tone."}}]}
      """
    When the client asks "prompts/get" with:
      """
      {"name": "greet", "arguments": {}}
      """
    Then the answer is the error "-32602"
    When the client asks "prompts/get" with:
      """
      {"name": "broken"}
      """
    Then the answer is the error "-32603"

  Scenario: Lines that are no message, and unknown methods, get their error codes
    Given the Python client of the spec server
    When the client sends the line:
      """
      not json
      """
    Then the answer is the error "-32700"
    When the client sends the line:
      """
      {"jsonrpc": "2.0", "id": 9}
      """
    Then the answer is the error "-32600"
    And the answer has the id 9
    When the client asks "sampling/createMessage"
    Then the answer is the error "-32601"
    When the client asks "initialize"
    Then the answer is the error "-32600"

  Scenario: The client of the package uses the server of the package
    Given a stdio server running the spec server
    When I list the tools
    Then the tools are "echo, add, fail, shout, count, wait"
    When I call "echo" with "hello"
    Then the call gives "hello"
    When I call "fail"
    Then the call gives the tool error "the disk is full"
