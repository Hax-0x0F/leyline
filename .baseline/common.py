"""Shared helpers for the baseline checks. Standard library only."""
import hashlib
import json
import re
import subprocess
from pathlib import Path


def git(*args, cwd=None):
    return subprocess.run(
        ["git", *args], cwd=cwd, capture_output=True, text=True, check=True
    ).stdout


def hooks_on(root):
    """core.hooksPath leads to the baseline's hooks: relative, or an absolute path to this or the main checkout."""
    try:
        value = git("config", "--type=path", "--get", "core.hooksPath", cwd=root).strip()
        main = Path(git("rev-parse", "--path-format=absolute", "--git-common-dir", cwd=root).strip()).parent
    except (subprocess.CalledProcessError, FileNotFoundError):
        return False
    hooks = (Path(root) / value).resolve()
    return bool(value) and hooks in [(p / ".githooks").resolve() for p in (Path(root), main)]


def find_root():
    try:
        return Path(git("rev-parse", "--show-toplevel").strip())
    except (subprocess.CalledProcessError, FileNotFoundError):
        return Path.cwd()


ROOT = find_root()

# Size limits: [glob, max lines, max bytes]; 0 means no limit. First match wins.
DEFAULT_BUDGETS = [
    ["AGENTS.md", 200, 14336],
    ["CLAUDE.md", 20, 0],
    ["docs/roadmap.md", 40, 0],
    ["handoff/HANDOFF.md", 40, 4096],
    ["**/SKILL.md", 500, 0],
    ["docs/findings/**", 300, 0],
    ["docs/adr/**", 200, 0],
    ["**/README.md", 250, 0],
    ["**/CHANGELOG.md", 0, 0],
    ["**", 400, 0],
]

DEFAULTS = {
    "neutral": "private",  # team | private | public
    "budgets": [],  # project entries, checked before DEFAULT_BUDGETS
    "docs_ignore": [],  # Markdown files the linter skips
    "scan_ignore": [],  # files the repo scan skips
    "max_line": 0,  # 0: no line length limit
    "max_line_paths": ["docs/**"],  # where max_line applies
    "max_sentence_words": 50,
    "require_updated": None,  # {"include": [...], "exclude": [...]}
    "index": {},  # {"docs/README.md": {"include": [...], "exclude": [...]}}
    "unverified_links": False,
    "allow_polish": ["docs/glossary.md", "docs/glossary/**"],
    # Markdown that uses the product's terms; interface string files are always checked.
    # Research notes quote vendors and sources in their own words, so they are not checked.
    "glossary_paths": {"include": ["docs/**", "**/README.md"],
                       "exclude": ["docs/roadmap.md", "**/CHANGELOG.md", ".claude/**", ".pi/**", ".baseline/**",
                                   "docs/findings/**", "docs/sources.md", "docs/open-questions.md",
                                   "docs/dead-ends.md", "docs/experiments/**"]},
    "fluff_allow": [],
    "max_file_kb": 1024,
    "large_files": [],
    "ban_lesson_refs": True,
    # check_repo.py --skips: a regex of a skipped test in the log (a group is summed), the count locally and in CI
    "skips": {"pattern": "", "local": 0, "ci": 0, "why": ""},
    "context_warn_tokens": 150000,  # the prompt hook warns above this context size; 0 turns it off
    "task_context_warn_tokens": 300000,  # the same for a task agent in a linked worktree
    # Apple stack: .baseline/sim.py
    "bundle_id": "",  # the app's bundle identifier, for .baseline/feedback.py
    "simulators": 1,  # simulators that may run at once
    "simulator_device": "",  # device type name; empty: the newest iPhone Pro
    "screens_dir": "work/screens",  # in the main checkout
    "screenshot_max_px": 800,
    "simulator_stale_hours": 3,
    # ops profile: the pre-bash hook and check_repo.py
    "secret_paths": [],  # more globs of files that hold secret values; adds to SECRET_PATHS
    "secret_ok": [],  # globs that look like secrets but hold none; adds to SECRET_OK
    "ops_block": [],  # [{"pattern": regex, "reason": text}]: commands the hook refuses in every session
    "ops_write": [],  # regexes of commands that write to a live system; refused in task agents
    # device profile
    "device_role": "",  # research | software
    "spec_source": "",  # software role: the research repo, as apply.py --spec-from wrote it
    "research_private": ["research", "re", "jadx-out", "apk", "firmware", "captures", "dumps", "data", "work", ".local"],
    "device_write": [],  # more regexes of commands that write to the device: the project's flash scripts
    "device_stale_hours": 4,  # .baseline/device.py: a lock older than this may be taken over
    "identifier_ok": [],  # files that may hold MAC addresses, with a reason in the project section
    "protected": {},  # {glob: the script that writes those files}: generated or byte-pinned, never edited by hand
    "append_only": [],  # knowledge profile: files whose lines are only ever added, such as a verified-claims log
    "keep_on_remove": [".local/**", "work/**", "data/**", "captures/**", "dumps/**"],  # herdr: evidence in a worktree
    # check_repo.py: ignored folders where sessions leave their output; keep: {glob: reason} for copies kept on purpose
    "artifacts": {"paths": ["artifacts", ".local", "work"], "max_gb": 20, "keep": {}},
    # tvOS stack: .baseline/atv.py
    "atv_cooldown_minutes": 10,  # after a run released with --heavy
    "atv_stale_hours": 2,
    "atv_screenshot_max_px": 1280,
}

