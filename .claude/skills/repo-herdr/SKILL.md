---
name: repo-herdr
description: Use when coordinating task work in this repo, one worktree and one agent per task, or when working as a task agent in a linked worktree. Covers roles, consent, briefs, reports, review and the fallback without herdr. Not for herdr outside this repo or for ordinary terminal work.
---

# Task work with herdr

The rules are in `AGENTS.md`, section Parallel work. This skill says how to apply them.

## First check

1. `test "${HERDR_ENV:-}" = 1`. If it fails, this session is not inside herdr: see [Without herdr](#without-herdr).
2. Read all of `herdr --skill` once per session. Run a command group without a subcommand (`herdr worktree`, `herdr agent`) to see its syntax. Never run bare `herdr`.
3. Your role: `git rev-parse --git-dir` equals `git rev-parse --git-common-dir` in the main checkout (coordinator) and differs in a linked worktree (task agent).

## Coordinator

### Plan

- Propose tasks to the user with their briefs, and start agents only after the user agrees. That consent covers the task's commits on its branch. It does not cover `main`, merges, pushes, releases or real devices.
- Tasks that run at the same time must not change the same files.
- Collect your questions to the user and ask them together.
- Save each brief as `handoff/briefs/<task>.md`, so it survives the session.

### Brief

```markdown
# <task>: <one-line goal>

Tracker: <task code or issue number>, done when: <copied from the task>
Branch: <type>/<task>   Agent: <agent>   Model: <model>   Effort: <effort>   Mode: <mode>

## Goal
## Out of scope
## Files you may change
## Read first
<ADRs, findings and READMEs by path; the facts it needs from the tracker, handoff or `handoff/lab.md`>
## Defaults for small choices
## Done when
<observable result, the level it is checked on (unit test, disk image, emulator, real hardware), and the
checks to run; for an app change, what the verify run must show; for interface work, the journeys it
touches in docs/journeys.md>
## Report
End with: what changed, what it was checked on and what that showed, checks skipped and why, what is
left, open questions, and "check.sh passed on <HEAD hash>".
```

- Do not restate `AGENTS.md` or this skill in a brief: the agent loads both. A brief holds only what is
  specific to the task. The post-edit hook checks the `Model:` line of files in `handoff/briefs/`.
- Leave context size out of the brief. The prompt hook warns a task agent at its own threshold and lets it
  commit the part it is on first. A stop rule in the brief makes it quit before any work is done.
- `Mode:` replaces paragraphs about how to work. `autonomous`: decide small choices with the defaults,
  ask only on what the brief leaves open, never stop for confirmation. `guided`: stop after each milestone and
  report. `night`: autonomous within the limits in `HANDOFF.md`, see [Unattended runs](#unattended-runs).
- Sequence numbers (ADRs, migrations) are assigned in the brief, one per task, so parallel tasks do not
  collide.
- Simulator checks: name the `sim-driver` agent and what each step must show. The lock and the device
  come from `.baseline/sim.py`. Do not describe them in the brief.

### Start

Run from the main checkout. Read every ID from the JSON responses. Never guess one.

```sh
herdr worktree create --cwd "$PWD" --branch <type>/<task> --base main --label <prefix>-<task> --no-focus
herdr agent start <prefix>-<task> --kind <agent> --pane <.result.root_pane.pane_id> -- <agent flags>
herdr agent prompt <prefix>-<task> "$(cat handoff/briefs/<task>.md)"
herdr agent get <prefix>-<task>        # confirm that it started working
herdr agent wait <prefix>-<task> --timeout 7200000   # in the background, one per agent
herdr agent read <prefix>-<task> --source recent-unwrapped --lines 80
```

- Agent: the one in the brief, `claude` by default, `pi` and `codex` when the brief or the user names them.
- Agent flags come from the brief and the kind: `claude` takes `--model <model> --effort <effort>`. `pi` takes `--model <provider>/<model> --thinking <level>` (the same level names), `--permission-mode auto` always, and `--approve` once the repository is trusted in pi. Pass them after `--`.
- Model: the one in the brief. Default `sonnet`. `opus` only with its reason in the brief, as `Model: opus (migration)`: changes to the core, migrations, performance work, independent reviews, or the user asked for it. The coordinator itself stays on the user's model. Never put a model in a committed `settings.json`.
- Effort: the one in the brief. Default `medium`. `high` for a bug fix in existing code, a migration or work with many edge cases. `low` for a sketch the user reviews next. Other models, and `xhigh` or `max`, only when the user names them.
- When a result falls short, change one thing per retry: first a sharper "Done when" with a check the agent can run, then one effort level up, then `opus` at a lower effort than before.
- A `pi` agent runs the baseline checks only in a trusted project: pass `--approve` after `--` once the user has trusted
  this repository in pi. In `auto` mode edits, tests and commits inside the worktree run without asking. `sudo`
  and writes outside the worktree stop the agent as `blocked`. Without `--permission-mode auto`, pi starts in
  `default` and blocks on its first command that changes anything.
- Use `--trust-repository` only after the user has checked the repository. Never skip an agent's permission checks.
- `blocked`: read the question with `agent read` and show it to the user. Never answer a permission or trust dialog for them.
- A timeout, `idle` or `done` is not proof. Read the report, then the branch.

### Wait

`herdr agent wait` is the only way to wait. Never write polling loops, `pgrep` or `sleep` scripts, or your
own watcher: they miss agents that finish.

1. After `agent start` and `agent prompt`, run exactly one `herdr agent wait <name> --timeout 7200000` per
   agent, in the background (`run_in_background`).
2. After a prompt to an agent that is `idle` or `done`, first run `herdr agent wait <name> --until working`,
   then the wait from step 1. Without it the wait returns at once on the old state.
3. When a wait returns, read `herdr agent read <name> --source recent-unwrapped --lines 80`, then
   `git -C <worktree> status` and `git log main..<branch>`. If the agent says it waits for its own
   background job ("shell still running"), go back to step 2.
4. Every coordinator turn that ends while an agent works ends with a wait running for that agent. Never tell
   the user you are waiting unless a wait is running.

### Review and merge

- Save the report as `handoff/reports/<task>.md`.
- Review the diff against the brief, and the evidence in the report against "Done when". Run `scripts/check.sh` in the worktree only if HEAD differs from the hash the report gives, for example after a rebase.
- A pass in an emulator does not finish a task whose "Done when" names real hardware: it stays open with what is left.
- Merge into `main` only when the user agrees, keeping history linear. Squash by feature if single commits do not build.
- One call changes one thing: a merge, a push or a branch delete, each with its own check chained by `&&`
  under `set -o pipefail`. Long chains of merges and pushes are refused by the permission classifier more
  often and hide which step failed. In the same turn, quote the user's words that allowed it.
- Never pipe a check into `tail` or `head` before `&&`: the pipe hides its exit code.
- Before you report a merge, confirm it with `git merge-base --is-ancestor <branch> main`.
- Before you report a push or delete a branch, local or on origin, run `git fetch`, then confirm with
  `git merge-base --is-ancestor <branch> origin/main`.
- Run `scripts/check.sh` on `main` before a push. Push only when the user asks.
- Update the tracker: a comment on each task the change finishes, splits or uncovers, and a new task for new work.
- After the merge, check that the worktree has nothing uncommitted, then `herdr worktree remove --workspace <id>`. Use `--force`, or delete an unmerged branch, only with the user's consent.
- Touch only the workspaces and agents of this project. Other projects share the herdr server.

### GUI and privacy permissions

Before agents drive a GUI (UI tests, screenshots, simulators, live runs on the local network), check in one
herdr pane that it has the permissions it needs:

```sh
security show-keychain-info ~/Library/Keychains/login.keychain-db   # locked: prompts in every pane
python3 -I .baseline/mac.py ready   # Apple stack: console session, screen lock, Accessibility, Screen Recording
```

- Agents share one screen. Each GUI run of a Mac app goes through `python3 -I .baseline/mac.py lock <command>`,
  which waits for its turn and stops when the screen is locked. Do not describe the lock in the brief.
- If a check fails, stop and tell the user what is missing. Never skip the GUI run silently or
  answer the system dialog.
- A locked keychain, or a dialog that names `sshd-keygen-wrapper`, means the herdr server was started from
  an SSH session: its panes inherit that session. The user restarts the server from a local terminal.
- Real secrets still stay out of panes. Synthetic vaults and lab credentials may run there. See `AGENTS.md`.

### Unattended runs

When the user lets work go on without them (overnight), write the grant in the Agreements section of
`handoff/HANDOFF.md` before starting: what is allowed (merges, pushes, worktree removal), how many agents
run at once, the usage budget they named, and when it ends.

- Before each agent start, check the free disk space with `df -h .`. A full disk stops every agent.
- When a usage limit stops the agents, set a wake-up for its reset time. Then resume each stopped agent.
- Stay inside the grant. When a limit is near or cannot be measured, stop starting new work.
- Anything the grant does not name waits for the user, with the question in `HANDOFF.md`.
- End with a short report in `HANDOFF.md`: what merged, what is waiting, what failed.

## Task agent

- Work only on your brief, in your worktree, and commit only on your branch. Commit at each working milestone, so work survives an interruption.
- If something outside your brief needs a change, report it instead of making it.
- Never push, merge, start agents, edit the tracker or read `handoff/`.
- Temporary files, commit messages included, go in a directory from `mktemp -d` or your tool's own scratchpad,
  never a fixed path that another agent may also use.
- Data that exists only in the main checkout (`original/`, `work/`) is reached through the paths your brief or the project's scripts give.
- Run narrow tests while working, `scripts/check.sh --fast` before each commit and the full check once before
  your last commit, again only after a fix. Run it in your tool's background mode. Write
  the final report only after its result arrives.
- Split commits by feature, so each one builds and passes its tests.
- End the report as the brief says, with the HEAD hash on which `scripts/check.sh` passed.

## Without herdr

When `HERDR_ENV` is not `1`, keep the same roles and limits. Tell the user that herdr is not available and
propose each task with its brief. With the user's agreement, they start a separate session in a new
worktree, for example after `git worktree add -b feat/example ../<repo>-example main`. That session follows
the task agent rules. The coordinator still writes no code in `main`.
