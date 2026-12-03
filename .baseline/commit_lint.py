#!/usr/bin/env python3
"""Check commit messages against the baseline's Git rules.

Usage:
  commit_lint.py --file PATH        # the commit-msg hook
  commit_lint.py --range A..B       # CI: every commit in a range
  commit_lint.py --message TEXT     # one message
"""
import re
import subprocess
import sys

TYPES = "feat|fix|perf|refactor|docs|test|build|ci|chore|revert|style"
SUBJECT = re.compile(r"^(" + TYPES + r")(\([a-z0-9][a-z0-9._/-]*\))?!?: \S")
AUTOSQUASH = re.compile(r"^(fixup|squash|amend)! ")
GIT_REVERT = re.compile(r'^Revert ".+"$')
MAX_SUBJECT = 72
AI = r"(claude|anthropic|openai|chatgpt|codex|copilot|gemini|cursor|devin|\bai\b)"
ATTRIBUTION = [
    re.compile(r"^\s*co-authored-by:.*" + AI, re.I | re.M),
    re.compile(r"\bgenerated (with|by)\b.{0,30}" + AI, re.I),
    re.compile(r"claude\.ai/code|chatgpt\.com/codex", re.I),
    re.compile("\U0001F916"),
]
SCISSORS = "# ------------------------ >8 ------------------------"


def clean(message):
    message = message.split(SCISSORS, 1)[0]
    lines = [line.rstrip() for line in message.splitlines() if not line.startswith("#")]
    while lines and not lines[0]:
        lines.pop(0)
    return lines


def lint(message):
    lines = clean(message)
    if not lines:
        return ["empty message"]
    subject, problems = lines[0], []
    if not (SUBJECT.match(subject) or AUTOSQUASH.match(subject) or GIT_REVERT.match(subject)):
        problems.append(f"subject is not 'type(scope): summary' with type {TYPES.replace('|', ', ')}: {subject!r}")
    if len(subject) > MAX_SUBJECT:
        problems.append(f"subject is {len(subject)} characters (max {MAX_SUBJECT})")
    if subject.endswith("."):
        problems.append("subject ends with a period")
    if len(lines) > 1 and lines[1]:
        problems.append("leave a blank line after the subject")
    text = "\n".join(lines)
    for pattern in ATTRIBUTION:
        m = pattern.search(text)
        if m:
            problems.append(f"AI attribution is not allowed: {m.group(0).strip()!r}")
    return problems


def commits(rng):
    out = subprocess.run(
        ["git", "rev-list", "--reverse", "--parents", rng], capture_output=True, text=True, check=True
    ).stdout
    for line in out.splitlines():
        sha, *parents = line.split()
        msg = subprocess.run(
            ["git", "log", "-1", "--format=%B", sha], capture_output=True, text=True, check=True
        ).stdout
        yield sha, parents, msg


def main(argv):
    if len(argv) != 2 or argv[0] not in ("--file", "--range", "--message"):
        print(__doc__.strip(), file=sys.stderr)
        return 2
    mode, value = argv
    failed = False
    if mode == "--range":
        for sha, parents, msg in commits(value):
            problems = lint(msg)
            if len(parents) > 1:
                problems.append("merge commit; rebase or squash instead")
            for p in problems:
                print(f"{sha[:10]}: {p}")
            failed |= bool(problems)
    else:
        message = open(value, encoding="utf-8").read() if mode == "--file" else value
        problems = lint(message)
        for p in problems:
            print(f"commit message: {p}", file=sys.stderr)
        failed = bool(problems)
    if failed:
        print("Rules: AGENTS.md, section Git.", file=sys.stderr)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