MANAGED_DIRS = (".baseline/", ".githooks/", ".pi/extensions/baseline/")

# Files that hold secret values in plain text, and look-alikes that hold none.
SECRET_PATHS = ["**/.env", "**/.env.*", "**/*.secret", "**/*.credentials", "**/*.dec", "**/*.dec.*",
                "**/secrets.yaml", "**/secrets.yml", "**/id_rsa", "**/id_ecdsa", "**/id_ed25519",
                "**/*.key", "**/*-key.pem", "**/*_key.pem", "**/*.key.pem"]
SECRET_OK = ["**/*.example", "**/*.sample", "**/*.template", "**/*.fake.*", "**/*.pub"]
# sops writes its metadata into every file it encrypts: YAML, JSON, dotenv and INI.
SOPS_MARK = re.compile(r'(?m)^sops:\s*$|"sops"\s*:\s*\{|^sops_[a-z_]+=|^\[sops\]')


def load():
    """Return (manifest, config) from .baseline.json, with defaults filled in."""
    path = ROOT / ".baseline.json"
    manifest = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}
    cfg = json.loads(json.dumps(DEFAULTS))
    cfg.update(manifest.get("config", {}))
    cfg["artifacts"] = {**DEFAULTS["artifacts"], **(cfg.get("artifacts") or {})}
    cfg["budgets"] = list(cfg.get("budgets") or []) + DEFAULT_BUDGETS
    # Defaults name baseline files (the glossary), so a project list adds to them instead of replacing them.
    cfg["allow_polish"] = list(dict.fromkeys(DEFAULTS["allow_polish"] + list(cfg.get("allow_polish") or [])))
    return manifest, cfg


def repo_files(tracked_only=False):
    """Files Git tracks, plus untracked files that are not ignored."""
    args = ["ls-files", "-z", "--cached"]
    if not tracked_only:
        args += ["--others", "--exclude-standard"]
    try:
        out = git(*args, cwd=ROOT)
    except subprocess.CalledProcessError:
        return []
    return sorted({p for p in out.split("\0") if p and (ROOT / p).is_file()})


_GLOB_CACHE = {}


def glob_re(pattern):
    if pattern not in _GLOB_CACHE:
        out, i = "", 0
        while i < len(pattern):
            if pattern.startswith("**/", i):
                out, i = out + "(?:.*/)?", i + 3
            elif pattern.startswith("**", i):
                out, i = out + ".*", i + 2
            elif pattern[i] == "*":
                out, i = out + "[^/]*", i + 1
            elif pattern[i] == "?":
                out, i = out + "[^/]", i + 1
            else:
                out, i = out + re.escape(pattern[i]), i + 1
        _GLOB_CACHE[pattern] = re.compile(out + r"\Z")
    return _GLOB_CACHE[pattern]


def matches(path, patterns):
    return any(glob_re(p).match(path) for p in patterns or [])


def selected(path, rule):
    """rule is None, a list of globs, or {"include": [...], "exclude": [...]}."""
    if not rule:
        return False
    if isinstance(rule, list):
        return matches(path, rule)
    return matches(path, rule.get("include")) and not matches(path, rule.get("exclude"))


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def vendored(path):
    """True when a folder between the file and the repo root holds a VENDORED file."""
    for folder in Path(path).resolve().parents:
        if (folder / "VENDORED").exists():
            return True
        if folder == ROOT:
            return False
    return False


def read_text(path):
    """File text, or None for binary or undecodable files."""
    try:
        data = Path(path).read_bytes()
    except OSError:
        return None
    if b"\0" in data[:8192]:
        return None
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        return None


BLOCK_BEGIN = "<!-- baseline:begin"
BLOCK_END = "<!-- baseline:end -->"


def agents_block(text):
    """The managed block of AGENTS.md, without its marker lines, or None."""
    start = text.find(BLOCK_BEGIN)
    end = text.find(BLOCK_END)
    if start < 0 or end < start:
        return None
    body_start = text.find("\n", start) + 1
    return text[body_start:end].strip("\n")


def is_secret_path(path, cfg):
    """A path (relative, absolute or remote) whose name says it holds secret values."""
    path = path.lstrip("/")
    if matches(path, SECRET_OK + list(cfg.get("secret_ok") or [])):
        return False
    return matches(path, SECRET_PATHS + list(cfg.get("secret_paths") or []))


def encrypted(path):
    """The file exists and sops encrypted it, so reading it shows no secret."""
    text = read_text(path)
    return bool(text and SOPS_MARK.search(text))


def denylist():
    """Private terms kept in the Git common dir, never committed."""
    try:
        common = Path(git("rev-parse", "--path-format=absolute", "--git-common-dir", cwd=ROOT).strip())
    except (subprocess.CalledProcessError, FileNotFoundError):
        return []
    path = common / "info" / "neutral-denylist"
    if not path.exists():
        return []
    terms = []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            terms.append(line.lower())
    return terms
