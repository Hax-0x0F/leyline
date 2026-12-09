---
name: leyline-herdr
description: Use when coordinating task work in the Leyline repo with herdr, or when working as a Leyline task agent in a linked worktree. Gives Leyline's commands, models, consent and the exceptions to the general repo-herdr procedure. Not for herdr outside this repo or for general terminal work.
---

# Working on Leyline with herdr

The general procedure is the `repo-herdr` skill, and the rules are in the Parallel work section of [AGENTS.md](../../../AGENTS.md). This skill holds only what is Leyline's own.

## Commands

Labels and agents are `ley-<task>`, because herdr names are shared with other projects. Use `--no-focus` unless the user asks to switch. Leyline adds two steps to the repo-herdr start:

```sh
uv run scripts/fetch_apple_hig.py --yes --root <worktree path from the response>
herdr agent start ley-example --kind claude --pane <root pane id from the response> -- --model sonnet --advisor opus
```

- A worktree needs a commit to start from.
- The Apple HIG copy ([agent kit](../../../docs/agent-kit.md#optional-apple-hig-copy)) is optional. If the download fails, report it and go on.

## Models

- Ordinary tasks (documentation, prototype test kits, rebases, fixes from a review): `-- --model sonnet --advisor opus`.
- Changes to `core/`, security-related code and independent reviews: `-- --model opus`, with no advisor. The brief gives the reason in its `Model:` line.
- `--advisor` is experimental and `claude --help` does not show it (values `fable`, `opus`, `sonnet`; [advisor docs](https://code.claude.com/docs/en/advisor.md), checked 2026-12-02). If it is refused, start the agent on Opus and report it.

## Briefs

Use the repo-herdr template, with `Mode: autonomous` unless the user asks otherwise. Add only what the task needs: the issue, what to read, the files it may change, the report's path. The agent talks to the user in Polish; that line stays in the brief.

## Consent and review

- Review the diff. Run the full `scripts/check.sh` in the worktree only if the agent did not report it on this HEAD for a task that touches `core/` or `platform/macos/`, for example after a rebase.
- After your review, push the task branch to `origin` for CI without asking ([ADR 0022](../../../docs/adr/0022-ci-and-merge-flow.md)). Wait for green CI on that branch.
- Merge into `main` fast-forward only, and only when the user agrees. If a branch's commits do not build one by one, squash them by feature when merging instead of asking the agent to rewrite them.

## Task agent checks

Narrow tests are `cargo test -p <crate>` and `swift test --filter <name>`, not `cargo test` on its own. The full `scripts/check.sh` is needed only when the task touches `core/` or `platform/macos/`. A commit that changes an FFI or Swift API carries the code that uses it. Say in the report whether the last check was `--fast` or the full one.

## What never runs in herdr

Besides the list in AGENTS.md: approvals, because a process that reaches herdr's socket can type into its panes. The exception is a GUI loop (`platform/macos/scripts/ui-*.sh`) that launches the Debug app through the shared guard of [ADR 0027](../../../docs/adr/0027-approvals-in-herdr-gui-loops.md): synthetic data in `.build/ui` or `$TMPDIR/leyline-ui-*`, local state in memory, no login keychain item. Until the guard and its test are on `main`, GUI loops with approvals run outside herdr. Approvals on real data never run in a pane. Prototypes that start Claude Code under test run outside herdr. The exceptions are the test that checks whether a session can reach the herdr socket, which uses a separate throwaway herdr server, and prototype 1's tests over SSH, which the coordinator may drive through a script with its own pseudo-terminal ([testing](../../../docs/testing.md#a-separate-macos-account-for-prototype-1)). The test account's SSH key is then readable by the coordinator's process, so the account must hold nothing real.
