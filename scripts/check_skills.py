# /// script
# requires-python = ">=3.12"
# dependencies = ["pyyaml==6.0.3"]
# ///
"""Check the project skills in .claude/skills.

Each skill folder is named leyline-<name>, holds Markdown files only, and has a
SKILL.md whose frontmatter has exactly a matching name and a description. Skills
never pre-approve tools, add hooks or run commands when they load. The copy that
scripts/fetch_apple_hig.py downloads is never tracked. The skills that the
baseline manages (the .claude/skills folders in .baseline.json's "managed") are
left to the baseline's own hash check.
"""

import json
import re
import subprocess
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
SKILLS = ".claude/skills/"
LOCAL_COPY = SKILLS + "leyline-apple-hig/"
# The baseline creates these once and the project fills them in. The baseline's
# rules call them by name, so they keep it, and are checked like our own.
BASELINE_NAMED = {"verify"}
NAME = re.compile(r"leyline-[a-z0-9]+(?:-[a-z0-9]+)*")
FIELDS = {"name", "description"}
# `!` before a backtick or a fenced block opened with ```! runs a command when a skill loads.
DYNAMIC = re.compile(r"(?:^|\s)!`|^\s*(?:```|~~~)!", re.MULTILINE)


def skill_problems(folder: str, text: str) -> list[str]:
    if not text.startswith("---\n"):
        return ["SKILL.md must start with --- frontmatter"]
    head, separator, body = text[4:].partition("\n---\n")
    if not separator:
        return ["frontmatter is not closed with ---"]
    try:
        meta = yaml.safe_load(head)
    except yaml.YAMLError:
        return ["frontmatter is not valid YAML"]
    if not isinstance(meta, dict):
        return ["frontmatter must be a mapping"]
    found = []
    if set(meta) != FIELDS:
        found.append(f"frontmatter must have exactly {sorted(FIELDS)}, found {sorted(map(str, meta))}")
    if meta.get("name") != folder:
        found.append(f"name {meta.get('name')!r} does not match its folder {folder!r}")
    description = meta.get("description")
    if not isinstance(description, str) or not description.strip():
        found.append("description must be a non-empty string")
    elif len(description) > 1024 or re.search("[<>]", description):
        found.append("description must be at most 1024 characters, without < or >")
    if not body.strip():
        found.append("SKILL.md has no instructions")
    if DYNAMIC.search(body):
        found.append("SKILL.md must not run commands when it loads")
    return found


def managed_folders(root: Path) -> tuple[str, ...]:
    """The skill folders the baseline manages, from .baseline.json."""
    try:
        managed = json.loads((root / ".baseline.json").read_text(encoding="utf-8")).get("managed", {})
    except FileNotFoundError:
        return ()
    return tuple(sorted({SKILLS + key[len(SKILLS) :].split("/")[0] + "/" for key in managed if key.startswith(SKILLS)}))


def file_problems(names: list[str], root: Path = ROOT) -> list[str]:
    found = []
    managed = managed_folders(root)
    folders = set()
    for name in sorted(names):
        if not name.startswith(SKILLS) or (managed and name.startswith(managed)):
            continue
        if name.startswith(LOCAL_COPY):
            found.append(f"{name}: the downloaded HIG copy must not be tracked")
            continue
        parts = name[len(SKILLS) :].split("/")
        if len(parts) < 2 or not (NAME.fullmatch(parts[0]) or parts[0] in BASELINE_NAMED):
            found.append(f"{name}: skills live in .claude/skills/leyline-<name>/")
            continue
        folders.add(parts[0])
        path = root / name
        if path.is_symlink() or not name.endswith(".md"):
            found.append(f"{name}: a skill holds Markdown files only, and no links")
    for folder in sorted(folders):
        path = root / SKILLS / folder / "SKILL.md"
        if f"{SKILLS}{folder}/SKILL.md" not in names or not path.is_file():
            found.append(f"{SKILLS}{folder}: no SKILL.md")
            continue
        problems = skill_problems(folder, path.read_text(encoding="utf-8"))
        found += [f"{SKILLS}{folder}/SKILL.md: {problem}" for problem in problems]
    return found


def main() -> int:
    listing = subprocess.run(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", ".claude"],
        cwd=ROOT,
        check=True,
        capture_output=True,
        text=True,
    ).stdout
    names = sorted(set(filter(None, listing.split("\0"))))
    problems = file_problems(names)
    for problem in problems:
        print(problem)
    skills = {name.split("/")[2] for name in names if name.startswith(SKILLS) and name.count("/") >= 3}
    print(f"project skills: {len(skills)} checked, {len(problems)} problem(s)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
