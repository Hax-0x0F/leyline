"""Check what the session needs, without starting Claude Code.

usage: preflight.py [--safe-subset]

Without the option, it checks for the full tests, which need a separate
account or machine without real secrets. --safe-subset is only for an everyday
macOS account (docs/testing.md). A PASS here is never a pass for prototype 1.

Reads no settings file and looks at no other account. It only checks whether
the managed files exist. Prints variable names, never values. It cannot see
where an SSH connection was started: that terminal must be outside herdr too.
PASS, FAIL, WARN, or MANUAL for what this script cannot find out.
"""

import os
import platform
import shutil
import subprocess
import sys
from pathlib import Path

failed = False
# The managed settings page and the managed MCP page, checked on 2026-12-02.
MANAGED = {
    "darwin": "/Library/Application Support/ClaudeCode",
    "linux": "/etc/claude-code",
}


def report(status, text):
    global failed
    failed = failed or status == "FAIL"
    print(f"{status:<6} {text}")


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
                [
                    "bwrap",
                    "--ro-bind",
                    "/",
                    "/",
                    "--unshare-user",
                    "--unshare-net",
                    "--unshare-pid",
                    "--",
                    sys.executable,
                    "-c",
                    "",
                ],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=15,
            )
            need(result.returncode == 0, "bubblewrap can create its namespaces")
        except (OSError, subprocess.TimeoutExpired):
            need(False, "bubblewrap can create its namespaces")
    # The documentation gives no path for the filter, only the /sandbox panel.
    report(
        "MANUAL",
        "seccomp filter: /sandbox must not show a Dependencies tab. Claude Code "
        "starts without the filter, so Leyline has to find this out itself",
    )


def managed():
    """Report managed files by their names only. Opens none of them."""
    folder = MANAGED.get("linux" if sys.platform.startswith("linux") else sys.platform)
    if folder is None:
        return
    # ADR 0005: with a deployed managed-mcp.json, a session cannot use only the gateway.
    need(not os.path.lexists(os.path.join(folder, "managed-mcp.json")), "no managed-mcp.json is deployed")
    for name in ("managed-settings.json", "managed-settings.d"):
        if os.path.lexists(os.path.join(folder, name)):
            report("MANUAL", f"managed {name} exists: pass each file to check_settings.py")
    other = ", and a configuration profile (com.anthropic.claudecode)" if sys.platform == "darwin" else ""
    report("MANUAL", f"managed settings that are not files cannot be checked here: server settings{other}")


def main():
    safe = sys.argv[1:] == ["--safe-subset"]
    if sys.argv[1:] and not safe:
        sys.exit(__doc__)
    if safe:
        need(sys.platform == "darwin", "macOS, the only system with a safe subset")
        report("MANUAL", "safe subset only: no controls, probes, traps or changes to user settings")
        report("MANUAL", "review each command, and agree to any use of the subscription")
    else:
        report("MANUAL", "full tests: use a separate account or machine without real secrets")
    report("PASS", f"system: {platform.system()} {platform.release()}, {platform.machine()}")
    need(sys.version_info >= (3, 9), "Python 3.9 or newer")
    homes = {Path.home(), Path.home().resolve()}
    python = {Path(sys.executable), Path(sys.executable).resolve()}
    need(
        not any(home in path.parents for home in homes for path in python),
        "Python is outside the home directory, which the sandbox hides",
    )
    need(os.getuid() != 0, "not running as root")
    over_ssh = "SSH_CONNECTION" in os.environ
    report("MANUAL", "session kind: " + ("ssh" if over_ssh else "local, or graphical in the account's own desktop"))
    if not safe:
        report("MANUAL", "other accounts: do the checks in README.md before any test, and stop if one fails")
        if sys.platform == "darwin":  # a missing group is not proof: System Settings shows the account type
            need(80 not in os.getgroups(), "this process is not in the admin group (80)")
        if over_ssh:
            need("SSH_AUTH_SOCK" not in os.environ, "SSH_AUTH_SOCK is not set, so no agent is forwarded")
    need(shutil.which("claude"), "claude is on PATH (record `claude --version` yourself)")
    for name in () if safe else ("ssh", "ssh-add"):
        need(os.access("/usr/bin/" + name, os.X_OK), f"/usr/bin/{name} exists (for the probes)")
    if sys.platform == "darwin":
        need(os.access("/usr/bin/sandbox-exec", os.X_OK), "Seatbelt: sandbox-exec exists")
    elif sys.platform.startswith("linux"):
        linux()
    else:
        need(False, "macOS or Linux")
    inside = sorted(
        name for name in os.environ if name.startswith("HERDR_") or name in ("TMUX", "STY", "ZELLIJ", "CLAUDECODE")
    )
    need(
        not inside,
        "not inside herdr, tmux, screen, zellij or Claude Code" + (": " + ", ".join(inside) if inside else ""),
    )
    for name in (
        "ANTHROPIC_API_KEY",
        "ANTHROPIC_AUTH_TOKEN",
        "CLAUDE_CODE_OAUTH_TOKEN",
        "CLAUDE_CODE_USE_BEDROCK",
        "CLAUDE_CODE_USE_VERTEX",
        "CLAUDE_CODE_USE_FOUNDRY",
        "ANTHROPIC_BASE_URL",
        "CLAUDE_CONFIG_DIR",
    ):
        if name in os.environ:
            report("WARN", name + " is set and can change the login or the account used")
    for name in (
        "CLAUDE_CODE_RESTRICTED",
        "CLAUDE_CODE_SAFE_MODE",
        "CLAUDE_CODE_SIMPLE",
        "CLAUDE_CODE_DISABLE_AUTO_MEMORY",
        "CLAUDE_CODE_DISABLE_CLAUDE_MDS",
        "CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS",
        "CLAUDE_CODE_MAX_MCP_DESCRIPTION_LENGTH",
        "CLAUDE_CODE_SUBPROCESS_ENV_SCRUB",
        "ENABLE_CLAUDEAI_MCP_SERVERS",
        "ENABLE_TOOL_SEARCH",
        "MAX_MCP_OUTPUT_TOKENS",
    ):
        if name in os.environ:
            report("WARN", name + " is set and can change a result")
    managed()
    report("MANUAL", "settings: pass each user and managed settings file to check_settings.py")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
