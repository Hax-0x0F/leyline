#!/usr/bin/env python3
"""Repo-wide baseline checks: managed files, forbidden files, neutrality, originals.

Usage:
  check_repo.py             # every check
  check_repo.py --managed   # only that the managed files are unchanged
  check_repo.py --staged    # content checks on staged files only (pre-commit)
  check_repo.py --term WORD # print the glossary entries that name WORD
  check_repo.py --skips LOG # compare the skips in a test log with config.skips
"""
import html
import json
import os
import re
import subprocess
import sys
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import common  # noqa: E402

ROOT = common.ROOT
FORBIDDEN = ["STATUS.md", "LESSONS.md", "NEXT.md", "docs/STATUS.md", "docs/LESSONS.md", "docs/NEXT.md"]
# Container definitions name paths inside the container, where /home/<user> is no one's machine.
CONTAINER_FILES = ["**/Dockerfile*", "**/Containerfile*", "**/*compose*.yml", "**/*compose*.yaml", ".devcontainer/**"]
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
# A real key block: the header alone on its line, then base64 or PEM headers. A header quoted in code or docs is not one.
PRIVATE_KEY = re.compile(r"^\s*-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----\s*$")
KEY_BODY = re.compile(r"^\s*(?:[A-Za-z0-9+/=]{40,}|Proc-Type:|PuTTY-User-Key-File)")
# ops profile: an example file gives the names of secret settings, never their values.
EXAMPLE_FILES = ["**/.env.example", "**/*.env.example", "**/*.example.env", "**/config.env.example"]
SECRET_NAME = re.compile(r"(?i)(?:token|key|secret|pass(?:word)?|credential|auth)")
PLACEHOLDER_VALUE = re.compile(r"(?i)^(?:|<[^>]*>|\$\{?\w+\}?|changeme|todo.*|x+|\*+|\.\.\.)$")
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
            if ".baseline/agent_hook.py" not in json.dumps(data.get("hooks", {})):
                out.append(".claude/settings.json: the baseline hooks are missing")
            elif "agent_hook.py pre-bash" not in json.dumps(data["hooks"].get("PreToolUse", [])):
                out.append(".claude/settings.json: the baseline PreToolUse hook is missing; re-apply the baseline")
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
        lines = text.splitlines()
        vendored = common.vendored(path)
        for n, line in enumerate(lines, 1):
            low = line.lower()
            m = HOME_PATH.search(line)
            if m and not (m.group(0).startswith("/home/") and common.matches(rel, CONTAINER_FILES)):
                out.append(f"{rel}:{n}: absolute local path")
            if PRIVATE_KEY.match(line) and n < len(lines) and KEY_BODY.match(lines[n]):
                out.append(f"{rel}:{n}: private key; remove it, rotate it, and keep the key out of Git")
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
                # A vendored file keeps upstream test data, such as sample addresses. Neutral terms above still apply.
                for m in [] if vendored else EMAIL.finditer(line):
                    if m.group(1) != "git" and not EMAIL_OK.search(m.group(2).lower()):
                        out.append(f"{rel}:{n}: email address in a public repo")
                if PRIVATE_IP.search(line):
                    out.append(f"{rel}:{n}: private IP address in a public repo; use 192.0.2.0/24")
    return out


def check_ops(files, cfg):
    """ops profile: no plain secret files in Git, examples without values, a Live systems section."""
    out = []
    for rel in files:
        path = ROOT / rel
        if common.is_secret_path(rel, cfg) and not common.encrypted(path):
            out.append(f"{rel}: holds secret values and Git would take it; ignore it in .gitignore "
                       "(git rm --cached if tracked) and rotate what it held if it was ever committed")
        elif common.matches(rel, EXAMPLE_FILES):
            for n, line in enumerate((common.read_text(path) or "").splitlines(), 1):
                key, eq, value = line.partition("=")
                key = key.strip().removeprefix("export ").strip()
                if eq and not key.startswith("#") and SECRET_NAME.search(key) and \
                        not PLACEHOLDER_VALUE.match(value.strip().strip("'\"")):
                    out.append(f"{rel}:{n}: {key} has a value; an example names the setting and leaves it empty")
    agents = common.read_text(ROOT / "AGENTS.md") or ""
    if not re.search(r"(?m)^## Live systems\s*$", agents):
        out.append("AGENTS.md: no '## Live systems' section above the baseline block; the ops rules point to it")
    return out


