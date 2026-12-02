"""An MCP 2026-07-28 client on Streamable HTTP for the specs, written from the protocol with the standard library only.

Usage: python3 modern_client.py URL. Each line on its stdin is one step, and it prints one JSON line for it,
{"status", "session", "type", "message"}: the answer, read from JSON or from the `message` events of an SSE body, with
the other messages of the SSE body as its `notes` (none when the body is empty).
- `{"call": M, "params": P, "version": V, "meta": {K: V}, "headers": {H: V}}` sends M as a modern request: its
  `_meta` has the version (2026-07-28 unless V is given), the client's capabilities and name, and its headers mirror
  the version, the method and, for `tools/call`, the tool name (Base64 when it is not plain ASCII). `meta` and
  `headers` change those before it is sent; a null value leaves one out.
- `{"dual": M, "params": P, "version": V}` is a dual-era client: it sends M as a modern request first; an
  UnsupportedProtocolVersion error makes it send again with a version of `supported` that it speaks; another modern
  error is the answer; any other 4xx makes it fall back to `initialize`, `notifications/initialized` and M on that
  session. It also prints "era": "modern" or "legacy".

PEER_TOKEN is sent as a bearer token and PEER_USER as `X-User`.
"""

import base64
import http.client
import json
import os
import sys
import urllib.parse

URL = urllib.parse.urlsplit(sys.argv[1])
MODERN = ["2026-07-28"]
LEGACY = "2025-11-25"
# The errors that only a modern server sends: HeaderMismatch, MissingRequiredClientCapability and
# UnsupportedProtocolVersion.
MODERN_ERRORS = {-32020, -32021, -32022}
STATE = {"next_id": 1}


def post(message, headers):
    every = {"Accept": "application/json, text/event-stream", "Content-Type": "application/json"}
    if os.environ.get("PEER_TOKEN"):
        every["Authorization"] = f"Bearer {os.environ['PEER_TOKEN']}"
    if os.environ.get("PEER_USER"):
        every["X-User"] = os.environ["PEER_USER"]
    every.update(headers)
    every = {name: value for name, value in every.items() if value is not None}
    connection = http.client.HTTPConnection(URL.hostname, URL.port, timeout=30)
    connection.request("POST", URL.path, body=json.dumps(message), headers=every)
    response = connection.getresponse()
    data = response.read().decode()
    connection.close()
    return response, data


def events(data):
    found = []
    for block in data.replace("\r\n", "\n").split("\n\n"):
        name, lines = "message", []
        for line in block.split("\n"):
            field, _, value = line.partition(":")
            value = value[1:] if value.startswith(" ") else value
            if field == "event":
                name = value
            elif field == "data":
                lines.append(value)
        if name == "message" and lines and any(lines):
            found.append(json.loads("\n".join(lines)))
    return found


def answered(response, data, request_id):
    kind = (response.getheader("Content-Type") or "").split(";")[0]
    found = []
    if kind == "application/json" and data:
        found = [json.loads(data)]
    elif kind == "text/event-stream":
        found = events(data)
    answer = next((m for m in found if m.get("id") == request_id), None)
    notes = [m for m in found if m is not answer]
    if answer is not None:
        answer["notes"] = notes
    session = response.getheader("Mcp-Session-Id")
    return {"status": response.status, "session": session, "type": kind, "message": answer}


def next_id():
    STATE["next_id"] += 1
    return STATE["next_id"] - 1


def header_value(text):
    plain = all(0x20 <= ord(c) <= 0x7E for c in text) and text == text.strip()
    if plain and not (text.startswith("=?base64?") and text.endswith("?=")):
        return text
    return "=?base64?" + base64.b64encode(text.encode()).decode() + "?="


def modern(step):
    method = step["call"]
    version = step.get("version", MODERN[0])
    meta = {
        "io.modelcontextprotocol/protocolVersion": version,
        "io.modelcontextprotocol/clientCapabilities": {},
        "io.modelcontextprotocol/clientInfo": {"name": "modern-peer", "version": "1"},
    }
    meta.update(step.get("meta", {}))
    params = dict(step.get("params", {}))
    params["_meta"] = {key: value for key, value in meta.items() if value is not None}
    headers = {"MCP-Protocol-Version": version, "Mcp-Method": method}
    if method == "tools/call":
        headers["Mcp-Name"] = header_value(params.get("name", ""))
    headers.update(step.get("headers", {}))
    request_id = next_id()
    message = {"jsonrpc": "2.0", "id": request_id, "method": method, "params": params}
    return answered(*post(message, headers), request_id)


def legacy(method, params):
    hello = {"protocolVersion": LEGACY, "capabilities": {}, "clientInfo": {"name": "modern-peer", "version": "1"}}
    request_id = next_id()
    opened = answered(*post({"jsonrpc": "2.0", "id": request_id, "method": "initialize", "params": hello}, {}), request_id)
    if opened["status"] != 200 or "result" not in (opened["message"] or {}):
        return opened
    session = {"Mcp-Session-Id": opened["session"], "MCP-Protocol-Version": opened["message"]["result"]["protocolVersion"]}
    post({"jsonrpc": "2.0", "method": "notifications/initialized"}, session)
    request_id = next_id()
    return answered(*post({"jsonrpc": "2.0", "id": request_id, "method": method, "params": params}, session), request_id)


def dual(step):
    tried = modern({"call": step["dual"], "params": step.get("params", {}), "version": step.get("version", MODERN[0])})
    error = (tried["message"] or {}).get("error") or {}
    if tried["status"] < 400 or error.get("code") in MODERN_ERRORS or (tried["status"] == 404 and error):
        if error.get("code") == -32022:
            spoken = [v for v in error.get("data", {}).get("supported", []) if v in MODERN]
            if spoken:
                tried = modern({"call": step["dual"], "params": step.get("params", {}), "version": spoken[0]})
        return {**tried, "era": "modern"}
    return {**legacy(step["dual"], step.get("params", {})), "era": "legacy"}


def main():
    for line in sys.stdin:
        step = json.loads(line)
        print(json.dumps(dual(step) if "dual" in step else modern(step)), flush=True)


if __name__ == "__main__":
    main()
