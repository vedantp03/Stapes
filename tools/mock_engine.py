#!/usr/bin/env python3
"""A stand-in for llama-blood-server, used by Stapes's tests. It is not a model.

It takes the real engine's command line and speaks the same HTTP on 127.0.0.1:

    mock_engine.py MODEL.gguf --port N [--ctx N] [--tail N] [--agents 1] [--no-think]

MODEL.gguf is never opened, so any path works.

Settings come from the environment:

    MOCK_LOAD_MS=300       wait this long before listening, like a model loading
    MOCK_TOKENS=40         reply length, unless the request's max_tokens is smaller
    MOCK_TOKEN_MS=20       wait before each token
    MOCK_THINK=1           send <think> text first
    MOCK_CALLS=JSON        when the request offers tools, ask for these before replying: a list of
                           steps, each a list of [tool name, arguments] that are asked for together
    MOCK_HOST=0.0.0.0      listen there, so that other computers could connect
    MOCK_IGNORE_TERM=1     ignore SIGTERM, to test a forced stop
    MOCK_FAIL=load         print an error and exit 1 instead of listening
    MOCK_FAIL=http400      answer chat requests with status 400 and a JSON error
    MOCK_FAIL=midstream    send half the reply, then an error event
    MOCK_FAIL=drop         send half the reply, then close the connection
"""

import argparse
import http.server
import json
import os
import signal
import socketserver
import sys
import time

FAILURES = ("", "load", "http400", "midstream", "drop")
OPENING = "Stand-in reply from a mock engine, not a real model.".split()
FILLER = "It repeats these words, with a café and a wave 🌊, until the reply is long enough.".split()
THOUGHT = "The stand-in engine is pretending to think.".split()


def log(message):
    print(f"mock_engine: {message}", file=sys.stderr, flush=True)


def number(name, default):
    text = os.environ.get(name) or str(default)
    if not text.isdigit():
        sys.exit(f"mock_engine: error: {name} must be a whole number, not {text!r}")
    return int(text)


def reply_words(count):
    words = list(OPENING)
    while len(words) < count:
        words += FILLER
    return words[:count]


