#!/usr/bin/env python3
"""Repo-wide baseline checks: managed files, forbidden files, neutrality, originals.

Usage:
  check_repo.py             # every check
  check_repo.py --managed   # only that the managed files are unchanged
  check_repo.py --staged    # content checks on staged files only (pre-commit)
"""
import json
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import common  # noqa: E402

ROOT = common.ROOT
FORBIDDEN = ["STATUS.md", "LESSONS.md", "NEXT.md", "docs/STATUS.md", "docs/LESSONS.md", "docs/NEXT.md"]
HOME_PATH = re.compile(r"(?:/Users|/home)/(?!(?:you|user|me|example|shared|Shared)/)[A-Za-z0-9._-]+/|[A-Z]:\\Users\\")
LESSON_REF = re.compile(r"\blessons? \d+\b", re.I)
ATTRIBUTION = [
    re.compile(r"^\s*co-authored-by:.*(claude|anthropic|openai|chatgpt|codex|copilot|gemini)", re.I),
    re.compile(r"generated with \[?(claude|chatgpt|codex|copilot)", re.I),
    re.compile("\U0001F916"),
]
EMAIL = re.compile(r"\b([A-Za-z0-9._%+-]+)@([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,})\b")
EMAIL_OK = re.compile(r"(^|\.)example\.(com|org|net)$|\.example$|^users\.noreply\.github\.com$|^noreply\.|\.noreply\.")
PRIVATE_IP = re.compile(r"\b(10\.\d{1,3}\.\d{1,3}\.\d{1,3}|192\.168\.\d{1,3}\.\d{1,3}|172\.(1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3})\b")


