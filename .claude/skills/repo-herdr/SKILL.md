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
Branch: <type>/<task>   Model: <model>

## Goal
## Out of scope
## Files you may change
## Read first
<ADRs, findings and READMEs by path; the facts it needs from the tracker or handoff>
## Defaults for small choices
## Done when
<observable result, and the checks to run>
## Report
End with: what changed, what is left, open questions, and
"check.sh passed on <HEAD hash>".
```

### Start

Run from the main checkout. Read every ID from the JSON responses; never guess one.

```sh
herdr worktree create --cwd "$PWD" --branch <type>/<task> --base main --label <prefix>-<task> --no-focus
herdr agent start <prefix>-<task> --kind claude --pane <.result.root_pane.pane_id> -- --model <model>
herdr agent prompt <prefix>-<task> "$(cat handoff/briefs/<task>.md)"
herdr agent get <prefix>-<task>        # confirm that it started working
herdr agent wait <prefix>-<task> --timeout 7200000   # in the background, one per agent
herdr agent read <prefix>-<task> --source recent-unwrapped --lines 120
```

- Model: the one in the brief. Default `sonnet`; changes to the core, security-related code and independent reviews use `opus`. Any other model or effort only when the user names it. Never put a model in a committed `settings.json`.
- Use `--trust-repository` only after the user has checked the repository. Never skip an agent's permission checks.
- `blocked`: read the question with `agent read` and show it to the user. Never answer a permission or trust dialog for them.
- A timeout, `idle` or `done` is not proof. Read the report, then the branch.

### Review and merge

- Save the report as `handoff/reports/<task>.md`.
- Review the diff against the brief. Run `scripts/check.sh` in the worktree only if HEAD differs from the hash the report gives, for example after a rebase.
- Merge into `main` only when the user agrees, keeping history linear. Squash by feature if single commits do not build.
- Run `scripts/check.sh` on `main` before a push. Push only when the user asks.
- Update the tracker: a comment on each task the change finishes, splits or uncovers, and a new task for new work.
- After the merge, check that the worktree has nothing uncommitted, then `herdr worktree remove --workspace <id>`. Use `--force`, or delete an unmerged branch, only with the user's consent.
- Touch only the workspaces and agents of this project. Other projects share the herdr server.

## Task agent

- Work only on your brief, in your worktree, and commit only on your branch. Commit at each working milestone, so work survives an interruption.
- If something outside your brief needs a change, report it instead of making it.
- Never push, merge, start agents, edit the tracker or read `handoff/`.
- Data that exists only in the main checkout (`original/`, `work/`) is reached through the paths your brief or the project's scripts give.
- Run narrow tests while working and `scripts/check.sh` once before your last commit, again only after a fix.
- Split commits by feature, so each one builds and passes its tests.
- End the report as the brief says, with the HEAD hash on which `scripts/check.sh` passed.

## Without herdr

When `HERDR_ENV` is not `1`, keep the same roles and limits. Tell the user that herdr is not available and
propose each task with its brief. With the user's agreement, they start a separate session in a new
worktree, for example after `git worktree add -b feat/example ../<repo>-example main`. That session follows
the task agent rules. The coordinator still writes no code in `main`.