# One separator throughout, as a MAC is written; "14:33:20-14:33:50" mixes them and is a time range.
MAC = re.compile(r"(?<![0-9A-Fa-f:.-])([0-9A-Fa-f]{2}([:-])(?:[0-9A-Fa-f]{2}\2){4}[0-9A-Fa-f]{2})(?![0-9A-Fa-f:.-])")
# RFC 7042 sets 00-00-5E-00-53-00 to -FF aside for documentation; all zeros and broadcast identify nothing.
MAC_OK = re.compile(r"^00[:-]00[:-]5e[:-]00[:-]53[:-]|^(?:00[:-]){5}00$|^(?:ff[:-]){5}ff$", re.I)


def check_device(files, cfg):
    """device profile: no hardware addresses in the repo, and an untouched copy of the research spec."""
    out = []
    for rel in files:
        if rel.startswith(common.MANAGED_DIRS) or common.matches(rel, cfg.get("identifier_ok")):
            continue
        for n, line in enumerate((common.read_text(ROOT / rel) or "").splitlines(), 1):
            for m in MAC.finditer(line):
                groups = re.split(r"[:-]", m.group(1))
                if all(g.isdigit() and int(g) < 60 for g in groups):
                    continue  # six clock fields, such as two times joined by a colon
                if not MAC_OK.search(m.group(1)):
                    out.append(f"{rel}:{n}: MAC address; keep device identifiers in an ignored file, "
                               "or use 00:00:5e:00:53:xx in examples")
    if (ROOT / ".baseline" / "spec.py").exists():
        import spec
        out += spec.problems()
    if not re.search(r"(?m)^## Device\s*$", common.read_text(ROOT / "AGENTS.md") or ""):
        out.append("AGENTS.md: no '## Device' section above the baseline block; the device rules point to it")
    return out


def check_append_only(files, cfg, staged):
    """Files named in config.append_only only gain lines; removing one hides what was once recorded."""
    out = []
    for rel in files:
        if not common.matches(rel, cfg.get("append_only")):
            continue
        args = ["diff", "--cached" if staged else "HEAD", "--numstat", "--", rel]
        try:
            stat = common.git(*args, cwd=ROOT).split()
        except subprocess.CalledProcessError:
            continue
        if len(stat) >= 2 and stat[1].isdigit() and int(stat[1]) > 0:
            out.append(f"{rel}: {stat[1]} line(s) removed from an append-only file; restore them and add a "
                       "correcting entry instead")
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
        if common.vendored(path):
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


# A name that adds only a version or a copy marker to a sibling's name: nand-root2, fixes2, qt8fix, data.old.
VERSION_SUFFIX = re.compile(r"[-_.]?(?:v?\d+|fix(?:es)?|old|bak|backup|copy|new|final|prev|tmp)\d*", re.I)


def tree_size(path):
    """Bytes on disk under path, without following links."""
    total, stack = 0, [path]
    while stack:
        try:
            with os.scandir(stack.pop()) as it:
                for e in it:
                    try:
                        st = e.stat(follow_symlinks=False)
                    except OSError:
                        continue
                    total += getattr(st, "st_blocks", 0) * 512 or st.st_size
                    if e.is_dir(follow_symlinks=False):
                        stack.append(e.path)
        except OSError:
            pass
    return total


def artifact_dirs(base, depth=3):
    """Folders under base up to depth, skipping checkouts (a .git entry): those are worktrees or repos."""
    out, level = [], [base]
    for _ in range(depth):
        nxt = []
        for d in level:
            try:
                kids = sorted((e for e in os.scandir(d) if e.is_dir(follow_symlinks=False)), key=lambda e: e.name)
            except OSError:
                continue
            for e in kids:
                if not os.path.lexists(os.path.join(e.path, ".git")):
                    out.append(Path(e.path))
                    nxt.append(e.path)
        level = nxt
    return out


