---
name: leyline-herdr
description: Use when coordinating task work in the Leyline repo with herdr, or when working as a Leyline task agent in a linked worktree. Gives Leyline's commands, models, consent and the exceptions to the general repo-herdr procedure. Not for herdr outside this repo or for general terminal work.
---

# Working on Leyline with herdr

The general procedure is the `repo-herdr` skill, and the rules are in the Parallel work section of [AGENTS.md](../../../AGENTS.md). This skill holds only what is Leyline's own.

## Commands

Run them from the main checkout. Labels and agents are `ley-<task>`, because herdr names are shared with other projects. Read ids from the JSON responses and never guess them. Use `--no-focus` unless the user asks to switch.

```sh
herdr worktree create --cwd "$PWD" --branch docs/example --base main --label ley-example --no-focus
uv run scripts/fetch_apple_hig.py --yes --root <worktree path from the response>
herdr agent start ley-example --kind claude --pane <root pane id from the response> -- --model sonnet --advisor opus
herdr agent prompt ley-example "<brief>"
herdr agent wait ley-example --timeout 7200000
herdr agent read ley-example --source recent-unwrapped --lines 120
```

- A worktree needs a commit to start from.
- The Apple HIG copy ([agent kit](../../../docs/agent-kit.md#optional-apple-hig-copy)) is optional. If the download fails, report it and go on.
- After `agent prompt`, confirm with `agent get` that the agent started. Then run one `agent wait` per agent in the background.
- Use `--trust-repository` only after the user has checked the repository. Never skip an agent's permission checks.

## Models

- Ordinary tasks (documentation, prototype test kits, rebases, fixes from a review): `-- --model sonnet --advisor opus`.
- Changes to `core/`, security-related code and independent reviews: `-- --model opus`, with no advisor.
- Any other model or effort only if the user names one. This rule lives here, never in a committed `settings.json`.
- `--advisor` is experimental and `claude --help` does not show it (values `fable`, `opus`, `sonnet`; [advisor docs](https://code.claude.com/docs/en/advisor.md), checked 2026-12-02). If it is refused, start the agent on Opus and report it.

## Consent and review

- The user's agreement to start a task also covers the task agent's local commits on its branch. It does not cover commits to `main`, merges, pushes of `main` or real devices.
- Review the diff. Run the full `scripts/check.sh` in the worktree only if the agent did not report it on this HEAD for a task that touches `core/` or `platform/macos/`, for example after a rebase.
- After your review, push the task branch to `origin` for CI without asking ([ADR 0022](../../../docs/adr/0022-ci-and-merge-flow.md)). Task agents never push. Wait for green CI on that branch.
- Merge into `main` fast-forward only, and only when the user agrees. If a branch's commits do not build one by one, squash them by feature when merging instead of asking the agent to rewrite them.
- After the merge, check that nothing is uncommitted, then run `herdr worktree remove --workspace <id>`. Use `--force`, or delete an unmerged branch, only with the user's consent.
- Tasks that run at the same time must not change the same files. Collect your questions to the user and ask them together.

## Task agent checks

Run narrow tests while working (`cargo test -p <crate>`, `swift test --filter <name>`), not `cargo test` on its own before `scripts/check.sh`. Run `scripts/check.sh --fast` before each commit. Run the full `scripts/check.sh` once before the last commit only if the task touches `core/` or `platform/macos/`, and again only after a change it found or a fix round. Split commits by feature, not by layer. A commit that changes an FFI or Swift API carries the code that uses it. End the report with the HEAD hash on which the last check passed, and say whether it was `--fast` or the full check.

## What never runs in herdr

Unlocked vaults, real secrets, privileged sessions and approvals. Prototypes that start Claude Code under test run outside herdr. The exceptions are the test that checks whether a session can reach the herdr socket, which uses a separate throwaway herdr server, and prototype 1's tests over SSH, which the coordinator may drive through a script with its own pseudo-terminal ([testing](../../../docs/testing.md#a-separate-macos-account-for-prototype-1)). The test account's SSH key is then readable by the coordinator's process, so the account must hold nothing real.

## Without herdr

Keep the same roles and limits. Tell the user that herdr is not available and propose each task with its brief. With the user's agreement, they start a separate Claude Code session in a new worktree, for example after `git worktree add -b feat/example ../example main`.
