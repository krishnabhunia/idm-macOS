"""Deterministic local fixtures for TransferKit. Bind loopback on an ephemeral port."""
import http.server
import pathlib
import re
import sys
import time

folder = pathlib.Path(sys.argv[1])
content = (bytes(range(256)) * 16385)[:4 * 1024 * 1024 + 123]


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        requested = self.headers.get("Range", "")
        condition = self.headers.get("If-Range", "")
        with (folder / "requests.log").open("a") as log:
            log.write(f"{self.path} {requested} {condition}\n")
        try:
            self.serve(requested, condition)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def serve(self, requested, condition):
        if self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", f"http://localhost:{self.server.server_port}/check")
            self.end_headers()
            return
        if self.path == "/check" and ("Authorization" in self.headers or "X-Secret" in self.headers):
            self.send_error(403)
            return
        if self.path == "/expired":
            self.send_error(410)
            return
        if self.path == "/auth":
            if "Authorization" in self.headers:
                self.send_error(403)
            else:
                self.send_response(401)
                self.send_header("WWW-Authenticate", 'Basic realm="fixture"')
                self.end_headers()
            return
        if self.path == "/zero" and requested:
            self.send_error(416)
            return

        data = content
        etag = '"v1"'
        if (folder / "changed").exists() or (self.path == "/mutate" and condition):
            data = bytes([42]) * len(content)
            etag = '"v2"'
        if self.path == "/weak":
            etag = 'W/"v1"'
        if self.path == "/small":
            data = content[:32768]
        if self.path == "/zero":
            data = b""
        if self.path == "/slow":
            time.sleep(0.3)

        match = re.fullmatch(r"bytes=(\d+)-(\d+)", requested)
        if match and self.path not in ("/single", "/unknown") and not (condition and self.path == "/ignored"):

            start, end = map(int, match.groups())
            self.send_response(206)
            if self.path == "/wrong" and condition:
                start += 1
            self.send_header("Content-Range", f"bytes {start}-{end}/{len(data)}")
            data = data[start:end + 1]
        else:
            self.send_response(200)
        if self.path != "/date":
            self.send_header("ETag", etag)
        self.send_header("Last-Modified", "Sun, 06 Nov 1994 08:49:37 GMT")
        if self.path != "/unknown":
            self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.path == "/short" and condition:
            data = data[:8192]
        self.wfile.write(data)


http.server.ThreadingHTTPServer.request_queue_size = 32
with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    print(server.server_port, flush=True)
    server.serve_forever()
