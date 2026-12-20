#!/usr/bin/env python3
"""wellspring: the dependency the apprentice draws on.

Revision: 1
Updated:  2026-10

Answers GET /health with 200 "wellspring-ok" on 127.0.0.1. Stopping it is
fault F4: the apprentice keeps running and its health check fails.

Standard library only. Loopback only.

Exit statuses: 0 stopped cleanly, 2 bad arguments, 5 port already in use.
"""

import argparse
import errno
import http.server
import signal
import sys

LOOPBACK = "127.0.0.1"


def log(message):
    print("wellspring: " + message, flush=True)


class Handler(http.server.BaseHTTPRequestHandler):
    server_version = "wellspring/1"

    def do_GET(self):  # noqa: N802 (name fixed by http.server)
        if self.path == "/health":
            status, body = 200, "wellspring-ok"
        else:
            status, body = 404, "not found"
        data = (body + "\n").encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, format, *arguments):  # noqa: A002 (signature fixed)
        return


def main(argv=None):
    parser = argparse.ArgumentParser(description="Systemd Fault Lab dependency")
    parser.add_argument("--port", type=int, required=True)
    arguments = parser.parse_args(argv)
    if arguments.port < 1024 or arguments.port > 65535:
        log("refusing to start: port outside 1024 to 65535")
        return 2

    try:
        server = http.server.HTTPServer((LOOPBACK, arguments.port), Handler)
    except OSError as error:
        if error.errno == errno.EADDRINUSE:
            log("refusing to start: port " + str(arguments.port) + " is already in use")
            return 5
        raise

    def stop(signal_number, frame):
        log("stopping on signal " + str(signal_number))
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, stop)
    log("listening on " + LOOPBACK + ":" + str(arguments.port))
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    log("stopped")
    return 0


if __name__ == "__main__":
    sys.exit(main())
