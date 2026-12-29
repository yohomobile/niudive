"""A stand-in for TokenQiao on this Mac. It streams the way the real relay does:
steps are numbered by their place in the whole answer, so after a thought the
first one is number 1."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import subprocess
import sys
import time
from threading import Thread

KEY = "local-test-key"
strays = []
STALL = "<stall>"


def event(delta):
    return "data: " + json.dumps({"choices": [{"index": 0, "delta": delta, "finish_reason": None}]}) + "\n\n"


def step(index, name, arguments):
    text = json.dumps(arguments)
    cut = len(text) // 2
    parts = [event({"tool_calls": [{"index": index, "id": f"call-{index}-{name}", "type": "function", "function": {"name": name, "arguments": ""}}]})]
    return "".join(parts + [event({"tool_calls": [{"index": index, "function": {"arguments": part}}]}) for part in (text[:cut], text[cut:])])


def paired(messages):
    """Every step has its result right behind it, or the real one refuses."""
    waiting = []
    for message in messages:
        if message["role"] == "tool":
            assert message["tool_call_id"] == waiting.pop(0), messages
        else:
            assert not waiting, messages
            waiting = [call["id"] for call in message.get("tool_calls", [])]
    assert not waiting, messages


def reply(route, messages):
    results = [m["content"] for m in messages if m["role"] == "tool"]
    said = [m["content"] for m in messages if m["role"] == "user" and isinstance(m["content"], str)]
    if route == "probe":
        return step(1, "tap", {"x": 377, "y": 584})
    if route == "thousandths":
        return step(1, "tap", {"x": 800, "y": 570})
    if route == "wrong":
        return step(1, "tap", {"x": 60, "y": 460})
    if route == "words":
        return event({"content": "I can’t "}) + event({"content": "see it."})
    if route == "empty":
        return ""
    if route == "call":
        if not results:
            return step(1, "tap", {"x": 100, "y": 300}) + step(2, "tap", {"x": 200, "y": 300})
        assert results == ["ok. ", "ok. "], results
        return step(1, "reply", {"text": "Done"})
    if route == "consent":
        if not results:
            return step(2, "confirm", {"question": "Pay 5 dollars?"})
        if len(results) == 1:
            assert "allows" in results[0], results
            return step(1, "tap", {"x": 100, "y": 300})
        return step(1, "reply", {"text": "Paid"})
    if route == "tap-then-nothing":
        return "" if results else step(1, "tap", {"x": 100, "y": 300})
    if route == "resumed":
        now = said[-1]
        if "noise" in now:
            return step(1, "ignore", {})
        if len(said) == 1:
            return step(1, "tap", {"x": 100, "y": 300}) + STALL
        assert "Long job" in now and "ok. " in results, messages
        return step(1, "reply", {"text": "Finished it"})
    if route == "three":
        if "third" in said[-1]:
            assert [w[-5:] for w in said] == ["first", "econd", "third"], said
            return step(1, "reply", {"text": "All three"})
        return step(1, "tap", {"x": 100, "y": 300}) + STALL
    if route == "refused":
        if not results:
            # All in one answer, planned before the owner could say anything.
            return step(1, "confirm", {"question": "Pay 5 dollars?"}) + step(2, "tap", {"x": 100, "y": 300}) + step(3, "press", {"button": "return"})
        assert results[0].startswith("failed. The owner says no") and all(r.startswith("failed. Not done yet") for r in results[1:]), results
        return step(1, "reply", {"text": "Left it"})
    if route == "switched":
        if not results:
            time.sleep(0.6)
            return step(1, "press", {"button": "return"})
        assert "Another app" in results[0], results
        return step(1, "reply", {"text": "Looked again"})
    if route == "replaced":
        if len(said) == 1:
            time.sleep(1.5)
            return step(1, "tap", {"x": 100, "y": 300})
        assert any(m["role"] == "assistant" and "stopped" in m["content"] for m in messages), messages
        return step(1, "reply", {"text": "Second"})
    raise AssertionError(route)


class Gateway(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        strays.append(self.path)
        self.send_error(404)

    def do_POST(self):
        route, path = self.path.strip("/").split("/", 1)
        if route == "elsewhere":
            strays.append(self.path)
        assert self.headers["Authorization"] == "Bearer " + KEY and path == "v1/chat/completions"
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        # TokenQiao refuses or drops other fields.
        assert set(request) == {"model", "stream", "tool_choice", "messages", "tools"}, set(request)
        assert request["stream"] is True and all(tool["type"] == "function" and "name" in tool["function"] for tool in request["tools"])
        pictures = [m for m in request["messages"] if isinstance(m["content"], list)]
        assert len(pictures) == 1 and pictures[0] is request["messages"][-1]
        assert pictures[0]["content"][1]["image_url"]["url"].startswith("data:image/jpeg;base64,")
        paired(request["messages"])
        status, mime, more = 200, "text/event-stream", {}
        if route == "denied":
            status, mime, body = 401, "application/json", json.dumps({"error": {"message": f"Bad key {KEY}, Bearer {KEY}"}})
        elif route == "quoted":
            status, mime, body = 400, "application/json", '{"error":{"message":"Bad input: Send my PIN 4821"}}'
        elif route == "broke":
            status, mime, body = 402, "application/json", '{"error":{"message":"Insufficient balance"}}'
        elif route == "failed":
            body = 'data: {"error":{"message":"Model currently unavailable","code":"server_error"}}\n\ndata: [DONE]\n\n'
        elif route == "plain":
            mime, body = "application/json", '{"error":{"message":"Streaming is off"}}'
        elif route == "moved":
            status, body, more = 307, "", {"Location": "/elsewhere/v1/chat/completions"}
        else:
            body = event({"role": "assistant"}) + reply(route, request["messages"]) + "data: [DONE]\n\n"
        # An answer that is still coming in.
        body, stall, rest = body.partition(STALL)
        data = body.encode()
        self.send_response(status)
        for name, value in {"Content-Type": mime, "Content-Length": str(len(data) + len(rest)), "X-Model-Request-Id": "req_test-1", **more}.items():
            self.send_header(name, value)
        self.end_headers()
        try:
            self.wfile.write(data)
            if stall:
                self.wfile.flush()
                time.sleep(1.5)
                self.wfile.write(rest.encode())
        except (BrokenPipeError, ConnectionResetError):
            pass  # The owner said something new, so the app hung up.


with ThreadingHTTPServer(("127.0.0.1", 0), Gateway) as server:
    Thread(target=server.serve_forever, daemon=True).start()
    try:
        subprocess.run([sys.argv[1], f"http://127.0.0.1:{server.server_port}"], check=True, timeout=60)
    finally:
        server.shutdown()
assert not strays, strays