def check_artifacts(cfg, files):
    """Ignored output that grows by copies: over the size limit, version series, and copies of the repo."""
    spec = cfg["artifacts"]
    keep = dict(spec.get("keep") or {})
    rel = lambda p: p.relative_to(ROOT).as_posix()  # noqa: E731
    kept = lambda p: common.matches(rel(p), list(keep))  # noqa: E731
    top = {p.split("/")[0] for p in files} - {".baseline", ".githooks", ".claude", ".gitignore", *(spec.get("paths") or [])}
    out, sizes = [], []
    for name in spec.get("paths") or []:
        base = ROOT / name
        if not base.is_dir() or base.is_symlink():
            continue
        dirs = artifact_dirs(base)
        copies = set()
        for d in dirs:
            if any(c in d.parents for c in copies):
                continue
            names = {e.name for e in d.iterdir()} if os.access(d, os.R_OK) else set()
            if len(top) >= 3 and len(top & names) >= max(3, len(top) * 0.6) and not kept(d):
                copies.add(d)
        if copies:
            shown = ", ".join(rel(c) for c in sorted(copies)[:5]) + (f" and {len(copies) - 5} more" if len(copies) > 5 else "")
            out.append(f"{name}: {len(copies)} copies of the repo without .git ({shown}). What they hold is in Git or "
                       "lost; move what notes cite into one place, then delete the copies.")
        by_parent = {}
        for d in dirs:
            if not any(c == d or c in d.parents for c in copies):
                by_parent.setdefault(d.parent, []).append(d.name)
        for parent, kids in sorted(by_parent.items()):
            for stem in sorted(kids):
                series = [k for k in kids if k == stem or (k.startswith(stem) and VERSION_SUFFIX.fullmatch(k[len(stem):]))]
                loose = [k for k in series if not kept(parent / k)]
                if len(series) > 1 and len(loose) > 1 and not any(stem.startswith(s) and s != stem and s in kids and
                                                                  VERSION_SUFFIX.fullmatch(stem[len(s):]) for s in kids):
                    out.append(f"{rel(parent / stem)}: versions {', '.join(sorted(series))}. Keep the newest checked one "
                               "and delete the rest, or name one in config.artifacts.keep with the reason to keep it.")
        sizes += [(tree_size(e.path), Path(e.path)) for e in os.scandir(base)
                  if not os.path.lexists(os.path.join(e.path, ".git"))]
    limit = float(spec.get("max_gb") or 0)
    total = sum(s for s, _ in sizes)
    if limit and total > limit * 1e9:
        big = sorted(sizes, key=lambda x: x[0], reverse=True)[:5]
        listed = "; ".join(f"{rel(p)} {s / 1e9:.1f} GB" for s, p in big)
        out.append(f"artifacts: {total / 1e9:.1f} GB, limit {limit:g} GB ({listed}). Delete what a newer run replaced "
                   "and what no note cites; ask the user before deleting a device backup. Raise config.artifacts.max_gb "
                   "only with the user's OK.")
    return out


def check_skips(log, cfg):
    """Skips in a test log against config.skips: more is a new skip, fewer leaves room for one to hide."""
    spec = cfg["skips"]
    if not spec.get("pattern"):
        return ["config.skips.pattern is empty: give the regex of a skipped test in the log; a group is summed as a count"]
    try:
        text = Path(log).read_text(encoding="utf-8", errors="replace")
    except OSError as e:
        return [f"{log}: {e.strerror}"]
    rx = re.compile(spec["pattern"], re.M)
    found = sum(int(m.group(1)) if rx.groups else 1 for m in rx.finditer(text))
    where = "ci" if os.environ.get("CI") else "local"
    want = int(spec.get(where, 0))
    if found > want:
        return [f"{found} skipped, {want} expected ({where}): a new skip is a failure. Fix its cause, or raise "
                f"config.skips.{where} with the reason in config.skips.why."]
    if found < want:
        return [f"{found} skipped, {want} expected ({where}): lower config.skips.{where} to {found}."]
    if want and not spec.get("why"):
        return ["config.skips.why is empty: say which tests skip and why."]
    return []


def main(argv):
    if argv[:1] == ["--term"] and len(argv) == 2:
        return glossary_lookup(argv[1])
    manifest, cfg = common.load()
    if argv[:1] == ["--skips"] and len(argv) == 2:
        problems = check_skips(argv[1], cfg)
    else:
        problems = check_managed(manifest)
    if "--managed" not in argv and "--skips" not in argv:
        tracked = common.repo_files(tracked_only=True)
        if "--staged" in argv:
            out = common.git("diff", "--cached", "--name-only", "--diff-filter=ACMR", "-z", cwd=ROOT)
            files = [p for p in out.split("\0") if p and (ROOT / p).is_file()]
        else:
            files = common.repo_files()
        problems += check_layout(tracked) + check_content(files, cfg, tracked) + check_glossary(files, cfg)
        if "ops" in manifest.get("modules", {}):
            problems += check_ops(files, cfg)
        if "device" in manifest.get("modules", {}):
            problems += check_device(files, cfg)
        problems += check_append_only(files, cfg, "--staged" in argv)
        if "--staged" not in argv:
            problems += check_artifacts(cfg, files)
    for p in problems:
        print(p)
    if problems:
        print(f"{len(problems)} problem(s). Rules: AGENTS.md, Baseline rules.", file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
