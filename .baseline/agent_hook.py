#!/usr/bin/env python3
"""Coding agent hooks for the baseline: Claude Code (.claude/settings.json) and pi (.pi/extensions/baseline).

  agent_hook.py session-start [--agent claude|pi]   # one line per thing the user must set up
  agent_hook.py pre-edit [PATH]    # before an edit: refuse managed and protected files
  agent_hook.py post-edit [PATH]   # after an edit: managed files, AGENTS.md block, Markdown lint, glossary, briefs
  agent_hook.py post-bash          # after Bash: the same for files the command changed
  agent_hook.py prompt [--tokens N]  # before a prompt: warn when the context is large
  agent_hook.py pre-bash           # before Bash: the checks of the repo's profiles (apple, ops, device, herdr)

PATH is the edited file. Without it the hook reads the agent's JSON on stdin: Claude Code's
tool_input.file_path or pi's input.path. pre-bash and post-bash read {"tool_input": {"command": ...}} on stdin
from both agents. prompt reads Claude Code's transcript_path on stdin; pi passes its context size as --tokens.
Exit code 2 sends stderr back to the agent.
"""
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(HERE))
import common  # noqa: E402

ROOT = common.ROOT


def session_start(agent="claude"):
    if not common.hooks_on(ROOT):
        print("Baseline: Git hooks are off in this clone. Ask the user to run: git config core.hooksPath .githooks")
    missing = missing_requirements(agent)
    if missing:
        print("Baseline: required but not installed: " + "; ".join(missing) + ". Tell the user once.")
    if not is_task_agent():
        for line in update_hints():
            print(line)
    return 0


WATCHED = ("modules", "managed", "template", "tools")  # what reaches a repo; tests and docs of the baseline do not
STALE_FETCH_DAYS = 7


def baseline_clone():
    """A local clone of the baseline: $BASELINES_DIR, or a `baselines` repo next to this one in the workspace."""
    if os.environ.get("BASELINES_DIR"):
        found = [Path(os.path.expanduser(os.environ["BASELINES_DIR"]))]
    else:
        try:
            main = Path(common.git("rev-parse", "--path-format=absolute", "--git-common-dir", cwd=ROOT).strip()).parent
        except (subprocess.CalledProcessError, FileNotFoundError):
            return None
        found = sorted(main.parent.parent.glob("*/baselines"))
    return next((p for p in found if (p / "tools" / "apply.py").is_file() and (p / ".git").exists()), None)


