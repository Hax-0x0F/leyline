#!/usr/bin/env python3
"""Drive a Mac app without taking the user's screen, mouse or keyboard.

  mac.py ready                      # can this session drive a GUI: console, screen lock, permissions
  mac.py lock [--wait S] CMD...     # run CMD while no other agent on this Mac uses the GUI
  mac.py launch PATH [ARG...]       # start an .app or a binary in the background; prints its PID
  mac.py windows PID                # the app's windows: id, title, on screen or not
  mac.py tree PID [--depth N]       # its accessibility tree as text: role, label, value
  mac.py press PID NAME             # press a button, menu item, checkbox or link by label or identifier
  mac.py set PID NAME TEXT          # set a text field's value; NAME '#N' takes the Nth field
  mac.py shot PID NAME [--px N]     # one window to an image under screens_dir, even when covered
  mac.py record start|stop PID NAME # one window to a video under screens_dir; sim.py strip makes frames of it
  mac.py quit PID

Clicks and text go through the accessibility API of the app's own process, never as key or mouse
events, so whatever the user is typing into stays untouched. Each command warns when the app takes
the foreground. Needs Accessibility and Screen Recording for the terminal that runs it.
"""
import ctypes
import fcntl
import os
import plistlib
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(HERE))
import common  # noqa: E402

PRESSABLE = {"AXButton", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXLink", "AXPopUpButton",
             "AXMenuButton", "AXCell", "AXDisclosureTriangle", "AXMenuBarItem"}
FIELDS = {"AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField"}
LABELS = ("AXTitle", "AXDescription", "AXPlaceholderValue")  # what the user reads; AXIdentifier is separate


