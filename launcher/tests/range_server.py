#!/usr/bin/env python3
"""Static file server with Range support and fault injection, for launcher tests.

    python3 range_server.py --dir D --port P [--no-range] [--truncate-after N]
        [--stall-after N] [--fail-first K] [--no-length] [--log FILE]
        [--tls-cert PEM --tls-key PEM]

Standard library only. Binds 127.0.0.1 and nothing else. Prints
"READY 127.0.0.1 <port>" when it is listening (--port 0 picks a free port).

  --no-range          ignore Range headers: always 200 with the whole file
  --truncate-after N  per request: drop the connection after N body bytes
  --stall-after N     per request: send N body bytes, then hang (stall tests)
  --fail-first K      answer 503 to the first K requests of each path
  --no-length         send no Content-Length; the body ends when the socket closes
  --log FILE          append the ready line and one line per request:
                      "GET <path> range=<header or -> status=<code>"

A path starting with /redirect/ answers 302 to the rest of the path.
"""
import argparse
import os
import socket
import ssl
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ARGS = None
SEEN = {}
LOCK = threading.Lock()


def log(line):
    print(line, flush=True)
    if ARGS.log:
        with LOCK, open(ARGS.log, "a") as out:
            out.write(line + "\n")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def reply(self, status, headers=(), length=0):
        log("GET %s range=%s status=%d" % (self.path, self.headers.get("Range", "-"), status))
        self.send_response(status)
        for name, value in headers:
            self.send_header(name, value)
        if length is not None:
            self.send_header("Content-Length", str(length))
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True

    def do_GET(self):
        path = self.path.split("?")[0]
        with LOCK:
            SEEN[path] = SEEN.get(path, 0) + 1
            failing = SEEN[path] <= ARGS.fail_first
        if failing:
            return self.reply(503)
        if path.startswith("/redirect/"):
            return self.reply(302, [("Location", path[len("/redirect"):])])
        root = os.path.realpath(ARGS.dir)
        target = os.path.realpath(os.path.join(root, path.lstrip("/")))
        if not target.startswith(root + os.sep) or not os.path.isfile(target):
            return self.reply(404)
        size = os.path.getsize(target)
        start, end, status, headers = 0, size - 1, 200, [("Accept-Ranges", "bytes")]
        spec = self.headers.get("Range", "")
        if spec.startswith("bytes=") and not ARGS.no_range:
            first, _, last = spec[len("bytes="):].partition("-")
            try:
                if first == "":
                    start = max(0, size - int(last))
                else:
                    start = int(first)
                    end = min(int(last), size - 1) if last else size - 1
            except ValueError:
                start = size
            if start >= size or start > end:
                return self.reply(416, [("Content-Range", "bytes */%d" % size)])
            status = 206
            headers.append(("Content-Range", "bytes %d-%d/%d" % (start, end, size)))
        headers.append(("Content-Type", "application/octet-stream"))
        self.reply(status, headers, None if ARGS.no_length else end - start + 1)
        self.send_body(target, start, end - start + 1)

    def send_body(self, target, start, count):
        sent = 0
        with open(target, "rb") as source:
            source.seek(start)
            while sent < count:
                limit = count - sent
                for cut in (ARGS.truncate_after, ARGS.stall_after):
                    if cut >= 0:
                        limit = min(limit, cut - sent)
                if limit <= 0:
                    break
                chunk = source.read(min(65536, limit))
                self.wfile.write(chunk)
                sent += len(chunk)
        self.wfile.flush()
        if sent < count and ARGS.stall_after >= 0:
            time.sleep(3600)
        if sent < count:
            # A dropped connection, as the client sees it: fewer bytes than promised.
            self.connection.shutdown(socket.SHUT_RDWR)


def main():
    global ARGS
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--dir", required=True)
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--no-range", action="store_true")
    parser.add_argument("--truncate-after", type=int, default=-1, metavar="N")
    parser.add_argument("--stall-after", type=int, default=-1, metavar="N")
    parser.add_argument("--fail-first", type=int, default=0, metavar="K")
    parser.add_argument("--no-length", action="store_true")
    parser.add_argument("--log")
    parser.add_argument("--tls-cert")
    parser.add_argument("--tls-key")
    ARGS = parser.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Handler)
    server.daemon_threads = True
    if ARGS.tls_cert:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(ARGS.tls_cert, ARGS.tls_key)
        server.socket = context.wrap_socket(server.socket, server_side=True)
    log("READY 127.0.0.1 %d" % server.server_address[1])
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
