#!/usr/bin/env python3
"""Problem reports from the app's FeedbackReporter, gathered into work/feedback/ of the main checkout.

  feedback.py pull [--from DIR]   # simulators, connected devices, this Mac, zips in work/feedback/inbox
  feedback.py list [--all]        # one line per open report
  feedback.py show ID             # note, steps, settings, log tail and file paths
  feedback.py done ID COMMIT      # mark a report fixed by a commit

Config in .baseline.json: bundle_id (the app's bundle identifier). work/feedback must be ignored by Git:
reports hold screenshots, logs and app state.
"""
import json
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(HERE))
import common  # noqa: E402

ROOT = common.ROOT
SUBPATHS = ["Library/Application Support/Feedback", "Library/Caches/Feedback"]  # iOS, tvOS


def main_checkout():
    common_dir = Path(common.git("rev-parse", "--path-format=absolute", "--git-common-dir", cwd=ROOT).strip())
    return common_dir.parent


def store():
    base = main_checkout()
    out = base / "work" / "feedback"
    probe = subprocess.run(["git", "check-ignore", "-q", "work/feedback/x"], cwd=base)
    if probe.returncode != 0:
        sys.exit("work/feedback is not ignored by Git, and reports hold personal data. Add /work/ to .gitignore first.")
    out.mkdir(parents=True, exist_ok=True)
    return out


def bundle_id():
    _, cfg = common.load()
    value = cfg.get("bundle_id") or ""
    if not value:
        sys.exit('Set "bundle_id" in the config section of .baseline.json.')
    return value


def take(src_dir, dest, origin):
    """Copy report folders that are complete (have report.json) and new. Returns their ids."""
    new = []
    if not src_dir.is_dir():
        return new
    for report in sorted(src_dir.iterdir()):
        if not (report / "report.json").is_file() or (dest / report.name).exists():
            continue
        shutil.copytree(report, dest / report.name)
        (dest / report.name / "origin.txt").write_text(origin + "\n", encoding="utf-8")
        new.append(report.name)
    return new


def from_simulators(dest, bundle):
    new = []
    if not shutil.which("xcrun"):
        return new
    run = subprocess.run(["xcrun", "simctl", "list", "devices", "booted", "-j"], capture_output=True, text=True)
    try:
        groups = json.loads(run.stdout).get("devices", {})
    except ValueError:
        return new
    for devices in groups.values():
        for d in devices:
            c = subprocess.run(["xcrun", "simctl", "get_app_container", d["udid"], bundle, "data"],
                               capture_output=True, text=True)
            if c.returncode == 0:
                for sub in SUBPATHS:
                    new += take(Path(c.stdout.strip()) / sub, dest, f"simulator {d['name']}")
    return new


def from_devices(dest, bundle):
    new = []
    if not shutil.which("xcrun"):
        return new
    with tempfile.TemporaryDirectory() as tmp:
        listing = Path(tmp) / "devices.json"
        subprocess.run(["xcrun", "devicectl", "list", "devices", "--json-output", str(listing)],
                       capture_output=True, text=True)
        try:
            devices = json.loads(listing.read_text(encoding="utf-8"))["result"]["devices"]
        except (OSError, ValueError, KeyError):
            return new
        for d in devices:
            if (d.get("connectionProperties") or {}).get("tunnelState") != "connected":
                continue
            name = (d.get("deviceProperties") or {}).get("name", d.get("identifier"))
            for sub in SUBPATHS:
                out = Path(tmp) / d["identifier"] / sub.replace("/", "_")
                run = subprocess.run(["xcrun", "devicectl", "device", "copy", "from", "--device", d["identifier"],
                                      "--domain-type", "appDataContainer", "--domain-identifier", bundle,
                                      "--source", sub, "--destination", str(out)], capture_output=True, text=True)
                if run.returncode == 0:
                    new += take(out, dest, f"device {name}")
    return new


def from_mac(dest, bundle):
    home = Path.home() / "Library"
    places = [home / "Application Support" / bundle / "Feedback",
              home / "Containers" / bundle / "Data/Library/Application Support" / bundle / "Feedback"]
    new = []
    for place in places:
        new += take(place, dest, "this Mac")
    return new