class AX:
    """The few CoreFoundation, accessibility and window-list calls this tool needs, through ctypes."""

    UTF8 = 0x08000100

    def __init__(self):
        fw = "/System/Library/Frameworks/{0}.framework/{0}"
        cf = self.cf = ctypes.cdll.LoadLibrary(fw.format("CoreFoundation"))
        ax = self.ax = ctypes.cdll.LoadLibrary(fw.format("ApplicationServices"))
        cg = self.cg = ctypes.cdll.LoadLibrary(fw.format("CoreGraphics"))
        vp, out = ctypes.c_void_p, ctypes.POINTER(ctypes.c_void_p)
        for lib, name, res, args in [
            (cf, "CFStringCreateWithCString", vp, [vp, ctypes.c_char_p, ctypes.c_uint32]),
            (cf, "CFStringGetLength", ctypes.c_long, [vp]),
            (cf, "CFStringGetCString", ctypes.c_bool, [vp, ctypes.c_char_p, ctypes.c_long, ctypes.c_uint32]),
            (cf, "CFGetTypeID", ctypes.c_ulong, [vp]),
            (cf, "CFStringGetTypeID", ctypes.c_ulong, []), (cf, "CFArrayGetTypeID", ctypes.c_ulong, []),
            (cf, "CFNumberGetTypeID", ctypes.c_ulong, []), (cf, "CFBooleanGetTypeID", ctypes.c_ulong, []),
            (cf, "CFArrayGetCount", ctypes.c_long, [vp]), (cf, "CFArrayGetValueAtIndex", vp, [vp, ctypes.c_long]),
            (cf, "CFNumberGetValue", ctypes.c_bool, [vp, ctypes.c_int, vp]),
            (cf, "CFBooleanGetValue", ctypes.c_bool, [vp]), (cf, "CFDictionaryGetValue", vp, [vp, vp]),
            (ax, "AXIsProcessTrusted", ctypes.c_bool, []),
            (ax, "AXUIElementCreateApplication", vp, [ctypes.c_int]),
            (ax, "AXUIElementCreateSystemWide", vp, []),
            (ax, "AXUIElementCopyAttributeValue", ctypes.c_int, [vp, vp, out]),
            (ax, "AXUIElementSetAttributeValue", ctypes.c_int, [vp, vp, vp]),
            (ax, "AXUIElementPerformAction", ctypes.c_int, [vp, vp]),
            (ax, "AXUIElementGetPid", ctypes.c_int, [vp, ctypes.POINTER(ctypes.c_int)]),
            (cg, "CGWindowListCopyWindowInfo", vp, [ctypes.c_uint32, ctypes.c_uint32]),
            (cg, "CGSessionCopyCurrentDictionary", vp, []),
            (cg, "CGPreflightScreenCaptureAccess", ctypes.c_bool, []),
        ]:
            fn = getattr(lib, name)
            fn.restype, fn.argtypes = res, args
        self.ids = {k: getattr(cf, f"CF{k}GetTypeID")() for k in ("String", "Array", "Number", "Boolean")}
        self._names = {}

    def s(self, text):
        if text not in self._names:
            self._names[text] = self.cf.CFStringCreateWithCString(None, text.encode(), self.UTF8)
        return self._names[text]

    def py(self, ref):
        """A CF string, number, boolean or array as a Python value; other types as the raw reference."""
        if not ref:
            return None
        kind = self.cf.CFGetTypeID(ref)
        if kind == self.ids["String"]:
            size = self.cf.CFStringGetLength(ref) * 4 + 1
            buf = ctypes.create_string_buffer(size)
            return buf.value.decode() if self.cf.CFStringGetCString(ref, buf, size, self.UTF8) else ""
        if kind == self.ids["Number"]:
            val = ctypes.c_double()
            self.cf.CFNumberGetValue(ref, 13, ctypes.byref(val))  # kCFNumberDoubleType
            return int(val.value) if val.value.is_integer() else val.value
        if kind == self.ids["Boolean"]:
            return bool(self.cf.CFBooleanGetValue(ref))
        if kind == self.ids["Array"]:
            return [self.cf.CFArrayGetValueAtIndex(ref, i) for i in range(self.cf.CFArrayGetCount(ref))]
        return ref

    def get(self, element, name):
        out = ctypes.c_void_p()
        if self.ax.AXUIElementCopyAttributeValue(element, self.s(name), ctypes.byref(out)) != 0:
            return None
        return self.py(out.value)

    def label(self, element):
        for name in LABELS:
            value = self.get(element, name)
            if isinstance(value, str) and value:
                return value
        return ""

    def names(self, element):
        """Every name the element answers to: its labels and its identifier, which does not change with language."""
        return {v for v in (self.get(element, n) for n in LABELS + ("AXIdentifier",)) if isinstance(v, str) and v}

    def press(self, element):
        return self.ax.AXUIElementPerformAction(element, self.s("AXPress")) == 0

    def set_text(self, element, text):
        return self.ax.AXUIElementSetAttributeValue(element, self.s("AXValue"), self.s(text)) == 0

    def app(self, pid):
        return self.ax.AXUIElementCreateApplication(pid)

    def frontmost(self):
        focused = self.get(self.ax.AXUIElementCreateSystemWide(), "AXFocusedApplication")
        pid = ctypes.c_int()
        if focused and self.ax.AXUIElementGetPid(focused, ctypes.byref(pid)) == 0:
            return pid.value
        return None

    def session(self):
        """(this login session is on the console, its screen is locked), from the window server."""
        ref = self.cg.CGSessionCopyCurrentDictionary()
        if not ref:  # no window server: an SSH login, or nobody is logged in
            return False, False
        field = lambda key: bool(self.py(self.cf.CFDictionaryGetValue(ref, self.s(key))))  # noqa: E731
        return field("kCGSSessionOnConsoleKey"), field("CGSSessionScreenIsLocked")

    def windows(self, pid):
        """Normal windows (layer 0) of a process, from the window server."""
        out = []
        for d in self.py(self.cg.CGWindowListCopyWindowInfo(0, 0)) or []:  # all windows, none excluded
            field = lambda key, ref=d: self.py(self.cf.CFDictionaryGetValue(ref, self.s(key)))  # noqa: E731
            if field("kCGWindowOwnerPID") != pid or field("kCGWindowLayer") != 0:
                continue
            bounds = self.cf.CFDictionaryGetValue(d, self.s("kCGWindowBounds"))
            size = [self.py(self.cf.CFDictionaryGetValue(bounds, self.s(k))) or 0 for k in ("Width", "Height")]
            out.append({"id": field("kCGWindowNumber"), "title": field("kCGWindowName") or "",
                        "onscreen": bool(field("kCGWindowIsOnscreen")), "size": size})
        return out


