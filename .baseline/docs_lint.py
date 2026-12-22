#!/usr/bin/env python3
"""Lint Markdown: size, tone, links, ADR and findings format.

Usage:
  docs_lint.py                 # every Markdown file in the repo
  docs_lint.py FILE...         # the given files
  docs_lint.py --staged        # files staged for commit
  docs_lint.py --exclude GLOB  # skip files (repeatable)

Settings come from the "config" of .baseline.json. Standard library only.
"""
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import common  # noqa: E402

ROOT = common.ROOT

FLUFF = [
    "it is worth noting", "it's worth noting", "worth mentioning", "it should be noted", "note that",
    "importantly", "interestingly", "essentially", "basically", "obviously", "of course",
    "needless to say", "as mentioned above", "in conclusion", "to summarize", "to sum up",
    "in order to", "due to the fact that", "the fact that", "at this point in time",
    "very", "really", "quite", "extremely", "incredibly", "truly", "actually", "literally",
    "crucial", "pivotal", "key insight", "delve", "dive into", "deep dive", "leverage", "utilize",
    "robust", "seamless", "seamlessly", "cutting-edge", "game-changer", "game changer",
    "comprehensive", "holistic", "empower", "elevate", "showcase", "testament",
    "plays a key role", "plays a crucial role",
    "amazing", "awesome", "fantastic", "terrible", "horrible", "awful", "insane", "crazy",
    "we believe", "i think", "i believe", "hopefully", "let's",
    # AI tells from the humanizer skill (sections 4, 12, 13, 16, 22)
    "tapestry", "underscores", "meticulous", "meticulously", "intricate", "intricacies", "garner",
    "bolstered", "interplay", "vibrant", "enduring", "a testament to", "evolving landscape",
    "setting the stage", "here's what you need to know", "without further ado", "here's the thing",
    "nestled", "breathtaking", "groundbreaking", "i hope this helps", "great question",
    "let me know if", "you're absolutely right",
    # Marketing words and soft phrasal verbs from ASD-STE100 (the asd-ste100 skill)
    "effortless", "effortlessly", "blazing-fast", "blazing fast", "world-class", "state-of-the-art",
    "game-changing", "spin up", "spins up", "spun up", "reach out", "reached out", "kick off", "kicks off",
    "kicked off", "circle back", "touch base",
]
# Em and en dashes as connectors (humanizer section 8): use a period, comma, colon or parentheses.
DASH = re.compile("[\u2014\u2013]")
# A verb that only carries an action noun (ASD-STE100 rule 3.7): "perform an analysis" means "analyze".
NOMINALIZATION = re.compile(r"\b(?:perform(?:s|ed|ing)?|conduct(?:s|ed|ing)?|carr(?:y|ies|ied|ying) out)\s+"
                            r"(?:a|an|the)\s+\w+(?:tion|sion|ment|ance|ence|ysis)\b", re.I)
PROFANITY = ["fuck", "shit", "crap", "damn", "wtf", "kurw", "chuj", "gówn", "pierdol", "jeb"]
EMOJI = re.compile("[\U0001F300-\U0001FAFF☀-➿⭐✅❌]")
POLISH = re.compile("[ąćęłńóśźżĄĆĘŁŃÓŚŹŻ]")
LINK = re.compile(r"\[[^\]]*\]\(<?([^)\s>]+)>?(?:\s+\"[^\"]*\")?\)")
HEADING = re.compile(r"^(#{1,6})\s+(.*?)\s*#*\s*$")
HTML_COMMENT = re.compile(r"<!--.*?-->")
ADR_FILE = re.compile(r"^docs/adr/\d{4}-[^/]+\.md$")
ADR_STATUS = re.compile(r"^- Status: (proposed|accepted|rejected|deprecated|superseded( by .+)?)\s*$", re.M)
ADR_DATE = re.compile(r"^- Date: \d{4}-\d{2}-\d{2}\s*$", re.M)
FINDINGS_FILE = re.compile(r"^docs/findings/[^/]+\.md$")
CONFIDENCE = re.compile(r"^- Confidence: (confirmed|likely|unknown)\b", re.M)
EVIDENCE = re.compile(r"^- Evidence: \S", re.M)


