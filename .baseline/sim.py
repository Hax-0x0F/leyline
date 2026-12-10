#!/usr/bin/env python3
"""iOS simulators shared by the worktrees of one repo: one lock slot per simulator, one device per slot.

  sim.py status                 # slots and who holds them
  sim.py acquire [--wait MIN]   # take a free slot for this worktree; exit 3 if none is free
  sim.py boot                   # boot this worktree's device and print its UDID
  sim.py install PATH.app       # uninstall the app first, then install it
  sim.py launch BUNDLE_ID [ARG...]
  sim.py shot NAME [--px N]     # screenshot, scaled down, saved under screens_dir; prints the path
  sim.py shake                  # the shake gesture, as Device Hub sends it; no window opens
  sim.py record start|stop NAME # record the screen to a video under screens_dir
  sim.py strip VIDEO [--frames N] # N frames of a video in one image, for one look at motion
  sim.py release                # shut the device down and free the slot

Config in .baseline.json: simulators (slots, default 1), simulator_device (device type; default the
newest iPhone Pro), screens_dir (in the main checkout), screenshot_max_px, simulator_stale_hours.
"""
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(HERE))
import common  # noqa: E402

ROOT = common.ROOT
BUSY = 3


def common_dir():
    return Path(common.git("rev-parse", "--path-format=absolute", "--git-common-dir", cwd=ROOT).strip())


def config():
    _, cfg = common.load()
    return cfg


def slots_dir():
    return common_dir() / "baseline-sim"


def repo_name():
    return common_dir().parent.name


