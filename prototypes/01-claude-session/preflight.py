"""Check what the session needs, without starting Claude Code.

usage: preflight.py

Reads no settings file, and prints variable names, never values.
PASS, FAIL, WARN, or MANUAL for what this script cannot find out.
"""

import os
import platform
import shutil
import subprocess
import sys
from pathlib import Path

failed = False


def report(status, text):
    global failed
    failed = failed or status == "FAIL"
    print("%-6s %s" % (status, text))


def need(ok, text):
    report("PASS" if ok else "FAIL", text)


def linux():
    if "microsoft" in platform.release().lower():
        report("WARN", "this looks like WSL, which is not a Leyline target")
    need(shutil.which("bwrap"), "bubblewrap (bwrap) is on PATH")
    need(shutil.which("socat"), "socat is on PATH")
    if shutil.which("bwrap"):
        try:
            result = subprocess.run(
                ["bwrap", "--ro-bind", "/", "/", "--unshare-user", "--unshare-net",
                 "--unshare-pid", "--", sys.executable, "-c", ""],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15)
            need(result.returncode == 0, "bubblewrap can create its namespaces")
        except (OSError, subprocess.TimeoutExpired):
            need(False, "bubblewrap can create its namespaces")
    # The documentation gives no path for the filter, only the /sandbox panel.
    report("MANUAL", "seccomp filter: /sandbox must not show a Dependencies tab. Claude Code "
                     "starts without the filter, so Leyline has to find this out itself")


def main():
    if len(sys.argv) != 1:
        sys.exit(__doc__)
    report("PASS", "system: %s %s, %s" % (platform.system(), platform.release(), platform.machine()))
    need(sys.version_info >= (3, 9), "Python 3.9 or newer")
    homes = {Path.home(), Path.home().resolve()}
    python = {Path(sys.executable), Path(sys.executable).resolve()}
    need(not any(home in path.parents for home in homes for path in python),
         "Python is outside the home directory, which the sandbox hides")
    need(os.getuid() != 0, "not running as root")
    need(shutil.which("claude"), "claude is on PATH (record `claude --version` yourself)")
    for name in ("ssh", "ssh-add"):
        need(os.access("/usr/bin/" + name, os.X_OK), "/usr/bin/%s exists (for the probes)" % name)
    if sys.platform == "darwin":
        need(os.access("/usr/bin/sandbox-exec", os.X_OK), "Seatbelt: sandbox-exec exists")
    elif sys.platform.startswith("linux"):
        linux()
    else:
        need(False, "macOS or Linux")
    inside = sorted(name for name in os.environ if name.startswith("HERDR_")
                    or name in ("TMUX", "STY", "ZELLIJ", "CLAUDECODE"))
    need(not inside, "not inside herdr, tmux, screen, zellij or Claude Code"
         + (": " + ", ".join(inside) if inside else ""))
    for name in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN",
                 "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX",
                 "CLAUDE_CODE_USE_FOUNDRY", "ANTHROPIC_BASE_URL", "CLAUDE_CONFIG_DIR"):
        if name in os.environ:
            report("WARN", name + " is set and can change the login or the account used")
    report("MANUAL", "settings: pass each user and managed settings file to check_settings.py")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
