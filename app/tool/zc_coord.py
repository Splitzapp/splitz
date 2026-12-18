#!/usr/bin/env python3
"""Key-value coordinator for the two-device Vizor lane.

Splitz (integration_test/vizor_settle_test.dart) stores `offer`, `code` and
`txid`; Vizor (regtest_mobile_zeconnect_splitz_test.dart, ZC_COORD) reads
them. PUT /<key> stores the body and answers 204; GET /<key> answers 200 with
the body, or 404 while nothing is stored. Memory only.

    tool/zc_coord.py [host:port]     # default 0.0.0.0:8799
"""
import socketserver
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Server(ThreadingHTTPServer):
    """Binds without HTTPServer.server_bind's socket.getfqdn(host), a reverse
    DNS lookup that can block for tens of seconds before the port is known;
    server_name is the bound address."""

    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


STORE: dict[str, bytes] = {}
MAX_BODY = 64 * 1024


class Handler(BaseHTTPRequestHandler):
    def _key(self) -> str | None:
        key = self.path.lstrip("/")
        return key if key.isidentifier() else None

    def do_PUT(self) -> None:
        key = self._key()
        length = self.headers.get("content-length") or ""
        n = int(length) if length.isascii() and length.isdigit() else -1
        if key is None or not 0 < n <= MAX_BODY:
            self.send_error(400)
            return
        STORE[key] = self.rfile.read(n)
        print(f"put {key} ({n} bytes)", flush=True)
        self.send_response(204)
        self.end_headers()

    def do_GET(self) -> None:
        key = self._key()
        if key is None or key not in STORE:
            self.send_error(404)
            return
        body = STORE[key]
        self.send_response(200)
        self.send_header("content-type", "text/plain; charset=utf-8")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args) -> None:
        pass


def main() -> None:
    host, _, port = (sys.argv[1] if len(sys.argv) > 1 else "0.0.0.0:8799").rpartition(":")
    server = Server((host or "0.0.0.0", int(port)), Handler)
    print(f"zc_coord on {host}:{port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
