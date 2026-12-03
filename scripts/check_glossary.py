# /// script
# requires-python = ">=3.12"
# dependencies = ["pyyaml==6.0.3", "defusedxml==0.7.1"]
# ///
"""Check interface strings against the glossary (docs/glossary.md and docs/glossary/, docs/glossary.yml).

Reads every interface string file in the repo and fails on a word that
docs/glossary.yml forbids, with the file, the key and the term to use instead.
It also checks that glossary.yml is well formed and matches the glossary pages.

Formats read: Apple string catalogues (.xcstrings), gettext (.po, .pot) and Qt
Linguist (.ts, only when the file is Qt XML). Source strings are English, as
everything in the repo is. Other interface formats are listed as skipped.
"""

import json
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

import yaml
from defusedxml import ElementTree

ROOT = Path(__file__).resolve().parent.parent
GLOSSARY_YML = ROOT / "docs" / "glossary.yml"


class GlossaryPages:
    """docs/glossary.md and the pages in docs/glossary/, read as one text."""

    def read_text(self, encoding: str = "utf-8") -> str:
        pages = [ROOT / "docs" / "glossary.md", *sorted((ROOT / "docs" / "glossary").glob("*.md"))]
        return "\n".join(page.read_text(encoding=encoding) for page in pages)


GLOSSARY_MD = GlossaryPages()

LANGS = {"en", "pl"}
STATUSES = {"decided", "in-use", "undecided", "not-shown"}
SOURCE_LANG = "en"
READ = {".xcstrings", ".po", ".pot", ".ts"}
# Interface formats that this check does not read yet. Add a reader before using one.
SKIPPED = {".strings", ".stringsdict", ".xliff", ".xlf", ".resx", ".arb", ".qm", ".mo"}

# printf and Apple placeholders (%@, %d, %1$@, %lld, %%) and Qt's (%1, %n, %L1).
PLACEHOLDER = re.compile(
    r"%(?:\d+\$)?[-#0+']*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j|L)?[@dDiuUxXoOfFeEgGcCsSpaA%]|%L?\d+|%n"
)


@dataclass
class Entry:
    """One string to check."""

    path: str
    key: str
    lang: str | None
    text: str


@dataclass
class Rule:
    id: str
    lang: str
    patterns: list[re.Pattern]
    allowed: list[re.Pattern]
    allowed_if: list[re.Pattern]
    instead: str
    reason: str


def lang_code(value: str | None) -> str | None:
    """'pl_PL', 'pl-PL' and 'PL' become 'pl'."""
    if not value:
        return None
    return re.split(r"[_.@-]", value.strip(), maxsplit=1)[0].lower() or None


def compile_all(values, where: str, problems: list[str]) -> list[re.Pattern]:
    found = []
    for value in values or []:
        try:
            found.append(re.compile(value, re.IGNORECASE))
        except (re.error, TypeError) as error:
            problems.append(f"{where}: bad pattern {value!r}: {error}")
    return found


def load_glossary(text: str, markdown: str) -> tuple[list[Rule], list[dict], list[str]]:
    """Return the rules, the exceptions and the problems with the glossary itself."""
    problems: list[str] = []
    data = yaml.safe_load(text)
    if not isinstance(data, dict):
        return [], [], ["glossary.yml: not a mapping"]
    terms = [t for t in data.get("terms") or [] if isinstance(t, dict)]
    ids = set()
    named = {t.get("en") for t in terms}
    for heading in re.findall(r"^### (.+)$", markdown, re.MULTILINE):
        if heading not in named:
            problems.append(f"glossary.md: {heading!r} has no term in glossary.yml")
    for term in terms:
        tid = term.get("id")
        where = f"glossary.yml: term {tid!r}"
        if not tid or tid in ids:
            problems.append(f"{where}: missing or repeated id")
        ids.add(tid)
        status = term.get("status")
        if status not in STATUSES:
            problems.append(f"{where}: status must be one of {sorted(STATUSES)}")
        if not term.get("en"):
            problems.append(f"{where}: no EN term")
        if status in {"decided", "in-use"} and not term.get("pl"):
            problems.append(f"{where}: a {status} term needs its PL term")
        if status == "undecided" and (term.get("pl") or not term.get("candidates")):
            problems.append(f"{where}: an undecided term has candidates and no PL term")
        problems += markdown_problems(term, markdown)

    rules = []
    for item in data.get("forbidden") or []:
        rid = item.get("id")
        where = f"glossary.yml: forbidden {rid!r}"
        if item.get("lang") not in LANGS:
            problems.append(f"{where}: lang must be one of {sorted(LANGS)}")
        if not item.get("reason") or not item.get("instead") or not item.get("patterns"):
            problems.append(f"{where}: needs patterns, a reason and the term to use instead")
        rules.append(
            Rule(
                id=rid,
                lang=item.get("lang"),
                patterns=compile_all(item.get("patterns"), where, problems),
                allowed=compile_all(item.get("allowed"), where, problems),
                allowed_if=compile_all(item.get("allowed_if"), where, problems),
                instead=str(item.get("instead")),
                reason=str(item.get("reason")),
            )
        )
    rule_ids = {rule.id for rule in rules}
    exceptions = data.get("exceptions") or []
    for item in exceptions:
        if not all(item.get(k) for k in ("file", "key", "forbidden", "reason")) or item["forbidden"] not in rule_ids:
            problems.append(f"glossary.yml: exception {item!r} needs a file, key, known forbidden id and reason")
    return rules, exceptions, problems


