#!/usr/bin/env python3
"""Compare two qm Codex supervisors in isolated local PTYs.

Build both qm binaries first (go build -buildvcs=false), then run:

    python3 scripts/bench-codex-startup.py --before /path/to/qm-old \
        --after /path/to/qm-new --codex /path/to/codex --pairs 20

Needs Python 3, a C compiler, and a Codex version whose TUI emits the
`state=idle:app=codex` terminal notification (tested with 0.172.0). Each launch
gets a fresh HOME, CODEX_HOME, state root, and working directory. The example
provider points at a closed loopback port; the input is never submitted. Runs
are sequential, with the order reversed on alternating pairs. Two warmup pairs
are excluded. This measures local startup and terminal input, not model work.
"""

import argparse
import errno
import fcntl
import math
import os
import pty
import select
import signal
import socket
import stat
import statistics
import struct
import subprocess
import sys
import tempfile
import termios
import time
from pathlib import Path


# A short exec shim timestamps child entry before handing control to the real
# Codex binary. CLOCK_MONOTONIC matches the clock used by the Python observer.
SHIM_SOURCE = r"""
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
int main(int argc, char **argv) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 1;
    int fd = open(getenv("QM_BENCH_LOG"), O_WRONLY | O_CREAT | O_APPEND, 0600);
    if (fd < 0) return 1;
    dprintf(fd, "%s %lld %ld\n",
        argc > 1 && strcmp(argv[1], "app-server") == 0 ? "server" : "tui",
        (long long)ts.tv_sec * 1000000000LL + ts.tv_nsec, (long)getpid());
    close(fd);
    argv[0] = getenv("QM_REAL_CODEX");
    execv(argv[0], argv);
    perror("execv Codex");
    return 1;
}
"""

CONFIG = '''model = "example-model"
model_provider = "example"
approval_policy = "never"
sandbox_mode = "workspace-write"

[model_providers.example]
name = "Example"
base_url = "http://127.0.0.1:{port}/v1"
wire_api = "responses"
requires_openai_auth = false
'''

# The notification is emitted after the remote TUI's thread becomes idle. The
# input burst is checked only after that and never includes Enter.
IDLE = b"state=idle:app=codex"
BURST = b"exampleinputxyz"
MS = 1_000_000


def now():
    return time.clock_gettime_ns(time.CLOCK_MONOTONIC)


def read_events(path):
    if not path.exists():
        return {}
    events = {}
    for line in path.read_text().splitlines():
        name, timestamp, pid = line.split()
        events[name] = (int(timestamp), int(pid))
    return events


def kill_process_groups(proc, log):
    # The server owns a separate process group from the supervisor and TUI.
    events = read_events(log)
    for pid in (events.get("server", (0, 0))[1], proc.pid):
        if pid:
            try:
                os.killpg(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass


def sample(qm, codex, shim, base):
    # Reserve a port without listening, so the example provider cannot reply.
    with tempfile.TemporaryDirectory(prefix="run-", dir=base) as tmp, socket.socket() as provider:
        provider.bind(("127.0.0.1", 0))
        root = Path(tmp)
        home, runtime, work = root / "home", root / "runtime", root / "work"
        for directory in (home, home / ".codex", runtime, work):
            directory.mkdir(mode=0o700)
        (home / ".codex" / "config.toml").write_text(CONFIG.format(port=provider.getsockname()[1]))
        marker = runtime / "codex-native"
        marker.write_text("1\n")
        marker.chmod(0o600)
        log = root / "events"
        env = {
            "PATH": "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin",
            "HOME": str(home),
            "CODEX_HOME": str(home / ".codex"),
            "XDG_CONFIG_HOME": str(home / ".config"),
            "QUESTMASTER_STATE_ROOT": str(root / "state"),
            "QUESTMASTER_RUNTIME_DIR": str(runtime),
            "TERM": "xterm-256color",
            "LANG": "en_US.UTF-8",
            "SHELL": "/bin/sh",
            "QM_REAL_CODEX": codex,
            "QM_BENCH_LOG": str(log),
        }
        master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 100, 0, 0))
        attrs = termios.tcgetattr(slave)
        attrs[3] &= ~termios.ECHO  # Do not mistake the PTY's own echo for the TUI.
        termios.tcsetattr(slave, termios.TCSANOW, attrs)
        args = [qm, "agent", "codex", "--binary", shim,
                "--config", 'developer_instructions="Example worker role."',
                "--config", 'model_reasoning_effort="medium"', "--"]
        started = now()
        try:
            proc = subprocess.Popen(args, cwd=work, env=env, stdin=slave,
                                    stdout=slave, stderr=slave, start_new_session=True)
        finally:
            os.close(slave)
        observed = {}
        output = bytearray()
        try:
            while now() - started < 20_000 * MS:
                # One independent connection observes when the real socket is
                # accepting. Its 1 ms sampling and scheduler delay mean this
                # timestamp can be later than the supervisor's own check.
                if "socket" not in observed:
                    try:
                        target = os.path.realpath(runtime / "cx.sock")
                        if stat.S_ISSOCK(os.stat(target).st_mode):
                            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as conn:
                                conn.settimeout(0.005)
                                conn.connect(target)
                            observed["socket"] = now()
                    except (FileNotFoundError, ConnectionRefusedError, socket.timeout):
                        pass
                readable, _, _ = select.select([master], [], [], 0.001)
                if readable:
                    try:
                        chunk = os.read(master, 65536)
                    except OSError as exc:
                        if exc.errno == errno.EIO:
                            break
                        raise
                    if not chunk:
                        break
                    output.extend(chunk)
                    if len(output) > 2 * 1024 * 1024:
                        raise RuntimeError("TUI output exceeded the 2 MiB startup limit")
                    if "idle" not in observed and IDLE in output:
                        observed["idle"] = now()
                        output.clear()
                        os.write(master, BURST)
                    if "idle" in observed and BURST in output:
                        observed["echo"] = now()
                        break
                if proc.poll() is not None:
                    break
        finally:
            try:
                exited_early = proc.poll() is not None
                if not exited_early:
                    proc.send_signal(signal.SIGTERM)
                try:
                    proc.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    kill_process_groups(proc, log)
                    proc.wait(timeout=4)
                else:
                    if exited_early or proc.returncode < 0 or "echo" not in observed:
                        kill_process_groups(proc, log)
            finally:
                os.close(master)
        events = read_events(log)
        if not all(name in events for name in ("server", "tui")) or not all(
            name in observed for name in ("socket", "idle", "echo")
        ):
            detail = bytes(output[-2000:]).decode("utf-8", errors="replace")
            raise RuntimeError(f"startup did not reach all markers; events={list(events)}, "
                               f"observed={list(observed)}, exit={proc.returncode}, output={detail!r}")
        if (runtime / "cx.sock").exists() or (runtime / "cx.sock").is_symlink():
            raise RuntimeError("supervisor did not clean up its socket")
        server, tui = events["server"][0], events["tui"][0]
        ready, idle, echo = (observed[k] for k in ("socket", "idle", "echo"))
        return {
            "launch -> server": (server - started) / MS,
            "server -> socket": (ready - server) / MS,
            "socket -> TUI": (tui - ready) / MS,
            "TUI -> idle": (idle - tui) / MS,
            "idle -> echo": (echo - idle) / MS,
            "launch -> echo": (echo - started) / MS,
            "supervisor + spawn": (server - started + tui - ready) / MS,
        }


