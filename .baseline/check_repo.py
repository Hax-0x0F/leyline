#!/usr/bin/env python3
"""Repo-wide baseline checks: managed files, forbidden files, neutrality, originals.

Usage:
  check_repo.py             # every check
  check_repo.py --managed   # only that the managed files are unchanged
  check_repo.py --staged    # content checks on staged files only (pre-commit)
  check_repo.py --term WORD # print the glossary entries that name WORD
"""
import html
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
# Documentation domains, no-reply senders, and SSH algorithm names such as sk-ssh-ed25519@openssh.com.
EMAIL_OK = re.compile(r"(^|\.)example\.(com|org|net)$|\.example$|^users\.noreply\.github\.com$|^noreply\.|\.noreply\.|^openssh\.com$")
# A team ID written into a tracked project file; the value belongs in an ignored local xcconfig.
TEAM_ID = re.compile(r"DEVELOPMENT_TEAM\s*[:=]\s*[\"']?[A-Z0-9]{10}\b")
TEAM_FILES = (".pbxproj", ".xcconfig", "project.yml", "project.yaml", "project.json")
# Untracked build output is not scanned: it is not committed, and it copies paths and names from the machine.
BUILD_DIRS = {".build", "build", "DerivedData", "node_modules", "target", ".venv", "dist", "__pycache__"}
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


def check_content(files, cfg, tracked=None):
    out = []
    tracked = None if tracked is None else set(tracked)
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
        if tracked is not None and rel not in tracked and BUILD_DIRS.intersection(rel.split("/")[:-1]):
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
            if rel.endswith(TEAM_FILES) and TEAM_ID.search(line):
                out.append(f"{rel}:{n}: team ID in a tracked file; set DEVELOPMENT_TEAM in an ignored local xcconfig")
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
# "- **Avoid:** a, b" is English; "- **Avoid (pl):** a, b" names the interface language it applies to.
AVOID = re.compile(r"^- \*\*Avoid(?: \(([A-Za-z]{2,3}(?:[-_][A-Za-z0-9]{1,8})*)\))?:\*\*\s*(.+?)\s*$")
STRING_FILES = (".xcstrings", ".po", ".pot", ".strings", ".ts")
# printf and Foundation formats (%@, %d, %lld, %1$@, %.2f, %%) and Qt markers (%1, %L1, %n).
PLACEHOLDER = re.compile(r"%(?:\d+\$)?[-+ #0']*\d*(?:\.\d+)?(?:hh|h|ll|l|q|L|z|j|t)?[@dDiuUxXoOfFeEgGcCsSpaA%]|%L?\d+|%n")


def lang_tag(tag):
    """Normalized language tag: pt_BR and pt-br both become pt-br."""
    return (tag or "en").strip().replace("_", "-").lower()


def lang_matches(rule, text):
    """A rule for pl applies to pl and pl-PL; a rule for pt-BR does not apply to pt."""
    return text == rule or text.startswith(rule + "-")


def is_glossary(rel):
    return rel == GLOSSARY or (rel.startswith(GLOSSARY_PAGES) and rel.endswith(".md"))


def glossary_rules():
    """[(term, word, regex, lang)] from the Avoid lines of docs/glossary.md and docs/glossary/**/*.md."""
    pages = ROOT / GLOSSARY_PAGES
    paths = [ROOT / GLOSSARY] + (sorted(pages.rglob("*.md")) if pages.is_dir() else [])
    rules = []
    for path in paths:
        term, fence = None, False
        for line in (common.read_text(path) or "").splitlines():
            if line.lstrip().startswith(("```", "~~~")):
                fence = not fence
            if fence:
                continue
            m = TERM.match(line)
            if m:
                term = m.group(1)
                continue
            m = AVOID.match(line)
            if m and term:
                lang = lang_tag(m.group(1))
                for word in (w.strip().strip("`") for w in m.group(2).split(",")):
                    if word:
                        pattern = re.compile(r"(?<![\w-])" + re.escape(word) + r"(?![\w-])", re.I)
                        rules.append((term, word, pattern, lang))
    return rules


def line_of(text, offset):
    return text.count("\n", 0, offset) + 1


def xcstrings_strings(text):
    try:
        data = json.loads(text)
    except ValueError:
        return []
    source = lang_tag(data.get("sourceLanguage"))

    def values(node):
        if isinstance(node, dict):
            unit = node.get("stringUnit")
            if isinstance(unit, dict) and isinstance(unit.get("value"), str):
                yield unit["value"]
            for key, child in node.items():
                if key != "stringUnit":
                    yield from values(child)

    def line(value):
        at = text.find(json.dumps(value, ensure_ascii=False)[1:-1])
        return line_of(text, at) if at >= 0 else 1

    out = []
    for key, entry in (data.get("strings") or {}).items():
        out.append((line(key), source, key))
        for lang, loc in ((entry or {}).get("localizations") or {}).items():
            out.extend((line(v), lang_tag(lang), v) for v in values(loc))
    return out


