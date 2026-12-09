#!/usr/bin/env python3
"""Claude Code hooks for the baseline.

  claude_hook.py session-start   # one line if the Git hooks are not enabled
  claude_hook.py post-edit       # after Edit/Write: protect managed files, lint Markdown
  claude_hook.py post-bash       # after Bash: the same for files the command changed
  claude_hook.py prompt          # before a prompt: warn when the context is large

The hooks read the hook's JSON on stdin. Exit code 2 sends stderr back to the agent.
"""
import json
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(HERE))
import common  # noqa: E402

ROOT = common.ROOT


def session_start():
    try:
        hooks = common.git("config", "--get", "core.hooksPath", cwd=ROOT).strip()
    except subprocess.CalledProcessError:
        hooks = ""
    if hooks != ".githooks":
        print("Baseline: Git hooks are off in this clone. Ask the user to run: git config core.hooksPath .githooks")
    missing = missing_requirements()
    if missing:
        print("Baseline: required but not installed: " + "; ".join(missing) + ". Tell the user once.")
    return 0


def missing_requirements():
    manifest, _ = common.load()
    needs = manifest.get("requires", {})
    home = Path.home() / ".claude"
    out = []
    for skill, source in needs.get("skills", {}).items():
        places = [ROOT / ".claude" / "skills" / skill, home / "skills" / skill]
        places += list((home / "plugins" / "cache").glob(f"*/*/*/skills/{skill}"))
        if not any((p / "SKILL.md").exists() for p in places):
            out.append(f"skill {skill} (from {source})")
    try:
        installed = json.loads((home / "plugins" / "installed_plugins.json").read_text()).get("plugins", {})
    except (OSError, ValueError):
        installed = {}
    for plugin in needs.get("plugins", []):
        if plugin not in installed:
            out.append(f"plugin {plugin} (/plugin install {plugin})")
    return out


def read_input():
    try:
        return json.load(sys.stdin)
    except ValueError:
        return {}


def problems_for(rel, path):
    """Problems with one changed file, for the agent that changed it."""
    if rel == ".baseline.json":
        return manifest_edit(path)
    if rel.startswith(common.MANAGED_DIRS):
        return [f"{rel} is managed by the baseline. Revert this edit; project rules go in AGENTS.md above the baseline block."]
    problems = []
    if rel == "AGENTS.md":
        run = subprocess.run([sys.executable, "-I", str(HERE / "check_repo.py"), "--managed"],
                             capture_output=True, text=True, cwd=ROOT)
        problems += [l for l in run.stdout.splitlines() if l.startswith("AGENTS.md")]
    if rel.endswith(".md") and path.exists():
        run = subprocess.run([sys.executable, "-I", str(HERE / "docs_lint.py"), str(path)],
                             capture_output=True, text=True, cwd=ROOT)
        problems += run.stdout.splitlines()
    problems += avoid_removed(rel, path) + brief_model(rel, path)
    return problems


def manifest_edit(path):
    """The project owns the "config" section of .baseline.json; the rest is written by apply.py."""
    try:
        now = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return [".baseline.json: not valid JSON; fix it"]
    try:
        before = json.loads(common.git("show", "HEAD:.baseline.json", cwd=ROOT))
    except (subprocess.CalledProcessError, ValueError):
        return []
    changed = sorted(k for k in set(now) | set(before) if k != "config" and now.get(k) != before.get(k))
    if changed:
        return [f".baseline.json: {', '.join(changed)} changed. Only \"config\" is the project's; revert the rest."]
    return []


def avoid_words(text):
    import check_repo
    words, term, fence = set(), None, False
    for line in (text or "").splitlines():
        if line.lstrip().startswith(("```", "~~~")):
            fence = not fence
        if fence:
            continue
        m = check_repo.TERM.match(line)
        if m:
            term = m.group(1)
            continue
        m = check_repo.AVOID.match(line)
        if m and term:
            words |= {f"'{w.strip().strip('`').lower()}' ({term}, {check_repo.lang_tag(m.group(1))})"
                      for w in m.group(2).split(",") if w.strip()}
    return words


def avoid_removed(rel, path):
    """Removing an Avoid word to pass the glossary check is the user's decision, not the agent's."""
    import check_repo
    if not check_repo.is_glossary(rel):
        return []
    try:
        before = common.git("show", f"HEAD:{rel}", cwd=ROOT)
    except subprocess.CalledProcessError:
        return []
    gone = sorted(avoid_words(before) - avoid_words(common.read_text(path) if path.exists() else ""))
    if not gone:
        return []
    return [f"{rel}: Avoid words removed: {', '.join(gone)}. Only the user changes the glossary. "
            "Unless the user agreed in this conversation, restore them and fix the text instead."]


MODEL = re.compile(r"\bModel:\s*(\S+)(.*)")


