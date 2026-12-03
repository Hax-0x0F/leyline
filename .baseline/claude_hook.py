#!/usr/bin/env python3
"""Claude Code hooks for the baseline.

  claude_hook.py session-start   # one line if the Git hooks are not enabled
  claude_hook.py post-edit       # after Edit/Write: protect managed files, lint Markdown

post-edit reads the hook's JSON on stdin. Exit code 2 sends stderr back to the agent.
"""
import json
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


def post_edit():
    try:
        data = json.load(sys.stdin)
    except ValueError:
        return 0
    file_path = (data.get("tool_input") or {}).get("file_path") or ""
    if not file_path:
        return 0
    path = Path(file_path).resolve()
    if not path.is_relative_to(ROOT):
        return 0
    rel = path.relative_to(ROOT).as_posix()
    if rel.startswith(common.MANAGED_DIRS) or rel == ".baseline.json":
        print(f"{rel} is managed by the baseline. Revert this edit; project rules go in AGENTS.md above the baseline block.", file=sys.stderr)
        return 2
    problems = []
    if rel == "AGENTS.md":
        run = subprocess.run([sys.executable, "-I", str(HERE / "check_repo.py"), "--managed"],
                             capture_output=True, text=True, cwd=ROOT)
        problems += [l for l in run.stdout.splitlines() if l.startswith("AGENTS.md")]
    if rel.endswith(".md"):
        run = subprocess.run([sys.executable, "-I", str(HERE / "docs_lint.py"), str(path)],
                             capture_output=True, text=True, cwd=ROOT)
        problems += run.stdout.splitlines()
    if problems:
        print("\n".join(problems), file=sys.stderr)
        return 2
    return 0


def main(argv):
    if argv == ["session-start"]:
        return session_start()
    if argv == ["post-edit"]:
        return post_edit()
    print(__doc__.strip(), file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
