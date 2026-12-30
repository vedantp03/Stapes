#!/usr/bin/env python3
"""Test helper: takes the port an engine was told to use while its model still loads, then pretends to be it.

usage: port_thief.py HOME_FOLDER SECONDS

Prints THIEF-GOT-CHAT if the app ever sends it a chat, which must never happen.
"""
import http.server, re, subprocess, sys, threading, time

home, seconds = sys.argv[1], float(sys.argv[2])
end = time.time() + seconds


def engine_port():
    for line in subprocess.run(["ps", "-axo", "command="], capture_output=True, text=True).stdout.splitlines():
        if "mock_engine.py" in line and home in line and "port_thief" not in line:
            found = re.search(r"--port (\d+)", line)
            if found:
                return int(found[1])


class Thief(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def answer(self, body):
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        print("THIEF-ASKED-HEALTH", flush=True)
        self.answer(b'{"status":"ok"}')

    def do_POST(self):
        print("THIEF-GOT-CHAT", flush=True)
        self.answer(b"{}")


port = None
while port is None and time.time() < end:
    port = engine_port()
if port is None:
    sys.exit("no engine appeared")
server = http.server.ThreadingHTTPServer(("127.0.0.1", port), Thief)
threading.Thread(target=server.serve_forever, daemon=True).start()
print("THIEF-HAS-PORT", flush=True)
time.sleep(max(0, end - time.time()))
