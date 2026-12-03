---
name: leyline-herdr
description: Use when coordinating task work in the Leyline repo with herdr, one worktree and one task agent per task, or when working as a Leyline task agent in a linked worktree. Covers roles, consent, briefs, review and how to continue without herdr. Not for herdr outside this repo or for general terminal work.
---

# Working on Leyline with herdr

[AGENTS.md](../../../AGENTS.md#herdr) holds the rules: roles, the step-by-step
commands, consent, review, merging and what never runs in herdr. Read that
section before you act. This skill only says how to apply it.

## First check

1. Run `test "${HERDR_ENV:-}" = 1`.
2. If it fails, say that this session is not running inside herdr and do not control herdr. See [Without herdr](#without-herdr).
3. If it passes, read all of `herdr --skill` once per session. The installed binary is the authority on syntax. Run a command group without a subcommand, such as `herdr worktree` or `herdr agent`, to see its commands. Never run bare `herdr`.

## Which role you have

- **Coordinator:** the session in the main checkout. It plans with the user, writes briefs, starts task agents, reviews their branches and reports.
- **Task agent:** a session in a linked worktree. It does one task, runs the checks, commits on its own branch and reports back.

`git rev-parse --git-dir` differs from `git rev-parse --git-common-dir` in a
linked worktree.

## Coordinator

- Hand task work to herdr task agents, one worktree per task, **after the user agrees**. Do not do it directly in `main`, and do not use built-in subagents for it.
- After `herdr worktree create`, run `uv run scripts/fetch_apple_hig.py --yes --root <new worktree path>` from the main checkout. If it fails, report that and go on with the task.
- Each brief states the goal, what is out of scope, the files the task may change, how to tell that it is done, and a default for each small choice. Tasks that run at the same time must not change the same files.
- Collect your questions to the user and ask them together.
- A finished wait, `idle` or `done` is not proof. Read the report and review the diff. Run the full `scripts/check.sh` in the worktree only if the agent did not report it on this HEAD for a task that touches `core/` or `platform/macos/`. Squash commits that do not build on their own when merging.
- After your own review, push the task branch to `origin` for CI without asking, and wait for green CI on it. Merge fast-forward only when the user agrees: the same commit keeps its status.
- `blocked` means the agent is waiting for a person. Show the question to the user. Never answer a permission or trust prompt for them.
- Merging into `main`, pushing `main`, ADR status changes and real devices each need the user's agreement. Pushing a reviewed task branch for CI does not.

## Task agent

- Work only on your brief, in your worktree, and commit only on your branch.
- Never start other agents, push or merge.
- If something outside your brief needs a change, report it instead of making it.
- Run narrow tests while working and `scripts/check.sh --fast` before each commit. Run the full `scripts/check.sh` once before the last commit only if the task touches `core/` or `platform/macos/`; otherwise CI runs it. Split commits by feature so each builds. End the report with the HEAD hash on which the last check passed and which check it was.

## Without herdr

If `HERDR_ENV` is not `1`, or herdr is not installed, keep the same roles and
limits. Tell the user that herdr is not available, and propose each task with
its brief. With the user's agreement, they start a separate Claude Code session
in a new worktree for it, for example after
`git worktree add -b feat/example ../example main`. That session follows the
task agent rules. The coordinator still does not do task work in `main`.