def holder(slot):
    try:
        return json.loads((slot / "owner.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def stale(owner, cfg):
    """A slot is stale when its worktree is gone or it was held longer than simulator_stale_hours."""
    worktree = owner.get("worktree")
    if worktree and not Path(worktree).exists():
        return "its worktree is gone"
    hours = cfg.get("simulator_stale_hours") or 0
    if hours and time.time() - owner.get("since", time.time()) > hours * 3600:
        return f"held for more than {hours} h"
    return ""


def slots(cfg):
    return [slots_dir() / f"slot-{i}" for i in range(1, int(cfg.get("simulators") or 1) + 1)]


def mine(cfg):
    for slot in slots(cfg):
        if slot.is_dir() and holder(slot).get("worktree") == str(ROOT):
            return slot
    return None


def device_name(slot):
    return f"{repo_name()}-{slot.name}"


def simctl(*args, check=True):
    if not shutil.which("xcrun"):
        sys.exit("xcrun not found: simulators need Xcode on macOS")
    return subprocess.run(["xcrun", "simctl", *args], capture_output=True, text=True, check=check)


def status():
    cfg = config()
    for slot in slots(cfg):
        if slot.is_dir():
            owner = holder(slot)
            since = time.strftime("%H:%M", time.localtime(owner.get("since", 0)))
            note = stale(owner, cfg)
            print(f"{slot.name}: {owner.get('branch', '?')} in {owner.get('worktree', '?')} since {since}"
                  + (f" (stale: {note})" if note else ""))
        else:
            print(f"{slot.name}: free")
    return 0


def try_take(cfg):
    for slot in slots(cfg):
        slot.parent.mkdir(parents=True, exist_ok=True)
        if slot.is_dir():
            note = stale(holder(slot), cfg)
            if not note:
                continue
            print(f"{slot.name}: taking over, {note}")
            shutil.rmtree(slot, ignore_errors=True)
        try:
            slot.mkdir()  # atomic: only one worktree wins
        except FileExistsError:
            continue
        branch = common.git("branch", "--show-current", cwd=ROOT).strip()
        (slot / "owner.json").write_text(json.dumps(
            {"worktree": str(ROOT), "branch": branch, "since": time.time()}), encoding="utf-8")
        return slot
    return None


def acquire(argv):
    cfg = config()
    if mine(cfg):
        print(f"{mine(cfg).name}: already held by this worktree")
        return 0
    wait = float(argv[1]) * 60 if argv[:1] == ["--wait"] and len(argv) > 1 else 0
    deadline = time.time() + wait
    while True:
        slot = try_take(cfg)
        if slot:
            print(f"{slot.name}: held by this worktree; release it with: sim.py release")
            return 0
        if time.time() >= deadline:
            status()
            print("No free simulator. Wait with --wait MINUTES, or ask the user.", file=sys.stderr)
            return BUSY
        time.sleep(10)


def require_slot():
    slot = mine(config())
    if not slot:
        sys.exit("This worktree holds no simulator slot: run sim.py acquire first.")
    return slot


def device_type(cfg):
    wanted = cfg.get("simulator_device") or ""
    types = json.loads(simctl("list", "devicetypes", "-j").stdout)["devicetypes"]
    if wanted:
        for t in types:
            if t["name"] == wanted:
                return t["identifier"]
        sys.exit(f"simulator_device '{wanted}' is not installed")

    def rank(t):
        m = re.match(r"iPhone (\d+)( Pro)?$", t["name"])
        return (int(m.group(1)), bool(m.group(2))) if m else (-1, False)
    best = max(types, key=rank)
    if rank(best)[0] < 0:
        sys.exit("no iPhone device type installed; set simulator_device in .baseline.json")
    return best["identifier"]


def udid(slot, create=True):
    name = device_name(slot)
    devices = json.loads(simctl("list", "devices", "available", "-j").stdout)["devices"]
    for group in devices.values():
        for d in group:
            if d["name"] == name:
                return d["udid"]
    if not create:
        return None
    return simctl("create", name, device_type(config())).stdout.strip()


def boot():
    slot = require_slot()
    dev = udid(slot)
    simctl("boot", dev, check=False)  # fails harmlessly when already booted
    simctl("bootstatus", dev, "-b")
    print(dev)
    return 0


def install(argv):
    if len(argv) != 1:
        sys.exit("usage: sim.py install PATH.app")
    dev = udid(require_slot())
    app = Path(argv[0])
    with open(app / "Info.plist", "rb") as f:
        bundle = plistlib.load(f)["CFBundleIdentifier"]
    simctl("uninstall", dev, bundle, check=False)
    simctl("install", dev, str(app))
    print(f"installed {bundle} on {dev}")
    return 0


def launch(argv):
    if not argv:
        sys.exit("usage: sim.py launch BUNDLE_ID [ARG...]")
    print(simctl("launch", udid(require_slot()), *argv).stdout.strip())
    return 0


def shot(argv):
    if not argv or "/" in argv[0]:
        sys.exit("usage: sim.py shot NAME [--px N]")
    cfg = config()
    dev = udid(require_slot())
    out_dir = common_dir().parent / (cfg.get("screens_dir") or "work/screens")
    out_dir.mkdir(parents=True, exist_ok=True)
    path = out_dir / f"{argv[0]}.png"
    simctl("io", dev, "screenshot", str(path))
    size = int(argv[2]) if argv[1:3] and argv[1] == "--px" and len(argv) > 2 else int(cfg.get("screenshot_max_px") or 0)
    if size and shutil.which("sips"):
        subprocess.run(["sips", "-Z", str(size), str(path)], capture_output=True, check=False)
    print(path)
    return 0


SHAKE = "com.apple.UIKit.SimulatorShake"  # what Device Hub's Shake command posts (Xcode 27)


def shake():
    simctl("notify_post", udid(require_slot()), SHAKE)
    print("shake sent")
    return 0


def screens_dir(cfg):
    out = common_dir().parent / (cfg.get("screens_dir") or "work/screens")
    out.mkdir(parents=True, exist_ok=True)
    return out


def record(argv):
    if len(argv) != 2 or argv[0] not in ("start", "stop") or "/" in argv[1]:
        sys.exit("usage: sim.py record start|stop NAME")
    action, name = argv
    slot = require_slot()
    pid_file = slot / "record.pid"
    video = screens_dir(config()) / f"{name}.mp4"
    if action == "start":
        if pid_file.exists():
            sys.exit("a recording is already running; stop it first")
        proc = subprocess.Popen(["xcrun", "simctl", "io", udid(slot), "recordVideo", "--force", str(video)],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        pid_file.write_text(str(proc.pid), encoding="utf-8")
        time.sleep(1)  # recording starts a moment after the call
        print(f"recording to {video}")
        return 0
    try:
        pid = int(pid_file.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        sys.exit("no recording is running")
    import signal
    try:
        os.kill(pid, signal.SIGINT)  # recordVideo writes the file on SIGINT
    except ProcessLookupError:
        pass
    for _ in range(50):
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            break
        time.sleep(0.2)
    pid_file.unlink(missing_ok=True)
    print(video)
    return 0


def strip(argv):
    """Frames spread over the video, scaled down and tiled into one image."""
    if not argv:
        sys.exit("usage: sim.py strip VIDEO [--frames N]")
    video = Path(argv[0])
    frames = int(argv[2]) if argv[1:2] == ["--frames"] and len(argv) > 2 else 9
    if not shutil.which("ffmpeg") or not shutil.which("ffprobe"):
        sys.exit("ffmpeg not installed: brew install ffmpeg")
    probe = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0",
                            str(video)], capture_output=True, text=True)
    try:
        duration = float(probe.stdout.strip())
    except ValueError:
        sys.exit(f"cannot read {video}: {probe.stderr.strip()[-300:]}")
    cols = 3 if frames <= 9 else 4
    rows = -(-frames // cols)
    out = video.with_suffix(".strip.png")
    run = subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(video), "-vf",
                          f"fps={frames / max(duration, 0.1):.4f},scale=320:-2,tile={cols}x{rows}",
                          "-frames:v", "1", str(out)], capture_output=True, text=True)
    if run.returncode != 0:
        sys.exit(run.stderr.strip()[-500:])
    step = duration / frames
    print(f"{out}  ({frames} frames, left to right, top to bottom, every {step:.2f} s)")
    return 0


def release():
    cfg = config()
    slot = mine(cfg)
    if not slot:
        print("This worktree holds no simulator slot.")
        return 0
    if shutil.which("xcrun"):
        dev = udid(slot, create=False)
        if dev:
            simctl("shutdown", dev, check=False)
    shutil.rmtree(slot, ignore_errors=True)
    print(f"{slot.name}: released")
    return 0


def main(argv):
    cmd, rest = (argv[0], argv[1:]) if argv else ("", [])
    if cmd == "status":
        return status()
    if cmd == "acquire":
        return acquire(rest)
    if cmd == "boot":
        return boot()
    if cmd == "install":
        return install(rest)
    if cmd == "launch":
        return launch(rest)
    if cmd == "shot":
        return shot(rest)
    if cmd == "record":
        return record(rest)
    if cmd == "shake":
        return shake()
    if cmd == "strip":
        return strip(rest)
    if cmd == "release":
        return release()
    print(__doc__.strip(), file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