def walk(ax, element, depth, limit, out):
    for child in ax.get(element, "AXChildren") or []:
        out.append((depth, ax.get(child, "AXRole") or "", child))
        if depth < limit:
            walk(ax, child, depth + 1, limit, out)
    return out


def elements(ax, pid, limit, menus=False):
    app = ax.app(pid)
    out = []
    if menus:
        bar = ax.get(app, "AXMenuBar")
        return walk(ax, bar, 1, limit, out) if bar else out
    for win in ax.get(app, "AXWindows") or []:
        out.append((0, "AXWindow", win))
        walk(ax, win, 1, limit, out)
    return out


def connect():
    if sys.platform != "darwin":
        sys.exit("mac.py runs on macOS only")
    ax = AX()
    if not ax.ax.AXIsProcessTrusted():
        sys.exit("No Accessibility access: allow the terminal in System Settings > Privacy & Security > Accessibility.")
    return ax


def guard(ax, pid, before):
    """Say so when the app took the foreground: the user's keystrokes now go to it."""
    if ax.frontmost() == pid and before != pid:
        print(f"WARNING: process {pid} took the foreground. If the app activates itself at launch, skip that in "
              "debug runs; tell the user that focus moved.", file=sys.stderr)


def executable(app):
    info = plistlib.loads((app / "Contents" / "Info.plist").read_bytes())
    return app / "Contents" / "MacOS" / info["CFBundleExecutable"]


def launch(argv):
    if not argv:
        sys.exit("usage: mac.py launch PATH [ARG...]")
    ax = connect()
    path, args = Path(argv[0]).resolve(), argv[1:]
    before = ax.frontmost()
    if path.suffix == ".app":
        # -g: do not bring it to the foreground; -n: a new instance even if one runs.
        subprocess.run(["open", "-g", "-n", str(path), *(["--args", *args] if args else [])], check=True)
        pid = None
        for _ in range(50):
            run = subprocess.run(["pgrep", "-n", "-f", str(executable(path))], capture_output=True, text=True)
            if run.stdout.strip():
                pid = int(run.stdout.split()[0])
                break
            time.sleep(0.2)
        if pid is None:
            sys.exit(f"{path.name} did not start within 10 s")
    else:
        pid = subprocess.Popen([str(path), *args], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                               start_new_session=True).pid
    time.sleep(1)
    print(pid)
    guard(ax, pid, before)
    return 0


def screen_problems(ax):
    """Why no window can be driven or captured now. Only the user can change it."""
    on_console, locked = ax.session()
    if not on_console:
        return ["This login session is not on the console. Ask the user to log in as this account at the Mac."]
    if locked:
        return ["The screen is locked. Ask the user to unlock it. caffeinate does not prevent the lock."]
    return []


def ready(argv):
    if argv:
        sys.exit("usage: mac.py ready")
    if sys.platform != "darwin":
        sys.exit("mac.py runs on macOS only")
    ax = AX()
    problems = screen_problems(ax)
    settings = "Ask the user to allow the terminal in System Settings > Privacy & Security >"
    if not ax.ax.AXIsProcessTrusted():
        problems.append(f"No Accessibility access. {settings} Accessibility.")
    if not ax.cg.CGPreflightScreenCaptureAccess():
        problems.append(f"No Screen Recording access. {settings} Screen & System Audio Recording.")
    for p in problems:
        print(f"FAIL  {p}")
    if problems:
        print("Do not run GUI checks. Report them as skipped, with this reason.")
        return 1
    print("ready: this session can drive and capture Mac apps")
    return 0