def update_hints():
    """Lines for the coordinator when the baseline moved on since this repo's last update. Local Git only."""
    manifest, _ = common.load()
    release = (manifest.get("release") or "").removesuffix("-dirty")
    clone = baseline_clone()
    if not clone or not release or release == "unreleased":
        return []
    shown = "~/" + clone.relative_to(Path.home()).as_posix() if clone.is_relative_to(Path.home()) else str(clone)
    out = []
    try:
        base = common.git("rev-parse", "--verify", "-q", release + "^{commit}", cwd=clone).strip()
        newer = int(common.git("rev-list", "--count", f"{base}..HEAD", "--", *WATCHED, cwd=clone).strip() or 0)
    except (subprocess.CalledProcessError, ValueError):
        base, newer = None, 0
    if base is None:
        out.append(f"Baseline: this repo was updated from a baseline commit the clone at {shown} does not have. "
                   f"Tell the user once: `git -C {shown} pull`.")
    elif newer:
        out.append(f"Baseline: {newer} newer baseline commit(s) since this repo's last update. Tell the user once; "
                   f"the update is `python3 {shown}/tools/apply.py update .`, then review the diff and commit it as "
                   "chore(baseline): ...")
    fetched = clone / ".git" / "FETCH_HEAD"
    if fetched.exists():
        days = int((time.time() - fetched.stat().st_mtime) // 86400)
        if days > STALE_FETCH_DAYS:
            out.append(f"Baseline: the clone at {shown} was last fetched {days} days ago; it may be behind. "
                       f"Tell the user once: `git -C {shown} pull`.")
    return out


def skill_places(agent, skill):
    home = Path.home()
    places = [ROOT / ".claude" / "skills" / skill, ROOT / ".agents" / "skills" / skill,
              home / ".agents" / "skills" / skill]
    if agent == "pi":
        places.append(home / ".pi" / "agent" / "skills" / skill)
    else:
        places.append(home / ".claude" / "skills" / skill)
        places += list((home / ".claude" / "plugins" / "cache").glob(f"*/*/*/skills/{skill}"))
    return places


def missing_requirements(agent="claude"):
    manifest, _ = common.load()
    needs = manifest.get("requires", {})
    out = []
    for skill, source in needs.get("skills", {}).items():
        if not any((p / "SKILL.md").exists() for p in skill_places(agent, skill)):
            out.append(f"skill {skill} (from {source})")
    if agent != "claude":
        return out
    try:
        path = Path.home() / ".claude" / "plugins" / "installed_plugins.json"
        installed = json.loads(path.read_text()).get("plugins", {})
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


def protected_problem(rel, command=None):
    """config.protected maps a glob to the script that writes those files: generated or byte-pinned files."""
    _, cfg = common.load()
    for glob, writer in (cfg.get("protected") or {}).items():
        if common.matches(rel, [glob]):
            if command and writer and (writer in command or Path(writer).name in command):
                return None
            return f"{rel} is written by `{writer}`, never by hand. Revert this edit and run that instead."
    return None


def ignored(rel):
    """Git ignores the file: a report in a build folder or a private note, not a doc of the repo."""
    return subprocess.run(["git", "check-ignore", "-q", "--", rel], cwd=ROOT, capture_output=True).returncode == 0


def problems_for(rel, path, command=None):
    """Problems with one changed file, for the agent that changed it."""
    if rel == ".baseline.json":
        return manifest_edit(path)
    why = protected_problem(rel, command)
    if why:
        return [why]
    if rel.startswith(common.MANAGED_DIRS):
        return [f"{rel} is managed by the baseline. Revert this edit; project rules go in AGENTS.md above the baseline block."]
    problems = []
    if rel == "AGENTS.md":
        run = subprocess.run([sys.executable, "-I", str(HERE / "check_repo.py"), "--managed"],
                             capture_output=True, text=True, cwd=ROOT)
        problems += [l for l in run.stdout.splitlines() if l.startswith("AGENTS.md")]
    if rel.endswith(".md") and path.exists() and not ignored(rel):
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


def edited_path(args):
    if args:
        return args[0]
    data = read_input()
    return (data.get("tool_input") or {}).get("file_path") or (data.get("input") or {}).get("path") or ""


def relative(file_path):
    """The path relative to the repo root, or None when it is outside the repo."""
    if not file_path:
        return None
    path = Path(file_path).expanduser().resolve()
    if not path.is_relative_to(ROOT):
        return None
    return path.relative_to(ROOT).as_posix()


def pre_edit(args):
    """Refuse an edit before it happens. .baseline.json is checked after the edit: its "config" is the project's."""
    rel = relative(edited_path(args))
    if rel is None:
        return 0
    if rel.startswith(common.MANAGED_DIRS):
        problem = f"{rel} is managed by the baseline. Do not edit it; project rules go in AGENTS.md above the baseline block."
    else:
        problem = protected_problem(rel)
    if problem:
        print(problem.replace("Revert this edit and run", "Do not edit it; run"), file=sys.stderr)
        return 2
    return 0


def post_edit(args):
    rel = relative(edited_path(args))
    if rel is None:
        return 0
    problems = problems_for(rel, ROOT / rel)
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
                problems += problems_for(rel, path, command)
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
            # A turn with several model calls (an advisor, for example) records their sum. The last call to
            # the main model has the size of the context.
            calls = [i for i in usage.get("iterations") or [] if isinstance(i, dict) and i.get("type") == "message"]
            usage = calls[-1] if calls else usage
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


def prompt(tokens=None):
    """Every turn re-reads the whole context, so a long session costs more with each prompt.

    tokens is the context size when the agent knows it (pi); otherwise it comes from Claude Code's transcript."""
    data = read_input() if tokens is None else {}
    _, cfg = common.load()
    task = is_task_agent()
    limit = cfg.get("task_context_warn_tokens" if task else "context_warn_tokens") or 0
    if tokens is None:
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


# ops profile. Pattern matching is a speed bump, not a boundary: the real limit is what each credential can do.
READERS = {"cat", "less", "more", "head", "tail", "sed", "awk", "grep", "egrep", "fgrep", "rg", "bat", "strings",
           "xxd", "od", "hexdump", "base64", "nl", "tac", "cut", "sort", "uniq", "diff", "vi", "vim", "nvim", "nano"}
PRINTERS = READERS | {"tee", "jq", "yq", "echo", "printf", "column", "xargs"}
SEGMENT = re.compile(r"&&|\|\||;|\n")  # commands; a pipeline stays together
STAGE = re.compile(r"&&|\|\||;|\n|\|")  # every single command
WORD = re.compile(r"[^\s;|&()<>'\"`]+")
# Commands that print a secret value unless their output goes to a consumer.
REVEAL = re.compile(r"\bsops\b(?!.*\bexec-(?:env|file)\b).*(?:\s-d\b|\s--decrypt\b|\sdecrypt\b)|\bage\b.*\s(?:-d|--decrypt)\b"
                    r"|\bop\s+read\b|\bsecurity\s+find-(?:generic|internet)-password\b.*\s-w\b"
                    r"|\bkeepassxc-cli\s+show\b.*\s(?:-s|--show-protected)\b")
ECHO_SECRET = re.compile(r"\b(?:echo|printf)\b[^|;&]*\$\{?\w*(?:token|key|secret|pass|credential)", re.I)
DUMP_ENV = re.compile(r"(?:^|[;&|(]\s*)(?:printenv|env|export\s+-p)\s*(?:$|[;&|)])|\bprintenv\s+\w*(?:token|key|secret|pass)",
                      re.I | re.M)
APPLY = re.compile(r"\b(?:tofu|terraform)\b(?:\s+-chdir=\S+)?\s+(apply|destroy)\b(.*)")
LIVE_WRITES = [
    r"\b(?:tofu|terraform)\b(?:\s+-chdir=\S+)?\s+(?:apply|destroy|import|taint|untaint|state\s+(?:rm|mv|push))\b",
    r"\bcurl\b.*(?:-X\s*|--request\s+)(?:POST|PUT|PATCH|DELETE)\b",
    r"\bcurl\b.*\s(?:-d|--data(?:-\w+)?|-F|--form|-T|--upload-file)\s",
    r"\bansible-playbook\b(?!.*(?:\s--check\b|\s-C\b))",
    r"\bssh\b.*\b(?:systemctl\s+(?:restart|stop|start|reload|enable|disable)|reboot|shutdown|rm\s|mv\s|tee\s"
    r"|sed\s+-i|apt(?:-get)?\s+(?:install|remove|upgrade)|pip\s+install|qm\s+(?:set|stop|start|destroy|create)"
    r"|pct\s+(?:set|stop|start|destroy|create)|zfs\s+(?:set|destroy|create|rollback)|midclt\s+call)",
]



def unquote(text):
    return re.sub(r"['\"`\\]", " ", text)


def secret_read(command, cfg):
    """A secret file named in the same command segment as a program that shows or edits files."""
    for segment in STAGE.split(unquote(command)):
        words = WORD.findall(segment)
        for i, word in enumerate(words):
            if not common.is_secret_path(word, cfg) or not READERS.intersection(w.rsplit("/", 1)[-1] for w in words[:i]):
                continue
            local = Path(word) if word.startswith("/") else ROOT / word
            if not common.encrypted(local):
                return word
    return None


def reveals(command, pattern=REVEAL):
    """A command that decrypts or prints a secret and lets the value reach the screen or a plain file."""
    for segment in SEGMENT.split(command):
        stages = re.split(r"(?<!\|)\|(?!\|)", segment)
        for i, stage in enumerate(stages):
            if not pattern.search(stage):
                continue
            if re.search(r"\s(?:-i|--in-place)\b", stage) or re.search(r"(?<![0-9&])>", stage):
                return "it writes the plain value to a file"
            if i == len(stages) - 1:
                return "the value reaches the screen"
            nxt = (WORD.findall(unquote(stages[i + 1])) or [""])[0].rsplit("/", 1)[-1]
            if nxt in PRINTERS:
                return f"`{nxt}` prints what it gets"
    return None


def ops_problem(command, cfg, task):
    """Why the ops hook refuses a shell command, or None."""
    name = secret_read(command, cfg)
    if name:
        return (f"{name} holds secret values; showing or editing it puts them in the context. List its keys without "
                "values, pass values to their consumer by stdin or exec-env, or give the user the command to run with `!`.")
    why = reveals(command)
    if why:
        return (f"This decrypts a secret and {why}. Pipe it into its consumer (sops exec-env, --value-stdin, pbcopy), "
                "or list keys only: --output-type json | python3 -I -c 'import json,sys; print(list(json.load(sys.stdin)))'.")
    if reveals(command, ECHO_SECRET) or DUMP_ENV.search(command):
        return "This prints environment values that may be secrets. Check that a variable is set with [ -n \"$NAME\" ] instead."
    if re.search(r"\bsops\s+set\b", command) and not re.search(r"--value-(?:stdin|file)\b", command):
        return "sops set with the value in argv shows it in the transcript and in ps. Use --value-stdin."
    for m in (APPLY.search(stage) for stage in STAGE.split(command)):
        if not m:
            continue
        args = m.group(2).split()
        if m.group(1) == "destroy" or "-destroy" in args:
            return "destroy removes live resources. Show the plan (plan -destroy -out=FILE) and give the user the apply to run with `!`."
        if not [a for a in args if not a.startswith("-")]:
            return "apply without a saved plan changes whatever is live now. Run plan -out=FILE, show it, then apply FILE once approved."
    for rule in cfg.get("ops_block") or []:
        if re.search(rule.get("pattern", "(?!)"), command):
            return rule.get("reason") or "the project refuses this command (config.ops_block)"
    if task:
        for pattern in LIVE_WRITES + list(cfg.get("ops_write") or []):
            if re.search(pattern, command):
                return ("Task agents only read live systems. Write the change and the exact command into your report; "
                        "the coordinator applies it.")
    return None


# apple stack: commands that take the user's screen, mouse or keyboard. The program is the first word of each
# command; quoted text is masked first, so a commit message or a grep pattern that says "open Xcode" passes.
QUOTED = re.compile(r"'[^']*'|\"(?:\\.|[^\"\\])*\"")
SEPARATOR = re.compile(r"&&|\|\||[;|\n]|\$\(|`|\bthen\b|\bdo\b|\belse\b")
PREFIXES = {"sudo", "env", "time", "exec", "nohup", "command", "builtin"}
GUI_APPS = re.compile(r"DeviceHub|Device Hub|Simulator|Xcode", re.I)


HEREDOC = re.compile(r"(?<!<)<<-?[ \t]*(['\"]?)([A-Za-z_]\w*)\1")
# Programs that run the text they get, as an argument or on stdin.
RUNNERS = {"sh", "bash", "zsh", "dash", "ksh", "eval", "source", ".", "su", "ssh", "sshpass", "adb", "docker", "podman",
           "kubectl", "lxc", "pct", "chroot", "nsenter", "xargs", "timeout", "watch", "parallel", "expect", "script",
           "screen", "tmux", "herdr", "minicom", "picocom", "tio", "nc", "telnet"}
INTERPRETERS = re.compile(r"(?:python|perl|ruby|node)[\d.]*")
CALLS_OUT = re.compile(r"\b(?:subprocess|os\.system|popen|pexpect|paramiko|serial|child_process|system|exec)\b", re.I)


def runs_text(prog, text):
    """The program can run a command that `text` holds."""
    return prog in RUNNERS or prog.endswith(".sh") or bool(INTERPRETERS.fullmatch(prog) and CALLS_OUT.search(text))


def mask(command):
    return QUOTED.sub(lambda m: m.group(0)[0] + "_" * (len(m.group(0)) - 2) + m.group(0)[-1], command)


def without_heredocs(command):
    """The command without heredoc bodies that are only data. A body stays when a program in the command can run it."""
    lines, kept, bodies, i = command.split("\n"), [], [], 0
    while i < len(lines):
        kept.append(lines[i])
        docs = list(HEREDOC.finditer(lines[i]))
        i += 1
        for m in docs:
            end = next((n for n in range(i, len(lines)) if lines[n].strip() == m.group(2)), None)
            if end is None:
                return command
            body = "\n".join(lines[i:end])
            if not m.group(1) and re.search(r"\$\(|`", body):
                return command  # the shell runs the substitutions in an unquoted heredoc
            bodies.append(body)
            i = end + 1
    rest = "\n".join(kept)
    if any(runs_text(prog, "\n".join(bodies)) for prog, _, _ in simple_commands(rest)):
        return command
    return rest


def commands(command):
    """(program, words outside quotes, the command as written) for each simple command, without heredoc data."""
    return simple_commands(without_heredocs(command) if "<<" in command else command)


def simple_commands(command):
    masked = mask(command)
    start = 0
    for m in list(SEPARATOR.finditer(masked)) + [None]:
        end = m.start() if m else len(masked)
        words = masked[start:end].split()
        while words and (words[0] in PREFIXES or re.match(r"\w+=", words[0])):
            words = words[1:]
        if words:
            yield words[0].rsplit("/", 1)[-1], words, command[start:end]
        start = m.end() if m else end


def gui_problem(command):
    """Why the apple hook refuses a shell command, or None."""
    for prog, words, raw in commands(command):
        if prog == "osascript":
            if re.search(r"\b(?:keystroke|key code)\b", raw):
                return "keystroke and key code go to whatever window is in front, often the user's. Use .baseline/mac.py set or press."
            if re.search(r"\b(?:activate|set frontmost)\b", raw):
                return "This brings an app to the front and takes the user's keyboard. Drive it in the background with .baseline/mac.py."
        elif prog == "open":
            if GUI_APPS.search(raw):
                return "Simulators need no window: drive them with the xcode plugin, .baseline/sim.py or xcrun simctl."
            if not any(re.fullmatch(r"-[a-zA-Z]*[gR][a-zA-Z]*|--background", w) for w in words[1:]):
                return "open brings what it opens to the front. Use open -g, or .baseline/mac.py launch for an app."
        elif prog == "cliclick":
            return "cliclick moves the user's mouse. Use .baseline/mac.py press."
        elif prog == "screencapture" and not re.search(r"\s-l\s*[\"']?[\d$]", raw):
            return "A screenshot of the whole screen shows the user's windows. Use .baseline/mac.py shot or screencapture -l WINDOW_ID."
    return None


# device profile: writes to flash, NAND or the bootloader environment are typed by the user with `!`.
DEVICE_WRITES = [
    r"\bdd\b[^|;&]*\bof=['\"]?/dev/",
    r"\bflashrom\b[^|;&]*\s(?:-w|--write|-E|--erase)\b",
    r"\b(?:nandwrite|flash_erase|flash_eraseall|flashcp|ubiformat)\b",
    r"\b(?:mtd|mtd_debug)\s+(?:write|erase)\b",
    r"\b(?:fw_setenv|saveenv)\b",
    r"\bfastboot\s+(?:flash|erase|format|oem|flashing)\b",
    r"\besptool(?:\.py)?\b[^|;&]*\b(?:write_flash|erase_flash|erase_region)\b",
    r"\bopenocd\b[^|;&]*\b(?:program|flash\s+write)",
]
QUIET = {"git", "gh", "tea", "echo", "printf", "grep", "egrep", "rg", "cat", "less", "head", "tail", "sed", "awk"}


def device_problem(command, cfg):
    """Why the device hook refuses a shell command, or None. Quoted text passes, unless the program can run it."""
    patterns = DEVICE_WRITES + list(cfg.get("device_write") or [])
    for prog, _, raw in commands(command):
        if prog in QUIET:
            continue
        quoted = [] if runs_text(prog, raw) else [m.span() for m in QUOTED.finditer(raw)]
        starts = [m.start() for p in patterns for m in re.finditer(p, raw)]
        if any(not any(a < s < b for a, b in quoted) for s in starts):
            return ("This writes to the device. Prepare it, show the user the exact command and the backup it relies "
                    "on, and let the user run it with `!`; then read the result back from the device.")
    return None


# herdr profile: removing a worktree deletes its ignored files, and evidence lives there.
WORKTREE_REMOVE = re.compile(r"\bgit\b(?:\s+-C\s+\S+)?\s+worktree\s+remove\b(?P<args>[^;&|\n]*)")


def worktree_problem(command, cfg):
    for m in WORKTREE_REMOVE.finditer(command):
        paths = [a for a in m.group("args").split() if not a.startswith("-")]
        if not paths:
            continue
        path = Path(os.path.expanduser(paths[-1].strip("'\"")))
        path = path if path.is_absolute() else ROOT / path
        try:
            out = common.git("status", "--ignored", "--porcelain=v1", "-z", cwd=path)
        except (subprocess.CalledProcessError, FileNotFoundError, NotADirectoryError):
            continue
        keep = list(cfg.get("keep_on_remove") or [])
        left = [e[3:] for e in out.split("\0") if e.startswith("!! ") and common.matches(e[3:], keep)]
        if left:
            shown = ", ".join(left[:5]) + (f" and {len(left) - 5} more" if len(left) > 5 else "")
            return (f"{path.name} still holds ignored evidence ({shown}). Move what notes cite to the main checkout, "
                    "replacing the older copy there, check it, then remove the worktree; never archive the worktree.")
    return None


def bash_problem(command, manifest, cfg):
    """The first reason any enabled profile refuses a shell command, with its profile, or None."""
    modules = manifest.get("modules", {})
    checks = [("apple", lambda: gui_problem(command)),
              ("ops", lambda: ops_problem(command, cfg, is_task_agent())),
              ("device", lambda: device_problem(command, cfg)),
              ("herdr", lambda: worktree_problem(command, cfg))]
    for module, check in checks:
        if module in modules:
            why = check()
            if why:
                return module, why
    return None


def pre_bash():
    """Before Bash: the checks of the repo's profiles, in one process."""
    manifest, cfg = common.load()
    found = bash_problem((read_input().get("tool_input") or {}).get("command") or "", manifest, cfg)
    if found:
        print(f"Baseline ({found[0]}): {found[1]} If only the user can do it, ask them.", file=sys.stderr)
        return 2
    return 0


def main(argv):
    if argv[:1] == ["session-start"]:
        return session_start(argv[2] if argv[1:2] == ["--agent"] and len(argv) > 2 else "claude")
    if argv[:1] == ["pre-edit"]:
        return pre_edit(argv[1:])
    if argv[:1] == ["post-edit"]:
        return post_edit(argv[1:])
    if argv == ["post-bash"]:
        return post_bash()
    if argv == ["prompt"]:
        return prompt()
    if argv[:2] == ["prompt", "--tokens"] and len(argv) == 3 and re.fullmatch(r"[0-9]+", argv[2]):
        return prompt(int(argv[2]))
    if argv in (["pre-bash"], ["pre-tool"], ["pre-gui"]):  # the last two: settings written before 2026-12
        return pre_bash()
    print(__doc__.strip(), file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
