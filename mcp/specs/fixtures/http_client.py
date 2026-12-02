"""An MCP client on Streamable HTTP for the specs, written from the protocol with the standard library only.

Usage: python3 http_client.py URL. Each line on its stdin is one step, and it prints one JSON line for it:
- `{"method": M, "params": P}` POSTs a request with the next id and prints {"status", "session", "type", "message"}:
  the answer, read from JSON or from the `message` events of an SSE body, must carry the id of the request; the other
  messages of the SSE body are its `notes`. With `"cancel_after_ms": N` it sends `notifications/cancelled` for the
  request N ms after it, while it waits, and with `"delete_after_ms": N` it ends the session then; with
  `"leave_after_first": 1` it closes the connection after the first SSE event and prints {"status"};
- `{"get": true, "last_event_id": L, "count": N, "during": STEP}` opens the GET stream (after L when given), runs
  STEP once it is open, and prints {"status", "message": {"notes", "ids", "primed"}}: the first N messages and their
  event ids, or those that came before a second without one, and the id of the first event, which has no data;
- `{"notify": M}` POSTs a notification and prints {"status"};
- `{"verb": V, "body": B, "headers": H, "path": P}` sends a raw request (to the path of URL unless P is given) and
  prints {"status", "body", "retry_after"}.

It keeps the `Mcp-Session-Id` that the answer to `initialize` gives, and sends it with the agreed version on every
later request. PEER_TOKEN is sent as a bearer token, PEER_USER as `X-User` and PEER_ORIGIN as the Origin. A broken
answer prints {"broken": WHY} and exits 1.
"""

import http.client
import json
import os
import sys
import threading
import time
import urllib.parse

URL = urllib.parse.urlsplit(sys.argv[1])
STATE = {"session": None, "version": None, "next_id": 1}


def broken(why):
    print(json.dumps({"broken": why}), flush=True)
    sys.exit(1)


def connect(verb, body, headers, path=None):
    every = {"Accept": "application/json, text/event-stream", "Content-Type": "application/json"}
    if os.environ.get("PEER_TOKEN"):
        every["Authorization"] = f"Bearer {os.environ['PEER_TOKEN']}"
    if os.environ.get("PEER_USER"):
        every["X-User"] = os.environ["PEER_USER"]
    if os.environ.get("PEER_ORIGIN"):
        every["Origin"] = os.environ["PEER_ORIGIN"]
    if STATE["version"]:
        every["MCP-Protocol-Version"] = STATE["version"]
    if STATE["session"]:
        every["Mcp-Session-Id"] = STATE["session"]
    every.update(headers)
    connection = http.client.HTTPConnection(URL.hostname, URL.port, timeout=30)
    connection.request(verb, path or URL.path, body=body, headers=every)
    return connection, connection.getresponse()


def send(verb, body, headers, path=None):
    connection, response = connect(verb, body, headers, path)
    data = response.read().decode()
    connection.close()
    return response, data


def events(data):
    messages = []
    for block in data.replace("\r\n", "\n").split("\n\n"):
        name, lines, event_id = "message", [], None
        for line in block.split("\n"):
            field, _, value = line.partition(":")
            value = value[1:] if value.startswith(" ") else value
            if field == "event":
                name = value
            elif field == "data":
                lines.append(value)
            elif field == "id":
                event_id = value
        if lines and name == "message" and any(lines):
            messages.append((event_id, "\n".join(lines)))
    return messages