def steps_taken(messages):
    """How many times the model has used tools since the last question. Checks that each call has its result."""
    steps, waiting = 0, []
    for message in messages:
        if message["role"] == "tool":
            if not waiting or message["tool_call_id"] != waiting.pop(0):
                raise ValueError("a tool result without its call")
            continue
        if waiting:
            raise ValueError("a tool call without its result")
        if message["role"] == "user":
            steps = 0
        elif message.get("tool_calls"):
            steps += 1
            waiting = [call["id"] for call in message["tool_calls"]]
            for call in message["tool_calls"]:
                json.loads(call["function"]["arguments"])
    if waiting:
        raise ValueError("a tool call without its result")
    return steps


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    disable_nagle_algorithm = True

    def log_message(self, format, *args):
        log(format % args)

    def host_allowed(self):
        port = self.server.server_address[1]
        return self.headers.get("Host") in (f"127.0.0.1:{port}", f"localhost:{port}")

    def send_json(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def send_error_json(self, status, message):
        # The request body may be unread, so this connection can't carry another request.
        self.close_connection = True
        self.send_json(status, {"error": {"message": message, "type": "invalid_request_error"}})

    def do_GET(self):
        if self.path == "/health":
            self.send_json(200, {"status": "ok"})
        elif self.path == "/v1/models":
            model = {"id": self.server.model_id, "object": "model", "owned_by": "mock_engine"}
            self.send_json(200, {"object": "list", "data": [model]})
        else:
            self.send_error_json(404, f"no such path: {self.path}")

    def do_POST(self):
        if self.path != "/v1/chat/completions":
            return self.send_error_json(404, f"no such path: {self.path}")
        if not self.host_allowed():
            return self.send_error_json(403, "Host must be 127.0.0.1 or localhost with the port")
        if self.headers.get_content_type() != "application/json":
            return self.send_error_json(415, "Content-Type must be application/json")
        try:
            request = json.loads(self.rfile.read(int(self.headers.get("Content-Length", ""))))
            if not request["messages"]:
                raise ValueError("messages is empty")
            limit = int(request.get("max_tokens") or self.server.tokens)
            step = steps_taken(request["messages"])
            calls = self.server.calls[step] if request.get("tools") and step < len(self.server.calls) else []
        except (ValueError, KeyError, TypeError) as problem:
            return self.send_error_json(400, f"bad request body: {problem}")
        if self.server.fail == "http400":
            return self.send_error_json(400, "simulated failure (MOCK_FAIL=http400)")

        count = min(limit, self.server.tokens)
        reason = "length" if limit < self.server.tokens else "stop"
        if request.get("stream"):
            self.stream(count, reason, calls)
        else:
            message = {"role": "assistant", "content": " ".join(reply_words(count))}
            choice = {"index": 0, "message": message, "finish_reason": reason}
            self.send_json(200, self.envelope("chat.completion", [choice], count))

    def envelope(self, kind, choices, tokens=None):
        body = {"id": "chatcmpl-mock", "object": kind, "created": int(time.time())}
        body.update(model=self.server.model_id, choices=choices)
        if tokens is not None:
            body["usage"] = {"prompt_tokens": 1, "completion_tokens": tokens, "total_tokens": tokens + 1}
        return body

    def send_chunk(self, data):
        self.wfile.write(b"%x\r\n%s\r\n" % (len(data), data))

    def send_event(self, body):
        self.send_chunk(b"data: " + json.dumps(body, ensure_ascii=False).encode() + b"\n\n")

    def send_delta(self, delta, reason=None, tokens=None):
        choice = {"index": 0, "delta": delta, "finish_reason": reason}
        self.send_event(self.envelope("chat.completion.chunk", [choice], tokens))

    def send_calls(self, calls):
        for index, (name, arguments) in enumerate(calls):
            function = {"name": name, "arguments": json.dumps(arguments)}
            call = {"index": index, "id": f"call_{time.time_ns()}_{index}", "type": "function", "function": function}
            self.send_delta({"tool_calls": [call]})
        self.send_delta({}, "tool_calls", 10 * len(calls))
        self.send_chunk(b"data: [DONE]\n\n")
        self.send_chunk(b"")
        log(f"asked for {len(calls)} tool calls")

    def stream(self, count, reason, calls=()):
        sent = 0
        try:
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            self.send_delta({"role": "assistant"})
            if self.server.think:
                for word in ["<think>\n", *(w + " " for w in THOUGHT), "\n</think>\n\n"]:
                    time.sleep(self.server.token_seconds)
                    self.send_delta({"content": word})
            if calls:
                return self.send_calls(calls)
            for word in reply_words(count):
                if self.server.fail in ("midstream", "drop") and sent >= count // 2:
                    return self.break_stream()
                time.sleep(self.server.token_seconds)
                self.send_delta({"content": word if sent == 0 else " " + word})
                sent += 1
            self.send_delta({}, reason, count)
            self.send_chunk(b"data: [DONE]\n\n")
            self.send_chunk(b"")
            log(f"sent {sent} tokens")
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True
            log(f"client disconnected after {sent} tokens")

    def break_stream(self):
        self.close_connection = True
        if self.server.fail == "midstream":
            self.send_event({"error": {"message": "simulated failure (MOCK_FAIL=midstream)", "type": "server_error"}})
            self.send_chunk(b"")
        log(f"broke the stream on purpose ({self.server.fail})")


# Not http.server.HTTPServer: it looks up the host's name when it starts, which can take seconds.
class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def main():
    parser = argparse.ArgumentParser(description="Stand-in for llama-blood-server. Not a model.")
    parser.add_argument("model")
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--ctx", type=int)
    parser.add_argument("--tail", type=int)
    parser.add_argument("--agents", type=int)
    parser.add_argument("--no-think", action="store_true")
    args = parser.parse_args()

    fail = os.environ.get("MOCK_FAIL", "")
    if fail not in FAILURES:
        sys.exit(f"mock_engine: error: MOCK_FAIL must be one of {', '.join(FAILURES[1:])}, not {fail!r}")
    if os.environ.get("MOCK_IGNORE_TERM") == "1":
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
    load_seconds = number("MOCK_LOAD_MS", 300) / 1000
    tokens = number("MOCK_TOKENS", 40)
    token_seconds = number("MOCK_TOKEN_MS", 20) / 1000

    log(f"stand-in engine, not a real model; loading {os.path.basename(args.model)}")
    time.sleep(load_seconds)
    if fail == "load":
        sys.exit("mock_engine: error: cannot load the model: simulated failure (MOCK_FAIL=load)")

    try:
        server = Server((os.environ.get("MOCK_HOST") or "127.0.0.1", args.port), Handler)
    except OSError as problem:
        sys.exit(f"mock_engine: error: cannot listen on port {args.port}: {problem.strerror}")
    server.model_id = os.path.basename(args.model)
    server.fail = fail
    server.think = os.environ.get("MOCK_THINK") == "1"
    server.tokens = tokens
    server.calls = json.loads(os.environ.get("MOCK_CALLS") or "[]")
    server.token_seconds = token_seconds
    log(f"listening on 127.0.0.1:{args.port}")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