def slug(text):
    """GitHub and Gitea heading anchor."""
    text = re.sub(r"`([^`]*)`", r"\1", text)
    text = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", text).strip().lower()
    text = re.sub(r"[^\w\- ]", "", text)
    return text.replace(" ", "-")


_ANCHORS = {}


def anchors(path):
    if path not in _ANCHORS:
        found, seen, fence = set(), {}, False
        text = common.read_text(path) or ""
        for line in text.splitlines():
            if line.lstrip().startswith(("```", "~~~")):
                fence = not fence
            elif not fence and (m := HEADING.match(line)):
                s = slug(m.group(2))
                n = seen.get(s, 0)
                seen[s] = n + 1
                found.add(s if n == 0 else f"{s}-{n}")
        found.update(re.findall(r'<a (?:name|id)="([^"]+)"', text))
        _ANCHORS[path] = found
    return _ANCHORS[path]


def prose_of(line):
    """Drop inline code, link targets, autolinks and comments before tone checks."""
    line = HTML_COMMENT.sub("", line)
    line = re.sub(r"`[^`]*`", "", line)
    line = re.sub(r"\]\([^)]*\)", "]", line)
    return re.sub(r"<https?://[^>]+>|https?://\S+", "", line)


def budget_for(rel, cfg):
    for glob, lines, size in cfg["budgets"]:
        if common.matches(rel, [glob]):
            return lines, size
    return 0, 0


def lint(path, cfg, fluff_re, linked_from_index):
    rel = path.relative_to(ROOT).as_posix()
    text = common.read_text(path)
    if text is None:
        return [f"{rel}:1: not UTF-8 text"]
    lines = text.splitlines()
    out = []

    def err(n, msg):
        out.append(f"{rel}:{n}: {msg}")

    max_lines, max_bytes = budget_for(rel, cfg)
    if max_lines and len(lines) > max_lines:
        err(len(lines), f"{len(lines)} lines (limit {max_lines}); split it, link instead of repeating, or delete what is stale")
    size = len(text.encode("utf-8"))
    if max_bytes and size > max_bytes:
        err(1, f"{size} bytes (limit {max_bytes})")

    if common.selected(rel, cfg.get("require_updated")):
        head = text.split("\n---\n", 1)[0] if text.startswith("---\n") else ""
        if not re.search(r"^updated: \d{4}-\d{2}-\d{2}$", head, re.M):
            err(1, "needs YAML frontmatter with 'updated: YYYY-MM-DD'")

    if ADR_FILE.match(rel):
        if not ADR_STATUS.search(text):
            err(1, "ADR needs '- Status: proposed|accepted|rejected|deprecated|superseded by …'")
        if not ADR_DATE.search(text):
            err(1, "ADR needs '- Date: YYYY-MM-DD'")

    if FINDINGS_FILE.match(rel) and not rel.endswith("README.md"):
        sections = re.split(r"^## ", text, flags=re.M)[1:]
        for sec in sections:
            title = sec.splitlines()[0]
            n = lines.index("## " + title) + 1 if ("## " + title) in lines else 1
            if not EVIDENCE.search(sec):
                err(n, f"finding '{title}' needs a '- Evidence: …' line")
            if not CONFIDENCE.search(sec):
                err(n, f"finding '{title}' needs '- Confidence: confirmed|likely|unknown'")

    if linked_from_index is not None and rel not in linked_from_index[1]:
        err(1, f"not listed in {linked_from_index[0]}")

    polish_ok = common.matches(rel, cfg["allow_polish"])
    max_line = cfg["max_line"] if common.matches(rel, cfg["max_line_paths"]) else 0
    max_words = cfg["max_sentence_words"]
    fence = front = False
    for n, line in enumerate(lines, 1):
        if n == 1 and line == "---":
            front = True
            continue
        if front:
            front = line != "---"
            continue
        if line.lstrip().startswith(("```", "~~~")):
            fence = not fence
            continue
        if fence:
            continue
        table = line.lstrip().startswith("|")
        if max_line and len(line) > max_line and not table and "http" not in line:
            err(n, f"line is {len(line)} characters (limit {max_line})")
        prose = prose_of(line)
        for m in fluff_re.finditer(prose):
            err(n, f"filler or hype: '{m.group(0)}'")
        low = prose.lower()
        for word in PROFANITY:
            if re.search(r"(?<!\w)" + re.escape(word), low):
                err(n, "profanity")
                break
        if EMOJI.search(prose):
            err(n, "emoji")
        if not table and DASH.search(prose):
            err(n, "em or en dash; use a period, comma, colon or parentheses")
        if not table and ";" in re.sub(r"&#?\w+;", "", prose):
            err(n, "semicolon. Write two sentences")
        for m in NOMINALIZATION.finditer(prose):
            err(n, f"action hidden in a noun: '{m.group(0)}'. Use the verb")
        if "!" in re.sub(r"!\[", "", prose):
            err(n, "exclamation mark")
        if not polish_ok and POLISH.search(prose):
            err(n, "Polish text; the repo is in English. Quote Polish data in backticks")
        if max_words and not table and not HEADING.match(line):
            for sentence in re.split(r"(?<=[.?;])\s+", prose):
                words = len(sentence.split())
                if words > max_words:
                    err(n, f"sentence of {words} words (limit {max_words}); split it")
        if cfg["unverified_links"] and re.search(r"\[unverified\]\((?![^)]*open-questions\.md#)", line):
            err(n, "an [unverified] link must point to open-questions.md#anchor")
        for target in LINK.findall(re.sub(r"`[^`]*`", "", line)):
            if re.match(r"[a-zA-Z][a-zA-Z0-9+.-]*:", target):
                continue
            file_part, _, frag = target.partition("#")
            if file_part.startswith("/"):
                err(n, f"absolute link; use a relative one: {target}")
                continue
            dest = (path.parent / file_part.replace("%20", " ")).resolve() if file_part else path
            if not dest.exists():
                err(n, f"broken link: {target}")
            elif frag and dest.suffix == ".md" and frag not in anchors(dest):
                err(n, f"missing anchor: {target}")
    return out


