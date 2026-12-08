#!/usr/bin/env python3
"""The owned loopback HTTP fixture the consumer tests (and nothing else) talk to.

    fixture.py <port-file> <log-file>

Binds 127.0.0.1 on a free port, writes the port to <port-file> once it is listening, appends one line to <log-file>
for every request it answers (`<METHOD> <path> <headers...>`), and serves until it is killed. It only ever listens on
the loopback interface and makes no request of its own. Standard library only.

Routes:
  GET  /hello            200, "hello from the neoc-hyper fixture", header x-fixture: neoc-hyper
  POST /echo             201, the body back as "echo:<body>", header x-method: POST
  *    /method           200, the method it was sent, as the body
  GET  /redirect         302 to /hello
  GET  /loop             302 to /loop
  GET  /big              200, 4096 bytes
  GET  /status/<n>       <n>, "status <n>"
  GET  /slow             holds the response for 3 s, then 200 "late"
  GET  /headers          200, the request's headers as lower-case "name: value" lines (so a test can see what was sent)
"""

import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOCK = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    log_file = None

    def log_message(self, *args):  # the access log is the fixture's own file, not stderr
        pass

    def record(self):
        with LOCK, open(self.log_file, "a", encoding="utf-8") as f:
            f.write(f"{self.command} {self.path}\n")

    def reply(self, status, body=b"", headers=None):
        self.send_response(status)
        self.send_header("content-type", "text/plain")
        self.send_header("content-length", str(len(body)))
        for name, value in (headers or {}).items():
            self.send_header(name, value)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def body(self):
        return self.rfile.read(int(self.headers.get("content-length", "0")))

    def route(self):
        self.record()
        data = self.body()
        path = self.path.split("?")[0]
        if path == "/hello":
            self.reply(200, b"hello from the neoc-hyper fixture", {"x-fixture": "neoc-hyper"})
        elif path == "/echo":
            self.reply(201, b"echo:" + data, {"x-method": self.command})
        elif path == "/method":
            self.reply(200, self.command.encode())
        elif path == "/redirect":
            self.reply(302, b"moved", {"location": "/hello"})
        elif path == "/loop":
            self.reply(302, b"moved", {"location": "/loop"})
        elif path == "/big":
            self.reply(200, b"x" * 4096)
        elif path.startswith("/status/"):
            code = int(path.rsplit("/", 1)[1])
            self.reply(code, f"status {code}".encode())
        elif path == "/slow":
            time.sleep(3)
            try:
                self.reply(200, b"late")
            except OSError:
                pass  # the client gave up first, as the test intends
        elif path == "/headers":
            lines = "".join(f"{k.lower()}: {v}\n" for k, v in self.headers.items())
            self.reply(200, lines.encode())
        else:
            self.reply(404, b"not found")

    do_GET = do_POST = do_PUT = do_DELETE = do_PATCH = do_HEAD = do_OPTIONS = route


def main(port_file, log_file):
    Handler.log_file = log_file
    open(log_file, "w").close()
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    server.daemon_threads = True
    with open(port_file + ".tmp", "w") as f:
        f.write(str(server.server_address[1]))
    import os

    os.replace(port_file + ".tmp", port_file)  # the port appears only once the server listens
    server.serve_forever()


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
