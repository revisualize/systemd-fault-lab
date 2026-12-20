"""Unit tests for apprentice.py and wellspring.py.

Revision: 3
Updated:  2026-12

Run: python3 -m unittest discover -s test -p 'test_*.py'
The HTTP tests use ports 18770 to 18772 on 127.0.0.1.
"""

import importlib.util
import os
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
PROGRAMS = os.path.join(os.path.dirname(HERE), "module", "programs")


def load(name):
    spec = importlib.util.spec_from_file_location(name, os.path.join(PROGRAMS, name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


apprentice = load("apprentice")

GOOD = {"APPRENTICE_MODE": "steady", "APPRENTICE_PORT": "8770", "WELLSPRING_PORT": "8771"}


class ReadConfigTests(unittest.TestCase):
    def write(self, text, mode=0o600):
        handle = tempfile.NamedTemporaryFile("w", delete=False, suffix=".environment")
        handle.write(text)
        handle.close()
        os.chmod(handle.name, mode)
        self.addCleanup(os.remove, handle.name)
        return handle.name

    def test_reads_pairs_and_skips_comments(self):
        path = self.write("# note\n\nAPPRENTICE_MODE=steady\nAPPRENTICE_PORT = 8770\n")
        self.assertEqual(
            apprentice.read_configuration(path),
            {"APPRENTICE_MODE": "steady", "APPRENTICE_PORT": "8770"},
        )

    def test_missing_file_is_exit_4(self):
        with self.assertRaises(apprentice.ConfigurationError) as caught:
            apprentice.read_configuration("/nonexistent/apprentice.environment")
        self.assertEqual(caught.exception.exit_status, 4)

    @unittest.skipIf(os.geteuid() == 0, "root reads files whatever their mode")
    def test_unreadable_file_is_exit_3(self):
        path = self.write("APPRENTICE_MODE=steady\n", mode=0o200)
        with self.assertRaises(apprentice.ConfigurationError) as caught:
            apprentice.read_configuration(path)
        self.assertEqual(caught.exception.exit_status, 3)
        self.assertIn("permission denied", str(caught.exception))

    def test_line_without_equals_is_exit_2(self):
        path = self.write("APPRENTICE_MODE steady\n")
        with self.assertRaises(apprentice.ConfigurationError) as caught:
            apprentice.read_configuration(path)
        self.assertEqual(caught.exception.exit_status, 2)

    def test_bytes_that_are_not_utf8_are_exit_2(self):
        handle = tempfile.NamedTemporaryFile("wb", delete=False, suffix=".environment")
        handle.write(b"APPRENTICE_MODE=steady\n\xff\n")
        handle.close()
        self.addCleanup(os.remove, handle.name)
        with self.assertRaises(apprentice.ConfigurationError) as caught:
            apprentice.read_configuration(handle.name)
        self.assertEqual(caught.exception.exit_status, 2)

    def test_directory_in_place_of_the_file_is_exit_3(self):
        path = tempfile.mkdtemp()
        self.addCleanup(os.rmdir, path)
        with self.assertRaises(apprentice.ConfigurationError) as caught:
            apprentice.read_configuration(path)
        self.assertEqual(caught.exception.exit_status, 3)

    def test_error_never_carries_a_value(self):
        path = self.write("APPRENTICE_MODE=secretvalue\nAPPRENTICE_PORT=8770\nWELLSPRING_PORT=8771\n")
        values = apprentice.read_configuration(path)
        with self.assertRaises(apprentice.ConfigurationError) as caught:
            apprentice.validate(values, {})
        self.assertNotIn("secretvalue", str(caught.exception))


class ValidateTests(unittest.TestCase):
    def check_rejects(self, values, environment=None):
        with self.assertRaises(apprentice.ConfigurationError) as caught:
            apprentice.validate(values, environment or {})
        self.assertEqual(caught.exception.exit_status, 2)
        return str(caught.exception)

    def test_good_configuration(self):
        self.assertEqual(apprentice.validate(GOOD, {}), ("steady", 8770, 8771))

    def test_each_required_key(self):
        for key in GOOD:
            values = dict(GOOD)
            del values[key]
            self.assertIn(key, self.check_rejects(values))

    def test_empty_value_counts_as_missing(self):
        self.check_rejects(dict(GOOD, APPRENTICE_MODE=""))

    def test_invalid_mode(self):
        self.assertIn("APPRENTICE_MODE", self.check_rejects(dict(GOOD, APPRENTICE_MODE="invalid")))

    def test_port_bounds_and_text(self):
        for bad in ("80", "1023", "65536", "eighty", "-1", "8770.0"):
            self.check_rejects(dict(GOOD, APPRENTICE_PORT=bad))

    def test_port_rejects_digits_int_cannot_read(self):
        # "\u00b2".isdigit() is True, but int() refuses it; both must be
        # a configuration error (exit 2), not an uncaught ValueError (exit 1).
        for text in ("\u00b2", "\u0668\u0667\u0667\u0660", "1" * 5000, "008770"):
            with self.assertRaises(apprentice.ConfigurationError) as caught:
                apprentice.parse_port("APPRENTICE_PORT", text)
            self.assertEqual(caught.exception.exit_status, apprentice.EXIT_CONFIGURATION_INVALID)

    def test_same_ports(self):
        self.check_rejects(dict(GOOD, WELLSPRING_PORT="8770"))

    def test_environment_port_overrides_file(self):
        self.assertEqual(apprentice.validate(GOOD, {"APPRENTICE_PORT": "8779"})[1], 8779)

    def test_empty_environment_port_is_ignored(self):
        self.assertEqual(apprentice.validate(GOOD, {"APPRENTICE_PORT": ""})[1], 8770)

    def test_environment_port_is_still_validated(self):
        self.check_rejects(GOOD, {"APPRENTICE_PORT": "22"})


class UnitTemplateTests(unittest.TestCase):
    def test_configuration_errors_are_never_retried(self):
        # A configuration error (exit 2 to 5) cannot be fixed by starting
        # again; the unit must not retry it. The stand-in manager does not
        # model Restart=, so this line is checked here.
        path = os.path.join(os.path.dirname(PROGRAMS), "units", "apprentice.service.template")
        with open(path) as handle:
            lines = [line.strip() for line in handle]
        prevent = [line for line in lines if line.startswith("RestartPreventExitStatus=")]
        self.assertEqual(len(prevent), 1)
        # 203: ExecStart could not be run (fault F3), also never retried.
        self.assertTrue({"2", "3", "4", "5", "203"} <= set(prevent[0].split("=", 1)[1].split()))
        self.assertIn("Restart=on-failure", lines)


def wait_for_port(port, seconds=5.0):
    deadline = time.time() + seconds
    while time.time() < deadline:
        with socket.socket() as probe:
            probe.settimeout(0.2)
            if probe.connect_ex(("127.0.0.1", port)) == 0:
                return True
        time.sleep(0.1)
    return False


def get(port, path="/health"):
    try:
        with urllib.request.urlopen("http://127.0.0.1:" + str(port) + path, timeout=3) as response:
            return response.status, response.read().decode().strip()
    except urllib.error.HTTPError as error:
        return error.code, error.read().decode().strip()


class ServiceTests(unittest.TestCase):
    apprentice_port = 18770
    wellspring_port = 18771

    def start(self, arguments):
        process = subprocess.Popen(
            [sys.executable] + arguments,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
        )
        self.addCleanup(self.stop, process)
        return process

    @staticmethod
    def stop(process):
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
        if process.stdout:
            process.stdout.close()

    def configuration(self):
        handle = tempfile.NamedTemporaryFile("w", delete=False, suffix=".environment")
        handle.write(
            "APPRENTICE_MODE=steady\n"
            "APPRENTICE_PORT=" + str(self.apprentice_port) + "\n"
            "WELLSPRING_PORT=" + str(self.wellspring_port) + "\n"
        )
        handle.close()
        self.addCleanup(os.remove, handle.name)
        return handle.name

    def test_healthy_only_while_wellspring_answers(self):
        wellspring = self.start([os.path.join(PROGRAMS, "wellspring.py"), "--port", str(self.wellspring_port)])
        self.assertTrue(wait_for_port(self.wellspring_port))
        self.start([os.path.join(PROGRAMS, "apprentice.py"), "--configuration", self.configuration()])
        self.assertTrue(wait_for_port(self.apprentice_port))
        self.assertEqual(get(self.apprentice_port), (200, "apprentice-ok"))

        self.stop(wellspring)
        status, body = get(self.apprentice_port)
        self.assertEqual(status, 503)
        self.assertIn("wellspring unreachable", body)

    def test_unknown_path_is_404(self):
        self.start([os.path.join(PROGRAMS, "wellspring.py"), "--port", str(self.wellspring_port)])
        self.assertTrue(wait_for_port(self.wellspring_port))
        self.assertEqual(get(self.wellspring_port, "/other")[0], 404)

    def test_invalid_configuration_exits_2_and_logs_the_key(self):
        path = self.configuration()
        with open(path, "a") as handle:
            handle.write("APPRENTICE_MODE=invalid\n")
        process = self.start([os.path.join(PROGRAMS, "apprentice.py"), "--configuration", path])
        self.assertEqual(process.wait(timeout=10), 2)
        output = process.stdout.read()
        self.assertIn("APPRENTICE_MODE is not one of", output)

    def test_port_in_use_exits_5(self):
        with socket.socket() as holder:
            holder.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            holder.bind(("127.0.0.1", self.apprentice_port))
            holder.listen()
            process = self.start([os.path.join(PROGRAMS, "apprentice.py"), "--configuration", self.configuration()])
            self.assertEqual(process.wait(timeout=10), 5)

    def test_listens_on_loopback_only(self):
        try:
            host_address = socket.gethostbyname(socket.gethostname())
        except OSError:
            self.skipTest("this host has no address of its own to try")
        if host_address.startswith("127."):
            self.skipTest("the host name resolves to loopback here")
        self.start([os.path.join(PROGRAMS, "wellspring.py"), "--port", str(self.wellspring_port)])
        self.assertTrue(wait_for_port(self.wellspring_port))
        with socket.socket() as probe:
            probe.settimeout(0.5)
            # Nonzero: nothing answers on the host's own address.
            self.assertNotEqual(probe.connect_ex((host_address, self.wellspring_port)), 0)


if __name__ == "__main__":
    unittest.main()