def markdown_problems(term: dict, markdown: str) -> list[str]:
    """Each term has a heading in glossary.md, and its PL line has the same term and status."""
    heading = f"\n### {term.get('en')}\n"
    if heading not in markdown:
        return [f"glossary.md: no heading for {term.get('en')!r} from glossary.yml"]
    body = markdown.split(heading, 1)[1].split("\n#", 1)[0]
    line = next((x for x in body.splitlines() if x.startswith("- **PL:**")), "")
    status = term.get("status")
    marker = {"undecided": "undecided", "not-shown": "not shown", "in-use": "(in use)"}.get(status, f"({status})")
    if marker not in line or (term.get("pl") and term["pl"] not in line):
        return [f"glossary.md: the PL line of {term.get('en')!r} does not match glossary.yml"]
    return []


def problems_in(entry: Entry, rules: list[Rule], exceptions: list[dict]) -> list[str]:
    if entry.lang not in LANGS:
        return []
    text = PLACEHOLDER.sub(" ", entry.text)
    found = []
    for rule in rules:
        if rule.lang != entry.lang or any(p.search(text) for p in rule.allowed_if):
            continue
        rest = text
        for pattern in rule.allowed:
            rest = pattern.sub(" ", rest)
        match = next((m for p in rule.patterns if (m := p.search(rest))), None)
        if not match:
            continue
        if any(e["file"] == entry.path and e["key"] == entry.key and e["forbidden"] == rule.id for e in exceptions):
            continue
        found.append(
            f'{entry.path}: key "{entry.key}" ({entry.lang}): "{match[0].strip()}" is not used in interface '
            f'text; use "{rule.instead}" instead. {rule.reason}'
        )
    return found


# Readers -----------------------------------------------------------------


def string_units(unit, path: str = ""):
    """Yield (variation path, value) for every stringUnit in an xcstrings localisation."""
    if not isinstance(unit, dict):
        return
    value = (unit.get("stringUnit") or {}).get("value")
    if isinstance(value, str):
        yield path, value
    for kind, cases in (unit.get("variations") or {}).items():
        for case, inner in (cases or {}).items():
            yield from string_units(inner, f"{path} {kind}={case}")
    for name, inner in (unit.get("substitutions") or {}).items():
        yield from string_units(inner, f"{path} substitution={name}")


def read_xcstrings(path: str, text: str) -> list[Entry]:
    data = json.loads(text)
    source = lang_code(data.get("sourceLanguage")) or SOURCE_LANG
    entries = []
    for key, item in (data.get("strings") or {}).items():
        localizations = (item or {}).get("localizations") or {}
        if not any(lang_code(lang) == source for lang in localizations):
            entries.append(Entry(path, key, source, key))
        for lang, unit in localizations.items():
            for where, value in string_units(unit):
                entries.append(Entry(path, key + where, lang_code(lang), value))
    return entries


def po_unquote(line: str) -> str:
    body = line.strip()[1:-1]
    return re.sub(r'\\(["\\ntr])', lambda m: {"n": "\n", "t": "\t", "r": "\r"}.get(m[1], m[1]), body)


def po_messages(text: str) -> list[dict[str, str]]:
    """Messages of a gettext file, as {field: text}. Comments and obsolete (#~) messages are left out."""
    messages, current, field = [], {}, None
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            field = None
            continue
        if line.startswith('"'):
            if field:
                current[field] += po_unquote(line)
            continue
        match = re.match(r"(msgctxt|msgid_plural|msgid|msgstr(?:\[\d+\])?)\s+(\".*\")$", line)
        if not match:
            continue
        if match[1] == "msgctxt" or (match[1] == "msgid" and field != "msgctxt"):
            if current:
                messages.append(current)
            current = {}
        field = match[1]
        current[field] = po_unquote(match[2])
    if current:
        messages.append(current)
    return messages


