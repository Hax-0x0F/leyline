# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Check that the repo stays neutral and that its relative Markdown links work.

This is a safety net, not a replacement for review. Terms that are private
themselves go, one per line, in <git common dir>/info/neutral-denylist, which
Git never commits. The check never prints those terms.
"""

import ipaddress
import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parent.parent
THIS = Path(__file__).resolve()

HOME = re.compile(r"/(?:Users|home)/[A-Za-z0-9._-]+")
# The last part has letters only, so a pinned package (name@1.2.3) is not an address.
EMAIL = re.compile(r"[\w.+-]+@([\w-]+(?:\.[\w-]+)*\.[A-Za-z]{2,})")
# "==" marks a pinned version, which can also have four parts.
IPV4 = re.compile(r"(?<![\w.])(?<!==)\d{1,3}(?:\.\d{1,3}){3}(?![\w.])")
MAC = re.compile(r"(?<![\w:-])[0-9A-Fa-f]{2}(?:[:-][0-9A-Fa-f]{2}){5}(?![\w:-])")
WORDING = re.compile(
    r"\b(?:our (?:company|customers?|clients?|employer|office)|the owner(?:'s)?"
    r"|work use|(?:used|use) at work|internal use only)\b",
    re.IGNORECASE,
)
LINK = re.compile(r"\]\(([^)\s]+)\)")

EXAMPLE_DOMAINS = ("example.com", "example.org", "example.net", "example.invalid")
ALLOWED_NETWORKS = [
    ipaddress.ip_network(net)
    for net in ("192.0.2.0/24", "198.51.100.0/24", "203.0.113.0/24", "127.0.0.0/8", "0.0.0.0/32")
]
EXAMPLE_MAC = "00005e0053"


def git(*args: str) -> str:
    return subprocess.run(["git", *args], cwd=ROOT, check=True, capture_output=True, text=True).stdout


def denylist() -> list[str]:
    path = (ROOT / git("rev-parse", "--git-common-dir").strip() / "info" / "neutral-denylist").resolve()
    if not path.is_file():
        return []
    return [term.strip().casefold() for term in path.read_text(encoding="utf-8").splitlines() if term.strip()]


def line_problems(line: str) -> list[str]:
    found = []
    if HOME.search(line):
        found.append("home directory path")
    for match in EMAIL.finditer(line):
        domain = match[1].lower()
        if not any(domain == d or domain.endswith("." + d) for d in EXAMPLE_DOMAINS):
            found.append("email address outside the example domains")
    for match in IPV4.finditer(line):
        try:
            address = ipaddress.ip_address(match[0])
        except ValueError:
            continue
        if not any(address in net for net in ALLOWED_NETWORKS):
            found.append("IPv4 address outside the documentation ranges")
    for match in MAC.finditer(line):
        if not re.sub("[:-]", "", match[0]).lower().startswith(EXAMPLE_MAC):
            found.append("MAC address outside the documentation range")
    if WORDING.search(line):
        found.append("wording tied to one person or organisation")
    return found


def link_problems(path: Path, line: str) -> list[str]:
    found = []
    for match in LINK.finditer(line):
        target = unquote(match[1].split("#", 1)[0])
        if not target or re.match(r"[a-z][a-z0-9+.-]*:", target, re.IGNORECASE):
            continue
        if not (path.parent / target).exists():
            found.append(f"broken link: {target}")
    return found


def main() -> int:
    private = denylist()
    names = git("ls-files", "-z", "--cached", "--others", "--exclude-standard").split("\0")
    failed = 0
    for name in sorted(set(filter(None, names))):
        path = ROOT / name
        if any(term in name.casefold() for term in private):
            print("a file name contains a term from the local denylist")
            failed += 1
        if path.is_symlink() or not path.is_file():
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        for number, line in enumerate(text.splitlines(), 1):
            problems = [] if path.resolve() == THIS else line_problems(line)
            if any(term in line.casefold() for term in private):
                problems.append("term from the local denylist")
            if path.suffix == ".md":
                problems += link_problems(path, line)
            for problem in problems:
                print(f"{name}:{number}: {problem}")
                failed += 1
    print(f"neutrality and links: {failed} problem(s), {len(private)} local term(s)")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