def brief_model(rel, path):
    """A brief names its model, and opus carries its reason."""
    if not common.matches(rel, ["handoff/briefs/*.md"]) or not path.exists():
        return []
    m = MODEL.search(common.read_text(path) or "")
    if not m:
        return [f"{rel}: no 'Model:' line. Default sonnet; opus needs a reason, as 'Model: opus (reason)'."]
    if "opus" in m.group(1).lower() and not re.match(r"\s*\(\S", m.group(2)):
        return [f"{rel}: 'Model: opus' without a reason. Write 'Model: opus (reason)' or use sonnet."]
    return []


def post_edit():
    file_path = (read_input().get("tool_input") or {}).get("file_path") or ""
    if not file_path:
        return 0
    path = Path(file_path).resolve()
    if not path.is_relative_to(ROOT):
        return 0
    problems = problems_for(path.relative_to(ROOT).as_posix(), path)
    if problems:
        print("\n".join(problems), file=sys.stderr)
        return 2
    return 0


def changed_files():
    """Paths that differ from HEAD or are untracked and not ignored."""
    out = common.git("status", "--porcelain", "-z", "--untracked-files=all", cwd=ROOT)
    entries, paths = out.split("\0"), []
    i = 0
    while i < len(entries):
        e = entries[i]
        i += 1
        if len(e) > 3:
            paths.append(e[3:])
            if e[0] in "RC":
                i += 1  # the old name of a rename follows
    return paths


def post_bash():
    """Files changed through the shell (sed, heredocs, scripts) get the same checks as Edit and Write."""
    command = (read_input().get("tool_input") or {}).get("command") or ""
    try:
        stamp = Path(common.git("rev-parse", "--absolute-git-dir", cwd=ROOT).strip()) / "baseline-hook-stamp"
        paths = changed_files()
    except (subprocess.CalledProcessError, FileNotFoundError):
        return 0
    last = stamp.stat().st_mtime_ns if stamp.exists() else None
    stamp.touch()
    if last is None:
        return 0
    problems = []
    for rel in paths:
        path = ROOT / rel
        try:
            if path.is_file() and path.stat().st_mtime_ns > last:
                if "apply.py" in command and (rel.startswith(common.MANAGED_DIRS) or rel == ".baseline.json"):
                    continue  # the maintainer re-applying the baseline
                problems += problems_for(rel, path)
        except OSError:
            continue
    if problems:
        print("\n".join(problems), file=sys.stderr)
        return 2
    return 0


def context_tokens(transcript):
    """Context size of the last assistant turn, from the usage the transcript records."""
    try:
        with open(transcript, "rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - (2 << 20)))
            lines = f.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return 0
    for line in reversed(lines):
        if '"usage"' not in line:
            continue
        try:
            usage = (json.loads(line).get("message") or {}).get("usage") or {}
        except ValueError:
            continue
        if usage:
            return sum(usage.get(k) or 0 for k in
                       ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"))
    return 0


def is_task_agent():
    """A task agent works in a linked worktree, where the Git dir differs from the common dir."""
    try:
        dirs = common.git("rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir",
                          cwd=ROOT).split("\n")
    except (subprocess.CalledProcessError, FileNotFoundError):
        return False
    return len(dirs) >= 2 and dirs[0] != dirs[1]


def prompt():
    """Every turn re-reads the whole context, so a long session costs more with each prompt."""
    data = read_input()
    _, cfg = common.load()
    task = is_task_agent()
    limit = cfg.get("task_context_warn_tokens" if task else "context_warn_tokens") or 0
    tokens = context_tokens(data.get("transcript_path") or "") if limit else 0
    if not limit or tokens < limit:
        return 0
    k = tokens // 1000
    if task:
        advice = (
            "Finish the part of the brief you are on and commit it; never stop for context size before "
            "your first commit. Then, if much of the brief is left, write the report of what is done and "
            "what is left, and stop: the coordinator starts a fresh agent. A brief update from the "
            "coordinator is part of this task, not new work.")
    else:
        advice = (
            "At the next natural break, save the state in handoff/HANDOFF.md and suggest that the user "
            "start a fresh session with /clear. New work goes to a new session or agent, not to this one.")
    print(json.dumps({
        "systemMessage": f"Context: {k}K tokens. Each prompt re-reads all of it; consider a fresh session.",
        "hookSpecificOutput": {
            "hookEventName": "UserPromptSubmit",
            "additionalContext": (
                f"Baseline: this session's context is {k}K tokens (warning at {limit // 1000}K). {advice}"),
        },
    }))
    return 0


def main(argv):
    if argv == ["session-start"]:
        return session_start()
    if argv == ["post-edit"]:
        return post_edit()
    if argv == ["post-bash"]:
        return post_bash()
    if argv == ["prompt"]:
        return prompt()
    print(__doc__.strip(), file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
