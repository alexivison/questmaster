#!/usr/bin/env python3
"""Regression tests for the isolated Codex startup benchmark."""

import fcntl
import importlib.util
import os
from pathlib import Path
import signal
import tempfile
import time
import unittest


BENCHMARK = Path(__file__).with_name("bench-codex-startup.py")
spec = importlib.util.spec_from_file_location("bench_codex_startup", BENCHMARK)
benchmark = importlib.util.module_from_spec(spec)
spec.loader.exec_module(benchmark)


class BenchmarkCleanupTests(unittest.TestCase):
    def test_process_groups_are_stopped_when_supervisor_dies(self):
        self.check_process_groups("abrupt")

    def test_process_groups_are_stopped_when_supervisor_will_not_stop(self):
        self.check_process_groups("timeout")

    def check_process_groups(self, mode):
        with tempfile.TemporaryDirectory(prefix="qm-bench-test-", dir="/tmp") as tmp:
            root = Path(tmp)
            server = root / "server.py"
            tui = root / "tui.py"
            supervisor = root / "qm"
            server_lock, server_pid = root / "server.lock", root / "server.pid"
            tui_lock, tui_pid = root / "tui.lock", root / "tui.pid"
            server.write_text(f'''import fcntl, os, signal, sys, time
parent = int(sys.argv[1])
lock = open({str(server_lock)!r}, "w")
fcntl.flock(lock, fcntl.LOCK_EX)
pid = os.getpid()
with open(os.environ["QM_BENCH_LOG"], "a") as log:
    log.write("server %d %d\\n" % (time.clock_gettime_ns(time.CLOCK_MONOTONIC), pid))
with open({str(server_pid)!r} + ".tmp", "w") as marker:
    marker.write(str(pid))
os.replace({str(server_pid)!r} + ".tmp", {str(server_pid)!r})
if {mode!r} == "abrupt":
    while not os.path.exists({str(tui_pid)!r}):
        time.sleep(0.01)
    if os.getppid() == parent:
        os.kill(parent, signal.SIGKILL)
while True:
    signal.pause()
''')
            tui.write_text(f'''import fcntl, os, signal, time, tty
lock = open({str(tui_lock)!r}, "w")
fcntl.flock(lock, fcntl.LOCK_EX)
pid = os.getpid()
with open(os.environ["QM_BENCH_LOG"], "a") as log:
    log.write("tui %d %d\\n" % (time.clock_gettime_ns(time.CLOCK_MONOTONIC), pid))
with open({str(tui_pid)!r} + ".tmp", "w") as marker:
    marker.write(str(pid))
os.replace({str(tui_pid)!r} + ".tmp", {str(tui_pid)!r})
if {mode!r} == "timeout":
    while not os.path.exists({str(server_pid)!r}):
        time.sleep(0.01)
    tty.setraw(0)
    os.write(1, {benchmark.IDLE!r})
    data = b""
    while len(data) < len({benchmark.BURST!r}):
        data += os.read(0, len({benchmark.BURST!r}) - len(data))
    os.write(1, data)
while True:
    signal.pause()
''')
            supervisor.write_text(f'''#!/usr/bin/env python3
import signal, subprocess, sys
import os
if {mode!r} == "timeout":
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
subprocess.Popen([sys.executable, {str(server)!r}, str(os.getpid())], start_new_session=True,
                 stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
subprocess.Popen([sys.executable, {str(tui)!r}])
while True:
    signal.pause()
''')
            supervisor.chmod(0o700)
            try:
                with self.assertRaisesRegex(RuntimeError, "startup did not reach all markers"):
                    benchmark.sample(str(supervisor), "/unused-codex", "/unused-shim", tmp)
                for name, lock_path, pid_path in (("server", server_lock, server_pid), ("TUI", tui_lock, tui_pid)):
                    self.assertTrue(pid_path.exists(), f"fixture did not launch the {name}")
                    deadline = time.monotonic() + 3
                    with open(lock_path, "a") as lock:
                        while True:
                            try:
                                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                                break
                            except BlockingIOError:
                                if time.monotonic() >= deadline:
                                    self.fail(f"{name} survived the supervisor")
                                time.sleep(0.01)
            finally:
                for lock_path, pid_path in ((server_lock, server_pid), (tui_lock, tui_pid)):
                    if pid_path.exists() and lock_path.exists():
                        with open(lock_path, "a") as lock:
                            try:
                                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                            except BlockingIOError:
                                try:
                                    group = os.getpgid(int(pid_path.read_text()))
                                    if group != os.getpgrp():
                                        os.killpg(group, signal.SIGKILL)
                                except ProcessLookupError:
                                    pass


if __name__ == "__main__":
    unittest.main()
