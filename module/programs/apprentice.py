#!/usr/bin/env python3
"""apprentice: the lab service for the Systemd Fault Lab.

Revision: 3
Updated:  2026-12

A deliberately small HTTP service. It reads one configuration file, checks
each value it uses before it listens (other keys in the file are ignored), and reports healthy only when its
configuration is valid and its dependency (the wellspring) answers.

Standard library only. Loopback only. No real data.

Exit statuses (the unit file's RestartPreventExitStatus lists 2 to 5, so
systemd does not retry a configuration error):
  0  stopped cleanly
  2  a configuration value is invalid
  3  the configuration file exists but cannot be read
  4  the configuration file does not exist
  5  the port is already in use

Precedence: an APPRENTICE_PORT environment variable overrides the file.
That is intentional. It is how a systemd drop-in can change the port while
the file on disk still looks right (fault F5).
"""

import argparse
import errno
import http.server
import os
import signal
import sys
import urllib.error
import urllib.request

LOOPBACK = "127.0.0.1"
VALID_MODES = ("steady",)
REQUIRED_KEYS = ("APPRENTICE_MODE", "APPRENTICE_PORT", "WELLSPRING_PORT")
EXIT_CONFIGURATION_INVALID = 2
EXIT_CONFIGURATION_UNREADABLE = 3
EXIT_CONFIGURATION_MISSING = 4
EXIT_PORT_IN_USE = 5


def log(message):
    """One line per decision. The journal captures stdout."""
    print("apprentice: " + message, flush=True)


class ConfigurationError(Exception):
    """A configuration problem, carrying the exit status it maps to."""

    def __init__(self, message, exit_status):
        super().__init__(message)
        self.exit_status = exit_status


def read_configuration(path):
    """Return the KEY=VALUE pairs in the file, or raise ConfigurationError.

    Blank lines and lines starting with # are ignored. Values are never
    logged, only key names, so the journal carries the fault class and not
    the file's contents.
    """
    try:
        with open(path, encoding="utf-8") as handle:
            lines = handle.read().splitlines()
    except FileNotFoundError:
        raise ConfigurationError("configuration file not found: " + path, EXIT_CONFIGURATION_MISSING)
    except PermissionError:
        raise ConfigurationError(
            "configuration file not readable (permission denied): " + path,
            EXIT_CONFIGURATION_UNREADABLE,
        )
    except IsADirectoryError:
        raise ConfigurationError(
            "configuration path is a directory, not a file: " + path,
            EXIT_CONFIGURATION_UNREADABLE,
        )
    except UnicodeDecodeError:
        # Bytes that are not UTF-8 are a bad file, not a crash: exit 2,
        # which systemd does not retry, rather than exit 1, which it does.
        raise ConfigurationError("configuration file is not UTF-8 text: " + path, EXIT_CONFIGURATION_INVALID)

    values = {}
    for number, line in enumerate(lines, start=1):
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if "=" not in stripped:
            raise ConfigurationError(
                "configuration line " + str(number) + " has no '='", EXIT_CONFIGURATION_INVALID
            )
        key, value = stripped.split("=", 1)
        values[key.strip()] = value.strip()
    return values


def parse_port(name, text):
    """Return text as a port number from 1024 to 65535, or raise ConfigurationError."""
    # ASCII digits only, at most five: str.isdigit() also accepts digits
    # int() rejects (a superscript two, for one), and a ValueError here
    # would exit 1, which systemd retries, instead of 2, which it does not.
    if not (text.isascii() and text.isdigit() and len(text) <= 5):
        raise ConfigurationError(name + " is not a number", EXIT_CONFIGURATION_INVALID)
    port = int(text)
    if port < 1024 or port > 65535:
        raise ConfigurationError(name + " is outside 1024 to 65535", EXIT_CONFIGURATION_INVALID)
    return port


