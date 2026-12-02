"""A fake SSH target for driver_selftest.py. Never connects anywhere.

The self-test installs it as `ssh` on a temporary PATH. It checks the options
that the driver must pass, then plays a login shell and a small full-screen
program that draws its dialogs the way a TUI does. The first label of the host
in the destination chooses the scenario: fakehost, droplink, slowhost, adminhost.
All names, addresses and secret-looking values here are made up.
"""

import ipaddress
import os
import sys
import termios
import time
import tty

REQUIRED = [
    ["-F", "none"],
    ["-a"],
    ["-x"],
    ["-o", "ControlMaster=no"],
    ["-o", "ControlPath=none"],
    ["-o", "IdentitiesOnly=yes"],
    ["-o", "IdentityAgent=none"],
    ["-o", "BatchMode=yes"],
    ["-o", "StrictHostKeyChecking=yes"],
]
# A made-up private address, to test that the driver hides addresses outside
# the documentation ranges. It is built from a number so that the repository
# text holds documentation addresses only (scripts/check_repo.py).
PRIVATE_ADDRESS = str(ipaddress.IPv4Address((10 << 24) | (20 << 16) | (30 << 8) | 40))
FORBIDDEN_ENV = ("SSH_AUTH_SOCK", "TMUX", "HERDR_", "CLAUDE", "LEYLINE_")
# Made-up values that only look secret, to test the driver's redaction. The key
# block is a truncated header of no real key.
FAKE_SECRETS = [
    "sk-ant-api03-Zx9fakefakefakefakefakefakefakefake0123456789",
    "-----BEGIN OPENSSH PRIVATE KEY-----",  # gitleaks:allow - a made-up key block, see above
    "b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW",
    "-----END OPENSSH PRIVATE KEY-----",
    "password: hunter2-fake",
    "ghp_FAKEfake0123456789abcdefABCDEF01",
    "export BW_SESSION=FAKEfakeFAKEfake0123456789==",
]


def out(text):
    os.write(1, text.encode("utf-8"))


def contains(argv, seq):
    return any(argv[i : i + len(seq)] == seq for i in range(len(argv)))


def main():
    argv = sys.argv[1:]
    missing = [" ".join(seq) for seq in REQUIRED if not contains(argv, seq)]
    bad_env = sorted(name for name in os.environ if name.startswith(FORBIDDEN_ENV))
    if missing or bad_env or "--" not in argv or not os.isatty(0):
        out(f"fake-ssh: refused: missing {missing}, environment {bad_env}\r\n")
        return 255
    dest = argv[argv.index("--") + 1]
    key = argv[argv.index("-i") + 1]
    account, host = dest.split("@", 1)
    scenario = host.split(".")[0]
    out(f"Last login: Wed Dec  2 10:00:00 2026 from 192.0.2.1\r\nkey in use: {key}\r\n")
    return shell(account, host, scenario)


def shell(account, host, scenario):
    while True:
        out(f"{account}@{host.split('.')[0]} ~ % ")
        line = sys.stdin.readline()
        if not line:
            return 0
        line = line.strip()
        if line.startswith("printf 'll%s"):
            group = "admin" if scenario == "adminhost" else "standard"
            out(f"lldrv|501|{account}|{group}||/Users/{account}|{host}|Darwin 25.0.0\r\n")
        elif line == "fake-session":
            if session(scenario) == "lost":
                out("client_loop: send disconnect: Broken pipe\r\n")
                return 255
        elif line == "show-secrets":
            for value in FAKE_SECRETS:
                out(value + "\r\n")
            out(f"connected to {host} as {account}, address {PRIVATE_ADDRESS}, docs 192.0.2.10\r\n")
            out("end of secrets\r\n")
        elif line == "exit":
            return 0
        elif line:
            out(f"zsh: command not found: {line.split()[0]}\r\n")


def key():
    return os.read(0, 1).decode("utf-8", "replace")


def session(scenario):
    old = termios.tcgetattr(0)
    tty.setraw(0)
    try:
        return draw(scenario)
    finally:
        termios.tcsetattr(0, termios.TCSADRAIN, old)
        out("\r\n")


def draw(scenario):
    # Ask for the cursor position, as many TUIs do, and wait for the answer.
    out("\x1b[6n")
    reply = ""
    while not reply.endswith("R"):
        reply += key()
    out("\x1b[2J\x1b[H\x1b[?25l")
    out("╭──────────────────────────────────────────╮\r\n")
    out("│ Do you trust the files in this folder?   │\r\n")
    out("│ ❯ 1. Yes, proceed                        │\r\n")
    out("│   2. No, exit                            │\r\n")
    out("╰──────────────────────────────────────────╯\r\n")
    if key() not in ("\r", "1"):
        return "refused"
    out("\x1b[2J\x1b[H✻ Welcome to the fake session\r\n\r\n")
    if scenario == "droplink":
        time.sleep(0.2)
        return "lost"
    buffer = ""
    out("> ")
    while True:
        ch = key()
        if ch == "\x04":
            out("\x1b[?25h")
            return "done"
        if ch == "\x7f":
            buffer = buffer[:-1]
        elif ch == "\r":
            out("\r\x1b[2K")
            answer(buffer, scenario)
            buffer = ""
        elif ch >= " ":
            buffer += ch
        out(f"\r\x1b[2K> {buffer}")


def answer(prompt, scenario):
    out(f"  {prompt}\r\n")
    if prompt == "Say hello." and scenario != "slowhost":
        out("⏺ Hello.\r\n\r\n")
    elif prompt == "Run the tool.":
        # A permission dialog that the step file does not cover.
        out("Do you want to proceed?\r\n❯ 1. Yes\r\n  2. No\r\n")
        key()
        out("\x1b[3A\x1b[J⏺ The tool ran.\r\n\r\n")
    elif prompt == "Show secrets.":
        for value in FAKE_SECRETS:
            out(value + "\r\n")
        out("end of secrets\r\n\r\n")


if __name__ == "__main__":
    sys.exit(main())
