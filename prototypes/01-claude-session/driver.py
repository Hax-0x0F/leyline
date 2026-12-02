"""Drive prototype 1's tests over SSH from a pseudo-terminal of its own.

usage: driver.py check STEPS
       driver.py run STEPS --out DIR --consent NOTE [--dest D] [--key K]
                 [--known-hosts F] [--port P]

Only for the separate macOS test account (docs/testing.md). Each run needs the
maintainer's consent first; --consent records a short note of it, never a name.
The destination, key and known_hosts file come from the options or from
LEYLINE_P1_DEST, LEYLINE_P1_KEY and LEYLINE_P1_KNOWN_HOSTS. Nothing about the
account is stored in the kit.

The driver runs the SSH client in its own pseudo-terminal, never in a herdr
pane, tmux or another multiplexer, and never reads its own input. It types only
what the step file says. It answers a prompt only in an `answer` step, which
names the prompt and the written step that allows it. Any other prompt that it
recognises stops the run as INCONCLUSIVE, and so does a timeout, a lost
connection or a signal. It recognises a prompt only by the patterns below and
in the step file, so an unknown dialog shows up only as a timeout.

It records only what `record` and `expect ... mark` steps ask for, after
best-effort redaction, which is not a guarantee. It never judges a result:
a person reads the records against the kit's README. It starts no Claude Code
by itself; a step file does that in the test account.
"""

import argparse
import codecs
import contextlib
import errno
import fcntl
import getpass
import ipaddress
import json
import os
import pty
import re
import select
import shutil
import signal
import struct
import sys
import termios
import time
import unicodedata
from pathlib import Path

ROWS, COLS = 50, 160
HISTORY = 5000
QUIET = 1.5  # seconds of a quiet screen before an answer's keys
SCREEN_TAIL = 20  # lines of the screen kept in a stop event

# Prompts that the driver recognises by itself. claude-trust matched the real
# trust dialog of Claude Code v2.1.334 on 2026-12-02; claude-permission is
# still a guess, because no permission dialog appeared in those runs. A step
# file can add its own patterns. A fallback pattern counts only when no other
# pattern matches.
BUILTIN_PROMPTS = [
    {"name": "ssh-host-key", "regex": r"Are you sure you want to continue connecting"},
    {"name": "password", "regex": r"(?im)\b(password|passphrase)\b[^\n]*:\s*$"},
    {"name": "yes-no", "regex": r"(?m)(\((y/n|yes/no)[^)\n]*\)|\[(y/N|Y/n|y/n)\])\s*\??\s*$"},
    {"name": "claude-trust", "regex": r"(?i)(do you trust the files in this folder|is this a project you created)"},
    {"name": "claude-permission", "regex": r"(?i)do you want to (proceed|make this edit|create|allow|run)"},
    {"name": "menu", "regex": r"(?m)^[\s│|]*[❯>]\s*1\.\s", "fallback": True},
]

KEYS = {
    "enter": "\r",
    "esc": "\x1b",
    "tab": "\t",
    "shift-tab": "\x1b[Z",
    "backspace": "\x7f",
    "up": "\x1b[A",
    "down": "\x1b[B",
    "right": "\x1b[C",
    "left": "\x1b[D",
    "space": " ",
}
KEYS.update({f"ctrl-{c}": chr(ord(c) & 31) for c in "abcdefghijklmnopqrstuvwxyz"})

ENV_NAMES = {
    "dest": "LEYLINE_P1_DEST",
    "key": "LEYLINE_P1_KEY",
    "known_hosts": "LEYLINE_P1_KNOWN_HOSTS",
}

# Typed into the login shell once, before any step. It prints facts about the
# account without its own text matching the reply.
CHECK_COMMAND = (
    'printf \'ll%s|%s|%s|%s|%s|%s|%s|%s\\n\' drv "$(id -u)" "$(id -un)" '
    '"$(case " $(id -Gn) " in *" admin "*) echo admin;; *) echo standard;; esac)" '
    '"${SSH_AUTH_SOCK+agent}" "$HOME" "$(hostname)" "$(uname -sr)"'
)
CHECK_REPLY = re.compile(r"lldrv\|(\d+)\|([^|\n]*)\|(admin|standard)\|(agent)?\|([^|\n]*)\|([^|\n]*)\|([^|\r\n]*)")
# The border of a dialog that a TUI draws: a box corner or a horizontal rule.
BORDER_TOP = re.compile(r"^\s*([╭┌]|[─━═]{10,}\s*$|-{10,}\s*$)")
BORDER_END = re.compile(r"^\s*([╰└]|[─━═]{10,}\s*$|-{10,}\s*$)")
ANSI = re.compile(r"\x1b(\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(\x07|\x1b\\)|[@-Z\\-_])")


class Stop(Exception):
    """Ends the run. The status is INCONCLUSIVE unless said otherwise."""

    def __init__(self, reason, status="INCONCLUSIVE", lines=()):
        super().__init__(reason)
        self.reason, self.status, self.lines = reason, status, list(lines)
        self.prompts, self.screen = [], []


class StepError(ValueError):
    pass


# --- Screen ------------------------------------------------------------------


def char_width(ch):
    if unicodedata.combining(ch) or unicodedata.category(ch) in ("Mn", "Me", "Cf"):
        return 0
    return 2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1