def request(step):
    request_id = STATE["next_id"]
    STATE["next_id"] += 1
    message = {"jsonrpc": "2.0", "id": request_id, "method": step["method"]}
    if "params" in step:
        message["params"] = step["params"]
    cancel = None
    if "cancel_after_ms" in step or "delete_after_ms" in step:
        note = {"jsonrpc": "2.0", "method": "notifications/cancelled", "params": {"requestId": request_id}}

        def later():
            time.sleep(step.get("cancel_after_ms", step.get("delete_after_ms", 0)) / 1000)
            if "cancel_after_ms" in step:
                send("POST", json.dumps(note), {})
            else:
                send("DELETE", None, {})

        cancel = threading.Thread(target=later)
        cancel.start()
    if "leave_after_first" in step:
        return leave_after_first(message)
    response, data = send("POST", json.dumps(message), {})
    if cancel:
        cancel.join()
    notes = []
    kind = (response.getheader("Content-Type") or "").split(";")[0]
    answer = None
    if kind == "application/json":
        answer = json.loads(data)
    elif kind == "text/event-stream":
        found = [json.loads(text) for _, text in events(data)]
        answer = next((m for m in found if m.get("id") == request_id), None)
        notes = [m for m in found if m is not answer]
        if answer is None and not ("cancel_after_ms" in step or "delete_after_ms" in step):
            broken(f"no answer in the stream: {data!r}")
    if answer is not None and response.status == 200:
        if answer.get("jsonrpc") != "2.0" or answer.get("id") != request_id:
            broken(f"not the answer to {request_id}: {answer!r}")
        if step["method"] == "initialize" and "result" in answer:
            STATE["session"] = response.getheader("Mcp-Session-Id")
            STATE["version"] = answer["result"]["protocolVersion"]
    if answer is not None:
        answer["notes"] = notes
    elif kind == "text/event-stream":
        answer = {"notes": notes}
    session = response.getheader("Mcp-Session-Id")
    return {"status": response.status, "session": session, "type": kind, "message": answer}


def leave_after_first(message):
    headers = {"Accept": "application/json, text/event-stream", "Content-Type": "application/json"}
    headers["MCP-Protocol-Version"] = STATE["version"]
    if STATE["session"]:
        headers["Mcp-Session-Id"] = STATE["session"]
    connection = http.client.HTTPConnection(URL.hostname, URL.port, timeout=30)
    connection.request("POST", URL.path, body=json.dumps(message), headers=headers)
    response = connection.getresponse()
    while response.readline() not in (b"\n", b"\r\n", b""):
        pass
    response.close()
    connection.close()
    return {"status": response.status}


def stream(step):
    headers = {"Accept": "text/event-stream"}
    if "last_event_id" in step:
        headers["Last-Event-ID"] = str(step["last_event_id"])
    connection, response = connect("GET", None, headers)
    connection.sock.settimeout(1)
    if response.status != 200:
        connection.close()
        return {"status": response.status}
    during = []
    if "during" in step:
        thread = threading.Thread(target=lambda: during.append(guarded(step["during"])))
        thread.start()
    block, found, primed = "", [], None
    try:
        while len(found) < step["count"] or primed is None:
            line = response.readline().decode()
            if not line:
                break
            block += line
            if line in ("\n", "\r\n"):
                if primed is None and "\ndata:\n" in "\n" + block:
                    primed = block.split("\n")[0].removeprefix("id: ")
                found += events(block)
                block = ""
    except OSError:
        pass
    response.close()
    connection.close()
    if "during" in step:
        thread.join()
        if "broken" in during[0]:
            broken(during[0]["broken"])
    notes = [json.loads(text) for _, text in found]
    ids = [event_id for event_id, _ in found]
    return {"status": 200, "message": {"notes": notes, "ids": ids, "primed": primed}}


def guarded(step):
    try:
        return run(step)
    except SystemExit:
        return {"broken": "the step during the stream broke"}


def run(step):
    if "get" in step:
        return stream(step)
    if "method" in step:
        return request(step)
    if "notify" in step:
        response, _ = send("POST", json.dumps({"jsonrpc": "2.0", "method": step["notify"]}), {})
        return {"status": response.status}
    response, data = send(step["verb"], step.get("body"), step.get("headers", {}), step.get("path"))
    return {"status": response.status, "body": data, "retry_after": response.getheader("Retry-After", "")}


def main():
    for line in sys.stdin:
        print(json.dumps(run(json.loads(line))), flush=True)


if __name__ == "__main__":
    main()
