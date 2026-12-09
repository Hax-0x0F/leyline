#!/usr/bin/env python3
"""Find layout jumps in element frames recorded by the LayoutRecorder UI test helper.

  layout_diff.py FILE... [--tolerance PT]

Each input line is one snapshot, as JSON or as a log line that starts with "LAYOUT ":
  {"screen": "...", "step": "type 3", "kind": "start|type|scroll", "field": "Amount",
   "viewport": [x, y, w, h], "elements": [{"type": "button", "id": "", "label": "Save",
   "frame": [x, y, w, h], "value": "", "scroll": false}]}

Typing: nothing outside the typed field moves, appears or disappears, and the field keeps what was typed.
Scrolling: content inside the scroll view moves as one, in the same order; nothing outside it moves; nothing
visible vanishes. Prints one line per problem and exits 1 if there is any.
"""
import json
import statistics
import sys
from collections import Counter

TOLERANCE = 2.0
SETTLED = {"start", "type", "scroll"}
# Rows of a list that a search field filters legitimately come and go while typing.
ROWS = {"cell"}


def read(paths):
    """Snapshots per screen, in file order."""
    screens = {}
    for path in paths:
        with open(path, encoding="utf-8", errors="replace") as f:
            for line in f:
                text = line.strip()
                if "LAYOUT " in text:
                    text = text.split("LAYOUT ", 1)[1]
                if not text.startswith("{"):
                    continue
                try:
                    snap = json.loads(text)
                except ValueError:
                    continue
                if snap.get("kind") in SETTLED:
                    screens.setdefault(snap.get("screen", path), []).append(snap)
    return screens


def keyed(snap):
    """{key: element}; a key is the identifier, or type and label with a count for repeats."""
    out, seen = {}, Counter()
    for e in snap.get("elements", []):
        base = e.get("id") or f"{e.get('type', '?')} '{e.get('label', '')}'"
        seen[base] += 1
        key = base if seen[base] == 1 else f"{base} #{seen[base]}"
        out[key] = e
    return out


def move(a, b):
    return b["frame"][0] - a["frame"][0], b["frame"][1] - a["frame"][1]


def visible(frame, viewport):
    x, y, w, h = frame
    vx, vy, vw, vh = viewport
    return x < vx + vw and x + w > vx and y < vy + vh and y + h > vy


def fmt(dx, dy):
    parts = [f"{'+' if d > 0 else ''}{d:.0f} pt {axis}" for d, axis in ((dx, "x"), (dy, "y")) if abs(d) >= 0.5]
    return ", ".join(parts) or "0 pt"


def is_field(key, e, field):
    return bool(field) and field in (e.get("id"), e.get("label"), key)


def typing(prev, cur, snap, tol, problems, where):
    field = snap.get("field", "")
    for key, e in cur.items():
        if key not in prev:
            if e.get("type") not in ROWS and not is_field(key, e, field):
                problems.append(f"{where}: {key} appeared")
            continue
        dx, dy = move(prev[key], e)
        if is_field(key, e, field):
            typed = snap.get("typed")
            if typed is not None and e.get("value", "") != typed:
                problems.append(f"{where}: {key} holds '{e.get('value', '')}', expected '{typed}'")
        if (abs(dx) > tol or abs(dy) > tol) and not is_field(key, e, field):
            problems.append(f"{where}: {key} moved {fmt(dx, dy)}")
    for key, e in prev.items():
        if key not in cur and e.get("type") not in ROWS:
            problems.append(f"{where}: {key} disappeared")


def scrolling(prev, cur, snap, tol, problems, where):
    viewport = snap.get("viewport") or [-1e9, -1e9, 2e9, 2e9]
    inside = [k for k in cur if k in prev and cur[k].get("scroll")]
    shifts = [move(prev[k], cur[k]) for k in inside]
    if not shifts:
        return
    sx = statistics.median(d[0] for d in shifts)
    sy = statistics.median(d[1] for d in shifts)
    for k in inside:
        dx, dy = move(prev[k], cur[k])
        if abs(dx - sx) > tol or abs(dy - sy) > tol:
            problems.append(f"{where}: {k} moved {fmt(dx - sx, dy - sy)} against the scroll")
    for k, e in cur.items():
        if k in prev and not e.get("scroll"):
            dx, dy = move(prev[k], e)
            if abs(dx) > tol or abs(dy) > tol:
                problems.append(f"{where}: {k} outside the scroll view moved {fmt(dx, dy)}")
    for k, e in prev.items():
        if k in cur or not e.get("scroll"):
            continue
        x, y, w, h = e["frame"]
        if visible([x + sx, y + sy, w, h], viewport):
            problems.append(f"{where}: {k} vanished while still in view")
    order_before = [k for k in sorted(inside, key=lambda k: (prev[k]["frame"][1], prev[k]["frame"][0]))]
    order_after = [k for k in sorted(inside, key=lambda k: (cur[k]["frame"][1], cur[k]["frame"][0]))]
    if order_before != order_after:
        moved = next(a for a, b in zip(order_before, order_after) if a != b)
        problems.append(f"{where}: order of the scrolled content changed at {moved}")


def diff(screens, tol):
    problems = []
    for screen, snaps in screens.items():
        for before, snap in zip(snaps, snaps[1:]):
            where = f"{screen}, {snap.get('step', '?')}"
            prev, cur = keyed(before), keyed(snap)
            if snap.get("kind") == "type":
                typing(prev, cur, snap, tol, problems, where)
            elif snap.get("kind") == "scroll":
                scrolling(prev, cur, snap, tol, problems, where)
    return problems


def main(argv):
    tol, paths = TOLERANCE, []
    it = iter(argv)
    for a in it:
        if a == "--tolerance":
            tol = float(next(it))
        else:
            paths.append(a)
    if not paths:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    screens = read(paths)
    if not screens:
        print("no layout snapshots found; did the test print LAYOUT lines?", file=sys.stderr)
        return 2
    problems = diff(screens, tol)
    for p in problems[:40]:
        print(p)
    if len(problems) > 40:
        print(f"... and {len(problems) - 40} more")
    steps = sum(len(s) for s in screens.values())
    print(f"{len(screens)} screen(s), {steps} snapshots, {len(problems)} problem(s)", file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