def po_strings(rel, text):
    """msgid (English source) and, in a translated .po, msgstr in the file's language."""
    entries, cur, field = [], None, None
    for n, raw in enumerate(text.splitlines(), 1):
        line = raw.strip()
        m = re.match(r'^(msgid|msgid_plural|msgstr(?:\[\d+\])?)\s+"(.*)"$', line)
        if m:
            if m.group(1) == "msgid":
                cur = {}
                entries.append(cur)
            field = m.group(1)
            if cur is not None:
                cur[field] = [n, m.group(2)]
        elif line.startswith('"') and line.endswith('"') and cur is not None and field in cur:
            cur[field][1] += line[1:-1]
        elif not line or line.startswith("#"):
            field = None
    unescape = lambda s: s.replace('\\"', '"').replace("\\n", "\n").replace("\\t", "\t").replace("\\\\", "\\")
    lang = None
    for e in entries:
        if e.get("msgid", [0, None])[1] == "" and "msgstr" in e:
            m = re.search(r"Language:\s*([A-Za-z0-9_-]+)", unescape(e["msgstr"][1]))
            lang = m.group(1) if m else None
    if not lang and rel.endswith(".po"):
        stem = Path(rel).stem
        lang = stem if re.fullmatch(r"[A-Za-z]{2,3}(?:[-_][A-Za-z0-9]{2,8})*", stem) else None
    out = []
    for e in entries:
        if e.get("msgid", [0, ""])[1] == "":
            continue
        for field, (n, value) in e.items():
            if field.startswith("msgid"):
                out.append((n, "en", unescape(value)))
            elif lang and value:
                out.append((n, lang_tag(lang), unescape(value)))
    return out


def strings_strings(rel, text):
    """Values of a .strings file; its language is the <lang>.lproj folder, English outside one or in Base."""
    m = re.search(r"(?:^|/)([^/]+)\.lproj/", rel)
    lang = lang_tag(None if not m or m.group(1) == "Base" else m.group(1))
    return [(n, lang, m.group(1)) for n, l in enumerate(text.splitlines(), 1)
            if (m := re.match(r'^\s*".*?"\s*=\s*"(.*)";', l))]


def ts_strings(text):
    """Qt Linguist: <source> in the source language, <translation> in the language of <TS>."""
    head = re.search(r"<TS\b[^>]*>", text)
    if not head:
        return []
    attr = lambda name: (m.group(1) if (m := re.search(name + r'="([^"]*)"', head.group(0))) else None)
    source, target = lang_tag(attr("sourcelanguage")), attr("language")
    out = []
    for m in re.finditer(r"<source>(.*?)</source>", text, re.S):
        out.append((line_of(text, m.start()), source, html.unescape(m.group(1))))
    if target:
        for m in re.finditer(r"<translation\b[^>]*>(.*?)</translation>", text, re.S):
            body = m.group(1)
            forms = re.findall(r"<numerusform\b[^>]*>(.*?)</numerusform>", body, re.S) or [body]
            out.extend((line_of(text, m.start()), lang_tag(target), html.unescape(f)) for f in forms)
    return out


def interface_strings(rel, text):
    """(line, language, text) for each string of an interface string file."""
    if rel.endswith(".xcstrings"):
        return xcstrings_strings(text)
    if rel.endswith((".po", ".pot")):
        return po_strings(rel, text)
    if rel.endswith(".strings"):
        return strings_strings(rel, text)
    return ts_strings(text)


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
            strings, fence = [], False
            for n, line in enumerate(text.splitlines(), 1):
                if line.lstrip().startswith(("```", "~~~")):
                    fence = not fence
                elif not fence and "glossary: allow" not in line:
                    strings.append((n, "en", re.sub(r"`[^`]*`|\]\([^)]*\)", "", line)))
        elif rel.endswith(STRING_FILES):
            strings = [(n, lang, PLACEHOLDER.sub(" ", s)) for n, lang, s in
                       interface_strings(rel, common.read_text(path) or "")]
        else:
            continue
        for n, lang, line in strings:
            for term, word, pattern, rule_lang in rules:
                if lang_matches(rule_lang, lang) and (m := pattern.search(line)):
                    out.append(f"{rel}:{n}: [{lang}] '{m.group(0)}'; the glossary term is '{term}'")
    return out


def glossary_lookup(word):
    """Print the glossary entries whose heading or text names the word; cheaper than reading the glossary."""
    pages = ROOT / GLOSSARY_PAGES
    paths = [ROOT / GLOSSARY] + (sorted(pages.rglob("*.md")) if pages.is_dir() else [])
    found = 0
    for path in paths:
        entry, rel = [], path.relative_to(ROOT).as_posix()
        for line in (common.read_text(path) or "").splitlines() + ["### "]:
            if TERM.match(line) or line == "### ":
                if entry and word.lower() in "\n".join(entry).lower():
                    print(f"{rel}:\n" + "\n".join(entry).rstrip() + "\n")
                    found += 1
                entry = [line]
            elif entry:
                entry.append(line)
    if not found:
        print(f"no glossary entry names '{word}'")
    return 0


def main(argv):
    if argv[:1] == ["--term"] and len(argv) == 2:
        return glossary_lookup(argv[1])
    manifest, cfg = common.load()
    problems = check_managed(manifest)
    if "--managed" not in argv:
        tracked = common.repo_files(tracked_only=True)
        if "--staged" in argv:
            out = common.git("diff", "--cached", "--name-only", "--diff-filter=ACMR", "-z", cwd=ROOT)
            files = [p for p in out.split("\0") if p and (ROOT / p).is_file()]
        else:
            files = common.repo_files()
        problems += check_layout(tracked) + check_content(files, cfg, tracked) + check_glossary(files, cfg)
    for p in problems:
        print(p)
    if problems:
        print(f"{len(problems)} problem(s). Rules: AGENTS.md, Baseline rules.", file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
