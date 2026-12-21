#!/usr/bin/env python3
"""Unit tests for the resident detector client/server in detect.py.

Run with: python3 -m unittest discover -s vnc/detector -p 'test_*.py'
They use WRANGLE_VNC_DETECTOR_FAKE=1 so no torch, numpy, PIL or weights are needed.
"""
import json
import os
import re
import signal
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("detect.py")
FAKE_BOXES = [{"bbox": [10, 20, 30, 40], "score": 0.9}]


def read_pids(log_file: Path) -> list[int]:
    if not log_file.exists():
        return []
    text = log_file.read_text(encoding="utf-8", errors="replace")
    return [int(pid) for pid in re.findall(r"serving pid=(\d+)", text)]


def pid_alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


class DetectorServerTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory(prefix="wrangle-detect-test-")
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name) / "home"
        self.vnc = self.home / "vnc"
        self.image = Path(self.temp.name) / "frame.png"
        self.image.write_bytes(b"not-a-real-png")
        self.weights_a = Path(self.temp.name) / "weights-a.pt"
        self.weights_a.write_bytes(b"a")
        self.weights_b = Path(self.temp.name) / "weights-b.pt"
        self.weights_b.write_bytes(b"b")
        self.addCleanup(self.stop_servers)

    def env(self, weights: Path | None = None, idle: str = "30") -> dict:
        env = os.environ.copy()
        env["WRANGLE_HOME"] = str(self.home)
        env["WRANGLE_VNC_DETECTOR_WEIGHTS"] = str(weights or self.weights_a)
        env["WRANGLE_VNC_DETECTOR_FAKE"] = "1"
        env["WRANGLE_VNC_DETECTOR_IDLE"] = idle
        return env

    def run_client(self, env: dict, timeout: float = 20) -> subprocess.CompletedProcess:
        return subprocess.run(
            [sys.executable, str(SCRIPT), str(self.image)],
            env=env,
            capture_output=True,
            text=True,
            timeout=timeout,
        )

    def stop_servers(self) -> None:
        for pid in read_pids(self.vnc / "detector.log"):
            if pid_alive(pid):
                try:
                    os.kill(pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
        deadline = time.monotonic() + 3
        pids = read_pids(self.vnc / "detector.log")
        while time.monotonic() < deadline and any(pid_alive(pid) for pid in pids):
            time.sleep(0.05)
        for pid in pids:
            if pid_alive(pid):
                try:
                    os.kill(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass

    def wait_until(self, predicate, timeout: float = 5) -> bool:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if predicate():
                return True
            time.sleep(0.05)
        return predicate()

    def test_client_starts_server_and_prints_boxes(self) -> None:
        result = self.run_client(self.env())
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), FAKE_BOXES)
        sock = self.vnc / "detector.sock"
        self.assertTrue(sock.exists())
        self.assertEqual(os.stat(self.vnc).st_mode & 0o777, 0o700)
        self.assertEqual(os.stat(sock).st_mode & 0o777, 0o600)
        log = (self.vnc / "detector.log").read_text()
        self.assertIn("loaded fake model", log)
        self.assertIn("serving pid=", log)
        self.assertIn("detect pid=", log)
        self.assertEqual(len(read_pids(self.vnc / "detector.log")), 1)

    def test_server_is_reused_across_calls(self) -> None:
        env = self.env()
        first = self.run_client(env)
        self.assertEqual(first.returncode, 0, first.stderr)
        second = self.run_client(env)
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertEqual(json.loads(second.stdout), FAKE_BOXES)
        log = (self.vnc / "detector.log").read_text()
        self.assertEqual(log.count("serving pid="), 1)
        self.assertEqual(log.count("detect pid="), 2)
        self.assertEqual(log.count("loaded fake model"), 1)

    def test_idle_timeout_exits_and_removes_socket(self) -> None:
        result = self.run_client(self.env(idle="0.4"))
        self.assertEqual(result.returncode, 0, result.stderr)
        pids = read_pids(self.vnc / "detector.log")
        self.assertEqual(len(pids), 1)
        sock = self.vnc / "detector.sock"
        self.assertTrue(
            self.wait_until(lambda: not sock.exists() and not pid_alive(pids[0]), timeout=5),
            "server did not exit and remove its socket after the idle timeout",
        )
        log = (self.vnc / "detector.log").read_text()
        self.assertIn("idle timeout", log)

    def test_stale_socket_is_replaced(self) -> None:
        self.vnc.mkdir(parents=True, mode=0o700)
        sock_path = self.vnc / "detector.sock"
        stale = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        stale.bind(str(sock_path))
        stale.close()  # leaves a socket file nobody listens on
        self.assertTrue(sock_path.exists())

        result = self.run_client(self.env())
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), FAKE_BOXES)
        probe = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        probe.settimeout(1)
        try:
            probe.connect(str(sock_path))
        finally:
            probe.close()

    def test_weights_mismatch_restarts_server(self) -> None:
        first = self.run_client(self.env(self.weights_a))
        self.assertEqual(first.returncode, 0, first.stderr)
        log_file = self.vnc / "detector.log"
        old_pids = read_pids(log_file)
        self.assertEqual(len(old_pids), 1)

        second = self.run_client(self.env(self.weights_b))
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertEqual(json.loads(second.stdout), FAKE_BOXES)
        new_pids = read_pids(log_file)
        self.assertEqual(len(new_pids), 2)
        self.assertNotEqual(new_pids[0], new_pids[1])
        self.assertFalse(pid_alive(old_pids[0]))
        self.assertTrue(pid_alive(new_pids[1]))
        log = log_file.read_text()
        self.assertIn("weights mismatch", log)
        self.assertIn(f"serving pid={new_pids[1]} weights={self.weights_b.resolve()}", log)

    def test_serve_refuses_live_server_and_replaces_stale(self) -> None:
        env = self.env(idle="30")
        live = subprocess.Popen(
            [sys.executable, str(SCRIPT), "--serve"],
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        def stop_live() -> None:
            if live.poll() is None:
                live.terminate()
                try:
                    live.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    live.kill()
                    live.wait(timeout=3)

        self.addCleanup(stop_live)
        sock = self.vnc / "detector.sock"
        self.assertTrue(self.wait_until(sock.exists, timeout=10))
        # A second --serve sees the live socket and exits without replacing it.
        duplicate = subprocess.run(
            [sys.executable, str(SCRIPT), "--serve"],
            env=env,
            capture_output=True,
            timeout=10,
        )
        self.assertEqual(duplicate.returncode, 0)
        self.assertEqual(live.poll(), None)
        self.assertEqual(len(read_pids(self.vnc / "detector.log")), 1)


if __name__ == "__main__":
    unittest.main()