def check_managed(manifest):
    out = []
    if not manifest:
        return [".baseline.json: missing; apply the baseline"]
    for rel, want in sorted(manifest.get("managed", {}).items()):
        if rel == "AGENTS.md#block":
            text = common.read_text(ROOT / "AGENTS.md") or ""
            block = common.agents_block(text)
            if block is None:
                out.append("AGENTS.md: the baseline block markers are missing")
            elif common.sha256_bytes(block.encode("utf-8")) != want:
                out.append("AGENTS.md: the baseline block was edited; put project rules above it")
            continue
        path = ROOT / rel
        if not path.exists():
            out.append(f"{rel}: managed file is missing")
        elif common.sha256_file(path) != want:
            out.append(f"{rel}: managed file was edited; change it in the baseline and re-apply")
    settings = ROOT / ".claude" / "settings.json"
    if manifest.get("claude_settings"):
        try:
            data = json.loads(settings.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            data = None
        if not data:
            out.append(".claude/settings.json: missing or not valid JSON")
        else:
            attr = data.get("attribution", {})
            if attr.get("commit") != "" or attr.get("pr") != "":
                out.append(".claude/settings.json: attribution.commit and attribution.pr must be empty")
            if ".baseline/claude_hook.py" not in json.dumps(data.get("hooks", {})):
                out.append(".claude/settings.json: the baseline hooks are missing")
    return out


def check_layout(tracked):
    out = []
    claude = ROOT / "CLAUDE.md"
    if not (ROOT / "AGENTS.md").exists():
        out.append("AGENTS.md: missing")
    if not claude.exists():
        out.append("CLAUDE.md: missing; it holds only '@AGENTS.md'")
    else:
        first = next((l.strip() for l in (common.read_text(claude) or "").splitlines() if l.strip()), "")
        if first != "@AGENTS.md":
            out.append("CLAUDE.md: its first line must be '@AGENTS.md'")
    for rel in FORBIDDEN:
        if (ROOT / rel).exists():
            out.append(f"{rel}: not used; see AGENTS.md, 'Where knowledge lives'")
    for rel in tracked:
        if rel.startswith("handoff/"):
            out.append(f"{rel}: handoff notes are private; remove from Git (git rm --cached)")
        if rel.startswith(("extracted/", "work/")):
            out.append(f"{rel}: generated or analysis data must not be tracked")
        if rel.startswith("original/") and rel not in ("original/README.md", "original/SHA256SUMS"):
            out.append(f"{rel}: original files must not be tracked")
    return out


def original_hashes():
    sums = ROOT / "original" / "SHA256SUMS"
    if not sums.exists():
        return {}
    known = {}
    for line in (common.read_text(sums) or "").splitlines():
        parts = line.split()
        if len(parts) >= 2 and not line.startswith("#") and re.fullmatch(r"[0-9a-fA-F]{64}", parts[0]):
            known[parts[0].lower()] = parts[-1].lstrip("*")
    return known


def check_content(files, cfg):
    out = []
    level = cfg["neutral"]
    terms = common.denylist()
    originals = original_hashes()
    limit = cfg["max_file_kb"] * 1024
    for rel in files:
        if rel.startswith(common.MANAGED_DIRS) or rel == ".baseline.json":
            continue
        path = ROOT / rel
        if common.matches(rel, cfg["scan_ignore"]):
            continue
        size = path.stat().st_size
        if limit and size > limit and not common.matches(rel, cfg["large_files"]):
            out.append(f"{rel}: {size // 1024} KB (limit {cfg['max_file_kb']} KB); add it to config.large_files with a reason, or keep it out of Git")
        if originals and size and common.sha256_file(path) in originals:
            out.append(f"{rel}: this is the original file {originals[common.sha256_file(path)]}; never commit it")
        text = common.read_text(path)
        if text is None:
            continue
        for n, line in enumerate(text.splitlines(), 1):
            low = line.lower()
            if HOME_PATH.search(line):
                out.append(f"{rel}:{n}: absolute local path")
            for i, term in enumerate(terms, 1):
                if term in low:
                    out.append(f"{rel}:{n}: matches entry {i} of the neutral denylist")
            for pattern in ATTRIBUTION:
                if pattern.search(line):
                    out.append(f"{rel}:{n}: AI attribution")
            if cfg["ban_lesson_refs"] and LESSON_REF.search(line):
                out.append(f"{rel}:{n}: numbered lesson; link a finding by its anchor instead")
            if level == "public":
                for m in EMAIL.finditer(line):
                    if m.group(1) != "git" and not EMAIL_OK.search(m.group(2).lower()):
                        out.append(f"{rel}:{n}: email address in a public repo")
                if PRIVATE_IP.search(line):
                    out.append(f"{rel}:{n}: private IP address in a public repo; use 192.0.2.0/24")
    return out


GLOSSARY = "docs/glossary.md"
GLOSSARY_PAGES = "docs/glossary/"  # optional pages linked from the index, one per area
TERM = re.compile(r"^###\s+(.+?)\s*$")
AVOID = re.compile(r"^- \*\*Avoid:\*\*\s*(.+?)\s*$")
STRING_FILES = (".xcstrings", ".po", ".pot", ".strings", ".ts")


def is_glossary(rel):
    return rel == GLOSSARY or (rel.startswith(GLOSSARY_PAGES) and rel.endswith(".md"))


def glossary_rules():
    """[(term, word, regex)] from the Avoid lines of docs/glossary.md and docs/glossary/**/*.md."""
    pages = ROOT / GLOSSARY_PAGES
    paths = [ROOT / GLOSSARY] + (sorted(pages.rglob("*.md")) if pages.is_dir() else [])
    rules = []
    for path in paths:
        term = None
        for line in (common.read_text(path) or "").splitlines():
            m = TERM.match(line)
            if m:
                term = m.group(1)
                continue
            m = AVOID.match(line)
            if m and term:
                for word in (w.strip().strip("`") for w in m.group(1).split(",")):
                    if word:
                        rules.append((term, word, re.compile(r"(?<![\w-])" + re.escape(word) + r"(?![\w-])", re.I)))
    return rules


def interface_strings(rel, text):
    """(line, English source string) pairs from an interface string file."""
    if rel.endswith(".xcstrings"):
        try:
            data = json.loads(text)
        except ValueError:
            return []
        out = []
        for key, entry in data.get("strings", {}).items():
            out.append((1, key))
            unit = entry.get("localizations", {}).get("en", {}).get("stringUnit", {})
            if unit.get("value"):
                out.append((1, unit["value"]))
        return out
    lines = text.splitlines()
    if rel.endswith((".po", ".pot")):
        return [(n, m.group(1)) for n, l in enumerate(lines, 1) if (m := re.match(r'^msgid(?:_plural)? "(.*)"$', l))]
    if rel.endswith(".strings"):
        return [(n, m.group(1)) for n, l in enumerate(lines, 1) if (m := re.match(r'^\s*".*?"\s*=\s*"(.*)";', l))]
    return [(n, m.group(1)) for n, l in enumerate(lines, 1) if (m := re.search(r"<source>(.*?)</source>", l))]


def check_glossary(files, cfg):
    rules = glossary_rules()
    if not rules:
        return []
    out = []
    for rel in files:
        if is_glossary(rel) or rel.startswith(common.MANAGED_DIRS):
            continue
        path = ROOT / rel
        if (path.parent / "VENDORED").exists():
            continue
        if rel.endswith(".md"):
            if not common.selected(rel, cfg["glossary_paths"]):
                continue
            text = common.read_text(path) or ""
            pairs, fence = [], False
            for n, line in enumerate(text.splitlines(), 1):
                if line.lstrip().startswith(("```", "~~~")):
                    fence = not fence
                elif not fence and "glossary: allow" not in line:
                    pairs.append((n, re.sub(r"`[^`]*`|\]\([^)]*\)", "", line)))
        elif rel.endswith(STRING_FILES):
            pairs = interface_strings(rel, common.read_text(path) or "")
        else:
            continue
        for n, line in pairs:
            for term, word, pattern in rules:
                if pattern.search(line):
                    out.append(f"{rel}:{n}: '{word}'; the glossary term is '{term}'")
    return out


def main(argv):
    manifest, cfg = common.load()
    problems = check_managed(manifest)
    if "--managed" not in argv:
        tracked = common.repo_files(tracked_only=True)
        if "--staged" in argv:
            out = common.git("diff", "--cached", "--name-only", "--diff-filter=ACMR", "-z", cwd=ROOT)
            files = [p for p in out.split("\0") if p and (ROOT / p).is_file()]
        else:
            files = common.repo_files()
        problems += check_layout(tracked) + check_content(files, cfg) + check_glossary(files, cfg)
    for p in problems:
        print(p)
    if problems:
        print(f"{len(problems)} problem(s). Rules: AGENTS.md, Baseline rules.", file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
