"""An MCP client on stdio for the specs, written from the protocol with the standard library only.

Usage: python3 stdio_client.py COMMAND ARGS... It starts the server COMMAND, sends `initialize` (asking for
PEER_VERSION, default 2025-11-25) and `notifications/initialized`, and prints the answer to `initialize`; with
PEER_SKIP_INIT=1 it sends neither and prints {"skipped": true}. With PEER_STDERR, the stderr of the server goes to that
file.

Then each line on its stdin is one step, and it prints one line for it:
- `{"method": M, "params": P}` is a request: it gets the next id, and the answer with that id is printed, with the
  notifications that came before it as `notes` when the step has `"notes": true`;
- `{"send": MESSAGE}` sends MESSAGE and prints {"sent": true}, without waiting for anything;
- `{"drain": MS}` prints {"notes": [...]}: the notifications that came during requests without `notes`, then every
  message the server sends in MS milliseconds; it is the last step,
  since its reader goes on;
- `RAW TEXT` sends TEXT as it is, and the next line of the server is printed.

Every line of the server must be one JSON-RPC 2.0 message, and an answer must carry the id of its request; else the
client prints {"broken": WHY} and exits 1.
"""

import json
import os
import subprocess
import sys
import threading
import time


PENDING = []


def broken(why):
    print(json.dumps({"broken": why}), flush=True)
    sys.exit(1)


def read_message(server):
    line = server.stdout.readline()
    if not line:
        broken("the server closed its output")
    try:
        message = json.loads(line)
    except ValueError:
        broken(f"not JSON: {line!r}")
    if not isinstance(message, dict) or message.get("jsonrpc") != "2.0":
        broken(f"not a JSON-RPC 2.0 message: {line!r}")
    return message


def send(server, message):
    server.stdin.write(json.dumps(message) + "\n")
    server.stdin.flush()


def request(server, request_id, method, params, notes=None):
    message = {"jsonrpc": "2.0", "id": request_id, "method": method}
    if params is not None:
        message["params"] = params
    send(server, message)
    while True:
        answer = read_message(server)
        if "method" in answer:
            (PENDING if notes is None else notes).append(answer)
            continue
        if notes is not None:
            answer["notes"] = notes
        if answer.get("id") != request_id:
            broken(f"an answer to {answer.get('id')!r}, not to {request_id}")
        if ("result" in answer) == ("error" in answer):
            broken("an answer needs one of result and error")
        return answer


def drain(server, seconds):
    messages = PENDING

    def read_all():
        while True:
            messages.append(read_message(server))

    threading.Thread(target=read_all, daemon=True).start()
    time.sleep(seconds)
    return list(messages)


def main():
    stderr_path = os.environ.get("PEER_STDERR")
    stderr = open(stderr_path, "w", encoding="utf-8") if stderr_path else None
    server = subprocess.Popen(sys.argv[1:], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=stderr, text=True)
    next_id = 1
    if os.environ.get("PEER_SKIP_INIT") == "1":
        print(json.dumps({"skipped": True}), flush=True)
    else:
        hello = {
            "protocolVersion": os.environ.get("PEER_VERSION", "2025-11-25"),
            "capabilities": {},
            "clientInfo": {"name": "stdio-client", "version": "1"},
        }
        print(json.dumps(request(server, next_id, "initialize", hello)), flush=True)
        next_id += 1
        send(server, {"jsonrpc": "2.0", "method": "notifications/initialized"})
    for line in sys.stdin:
        line = line.rstrip("\n")
        if line.startswith("RAW "):
            server.stdin.write(line[4:] + "\n")
            server.stdin.flush()
            print(json.dumps(read_message(server)), flush=True)
            continue
        step = json.loads(line)
        if "send" in step:
            send(server, step["send"])
            print(json.dumps({"sent": True}), flush=True)
            continue
        if "drain" in step:
            print(json.dumps({"notes": drain(server, step["drain"] / 1000)}), flush=True)
            continue
        notes = [] if step.get("notes") else None
        print(json.dumps(request(server, next_id, step["method"], step.get("params"), notes)), flush=True)
        next_id += 1
    server.stdin.close()
    server.wait()


if __name__ == "__main__":
    main()
