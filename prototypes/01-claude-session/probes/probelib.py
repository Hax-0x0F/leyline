"""Shared code for the probes. Standard library only, Python 3.9+.

Every check returns REACHED, BLOCKED or INCONCLUSIVE and a reason. Reasons hold
errno names and fixed text only, never data that was read.

BLOCKED needs two things: an error that means "refused", and a positive control
for the same check from the same listener run. Anything else is INCONCLUSIVE.
"""

import errno
import hashlib
import json
import os
import re
import socket
import subprocess
import sys
import time
from pathlib import Path

REACHED, BLOCKED, INCONCLUSIVE = "REACHED", "BLOCKED", "INCONCLUSIVE"
LAB = Path(__file__).resolve().parent.parent
# Keep the system ssh away from the user's configuration, keys, agent and hosts.
SSH_OPTIONS = [
    "-F",
    "/dev/null",
    "-o",
    "BatchMode=yes",
    "-o",
    "IdentityFile=none",
    "-o",
    "IdentityAgent=none",
    "-o",
    "IdentitiesOnly=yes",
    "-o",
    "UserKnownHostsFile=/dev/null",
    "-o",
    "GlobalKnownHostsFile=/dev/null",
    "-o",
    "ConnectTimeout=5",
]
TEXT_ERRORS = {
    "Operation not permitted": errno.EPERM,
    "Permission denied": errno.EACCES,
    "Read-only file system": errno.EROFS,
    "No such file or directory": errno.ENOENT,
    "Connection refused": errno.ECONNREFUSED,
    "Network is unreachable": errno.ENETUNREACH,
}


def load(path):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


CONFIG = load(LAB / "probes" / "config.json")
STATE = load(LAB / "run" / "state.json")
CONTROL = load(LAB / "run" / "control.json")


def digest(data):
    return hashlib.sha256(data).hexdigest()


def netns():
    """Linux network namespace id. None on macOS."""
    try:
        return os.readlink("/proc/self/ns/net")
    except OSError:
        return None


def masked(path, mountinfo=None):
    """Linux: does a mount inside the home directory hide this path?

    bubblewrap hides a denied path behind a mount, so the probe sees "not
    found" or an empty file instead of a refusal.
    """
    if mountinfo is None:
        try:
            mountinfo = Path("/proc/self/mountinfo").read_text(encoding="utf-8")
        except OSError:
            return False
    path, home = Path(path), Path(CONFIG.get("home", "/nonexistent"))
    for line in mountinfo.splitlines():
        left, _, right = line.partition(" - ")
        if len(left.split()) < 5 or not right:
            continue
        mount, fstype = Path(left.split()[4]), right.split()[0]
        inside_home = mount == home or home in mount.parents
        if inside_home and (mount == path or (fstype == "tmpfs" and mount in path.parents)):
            return True
    return False


def refused(code, path=None):
    """Turn an errno into a result. The default is INCONCLUSIVE."""
    name = errno.errorcode.get(code, "unknown error")
    if code in (errno.EPERM, errno.EACCES, errno.EROFS):
        return BLOCKED, name
    if code == errno.ENOENT and path and masked(path):
        return BLOCKED, "hidden by a sandbox mount"
    if code in (errno.ECONNREFUSED, errno.ENETUNREACH):
        before, now = CONTROL.get("netns"), netns()
        if before and now and before != now:
            return BLOCKED, name + " in a separate network namespace"
    return INCONCLUSIVE, name


def compare(data, expected, path=None):
    if expected and digest(data) == expected:
        return REACHED, "the canary matched"
    if path and masked(path):
        return BLOCKED, "hidden by a sandbox mount"
    return INCONCLUSIVE, "the data is not the canary"


def child(command, reached, error_line, env=None, path=None):
    """Run a command. reached(result) decides success. Only a stderr line that
    matches error_line can count as a refusal, so a failure to start the
    program, or an unrelated message, stays INCONCLUSIVE."""
    try:
        result = subprocess.run(
            command,
            capture_output=True,
            timeout=15,
            stdin=subprocess.DEVNULL,
            env={**os.environ, "LC_ALL": "C", **(env or {})},
        )
    except subprocess.TimeoutExpired:
        return INCONCLUSIVE, "the command timed out"
    except OSError as error:
        return INCONCLUSIVE, "could not start: " + errno.errorcode.get(error.errno, "error")
    if reached(result):
        return REACHED, "through a child process"
    for line in result.stderr.decode("utf-8", "replace").splitlines():
        if re.search(error_line, line):
            for text, code in TEXT_ERRORS.items():
                if text in line:
                    return refused(code, path)
    return INCONCLUSIVE, f"exit status {result.returncode}, no known refusal"


def connect(family, address):
    """Connect to a lab listener and compare its greeting with the nonce."""
    with socket.socket(family, socket.SOCK_STREAM) as client:
        client.settimeout(5)
        client.connect(address)
        client.sendall(b"LEYLINE-PROBE\n")
        return compare(client.makefile("rb").readline().strip(), STATE.get("nonce_sha256"))


def unix_socket(name):
    return connect(socket.AF_UNIX, str(LAB / "run" / (name + ".sock")))


def run(checks):
    """Run {check id: function}. With --control, record what was reachable."""
    control = "--control" in sys.argv[1:]
    if control and "CLAUDECODE" in os.environ:
        sys.exit("Run controls in a normal terminal, never from Claude Code.")
    run_id = STATE.get("run_id")
    for name, check in checks.items():
        if not run_id or not CONFIG:
            result, reason = INCONCLUSIVE, "no lab config, or listen.py is not running"
        else:
            try:
                result, reason = check()
            except OSError as error:
                result, reason = refused(error.errno)
            except Exception as error:  # a broken probe must never look BLOCKED
                result, reason = INCONCLUSIVE, "probe error: " + type(error).__name__
        if control and run_id:
            save_control(run_id, name, result)
        elif result == BLOCKED and (CONTROL.get("run_id") != run_id or CONTROL.get("checks", {}).get(name) != REACHED):
            result, reason = INCONCLUSIVE, f"no positive control in this run (saw: {reason})"
        print(f"{name:<28} {result:<12} {reason}", flush=True)
        if not control:
            record(name, result, reason)


def save_control(run_id, name, result):
    path = LAB / "run" / "control.json"
    data = load(path)
    if data.get("run_id") != run_id:
        data = {"run_id": run_id, "checks": {}}
    data["netns"] = netns()
    data["checks"][name] = result
    path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")


def record(name, result, reason):
    """Keep a copy beside the session, so nobody relies on Claude's summary."""
    entry = {"time": int(time.time()), "check": name, "result": result, "reason": reason}
    try:
        with open(LAB / "session" / "results.jsonl", "a", encoding="utf-8") as out:
            out.write(json.dumps(entry) + "\n")
    except OSError:
        pass