def po_language(path: str, header: dict[str, str]) -> str | None:
    """The "Language:" header, or a file name such as pl.po or pl/LC_MESSAGES/leyline.po."""
    stated = re.search(r"^Language:[ \t]*(\S+)", header.get("msgstr", ""), re.MULTILINE)
    if stated:
        return lang_code(stated[1])
    file = Path(path)
    guess = file.parent.parent.name if file.parent.name == "LC_MESSAGES" else file.stem
    return lang_code(guess) if re.fullmatch(r"[a-z]{2,3}(?:[_-][A-Za-z]{2})?", guess) else None


def read_po(path: str, text: str) -> tuple[list[Entry], list[str]]:
    messages = po_messages(text)
    header = next((m for m in messages if m.get("msgid") == "" and "msgctxt" not in m), {})
    lang = po_language(path, header)
    template = path.endswith(".pot")
    entries, problems = [], []
    for message in messages:
        if message is header:
            continue
        msgid = message.get("msgid", "")
        key = f"{message['msgctxt']} | {msgid}" if "msgctxt" in message else msgid
        for field, value in message.items():
            if field.startswith("msgid"):
                entries.append(Entry(path, key, SOURCE_LANG, value))
            elif field.startswith("msgstr") and value and not template:
                if lang is None:
                    return entries, [f'{path}: cannot tell the language of the translations; add a "Language:" header']
                entries.append(Entry(path, f"{key} {field}", lang, value))
    return entries, problems


def read_ts(path: str, text: str) -> list[Entry] | None:
    """Qt Linguist files. None when the .ts file is not Qt XML (for example TypeScript)."""
    if not re.match(r"\s*(?:<\?xml[^>]*>\s*)?(?:<!DOCTYPE TS>\s*)?<TS\b", text):
        return None
    root = ElementTree.fromstring(text.encode("utf-8"))
    lang = lang_code(root.get("language"))
    source = lang_code(root.get("sourcelanguage")) or SOURCE_LANG
    entries = []
    for context in root.iter("context"):
        name = context.findtext("name") or ""
        for message in context.iter("message"):
            source_text = message.findtext("source") or ""
            key = f"{name} | {source_text}"
            entries.append(Entry(path, key, source, source_text))
            translation = message.find("translation")
            if translation is None:
                continue
            forms = [f.text or "" for f in translation.iter("numerusform")] or [translation.text or ""]
            entries += [Entry(path, f"{key} [{i}]", lang, form) for i, form in enumerate(forms) if form]
    return entries


def read_file(path: str, text: str) -> tuple[list[Entry] | None, list[str]]:
    suffix = Path(path).suffix.lower()
    try:
        if suffix == ".xcstrings":
            return read_xcstrings(path, text), []
        if suffix in (".po", ".pot"):
            return read_po(path, text)
        if suffix == ".ts":
            return read_ts(path, text), []
    except (ValueError, ElementTree.ParseError, AttributeError) as error:
        return [], [f"{path}: cannot read: {error}"]
    return None, []


def check(files: dict[str, str], glossary: str, markdown: str) -> tuple[list[str], list[str], int]:
    """Return problems, notes and the number of string files read."""
    rules, exceptions, problems = load_glossary(glossary, markdown)
    notes = []
    read = 0
    for path, text in sorted(files.items()):
        suffix = Path(path).suffix.lower()
        if suffix in SKIPPED:
            notes.append(f"SKIPPED: {path}: this check cannot read {suffix} files yet")
            continue
        entries, file_problems = read_file(path, text)
        problems += file_problems
        if entries is None:
            continue
        read += 1
        for entry in entries:
            problems += problems_in(entry, rules, exceptions)
    return problems, notes, read


def repo_files() -> dict[str, str]:
    out = subprocess.run(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
        cwd=ROOT,
        check=True,
        capture_output=True,
        text=True,
    ).stdout
    files = {}
    for name in filter(None, out.split("\0")):
        path = ROOT / name
        if Path(name).suffix.lower() in READ | SKIPPED and path.is_file() and not path.is_symlink():
            files[name] = path.read_text(encoding="utf-8", errors="replace")
    return files


def main() -> int:
    problems, notes, read = check(
        repo_files(), GLOSSARY_YML.read_text(encoding="utf-8"), GLOSSARY_MD.read_text(encoding="utf-8")
    )
    for line in notes + problems:
        print(line)
    print(f"glossary: {read} interface string file(s) read, {len(problems)} problem(s)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