def index_map(cfg, files):
    """For each Markdown file an index must list: (index name, set of files it links)."""
    result = {}
    for index, rule in (cfg.get("index") or {}).items():
        ipath = ROOT / index
        linked = set()
        if ipath.exists():
            for target in LINK.findall(common.read_text(ipath) or ""):
                dest = (ipath.parent / target.partition("#")[0]).resolve()
                if dest.is_relative_to(ROOT):
                    linked.add(dest.relative_to(ROOT).as_posix())
        for rel in files:
            if rel != index and common.selected(rel, rule):
                result[rel] = (index, linked)
    return result


def main(argv):
    _, cfg = common.load()
    exclude, args, staged = [], [], False
    it = iter(argv)
    for a in it:
        if a == "--exclude":
            exclude.append(next(it))
        elif a == "--staged":
            staged = True
        else:
            args.append(a)
    if staged:
        out = common.git("diff", "--cached", "--name-only", "--diff-filter=ACMR", "-z", cwd=ROOT)
        args = [str(ROOT / p) for p in out.split("\0") if p]
    every = [p for p in common.repo_files() if p.endswith(".md")]
    if args:
        paths = [Path(a).resolve() for a in args]
    else:
        paths = [ROOT / p for p in every]
    skip = list(cfg["docs_ignore"]) + exclude
    fluff = [w for w in FLUFF if w not in cfg["fluff_allow"]]
    fluff_re = re.compile(r"\b(" + "|".join(re.escape(w) for w in fluff) + r")\b", re.I)
    indexed = index_map(cfg, every)
    problems = []
    for path in paths:
        if path.suffix != ".md" or not path.exists() or not path.is_relative_to(ROOT):
            continue
        rel = path.relative_to(ROOT).as_posix()
        if common.matches(rel, skip) or common.vendored(path):
            continue
        problems += lint(path, cfg, fluff_re, indexed.get(rel))
    for p in problems:
        print(p)
    if problems:
        print(f"{len(problems)} problem(s). Rules: AGENTS.md, section Writing.", file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