def validate(values, environment):
    """Return (mode, port, wellspring_port), or raise ConfigurationError."""
    for key in REQUIRED_KEYS:
        if key not in values or values[key] == "":
            raise ConfigurationError("required key missing: " + key, EXIT_CONFIGURATION_INVALID)

    mode = values["APPRENTICE_MODE"]
    if mode not in VALID_MODES:
        raise ConfigurationError(
            "APPRENTICE_MODE is not one of: " + ", ".join(VALID_MODES),
            EXIT_CONFIGURATION_INVALID,
        )

    port_text = values["APPRENTICE_PORT"]
    if environment.get("APPRENTICE_PORT", "") != "":
        port_text = environment["APPRENTICE_PORT"]
        log("APPRENTICE_PORT taken from the environment, not the configuration file")

    port = parse_port("APPRENTICE_PORT", port_text)
    wellspring_port = parse_port("WELLSPRING_PORT", values["WELLSPRING_PORT"])
    if port == wellspring_port:
        raise ConfigurationError(
            "APPRENTICE_PORT and WELLSPRING_PORT are the same", EXIT_CONFIGURATION_INVALID
        )
    return mode, port, wellspring_port


def wellspring_answers(wellspring_port, timeout_seconds=1.0):
    """Return (True, '') if the wellspring's /health returns 200, else (False, reason)."""
    url = "http://" + LOOPBACK + ":" + str(wellspring_port) + "/health"
    try:
        with urllib.request.urlopen(url, timeout=timeout_seconds) as response:
            if response.status == 200:
                return True, ""
            return False, "wellspring returned HTTP " + str(response.status)
    except urllib.error.HTTPError as error:
        return False, "wellspring returned HTTP " + str(error.code)
    except (urllib.error.URLError, OSError) as error:
        reason = getattr(error, "reason", error)
        return False, "wellspring unreachable (" + str(reason) + ")"


def make_handler(wellspring_port):
    """Build the request handler bound to one wellspring port."""

    class Handler(http.server.BaseHTTPRequestHandler):
        server_version = "apprentice/1"
        last_health = None

        def send_text(self, status, body):
            data = (body + "\n").encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):  # noqa: N802 (name fixed by http.server)
            if self.path == "/health":
                healthy, reason = wellspring_answers(wellspring_port)
                state = "healthy" if healthy else "unhealthy: " + reason
                # Log changes of health, not every probe, so a probe loop
                # does not bury the journal.
                if state != Handler.last_health:
                    log("health is now " + state)
                    Handler.last_health = state
                if healthy:
                    self.send_text(200, "apprentice-ok")
                else:
                    self.send_text(503, "apprentice-unhealthy: " + reason)
            elif self.path == "/":
                self.send_text(200, "apprentice: lab service; see /health")
            else:
                self.send_text(404, "not found")

        def log_message(self, format, *arguments):  # noqa: A002 (signature fixed)
            # Request lines are noise in the journal; health changes are logged above.
            return

    return Handler


def main(argv=None):
    parser = argparse.ArgumentParser(description="Systemd Fault Lab service")
    parser.add_argument("--configuration", required=True, help="path to apprentice.environment")
    arguments = parser.parse_args(argv)

    log("starting; configuration " + arguments.configuration)
    try:
        values = read_configuration(arguments.configuration)
        mode, port, wellspring_port = validate(values, os.environ)
    except ConfigurationError as error:
        log("refusing to start: " + str(error))
        return error.exit_status

    handler = make_handler(wellspring_port)
    try:
        server = http.server.HTTPServer((LOOPBACK, port), handler)
    except OSError as error:
        if error.errno == errno.EADDRINUSE:
            log("refusing to start: port " + str(port) + " is already in use")
            return EXIT_PORT_IN_USE
        raise

    def stop(signal_number, frame):
        log("stopping on signal " + str(signal_number))
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, stop)
    log(
        "listening on " + LOOPBACK + ":" + str(port)
        + " mode=" + mode + " wellspring port " + str(wellspring_port)
    )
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
