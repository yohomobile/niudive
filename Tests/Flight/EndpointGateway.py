"""Loopback gateway for the endpoint and tool-stream regression."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import subprocess
import sys
from threading import Thread


def event(delta, space=" "):
    return f"data:{space}" + json.dumps({"choices": [{"delta": delta}]}) + "\n\n"


class Gateway(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        assert self.headers["Authorization"] == "Bearer local-test-key"
        assert self.headers["Accept"] == "text/event-stream"
        route, path = self.path.strip("/").split("/", 1)
        assert path == "v1/chat/completions"
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        assert request["stream"] is True and request["model"] == "gpt-6.1-sol"
        assert "max_tokens" not in request
        if route == "vision":
            assert request["tools"][0]["function"]["name"] == "tap"
            assert request["messages"][0]["content"][0]["type"] == "image_url"
            body = "".join(
                event({"tool_calls": [{"index": 0, "function": {"arguments": part}}]})
                for part in ('{"x":', "15}")
            )
        else:
            assert request["messages"] == [{"role": "user", "content": "Reply with OK."}]
            body = event({"role": "assistant"}) + event({"content": "OK"}, space="")
        status, mime = 200, "text/event-stream"
        if route == "empty":
            body = "data: [DONE]\n\n"
        elif route == "json":
            body, mime = '{"choices":[{"message":{"content":"OK"}}]}', "application/json"
        elif route == "validation":
            status, body, mime = 400, '{"detail":[{"msg":"Streaming required"}]}', "application/json"
        elif route == "denied":
            status, body, mime = 401, '{"error":{"message":"Bearer local-test-key"}}', "application/json"
        elif route == "sse-error":
            body = 'data: {"error":{"message":"Model currently unavailable"}}\n\n'
        elif mime == "text/event-stream":
            body += "data: [DONE]\n\n"
        data = body.encode()
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("X-Request-ID", "test-request")
        self.end_headers()
        self.wfile.write(data)


with ThreadingHTTPServer(("127.0.0.1", 0), Gateway) as server:
    worker = Thread(target=server.serve_forever, daemon=True)
    worker.start()
    try:
        subprocess.run([sys.argv[1], f"http://127.0.0.1:{server.server_port}"], check=True, timeout=30)
    finally:
        server.shutdown()
