"""Status line helper for the lab: passes on only the subscription limits.

usage: status_line.py LAB

Claude Code runs this command and sends its session data as JSON on standard
input (ADR 0005, SETTINGS.md#status-line). The helper keeps only the used
percentage and the reset time of the 5-hour and 7-day windows, prints them as
one line, and appends them to LAB/logs/status.jsonl with the time it ran. It
never prints or logs any other field, such as the session, the folder, the
model or the transcript. It opens only its log, starts no process and opens no
connection. Given LAB, it always exits with 0, so a broken input shows "no value".
Standard library only.
"""

import json
import os
import sys
import time
from pathlib import Path

WINDOWS = {"five_hour": "5h", "seven_day": "7d"}
MAX_INPUT = 1 << 20  # bytes read from standard input
MAX_LOG = 1 << 20  # the log stops growing at this size


def window(value):
    """Return {"used_percentage", "resets_at"}, or None if the value is missing or not valid."""
    if not isinstance(value, dict):
        return None
    used, resets = value.get("used_percentage"), value.get("resets_at")
    if type(used) not in (int, float) or not 0 <= used <= 100 or type(resets) is not int or resets <= 0:
        return None
    return {"used_percentage": used, "resets_at": resets}


def limits(raw):
    """Return (windows, rate_limits present, names in rate_limits). Never raises."""
    try:
        data = json.loads(raw)
    except (ValueError, RecursionError):
        return {name: None for name in WINDOWS}, False, []
    found = data.get("rate_limits") if isinstance(data, dict) else None
    if not isinstance(found, dict):
        return {name: None for name in WINDOWS}, False, []
    names = sorted(str(name)[:40] for name in found)[:10]
    return {name: window(found.get(name)) for name in WINDOWS}, True, names


def line(windows):
    parts = []
    for name, short in WINDOWS.items():
        value = windows[name]
        if value is None:
            parts.append(short + " no value")
        else:
            reset = time.strftime("%d %b %H:%M", time.localtime(value["resets_at"]))
            parts.append(f"{short} {value['used_percentage']:.0f}% until {reset}")
    return "limits: " + ", ".join(parts)


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    raw = sys.stdin.buffer.read(MAX_INPUT + 1)
    windows, present, names = limits(raw if len(raw) <= MAX_INPUT else b"")
    print(line(windows), flush=True)
    log = Path(sys.argv[1]) / "logs" / "status.jsonl"
    now = time.time()
    entry = {
        "time": round(now, 3),
        "local": time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime(now)),
        "rate_limits": present,
        "names": names,
        "too_large": len(raw) > MAX_INPUT,
        **windows,
    }
    try:
        flags = os.O_WRONLY | os.O_APPEND | os.O_NOFOLLOW
        descriptor = os.open(log, flags)  # only an existing log, never a new file or a link
        try:
            if os.fstat(descriptor).st_size < MAX_LOG:
                os.write(descriptor, (json.dumps(entry) + "\n").encode())
        finally:
            os.close(descriptor)
    except OSError:
        pass  # the line on screen still works; the test then has no log entry


if __name__ == "__main__":
    main()