def from_inbox(dest):
    inbox = dest / "inbox"
    inbox.mkdir(exist_ok=True)
    new = []
    for z in sorted(inbox.glob("*.zip")):
        with tempfile.TemporaryDirectory() as tmp:
            with zipfile.ZipFile(z) as archive:
                for member in archive.namelist():
                    target = (Path(tmp) / member).resolve()
                    if not target.is_relative_to(Path(tmp).resolve()):
                        sys.exit(f"{z.name}: unsafe path in the zip: {member}")
                archive.extractall(tmp)
            roots = [p.parent for p in Path(tmp).rglob("report.json")]
            for root in roots:
                if not (dest / root.name).exists():
                    shutil.copytree(root, dest / root.name)
                    (dest / root.name / "origin.txt").write_text(f"zip {z.name}\n", encoding="utf-8")
                    new.append(root.name)
        z.rename(z.with_suffix(".zip.done"))
    return new


def pull(argv):
    dest = store()
    if argv[:1] == ["--from"] and len(argv) > 1:
        new = take(Path(argv[1]), dest, f"folder {argv[1]}")
    else:
        bundle = bundle_id()
        new = from_simulators(dest, bundle) + from_devices(dest, bundle) + from_mac(dest, bundle) + from_inbox(dest)
    print(f"{len(new)} new report(s)")
    return list_reports([]) if new else 0


def load(report):
    try:
        return json.loads((report / "report.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def reports():
    base = main_checkout() / "work" / "feedback"
    return sorted((p for p in base.iterdir() if (p / "report.json").is_file()), reverse=True) if base.is_dir() else []


def list_reports(argv):
    shown = 0
    for report in reports():
        done = (report / "done.json").exists()
        if done and "--all" not in argv:
            continue
        r = load(report)
        note = " ".join(str(r.get("note", "")).split())
        extras = [k for k, f in (("image", "screen.png"), ("clip", "clip.mp4"), ("crash", None))
                  if (f and (report / f).exists()) or (k == "crash" and r.get("crashes"))]
        print(f"{report.name}  {'done ' if done else ''}{r.get('screen') or '?'}: {note[:90]}"
              + (f"  [{', '.join(extras)}]" if extras else ""))
        shown += 1
    if not shown:
        print("no open reports")
    return 0


def find(report_id):
    path = main_checkout() / "work" / "feedback" / report_id
    if not (path / "report.json").is_file():
        sys.exit(f"no report {report_id}; see feedback.py list")
    return path


def show(argv):
    if len(argv) != 1:
        sys.exit("usage: feedback.py show ID")
    report = find(argv[0])
    r = load(report)
    origin = (report / "origin.txt").read_text(encoding="utf-8").strip() if (report / "origin.txt").exists() else "?"
    print(f"Note: {r.get('note', '')}")
    print(f"Screen: {r.get('screen', '')}   From: {origin}")
    for key in ("build", "device", "settings", "state"):
        if r.get(key):
            print(f"{key.capitalize()}: " + ", ".join(f"{k}={v}" for k, v in sorted(r[key].items())))
    if r.get("steps"):
        print("Steps:")
        for s in r["steps"]:
            print(f"  {s}")
    logs = report / "logs.txt"
    if logs.exists():
        lines = logs.read_text(encoding="utf-8", errors="replace").splitlines()
        print(f"Log, last 20 of {len(lines)} lines ({logs}):")
        for line in lines[-20:]:
            print(f"  {line[:200]}")
    for name in ("screen.png", "clip.mp4"):
        if (report / name).exists():
            print(f"File: {report / name}")
    if (report / "clip.mp4").exists():
        print(f"Motion: python3 -I .baseline/sim.py strip {report / 'clip.mp4'}")
    for c in r.get("crashes") or []:
        print(f"Crash: {report / c}")
    return 0


def done(argv):
    if len(argv) != 2:
        sys.exit("usage: feedback.py done ID COMMIT")
    report = find(argv[0])
    (report / "done.json").write_text(json.dumps({"commit": argv[1], "at": time.strftime("%Y-%m-%d %H:%M")}),
                                      encoding="utf-8")
    print(f"{argv[0]}: done in {argv[1]}")
    return 0


def main(argv):
    cmd, rest = (argv[0], argv[1:]) if argv else ("", [])
    commands = {"pull": pull, "list": list_reports, "show": show, "done": done}
    if cmd in commands:
        return commands[cmd](rest)
    print(__doc__.strip(), file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