def percentile(values, fraction):
    return sorted(values)[math.ceil(len(values) * fraction) - 1]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--before", required=True, help="baseline qm binary")
    parser.add_argument("--after", required=True, help="candidate qm binary")
    parser.add_argument("--codex", required=True, help="real Codex executable")
    parser.add_argument("--pairs", type=int, default=20, help="measured pairs (1-100)")
    args = parser.parse_args()
    if not 1 <= args.pairs <= 100:
        parser.error("--pairs must be between 1 and 100")
    before, after, codex = (str(Path(p).resolve(strict=True)) for p in (args.before, args.after, args.codex))
    print("Codex:", subprocess.check_output([codex, "--version"], text=True).strip(), flush=True)
    print(f"pairs={args.pairs}; warmup_pairs=2; fresh isolated profile per launch; "
          "example-model, loopback provider; 30x100 PTY", flush=True)
    # macOS's default TMPDIR can be too long for Unix socket paths after
    # resolving /var to /private/var; keep the isolated fixture path short.
    with tempfile.TemporaryDirectory(prefix="qm-startup-", dir="/tmp") as base:
        source, shim = Path(base) / "shim.c", Path(base) / "codex-shim"
        source.write_text(SHIM_SOURCE)
        subprocess.run(["cc", "-O2", "-o", str(shim), str(source)], check=True)
        samples = {"before": [], "after": []}
        binaries = {"before": before, "after": after}
        for pair in range(-2, args.pairs):
            order = ("before", "after") if pair % 2 == 0 else ("after", "before")
            for name in order:
                result = sample(binaries[name], codex, str(shim), base)
                if pair >= 0:
                    samples[name].append(result)
            if pair >= 0:
                print(f"completed pair {pair + 1}/{args.pairs}", file=sys.stderr, flush=True)
        print("\nMilliseconds (p50 / p95 / max; p95 is nearest-rank):")
        for stage in samples["before"][0]:
            print(f"{stage:19}", end="")
            for name in ("before", "after"):
                values = [row[stage] for row in samples[name]]
                print(f" {name}: {statistics.median(values):8.2f} / "
                      f"{percentile(values, .95):8.2f} / {max(values):8.2f}", end="")
            delta = [a[stage] - b[stage] for a, b in zip(samples["before"], samples["after"])]
            print(f"  paired before-after p50: {statistics.median(delta):+.2f}")
        print("Socket observation includes polling/scheduler delay and one extra connection; "
              "socket -> TUI can be negative when the observer runs late.")
        print("Supervisor + spawn includes OS scheduling and the timestamping shim.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
        sys.exit(f"benchmark failed: {exc}")
