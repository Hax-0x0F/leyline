# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Check that the repo stays neutral, holds no workspace data, and has working links.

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
# An exact Alpine pin (name=1.2.3.4-r0). It needs both the package name and the
# revision, so an address after "=" or before "-r0" alone is still found.
ALPINE_PIN = re.compile(r"(?<![\w.+-])[a-z0-9][a-z0-9._+-]*=\d{1,3}(?:\.\d{1,3}){3}-r\d+(?![\w.-])")
# One separator throughout, as a MAC is written: a time range such as two times joined by "-" mixes
# separators. Six groups that are all clock fields (decimal, below 60) are a time range too. Same
# behaviour as the baseline's MAC rule in .baseline/check_repo.py.
MAC = re.compile(r"(?<![\w:-])[0-9A-Fa-f]{2}([:-])(?:[0-9A-Fa-f]{2}\1){4}[0-9A-Fa-f]{2}(?![\w:-])")
WORDING = re.compile(
    r"\b(?:our (?:company|customers?|clients?|employer|office)|the owner(?:'s)?"
    r"|work use|(?:used|use) at work|internal use only)\b",
    re.IGNORECASE,
)
LINK = re.compile(r"\]\(([^)\s]+)\)")
# A Leyline object: the schema key at the start of a line, in a data file or front matter.
OBJECT = re.compile(r"""^\s*["']?schema["']?\s*:\s*["']?leyline/v\d""")
OBJECT_SUFFIXES = {".yml", ".yaml", ".json", ".md"}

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


def line_problems(line: str, vendored: bool = False) -> list[str]:
    found = []
    if HOME.search(line):
        found.append("home directory path")
    # A vendored file keeps upstream's sample addresses, as in the baseline's
    # own check. Every other rule still applies to it.
    for match in [] if vendored else EMAIL.finditer(line):
        domain = match[1].lower()
        # SSH algorithm names such as sk-ssh-ed25519@openssh.com look like addresses.
        if domain == "openssh.com":
            continue
        if not any(domain == d or domain.endswith("." + d) for d in EXAMPLE_DOMAINS):
            found.append("email address outside the example domains")
    for match in IPV4.finditer(ALPINE_PIN.sub(" ", line)):
        try:
            address = ipaddress.ip_address(match[0])
        except ValueError:
            continue
        if not any(address in net for net in ALLOWED_NETWORKS):
            found.append("IPv4 address outside the documentation ranges")
    for match in MAC.finditer(line):
        groups = re.split("[:-]", match[0])
        if all(g.isdigit() and int(g) < 60 for g in groups):
            continue
        if not re.sub("[:-]", "", match[0]).lower().startswith(EXAMPLE_MAC):
            found.append("MAC address outside the documentation range")
    if WORDING.search(line):
        found.append("wording tied to one person or organisation")
    return found


def may_hold_objects(name: str) -> bool:
    """Synthetic objects belong in schema/<version>/examples/ or a directory named fixtures (ADR 0013)."""
    folders = Path(name).parts[:-1]
    return "fixtures" in folders or (len(folders) >= 3 and folders[0] == "schema" and folders[2] == "examples")


def boundary_problems(name: str) -> list[str]:
    path = Path(name)
    found = []
    if path.parts[0] == "handoff":
        found.append("private handoff notes must not be tracked")
    if path.name == ".gitmodules":
        found.append("submodules are not allowed")
    is_workspace = path.suffix.lower() == ".leyline" or path.name.lower() in {"leyline.yml", "leyline.yaml"}
    if is_workspace and not may_hold_objects(name):
        found.append("workspace file outside examples and fixtures")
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


def is_vendored(path: Path) -> bool:
    """A folder between the file and the repo root holds a VENDORED file."""
    folders = [folder for folder in path.parents if folder.is_relative_to(ROOT)]
    return any((folder / "VENDORED").exists() for folder in folders)


def main() -> int:
    private = denylist()
    names = git("ls-files", "-z", "--cached", "--others", "--exclude-standard").split("\0")
    failed = 0
    for name in sorted(set(filter(None, names))):
        path = ROOT / name
        for problem in boundary_problems(name):
            print(f"{name}: {problem}")
            failed += 1
        if any(term in name.casefold() for term in private):
            print("a file name contains a term from the local denylist")
            failed += 1
        if path.is_symlink() or not path.is_file():
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        check_objects = path.suffix.lower() in OBJECT_SUFFIXES and not may_hold_objects(name)
        vendored = is_vendored(path)
        in_code_block = False
        for number, line in enumerate(text.splitlines(), 1):
            if path.suffix.lower() == ".md" and line.lstrip().startswith("```"):
                in_code_block = not in_code_block
            problems = [] if path.resolve() == THIS else line_problems(line, vendored)
            if check_objects and not in_code_block and OBJECT.match(line):
                problems.append("Leyline object outside examples and fixtures")
            if any(term in line.casefold() for term in private):
                problems.append("term from the local denylist")
            if path.suffix == ".md":
                problems += link_problems(path, line)
            for problem in problems:
                print(f"{name}:{number}: {problem}")
                failed += 1
    print(f"neutrality, boundaries and links: {failed} problem(s), {len(private)} local term(s)")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