def lock(argv):
    """One GUI run at a time for this account. The lock ends with this process, also after a crash."""
    wait = 3600
    if argv[:1] == ["--wait"] and len(argv) > 1 and argv[1].isdigit():
        wait, argv = int(argv[1]), argv[2:]
    if not argv or argv[0].startswith("-"):
        sys.exit("usage: mac.py lock [--wait SECONDS] CMD [ARG...]")
    path = os.environ.get("BASELINE_GUI_LOCK") or f"/tmp/baseline-gui-{os.getuid()}.lock"
    fd = os.open(path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    end, told = time.monotonic() + wait, False
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except BlockingIOError:
            holder = os.pread(fd, 500, 0).decode("utf-8", "replace").strip() or "another process"
            if time.monotonic() >= end:
                sys.exit(f"The GUI is still in use after {wait} s by {holder}. The command did not run.")
            if not told:
                print(f"waiting for the GUI, in use by {holder}", file=sys.stderr, flush=True)
                told = True
            time.sleep(1)
    os.ftruncate(fd, 0)
    os.pwrite(fd, f"process {os.getpid()} in {Path.cwd()}".encode(), 0)
    # The screen can lock during the wait. A run on a locked screen gives false failures.
    problems = screen_problems(AX()) if sys.platform == "darwin" else []
    if problems:
        sys.exit(f"{problems[0]} The command did not run.")
    try:
        proc = subprocess.Popen(argv)
    except OSError as e:
        sys.exit(f"{argv[0]}: {e.strerror}")
    signal.signal(signal.SIGTERM, lambda *_: proc.terminate())
    try:
        code = proc.wait()
    except KeyboardInterrupt:
        code = proc.wait()
    return code if code >= 0 else 128 - code


def pid_arg(argv, usage, count=1):
    if len(argv) < count or not argv[0].isdigit():
        sys.exit(f"usage: mac.py {usage}")
    return int(argv[0])


def windows(argv):
    pid = pid_arg(argv, "windows PID")
    for w in connect().windows(pid):
        state = "on screen" if w["onscreen"] else "hidden"
        print(f"{w['id']}\t{state}\t{w['size'][0]}x{w['size'][1]}\t{w['title']}")
    return 0


def tree(argv):
    pid = pid_arg(argv, "tree PID [--depth N]")
    depth = int(argv[2]) if argv[1:2] == ["--depth"] and len(argv) > 2 else 8
    ax = connect()
    for level, role, el in elements(ax, pid, depth):
        value = ax.get(el, "AXValue")
        shown = f" = {str(value)[:80]!r}" if isinstance(value, (str, int, float)) and value != "" else ""
        ident = ax.get(el, "AXIdentifier")
        ident = f" #{ident}" if isinstance(ident, str) and ident else ""
        print(f"{'  ' * level}{role.removeprefix('AX')} {ax.label(el)!r}{ident}{shown}")
    return 0


def press(argv):
    pid = pid_arg(argv, "press PID NAME", 2)
    ax = connect()
    before = ax.frontmost()
    for menus in (False, True):
        for _, role, el in elements(ax, pid, 12 if not menus else 4, menus):
            if role in PRESSABLE and argv[1] in ax.names(el):
                if not ax.press(el):
                    sys.exit(f"{role} {argv[1]!r} refused the press")
                print(f"pressed {role.removeprefix('AX')} {argv[1]!r}")
                guard(ax, pid, before)
                return 0
    sys.exit(f"no button, menu item or control labelled {argv[1]!r}; see mac.py tree {pid}")


def set_field(argv):
    pid = pid_arg(argv, "set PID NAME TEXT", 3)
    ax = connect()
    before = ax.frontmost()
    fields = [el for _, role, el in elements(ax, pid, 12) if role in FIELDS]
    label = argv[1]
    if label.startswith("#") and label[1:].isdigit():
        hit = fields[int(label[1:]) - 1] if 0 < int(label[1:]) <= len(fields) else None
    else:
        hit = next((el for el in fields if label in ax.names(el)), None)
    if hit is None:
        sys.exit(f"no text field {label!r} among {len(fields)}; see mac.py tree {pid}")
    if not ax.set_text(hit, argv[2]):
        sys.exit(f"text field {label!r} refused the value")
    print(f"set {label!r} = {ax.get(hit, 'AXValue')!r}")
    guard(ax, pid, before)
    return 0


def screens_dir():
    _, cfg = common.load()
    common_dir = Path(common.git("rev-parse", "--path-format=absolute", "--git-common-dir", cwd=common.ROOT).strip())
    out = common_dir.parent / (cfg.get("screens_dir") or "work/screens")
    out.mkdir(parents=True, exist_ok=True)
    return out, cfg, common_dir


def window_of(pid):
    wins = [w for w in connect().windows(pid) if w["size"][0] > 1 and w["size"][1] > 1]
    if not wins:
        sys.exit(f"process {pid} has no window; a minimized or hidden window cannot be captured")
    return next((w for w in wins if w["onscreen"]), wins[0])


def record(argv):
    if len(argv) != 3 or argv[0] not in ("start", "stop") or not argv[1].isdigit() or "/" in argv[2]:
        sys.exit("usage: mac.py record start|stop PID NAME")
    action, pid, name = argv[0], int(argv[1]), argv[2]
    out, _, common_dir = screens_dir()
    video, state = out / f"{name}.mov", common_dir / f"baseline-mac-record-{name}.pid"
    if action == "start":
        if state.exists():
            sys.exit(f"{name} is already recording; stop it first")
        win = window_of(pid)
        proc = subprocess.Popen(["screencapture", "-x", "-v", f"-l{win['id']}", str(video)],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        state.write_text(str(proc.pid), encoding="utf-8")
        time.sleep(1)  # the first frames arrive a moment after the call
        print(f"recording window {win['id']} to {video}")
        return 0
    try:
        rec = int(state.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        sys.exit(f"{name} is not recording")
    try:
        os.kill(rec, signal.SIGINT)  # screencapture writes the movie on SIGINT
    except ProcessLookupError:
        pass
    for _ in range(50):
        try:
            os.kill(rec, 0)
        except ProcessLookupError:
            break
        time.sleep(0.2)
    state.unlink(missing_ok=True)
    print(video)
    return 0


def shot(argv):
    pid = pid_arg(argv, "shot PID NAME [--px N]", 2)
    if "/" in argv[1]:
        sys.exit("usage: mac.py shot PID NAME [--px N]")
    win = window_of(pid)
    out, cfg, _ = screens_dir()
    path = out / f"{argv[1]}.png"
    # -l: that window only, also when other windows cover it; -o: no shadow; -x: no sound.
    subprocess.run(["screencapture", "-x", "-o", "-l", str(win["id"]), str(path)], check=True)
    size = int(argv[3]) if argv[2:3] == ["--px"] and len(argv) > 3 else int(cfg.get("screenshot_max_px") or 0)
    if size and shutil.which("sips"):
        subprocess.run(["sips", "-Z", str(size), str(path)], capture_output=True, check=False)
    print(path)
    return 0


def quit_app(argv):
    pid = pid_arg(argv, "quit PID")
    try:
        os.kill(pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    print(f"{pid}: quit")
    return 0


def main(argv):
    commands = {"ready": ready, "lock": lock, "launch": launch, "windows": windows, "tree": tree, "press": press, "set": set_field,
                "shot": shot, "record": record, "quit": quit_app}
    cmd, rest = (argv[0], argv[1:]) if argv else ("", [])
    if cmd not in commands:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    return commands[cmd](rest)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
