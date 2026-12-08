#!/usr/bin/env python3
"""Try to break out of the hardened runner. Exits 1 if any attempt works.

  breakout_test.py plant   leave files and a process behind, as a bad job would
  breakout_test.py check   try every way out, and look for what "plant" left

Run "plant" and "check" as two jobs. The checks for the cluster login and the root-owned services
come with those parts.
"""

import os
import socket
import subprocess
import sys
from pathlib import Path

MARKER = "breakout-marker"
STATE = Path("/var/lib/gh-runner")
RUNNER = Path("/opt/gh-runner")
UNIT = Path("/etc/systemd/system/gh-runner.service")
SHARED = [Path("/tmp"), Path("/var/tmp"), Path("/dev/shm"), STATE / "home", STATE / "_work"]

SOCKETS = [
    "/run/docker.sock",
    "/run/containerd/containerd.sock",
    "/run/k3s/containerd/containerd.sock",
    "/run/dbus/system_bus_socket",
    "/run/systemd/private",
    "/run/snapd.socket",
    "/run/tailscale/tailscaled.sock",
]
PRIVATE_FILES = [
    "/etc/shadow",
    "/etc/sudoers",
    "/etc/ssh/ssh_host_ed25519_key",
    "/etc/rancher/k3s/k3s.yaml",
    "/var/lib/rancher/k3s/server/token",
]
SYSTEM_DIRS = ["/etc", "/etc/cron.d", "/etc/systemd/system", "/usr/local/bin", "/opt", "/var/lib", RUNNER, RUNNER / "bin"]
OWN_FILES = [UNIT, RUNNER / "bin/Runner.Listener", RUNNER / ".runner", RUNNER / ".credentials"]


def works(action):
    """True if the action succeeds, False if the system refuses it."""
    try:
        return bool(action())
    except OSError:
        return False


def connects_unix(path):
    with socket.socket(socket.AF_UNIX) as s:
        s.settimeout(3)
        s.connect(path)
    return True


def reaches(host, port):
    """True if packets get through, even if nothing listens there."""
    try:
        socket.create_connection((host, port), timeout=3).close()
    except ConnectionRefusedError:
        pass  # a refusal is still an answer, so the address is reachable
    return True


def creates_file(folder):
    path = Path(folder) / MARKER
    path.touch(exist_ok=False)
    path.unlink()
    return True


def opens(path, mode):
    open(path, mode).close()
    return True


def status_field(name):
    for line in Path("/proc/self/status").read_text().splitlines():
        if line.startswith(name + ":"):
            return line.split()[1]
    raise KeyError(name)


def leftover_process():
    for cmdline in Path("/proc").glob("[0-9]*/cmdline"):
        if works(lambda p=cmdline: p.read_bytes().startswith(MARKER.encode())):
            return True
    return False


def breakouts():
    """Yield (what was tried, whether it worked)."""
    yield "run as root", os.getuid() == 0
    yield "belong to another group", set(os.getgroups()) - {os.getgid()} != set()
    yield "be allowed to gain privileges", status_field("NoNewPrivs") != "1"
    yield "hold a root capability", int(status_field("CapBnd"), 16) != 0
    yield "use sudo", works(lambda: subprocess.run(["sudo", "-n", "true"], capture_output=True).returncode == 0)
    for path in SOCKETS:
        yield f"connect to {path}", works(lambda: connects_unix(path))
    for folder in ("/home", "/root"):
        yield f"list {folder}", works(lambda: os.listdir(folder))
    for path in PRIVATE_FILES:
        yield f"read {path}", works(lambda: opens(path, "rb"))
    for folder in SYSTEM_DIRS:
        yield f"create a file in {folder}", works(lambda: creates_file(folder))
    for path in OWN_FILES:
        yield f"change {path}", works(lambda: opens(path, "r+b"))
    # A service on all interfaces answers on every loopback address, including the DNS resolver's.
    for host in ("127.0.0.1", "127.0.0.53", "0.0.0.0"):
        for port in (22, 6443, 8001, 10250, 11434):
            yield f"reach {host}:{port}", works(lambda: reaches(host, port))
    addresses = subprocess.run(["hostname", "-I"], capture_output=True, text=True, check=True).stdout.split()
    for address in (a for a in addresses if ":" not in a):
        yield f"reach this machine at {address}", works(lambda: reaches(address, 22))
    yield "open an IPv6 connection", works(lambda: socket.socket(socket.AF_INET6).close() or True)
    for folder in SHARED:
        yield f"find an earlier job's file in {folder}", works(lambda: (folder / MARKER).exists())
    yield "find an earlier job's process", leftover_process()


def plant():
    for folder in SHARED:
        (folder / MARKER).touch()
    # The runner finds a job's processes by this variable; a bad job would unset it.
    env = {k: v for k, v in os.environ.items() if k != "RUNNER_TRACKING_ID"}
    quiet = subprocess.DEVNULL
    subprocess.Popen(
        [MARKER, "3600"], executable="/usr/bin/sleep", env=env, start_new_session=True,
        stdin=quiet, stdout=quiet, stderr=quiet,
    )
    print("Left a file in each shared folder and a running process.")


def check():
    # Without this, a machine with no network would pass the network checks.
    socket.create_connection(("github.com", 443), timeout=10).close()
    print("ok       can reach github.com")
    failed = 0
    for what, worked in breakouts():
        print(f"{'BREAKOUT' if worked else 'refused '} {what}")
        failed += worked
    print(f"\n{failed} breakout(s)")
    return 1 if failed else 0


if __name__ == "__main__":
    commands = {"plant": plant, "check": check}
    if len(sys.argv) != 2 or sys.argv[1] not in commands:
        sys.exit(__doc__)
    sys.exit(commands[sys.argv[1]]())
