"""An MCP server on stdio for the specs, written from the protocol with the standard library only.

Usage: python3 stdio_peer.py. It reads one JSON-RPC message per line on stdin and writes its answers on stdout.

`initialize` is answered with PEER_VERSION (default 2025-06-18). The tools: `echo` (the `text` argument), `fail` (a
tool error), `greeting` (the variable PEER_GREETING), `image` (an image part), `cwd` (its folder), `grandchild`
(starts a `sleep` that outlives this server and gives its pid), `broken` (an answer with no `"jsonrpc"`), `crash`
(exits) and `hang` (never answers, and goes on reading); `work`, not listed, tells its progress (when the call
gives a `progressToken`), a log line and that the tools changed, then answers `done`. Any other name gets the error
-32602. `tools/list` comes in two pages, the first after two requests of the server (`ping` and
`sampling/createMessage`), a notification and a line that is no JSON.

Each start adds a line to the file PEER_STARTS, and each line the client sends goes to PEER_SEEN, when they are set.
PEER_MODE: `loop` gives the same next cursor for ever, `endless` a new one each time, `shuffle` answers a call
first with another id, and `refuse` answers `initialize` with the error -32602.
"""

import json
import os
import subprocess
import sys
import time

TOOLS = ["echo", "fail", "greeting", "image", "grandchild", "crash", "hang", "cwd"]
MODE = os.environ.get("PEER_MODE", "")


def append(variable, line):
    path = os.environ.get(variable)
    if path:
        with open(path, "a", encoding="utf-8") as file:
            file.write(line + "\n")


def send(message):
    sys.stdout.write(json.dumps(message) + "\n")
    sys.stdout.flush()


def answer(request_id, result):
    send({"jsonrpc": "2.0", "id": request_id, "result": result})


def text_part(text):
    return {"type": "text", "text": text}


def content(parts, is_error=False):
    return {"content": parts, "isError": is_error}


def tool(name):
    schema = {"type": "object", "properties": {"text": {"type": "string"}}}
    return {"name": name, "description": f"The {name} tool.", "inputSchema": schema}


def initialize(request_id):
    if MODE == "refuse":
        error = {"code": -32602, "message": "Unsupported protocol version"}
        return send({"jsonrpc": "2.0", "id": request_id, "error": error})
    version = os.environ.get("PEER_VERSION", "2025-06-18")
    answer(request_id, {
        "protocolVersion": version,
        "capabilities": {"tools": {}},
        "serverInfo": {"name": "stdio-peer", "version": "1"},
    })


def list_tools(request_id, params):
    cursor = params.get("cursor", "")
    if MODE == "endless":
        answer(request_id, {"tools": [tool("echo")], "nextCursor": f"c{len(cursor)}-{time.monotonic_ns()}"})
    elif MODE == "loop":
        answer(request_id, {"tools": [tool("echo")], "nextCursor": "same"})
    elif cursor == "page2":
        answer(request_id, {"tools": [tool(name) for name in TOOLS[3:]]})
    else:
        send({"jsonrpc": "2.0", "id": "srv-1", "method": "ping"})
        send({"jsonrpc": "2.0", "id": "srv-2", "method": "sampling/createMessage", "params": {}})
        send({"jsonrpc": "2.0", "method": "notifications/message", "params": {"level": "info", "data": "hi"}})
        sys.stdout.write("not json\n")
        answer(request_id, {"tools": [tool(name) for name in TOOLS[:3]], "nextCursor": "page2"})


def call_tool(request_id, params):
    name = params.get("name", "")
    arguments = params.get("arguments", {})
    if MODE == "shuffle":
        answer(request_id + 1000, content([text_part("not yours")]))
    if name == "echo":
        answer(request_id, content([text_part(arguments.get("text", ""))]))
    elif name == "fail":
        answer(request_id, content([text_part("it failed")], True))
    elif name == "greeting":
        answer(request_id, content([text_part(os.environ.get("PEER_GREETING", ""))]))
    elif name == "image":
        image = {"type": "image", "mimeType": "image/png", "data": "AA=="}
        answer(request_id, content([text_part("a picture:"), image]))
    elif name == "cwd":
        answer(request_id, content([text_part(os.getcwd())]))
    elif name == "grandchild":
        child = subprocess.Popen(["sleep", "300"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                 stderr=subprocess.DEVNULL)
        answer(request_id, content([text_part(str(child.pid))]))
    elif name == "broken":
        send({"id": request_id, "result": content([text_part("no version")])})
    elif name == "crash":
        os._exit(1)
    elif name == "hang":
        pass
    elif name == "work":
        token = params.get("_meta", {}).get("progressToken")
        if token is not None:
            progress = {"progressToken": token, "progress": 1, "total": 2, "message": "half way"}
            send({"jsonrpc": "2.0", "method": "notifications/progress", "params": progress})
            other = dict(progress, progressToken=f"other-{token}")
            send({"jsonrpc": "2.0", "method": "notifications/progress", "params": other})
        log = {"level": "info", "logger": "peer", "data": "working"}
        send({"jsonrpc": "2.0", "method": "notifications/message", "params": log})
        send({"jsonrpc": "2.0", "method": "notifications/tools/list_changed"})
        answer(request_id, content([text_part("done")]))
    else:
        error = {"code": -32602, "message": f"unknown tool {name}"}
        send({"jsonrpc": "2.0", "id": request_id, "error": error})


def main():
    append("PEER_STARTS", "start")
    for line in sys.stdin:
        line = line.rstrip("\n")
        append("PEER_SEEN", line)
        message = json.loads(line)
        method = message.get("method")
        params = message.get("params", {})
        if method == "initialize":
            initialize(message["id"])
        elif method == "tools/list":
            list_tools(message["id"], params)
        elif method == "tools/call":
            call_tool(message["id"], params)


if __name__ == "__main__":
    main()