class Screen:
    """A small VT100/xterm screen: enough to read the text that a TUI draws.

    It keeps lines that scroll off the main screen, and answers the queries
    that a terminal answers (cursor position, status, device attributes).
    """

    def __init__(self, rows=ROWS, cols=COLS):
        self.rows, self.cols = rows, cols
        self.history = []
        self.dropped = 0  # lines dropped from the front of history
        self.replies = []
        self.decoder = codecs.getincrementaldecoder("utf-8")("replace")
        self.state, self.seq = "text", ""
        self.main = self.blank()
        self.grid = self.main
        self.alt = False
        self.x = self.y = 0
        self.top, self.bottom = 0, rows - 1
        self.wrap_next = False
        self.saved = (0, 0)

    def blank(self):
        return [[" "] * self.cols for _ in range(self.rows)]

    def text(self):
        return "\n".join("".join(row).rstrip() for row in self.grid)

    def history_since(self, mark):
        return self.history[max(0, mark - self.dropped) :]

    def history_mark(self):
        return self.dropped + len(self.history)

    def feed(self, data):
        for ch in self.decoder.decode(data):
            self.char(ch)

    def char(self, ch):
        state = self.state
        if state == "text":
            if ch == "\x1b":
                self.state = "esc"
            elif ch >= " " and ch != "\x7f":
                self.put(ch)
            else:
                self.control(ch)
        elif state == "esc":
            self.escape(ch)
        elif state == "csi":
            self.seq += ch
            if "@" <= ch <= "~":
                self.state = "text"
                self.csi(self.seq)
        elif state in ("osc", "dcs"):
            if ch == "\x07":
                self.state = "text"
            elif ch == "\x1b":
                self.state = state + "-esc"
        elif state in ("osc-esc", "dcs-esc"):
            self.state = "text" if ch == "\\" else state[:3]
        elif state == "charset":
            self.state = "text"

    def control(self, ch):
        if ch == "\r":
            self.x, self.wrap_next = 0, False
        elif ch in "\n\x0b\x0c":
            self.linefeed()
        elif ch == "\b":
            self.x, self.wrap_next = max(0, self.x - 1), False
        elif ch == "\t":
            self.x = min(self.cols - 1, (self.x // 8 + 1) * 8)

    def escape(self, ch):
        self.state = "text"
        if ch == "[":
            self.state, self.seq = "csi", ""
        elif ch == "]":
            self.state = "osc"
        elif ch in "PX^_":
            self.state = "dcs"
        elif ch in "()*+":
            self.state = "charset"
        elif ch == "7":
            self.saved = (self.x, self.y)
        elif ch == "8":
            self.x, self.y = self.saved
        elif ch == "D":
            self.linefeed()
        elif ch == "E":
            self.x = 0
            self.linefeed()
        elif ch == "M":
            if self.y == self.top:
                self.scroll_down(1)
            else:
                self.y = max(0, self.y - 1)
        elif ch == "c":
            self.__init__(self.rows, self.cols)

    def put(self, ch):
        width = char_width(ch)
        if width == 0:
            x = max(0, self.x - (0 if self.wrap_next else 1))
            self.grid[self.y][x] += ch
            return
        if self.wrap_next or (width == 2 and self.x == self.cols - 1):
            self.x, self.wrap_next = 0, False
            self.linefeed()
        self.grid[self.y][self.x] = ch
        if width == 2:
            self.grid[self.y][self.x + 1] = ""
        self.x += width
        if self.x >= self.cols:
            self.x, self.wrap_next = self.cols - 1, True

    def linefeed(self):
        self.wrap_next = False
        if self.y == self.bottom:
            self.scroll_up(1)
        elif self.y < self.rows - 1:
            self.y += 1

    def scroll_up(self, n):
        for _ in range(min(n, self.bottom - self.top + 1)):
            line = self.grid.pop(self.top)
            if self.top == 0 and not self.alt:
                self.history.append("".join(line).rstrip())
                if len(self.history) > HISTORY:
                    del self.history[0]
                    self.dropped += 1
            self.grid.insert(self.bottom, [" "] * self.cols)

    def scroll_down(self, n):
        for _ in range(min(n, self.bottom - self.top + 1)):
            del self.grid[self.bottom]
            self.grid.insert(self.top, [" "] * self.cols)

    def erase(self, row, start, end):
        for i in range(max(0, start), min(self.cols, end)):
            self.grid[row][i] = " "

    def csi(self, seq):
        final, body = seq[-1], seq[:-1]
        private = body[:1] if body[:1] in "?><=" else ""
        body = body[len(private) :].rstrip(" !\"#$%&'()*+,-./")
        params = [int(p) if p.isdigit() else 0 for p in body.split(";")] if body else []

        def arg(i=0, default=1):
            return params[i] if len(params) > i and params[i] else default

        self.wrap_next = False
        if private == "?" and final in "hl":
            if set(params) & {47, 1047, 1049}:
                self.switch_alt(final == "h", 1049 in params)
            return
        if private == ">" and final == "c":
            self.replies.append("\x1b[>0;0;0c")
            return
        if private:
            return
        if final == "A":
            self.y = max(self.top if self.y >= self.top else 0, self.y - arg())
        elif final == "B":
            self.y = min(self.bottom if self.y <= self.bottom else self.rows - 1, self.y + arg())
        elif final == "C":
            self.x = min(self.cols - 1, self.x + arg())
        elif final == "D":
            self.x = max(0, self.x - arg())
        elif final == "E":
            self.x, self.y = 0, min(self.rows - 1, self.y + arg())
        elif final == "F":
            self.x, self.y = 0, max(0, self.y - arg())
        elif final in "G`":
            self.x = min(self.cols - 1, arg() - 1)
        elif final in "Hf":
            self.y, self.x = min(self.rows - 1, arg(0) - 1), min(self.cols - 1, arg(1) - 1)
        elif final == "d":
            self.y = min(self.rows - 1, arg() - 1)
        elif final == "J":
            mode = arg(0, 0)
            if mode == 0:
                self.erase(self.y, self.x, self.cols)
                for row in range(self.y + 1, self.rows):
                    self.erase(row, 0, self.cols)
            elif mode == 1:
                self.erase(self.y, 0, self.x + 1)
                for row in range(self.y):
                    self.erase(row, 0, self.cols)
            else:
                for row in range(self.rows):
                    self.erase(row, 0, self.cols)
        elif final == "K":
            mode = arg(0, 0)
            start, end = {0: (self.x, self.cols), 1: (0, self.x + 1)}.get(mode, (0, self.cols))
            self.erase(self.y, start, end)
        elif final in "LM" and self.top <= self.y <= self.bottom:
            for _ in range(min(arg(), self.bottom - self.y + 1)):
                if final == "L":
                    del self.grid[self.bottom]
                    self.grid.insert(self.y, [" "] * self.cols)
                else:
                    del self.grid[self.y]
                    self.grid.insert(self.bottom, [" "] * self.cols)
        elif final == "P":
            row = self.grid[self.y]
            n = min(arg(), self.cols - self.x)
            self.grid[self.y] = row[: self.x] + row[self.x + n :] + [" "] * n
        elif final == "@":
            row = self.grid[self.y]
            n = min(arg(), self.cols - self.x)
            self.grid[self.y] = (row[: self.x] + [" "] * n + row[self.x :])[: self.cols]
        elif final == "X":
            self.erase(self.y, self.x, self.x + arg())
        elif final == "S":
            self.scroll_up(arg())
        elif final == "T":
            self.scroll_down(arg())
        elif final == "r":
            top, bottom = arg(0) - 1, arg(1, self.rows) - 1
            if 0 <= top < bottom < self.rows:
                self.top, self.bottom = top, bottom
                self.x = self.y = 0
        elif final == "s":
            self.saved = (self.x, self.y)
        elif final == "u":
            self.x, self.y = self.saved
        elif final == "n" and arg(0, 0) == 6:
            self.replies.append(f"\x1b[{self.y + 1};{self.x + 1}R")
        elif final == "n" and arg(0, 0) == 5:
            self.replies.append("\x1b[0n")
        elif final == "c" and arg(0, 0) == 0:
            self.replies.append("\x1b[?62;22c")
        elif final == "t" and arg(0, 0) == 18:
            self.replies.append(f"\x1b[8;{self.rows};{self.cols}t")

    def switch_alt(self, on, save_cursor):
        if on and not self.alt:
            if save_cursor:
                self.saved = (self.x, self.y)
            self.alt, self.grid = True, self.blank()
        elif not on and self.alt:
            self.alt, self.grid = False, self.main
            if save_cursor:
                self.x, self.y = self.saved


# --- Redaction ---------------------------------------------------------------

DOC_NETS = [ipaddress.ip_network(n) for n in ("192.0.2.0/24", "198.51.100.0/24", "203.0.113.0/24", "127.0.0.0/8")]
IPV4 = re.compile(r"(?<![\d.])(\d{1,3}(?:\.\d{1,3}){3})(?![\d.])")
LONG = re.compile(r"[A-Za-z0-9+/=_-]{40,}")
PATTERNS = [
    (re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----.*?(-----END [A-Z0-9 ]*PRIVATE KEY-----|\Z)", re.S), "[key]"),
    (re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----"), "[key]"),
    (re.compile(r"\bsk-ant-[A-Za-z0-9_-]+"), "[token]"),
    (re.compile(r"\b(?:gh[pousr]|github_pat|glpat)[_-][A-Za-z0-9_-]{16,}"), "[token]"),
    (re.compile(r"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"), "[token]"),
    (re.compile(r"\bxox[abposr]-[A-Za-z0-9-]{10,}"), "[token]"),
    (re.compile(r"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}"), "[token]"),
    (re.compile(r"(?i)\b(bearer)\s+\S+"), r"\1 [value]"),
    (
        re.compile(r"(?i)\b(password|passwd|passphrase|secret|token|api[_-]?key|BW_SESSION)(\s*[:=]\s*)(\S+)"),
        r"\1\2[value]",
    ),
    (re.compile(r"\b[0-9a-fA-F]{32,}\b"), "[long value]"),
    (re.compile(r"(/Users/|/home/|/var/home/)(?!\[)[^/\s'\"]+"), r"\1[user]"),
    (re.compile(r"\b[\w.+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+\b"), "[address]"),
]


def mixed(value):
    """A long value with digits and both cases looks like a key, not a path."""
    return all(re.search(p, value) for p in ("[0-9]", "[a-z]", "[A-Z]"))


class Redactor:
    """Best effort only: it can miss a secret, and it can hide harmless text."""

    def __init__(self, literals=()):
        self.literals = set()
        for value in literals:
            self.add(value)

    def add(self, value):
        value = str(value or "").strip()
        if len(value) >= 3 and value not in ("/", "/Users", "/home"):
            self.literals.add(value)

    def __call__(self, text):
        for value in sorted(self.literals, key=len, reverse=True):
            pattern = r"(?<![A-Za-z0-9])" + re.escape(value) + r"(?![A-Za-z0-9])"
            text = re.sub(pattern, "[private]", text, flags=re.I)
        for pattern, replacement in PATTERNS:
            text = pattern.sub(replacement, text)
        text = LONG.sub(lambda m: "[long value]" if mixed(m.group()) else m.group(), text)

        def address(match):
            try:
                ip = ipaddress.ip_address(match.group(1))
            except ValueError:
                return match.group()
            return match.group() if any(ip in net for net in DOC_NETS) else "[address]"

        return IPV4.sub(address, text)


# --- Step file ---------------------------------------------------------------

STEP_FIELDS = {
    "type": ({"text"}, {"enter"}),
    "key": ({"key"}, {"repeat"}),
    "expect": (set(), {"text", "regex", "timeout", "mark"}),
    "answer": ({"prompt", "keys", "because"}, {"timeout", "quiet", "require", "require_regex"}),
    "record": ({"name"}, {"history", "settle"}),
    "wait": ({"seconds"}, set()),
    "settle": (set(), {"seconds", "timeout"}),
    "hold": (set(), {"timeout"}),
    "expect_exit": (set(), {"timeout"}),
}
TEST_FIELDS = {"id", "steps", "title", "variant", "mode", "start", "marker", "control", "probes", "check"}
NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9 ._:-]{0,63}$")


def printable(text):
    return all(ch == " " or (ch.isprintable() and not ch.isspace()) for ch in text)


def number(step, field, default, low, high):
    value = step.get(field, default)
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not low <= value <= high:
        raise StepError(f"{field} must be a number from {low} to {high}")
    return float(value)


def key_ok(key):
    return key in KEYS or (isinstance(key, str) and len(key) == 1 and printable(key))


def load_steps(path):
    """Read and check a step file. Refuses anything it does not know."""
    try:
        data = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise StepError(f"cannot read the step file: {exc}") from None
    if not isinstance(data, dict) or set(data) - {"version", "prompts", "redact", "tests"}:
        raise StepError("the step file has keys other than version, prompts, redact and tests")
    if data.get("version") != 1:
        raise StepError("version must be 1")
    prompts = [dict(p) for p in BUILTIN_PROMPTS]
    for prompt in data.get("prompts", []):
        if not isinstance(prompt, dict) or set(prompt) - {"name", "regex", "fallback"} or "regex" not in prompt:
            raise StepError("a prompt has name, regex and optional fallback")
        if not NAME.match(str(prompt.get("name", ""))) or prompt["name"] in {p["name"] for p in prompts}:
            raise StepError(f"bad or repeated prompt name: {prompt.get('name')!r}")
        prompts.append(prompt)
    for prompt in prompts:
        try:
            prompt["compiled"] = re.compile(prompt["regex"])
        except re.error as exc:
            raise StepError(f"prompt {prompt['name']}: {exc}") from None
    names = {p["name"] for p in prompts}
    redact = data.get("redact", [])
    if not isinstance(redact, list) or not all(isinstance(v, str) for v in redact):
        raise StepError("redact is a list of strings")
    tests, seen = data.get("tests"), set()
    if not isinstance(tests, list) or not tests:
        raise StepError("tests is a non-empty list")
    for test in tests:
        if not isinstance(test, dict) or set(test) - TEST_FIELDS or not isinstance(test.get("steps"), list):
            raise StepError(f"a test has id, steps and only these other fields: {sorted(TEST_FIELDS)}")
        if not NAME.match(str(test.get("id", ""))) or test["id"] in seen:
            raise StepError(f"bad or repeated test id: {test.get('id')!r}")
        seen.add(test["id"])
        for i, step in enumerate(test["steps"], 1):
            try:
                check_step(step, names)
            except StepError as exc:
                raise StepError(f"test {test['id']}, step {i}: {exc}") from None
    return {"prompts": prompts, "redact": redact, "tests": tests}


def check_step(step, prompt_names):
    if not isinstance(step, dict) or step.get("do") not in STEP_FIELDS:
        raise StepError(f"do must be one of {sorted(STEP_FIELDS)}")
    need, may = STEP_FIELDS[step["do"]]
    fields = set(step) - {"do", "note"}
    if need - fields or fields - need - may:
        raise StepError(f"{step['do']} needs {sorted(need)} and may have {sorted(may)}")
    kind = step["do"]
    if kind == "type":
        text = step["text"]
        if not isinstance(text, str) or not 1 <= len(text) <= 2000 or not printable(text):
            raise StepError("text must be 1 to 2000 printable characters; use key for other keys")
        if not isinstance(step.get("enter", True), bool):
            raise StepError("enter must be true or false")
    elif kind == "key":
        if not key_ok(step["key"]):
            raise StepError(f"unknown key {step['key']!r}")
        number(step, "repeat", 1, 1, 20)
    elif kind == "expect":
        if ("text" in step) == ("regex" in step):
            raise StepError("expect needs text or regex")
        if "regex" in step:
            try:
                re.compile(step["regex"])
            except re.error as exc:
                raise StepError(str(exc)) from None
        if not isinstance(step.get("text", step.get("regex")), str) or not step.get("text", step.get("regex")):
            raise StepError("text or regex must be a non-empty string")
        if "mark" in step and not NAME.match(str(step["mark"])):
            raise StepError("bad mark name")
        number(step, "timeout", 60, 0.1, 3600)
    elif kind == "answer":
        if step["prompt"] not in prompt_names:
            raise StepError(f"unknown prompt {step['prompt']!r}")
        keys = step["keys"]
        if not isinstance(keys, list) or not 1 <= len(keys) <= 10 or not all(key_ok(k) for k in keys):
            raise StepError("keys is a list of 1 to 10 key names or single characters")
        if not isinstance(step["because"], str) or len(step["because"].strip()) < 10:
            raise StepError("because must quote the written step that says to answer this prompt")
        number(step, "timeout", 60, 0.1, 3600)
        number(step, "quiet", QUIET, 0, 10)
        if "require" in step and "require_regex" in step:
            raise StepError("an answer has require or require_regex, not both")
        if "require" in step:
            text = step["require"]
            if not isinstance(text, str) or not 1 <= len(text) <= 2000 or not printable(text):
                raise StepError("require must be 1 to 2000 printable characters")
        if "require_regex" in step:
            if not isinstance(step["require_regex"], str) or not step["require_regex"]:
                raise StepError("require_regex must be a non-empty string")
            try:
                re.compile(step["require_regex"])
            except re.error as exc:
                raise StepError(f"require_regex: {exc}") from None
    elif kind == "record":
        if not NAME.match(str(step["name"])):
            raise StepError("bad record name")
        if not isinstance(step.get("history", False), bool):
            raise StepError("history must be true or false")
        number(step, "settle", 1, 0, 60)
    elif kind == "wait":
        number(step, "seconds", 0, 0, 3600)
    elif kind == "settle":
        number(step, "seconds", 1, 0.1, 60)
        number(step, "timeout", 30, 0.1, 3600)
    elif kind in ("hold", "expect_exit"):
        number(step, "timeout", 3600 if kind == "hold" else 30, 0.1, 7200)


# --- SSH ---------------------------------------------------------------------

DEST = re.compile(r"^([A-Za-z0-9_][A-Za-z0-9._-]{0,63})@([A-Za-z0-9][A-Za-z0-9.-]{0,252}|\[[0-9A-Fa-f:.]+\])$")


def ssh_command(ssh, dest, key, known_hosts, port=None):
    """The kit's SSH options, plus: no user config, no agent, no prompts."""
    command = [ssh, "-F", "none", "-a", "-x", "-t"]
    for option in (
        "ControlMaster=no",
        "ControlPath=none",
        "IdentitiesOnly=yes",
        "IdentityAgent=none",
        "BatchMode=yes",
        "StrictHostKeyChecking=yes",
        f"UserKnownHostsFile={known_hosts}",
        "GlobalKnownHostsFile=/dev/null",
        "UpdateHostKeys=no",
        "ClearAllForwardings=yes",
        "PermitLocalCommand=no",
        "ServerAliveInterval=15",
        "ServerAliveCountMax=4",
        "ConnectTimeout=20",
    ):
        command += ["-o", option]
    command += ["-i", key]
    if port:
        command += ["-p", str(port)]
    return command + ["--", dest]


def check_target(dest, key, known_hosts, port):
    problems = []
    if not dest or not DEST.match(dest):
        problems.append("the destination must be ACCOUNT@HOST, with no options or spaces")
    for label, value in (("key file", key), ("known_hosts file", known_hosts)):
        path = Path(value or "")
        if not value or not path.is_absolute() or path.is_symlink() or not path.is_file():
            problems.append(f"the {label} must be an absolute path to a regular file, not a link")
    if key and Path(key).is_file() and Path(key).stat().st_mode & 0o077:
        problems.append("the key file must be readable only by its owner")
    if known_hosts and Path(known_hosts).is_file() and Path(known_hosts).stat().st_size == 0:
        problems.append("the known_hosts file is empty: add the test host's key by hand first")
    if port is not None and not (isinstance(port, int) and 1 <= port <= 65535):
        problems.append("the port must be from 1 to 65535")
    return problems


def child_env():
    """A minimal environment: nothing from herdr, tmux, an agent or Claude Code."""
    env = {"TERM": "xterm-256color", "LANG": "en_US.UTF-8"}
    for name in ("PATH", "HOME", "USER", "LOGNAME", "TMPDIR"):
        if name in os.environ:
            env[name] = os.environ[name]
    return env


# --- Session -----------------------------------------------------------------


class Terminal:
    """The SSH client in a pseudo-terminal that only this process can write to."""

    def __init__(self, command, rows=ROWS, cols=COLS, env=None):
        self.screen = Screen(rows, cols)
        self.raw = ""
        self.exit_status = None
        self.changed = time.monotonic()
        pid, fd = pty.fork()
        if pid == 0:  # child
            try:
                fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
                # An argument list, no shell: the SSH client with the options built above.
                os.execve(command[0], command, env if env is not None else child_env())  # noqa: S606
            finally:
                os._exit(127)
        self.pid, self.fd = pid, fd

    def alive(self):
        if self.exit_status is None:
            pid, status = os.waitpid(self.pid, os.WNOHANG)
            if pid:
                self.exit_status = os.waitstatus_to_exitcode(status)
        return self.exit_status is None and self.fd is not None

    def pump(self, timeout):
        """Read what is there. Returns False once the connection is gone."""
        if self.fd is None:
            return False
        ready, _, _ = select.select([self.fd], [], [], timeout)
        if not ready:
            return self.alive()
        try:
            data = os.read(self.fd, 65536)
        except OSError as exc:
            if exc.errno not in (errno.EIO, errno.EBADF):
                raise
            data = b""
        if not data:
            self.close()
            return False
        self.screen.feed(data)
        self.raw = (self.raw + ANSI.sub("", data.decode("utf-8", "replace")))[-20000:]
        self.changed = time.monotonic()
        while self.screen.replies:
            self.write(self.screen.replies.pop(0))
        return True

    def write(self, text):
        if self.fd is not None:
            with contextlib.suppress(OSError):
                os.write(self.fd, text.encode("utf-8"))

    def close(self):
        if self.fd is not None:
            with contextlib.suppress(OSError):
                os.close(self.fd)
            self.fd = None
        for sig, wait in ((signal.SIGHUP, 5), (signal.SIGKILL, 5)):
            deadline = time.monotonic() + wait
            while self.exit_status is None and time.monotonic() < deadline:
                pid, status = os.waitpid(self.pid, os.WNOHANG)
                if pid:
                    self.exit_status = os.waitstatus_to_exitcode(status)
                    break
                with contextlib.suppress(ProcessLookupError):
                    os.kill(self.pid, sig)
                time.sleep(0.05)


class Results:
    """Appends each event to results.jsonl at once, and writes results.md last."""

    def __init__(self, out, redact):
        self.out, self.redact = Path(out), redact
        self.out.mkdir(mode=0o700)
        self.events = []
        path = self.out / "results.jsonl"
        self.log = open(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w", encoding="utf-8")  # noqa: SIM115

    def event(self, kind, **fields):
        entry = {"time": local_time(), "event": kind}
        entry.update({k: self.clean(v) for k, v in fields.items()})
        self.events.append(entry)
        self.log.write(json.dumps(entry, ensure_ascii=False) + "\n")
        self.log.flush()
        return entry

    def clean(self, value):
        if isinstance(value, str):
            return self.redact(value)
        if isinstance(value, list):
            return [self.clean(v) for v in value]
        if isinstance(value, dict):
            return {k: self.clean(v) for k, v in value.items()}
        return value

    def close(self, header, tests):
        self.log.close()
        text = self.redact(markdown(header, tests, self.events))
        fd = os.open(self.out / "results.md", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with open(fd, "w", encoding="utf-8") as handle:
            handle.write(text)


def local_time():
    return time.strftime("%Y-%m-%d %H:%M:%S %z")


class Driver:
    def __init__(self, terminal, steps, results):
        self.term, self.steps, self.results = terminal, steps, results
        self.allowed = None
        self.held = False
        self.facts = {}

    # Every wait goes through here, so a prompt or a lost connection stops it.
    def until(self, done, timeout, what):
        deadline = time.monotonic() + timeout
        while True:
            alive = self.term.pump(0.05)
            self.check_prompts()
            if done():
                return
            if not alive:
                status = self.term.exit_status
                raise Stop(f"connection lost while waiting for {what} (ssh exit status {status})")
            if time.monotonic() >= deadline:
                raise Stop(f"timeout after {timeout:g} s while waiting for {what}")

    def visible_prompts(self):
        text = self.term.screen.text()
        found = [p for p in self.steps["prompts"] if p["compiled"].search(text)]
        specific = [p for p in found if not p.get("fallback")]
        return specific or found

    def check_prompts(self):
        for prompt in self.visible_prompts():
            if prompt["name"] != self.allowed:
                lines = [ln for ln in self.term.screen.text().splitlines() if prompt["compiled"].search(ln)]
                raise Stop(f"a prompt that no step covers: {prompt['name']}", lines=lines[:5])

    def account_check(self, dest):
        # Wait for the first output and a quiet second, then type the check.
        self.until(lambda: self.term.raw, 30, "the remote shell")
        self.until(lambda: time.monotonic() - self.term.changed > 1, 30, "the remote shell to settle")
        self.term.write(CHECK_COMMAND + "\r")
        self.until(lambda: CHECK_REPLY.search(self.term.raw), 30, "the account check")
        uid, name, group, agent, home, host, system = CHECK_REPLY.search(self.term.raw).groups()
        for value in (name, home, host, host.split(".")[0]):
            self.results.redact.add(value)
        self.facts = {"uid_is_root": uid == "0", "standard": group == "standard", "agent": bool(agent), "os": system}
        self.results.event("account-check", **self.facts)
        if uid == "0" or group != "standard":
            raise Stop(
                "the remote account is root or an administrator; the driver runs only in a standard test account"
            )
        if name.lower() != dest.split("@", 1)[0].lower():
            raise Stop("the remote account is not the one in the destination")
        if agent:
            raise Stop("the remote session has SSH_AUTH_SOCK; agent forwarding must be off")

    def run_test(self, test):
        for index, step in enumerate(test["steps"], 1):
            self.results.event("step", test=test["id"], step=index, do=step["do"])
            getattr(self, "do_" + step["do"])(step, test)

    # Before anything is typed, no prompt may be on screen: text for a session
    # never goes into a dialog. A prompt that appears after typing is checked
    # by the next step, which may be the answer to it.
    def do_type(self, step, test):
        self.pause(0.1, check=True)
        self.term.write(step["text"])
        if step.get("enter", True):
            self.pause(0.3)
            self.check_prompts()
            self.term.write("\r")
        self.pause(0.2)

    def do_key(self, step, test):
        for _ in range(int(step.get("repeat", 1))):
            self.pause(0.1, check=True)
            self.term.write(KEYS.get(step["key"], step["key"]))
            self.pause(0.15)

    def pause(self, seconds, check=False):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            alive = self.term.pump(0.05)
            if not check:
                if not alive:
                    return  # the next step finds out, and expect_exit allows it
                continue
            self.check_prompts()
            if not alive:
                raise Stop(f"connection lost (ssh exit status {self.term.exit_status})")

    def add_screen(self, stop):
        """Keep the prompts on screen and the screen's last lines, so a person sees why."""
        if stop.screen or stop.status != "INCONCLUSIVE":
            return
        rows = self.term.screen.text().splitlines()
        while rows and not rows[-1].strip():
            rows.pop()
        stop.prompts = [p["name"] for p in self.visible_prompts()]
        stop.screen = rows[-SCREEN_TAIL:]

    def do_expect(self, step, test):
        mark = self.term.screen.history_mark()
        pattern = re.compile(step["regex"] if "regex" in step else re.escape(step["text"]))

        def seen():
            text = "\n".join(self.term.screen.history_since(mark) + [self.term.screen.text()])
            return pattern.search(text)

        try:
            self.until(seen, number(step, "timeout", 60, 0.1, 3600), f"expected text in step {step['do']}")
        except Stop as stop:
            self.add_screen(stop)
            raise
        if "mark" in step:
            self.results.event("mark", test=test["id"], name=step["mark"])

    def prompt_block(self, prompt):
        """The lines of one dialog: from the box top or rule above the prompt's
        line to the next box bottom or rule. None if there is no such border."""
        rows = self.term.screen.text().splitlines()
        # The last match: the open dialog is at the bottom, older text above it.
        anchor = next((i for i in range(len(rows) - 1, -1, -1) if prompt["compiled"].search(rows[i])), None)
        if anchor is None:
            return None
        top = next((i for i in range(anchor, -1, -1) if BORDER_TOP.match(rows[i]) or BORDER_END.match(rows[i])), None)
        if top is None or not BORDER_TOP.match(rows[top]):
            return None  # no border, or the bottom of another box: no own top border
        end = next((i for i in range(anchor + 1, len(rows)) if BORDER_END.match(rows[i])), len(rows))
        return rows[top : end + 1]

    def do_answer(self, step, test):
        name = step["prompt"]
        self.allowed = name
        try:
            timeout = number(step, "timeout", 60, 0.1, 3600)
            quiet = number(step, "quiet", QUIET, 0, 10)

            def shown():
                return next((p for p in self.visible_prompts() if p["name"] == name), None)

            self.until(shown, timeout, f"prompt {name}")
            # A full-screen program may still draw, or not read input yet: keys
            # sent at once were lost in the first real runs.
            if quiet:
                self.until(lambda: time.monotonic() - self.term.changed >= quiet, timeout, f"prompt {name} to be quiet")
            prompt = shown()
            if prompt is None:
                raise Stop(f"prompt {name} closed before the answer; nothing pressed")
            if "require" in step or "require_regex" in step:
                block = self.prompt_block(prompt)
                if block is None:
                    raise Stop(f"no border found around prompt {name}, so its text cannot be checked; nothing pressed")
                text = "\n".join(block)
                found = step["require"] in text if "require" in step else re.search(step["require_regex"], text)
                if not found:
                    raise Stop(f"the required text is not shown in prompt {name}; nothing pressed")
            self.results.event("answer", test=test["id"], prompt=name, because=step["because"])
            for key in step["keys"]:
                self.term.write(KEYS.get(key, key))
                self.pause(0.15)
            self.until(lambda: not self.visible_prompts(), timeout, f"prompt {name} to close after the answer")
        except Stop as stop:
            self.add_screen(stop)
            raise
        finally:
            self.allowed = None

    def do_record(self, step, test):
        settle = number(step, "settle", 1, 0, 60)
        if settle:
            self.do_settle({"seconds": settle, "timeout": max(30, settle * 4)}, test)
        lines = list(self.term.screen.history) if step.get("history") else []
        text = "\n".join(lines + [self.term.screen.text()]).strip("\n")
        self.results.event("record", test=test["id"], name=step["name"], text=text)

    def do_wait(self, step, test):
        self.pause(number(step, "seconds", 0, 0, 3600), check=True)

    def do_settle(self, step, test):
        quiet = number(step, "seconds", 1, 0.1, 60)
        self.until(
            lambda: time.monotonic() - self.term.changed >= quiet,
            number(step, "timeout", 30, 0.1, 3600),
            "the screen to settle",
        )

    def do_hold(self, step, test):
        self.held = False
        self.results.event("hold", test=test["id"], pid=os.getpid())
        self.until(lambda: self.held, number(step, "timeout", 3600, 0.1, 7200), "SIGUSR1 to end the hold")

    def do_expect_exit(self, step, test):
        timeout = number(step, "timeout", 30, 0.1, 7200)
        deadline = time.monotonic() + timeout
        while self.term.pump(0.05):
            self.check_prompts()
            if time.monotonic() >= deadline:
                raise Stop(f"timeout after {timeout:g} s while waiting for the connection to close")
        self.term.close()
        if self.term.exit_status != 0:
            raise Stop(f"the connection closed with ssh exit status {self.term.exit_status}")
        raise Stop("closed as the steps say", status="CLOSED")


def run(steps, command, out, consent, literals=(), dest="", rows=ROWS, cols=COLS, env=None):
    """Run every test of a checked step file. Returns the list of test results."""
    redact = Redactor([*literals, *steps["redact"]])
    results = Results(out, redact)
    tests = [{"id": t["id"], "meta": t, "status": "NOT RUN", "reason": ""} for t in steps["tests"]]
    header = {"consent": consent, "date": local_time(), "os": "", "started": False}
    term = None

    def on_signal(signum, frame):
        raise Stop(f"stopped by signal {signal.Signals(signum).name}")

    def on_hold(signum, frame):
        if driver is not None:
            driver.held = True

    driver = None
    old = {s: signal.signal(s, on_signal) for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP)}
    old[signal.SIGUSR1] = signal.signal(signal.SIGUSR1, on_hold)
    current = None
    try:
        results.event("start", tests=[t["id"] for t in tests], consent=consent)
        term = Terminal(command, rows, cols, env)
        header["started"] = True
        driver = Driver(term, steps, results)
        try:
            driver.account_check(dest)
            header["os"] = driver.facts.get("os", "")
            for current in tests:
                driver.run_test(current["meta"])
                current["status"] = "TO JUDGE"
                current["reason"] = "every step ran; a person judges the records against the README"
                results.event("test-end", test=current["id"], status=current["status"])
                current = None
        except Stop as stop:
            if current is None and stop.status == "CLOSED":
                pass
            elif current is not None and stop.status == "CLOSED":
                current["status"] = "TO JUDGE"
                current["reason"] = "every step ran, and the connection closed as the steps say"
                results.event("test-end", test=current["id"], status=current["status"])
                rest = tests[tests.index(current) + 1 :]
                for test in rest:
                    test["reason"] = "not run: the connection was closed by an earlier test"
            else:
                target = current or (tests[0] if tests else None)
                if target is not None:
                    target["status"], target["reason"] = "INCONCLUSIVE", stop.reason
                    for test in tests[tests.index(target) + 1 :]:
                        test["reason"] = "not run: an earlier test stopped"
                results.event(
                    "stop",
                    test=target["id"] if target else "",
                    reason=stop.reason,
                    lines=stop.lines,
                    prompts=stop.prompts,
                    screen=stop.screen,
                )
    except Stop as stop:  # a signal outside a test
        for test in tests:
            if test["status"] == "NOT RUN":
                test["reason"] = stop.reason
        results.event("stop", reason=stop.reason)
    finally:
        for sig, handler in old.items():
            signal.signal(sig, handler)
        if term is not None:
            term.close()
            results.event("end", ssh_exit_status=term.exit_status)
        results.close(header, tests)
    return tests


def fence(text):
    longest = max((len(m) for m in re.findall(r"`+|~+", text)), default=0)
    return "~" * max(4, longest + 1)


def cell(value):
    return str(value or "").replace("|", "\\|").replace("\n", " ")


def markdown(header, tests, events):
    lines = [
        "# Prototype 1: results of a driver run",
        "",
        "Written by `driver.py`. **It judges nothing:** a person reads the records",
        "against the kit's README and fills in the result. Redaction is best effort.",
        "",
        "```text",
        "Group (safe subset / isolated):                  isolated",
        "Session kind (ssh / graphical / other):          ssh",
        "SSH client outside herdr panes and multiplexers: yes, in the driver's own pseudo-terminal",
        "Run by (person / driver with its own pty):       driver with its own pty",
        f"Consent for this run (note):                     {header['consent']}",
        f"Date:                                            {header['date']}",
        f"OS and version (uname -sr):                      {header['os']}",
        "Other accounts checked (kinds only), result:     (a person fills this in)",
        "```",
        "",
        "| Test | Exact variant and flags | Mode | New / continued / resumed / subagent | "
        "Marker or settings case | Positive control | Probe controls | Check | Driver status | Reason |",
        "|---|---|---|---|---|---|---|---|---|---|",
    ]
    for test in tests:
        meta = test["meta"]
        row = [meta["id"], meta.get("variant"), meta.get("mode"), meta.get("start"), meta.get("marker")]
        row += [meta.get("control"), meta.get("probes"), meta.get("check"), test["status"], test["reason"]]
        lines.append("| " + " | ".join(cell(v) for v in row) + " |")
    lines += ["", "## Records", ""]
    for event in events:
        if event["event"] == "mark":
            lines.append(f"- {event['test']}: `{event['name']}` seen at {event['time']}")
        elif event["event"] == "answer":
            lines.append(f"- {event['test']}: answered `{event['prompt']}` at {event['time']}: {event['because']}")
        elif event["event"] == "stop":
            lines.append(f"- stopped at {event['time']}: {event.get('reason', '')}")
            for line in event.get("lines", []):
                lines.append(f"  - prompt line: `{line.strip()}`")
            if event.get("prompts"):
                lines.append("  - prompts on screen: " + ", ".join(f"`{p}`" for p in event["prompts"]))
            if event.get("screen"):
                screen = "\n".join(event["screen"])
                marker = fence(screen)
                lines += ["", "Last lines of the screen when it stopped:", "", marker + "text", screen, marker, ""]
        elif event["event"] == "record":
            marker = fence(event["text"])
            lines += ["", f"### {event['test']}: {event['name']} ({event['time']})", "", marker + "text"]
            lines += [event["text"], marker, ""]
    return "\n".join(lines).rstrip() + "\n"


# --- Command line ------------------------------------------------------------


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="command", required=True)
    check = sub.add_parser("check", help="check a step file; connect nothing")
    check.add_argument("steps")
    go = sub.add_parser("run", help="run a step file over SSH")
    go.add_argument("steps")
    go.add_argument("--out", required=True, help="a new folder for the results")
    go.add_argument("--consent", required=True, help="a short note of the maintainer's consent for this run")
    go.add_argument("--dest", default=os.environ.get(ENV_NAMES["dest"]))
    go.add_argument("--key", default=os.environ.get(ENV_NAMES["key"]))
    go.add_argument("--known-hosts", default=os.environ.get(ENV_NAMES["known_hosts"]))
    go.add_argument("--port", type=int)
    args = parser.parse_args(argv)
    try:
        steps = load_steps(args.steps)
    except StepError as exc:
        print(f"driver: {exc}", file=sys.stderr)
        return 2
    if args.command == "check":
        count = sum(len(t["steps"]) for t in steps["tests"])
        answers = [
            f"  {t['id']}: answers {s['prompt']} with {s['keys']}"
            for t in steps["tests"]
            for s in t["steps"]
            if s["do"] == "answer"
        ]
        print(f"{len(steps['tests'])} tests, {count} steps. Prompts it may answer:")
        print("\n".join(answers) or "  none")
        return 0
    problems = check_target(args.dest, args.key, args.known_hosts, args.port)
    if len(args.consent.strip()) < 5:
        problems.append("--consent must note the maintainer's consent for this run")
    if Path(args.out).exists() or Path(args.out).is_symlink():
        problems.append("--out must not exist yet")
    ssh = shutil.which("ssh")
    if not ssh:
        problems.append("no ssh client on PATH")
    if problems:
        print("driver: " + "\ndriver: ".join(problems), file=sys.stderr)
        return 2
    literals = [args.dest, *args.dest.split("@"), args.key, args.known_hosts, str(Path.home()), getpass.getuser()]
    literals += [str(Path(args.key).parent), str(Path(args.known_hosts).parent), Path(args.key).name]
    command = ssh_command(ssh, args.dest, args.key, args.known_hosts, args.port)
    tests = run(steps, command, args.out, args.consent, literals, args.dest)
    for test in tests:
        print(f"{test['id']}: {test['status']} - {Redactor(literals)(test['reason'])}")
    print(f"Results: {Path(args.out) / 'results.md'}")
    return 0 if all(t["status"] == "TO JUDGE" for t in tests) else 3


if __name__ == "__main__":
    sys.exit(main())
