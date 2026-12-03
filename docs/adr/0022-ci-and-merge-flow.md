# 0022: CI and the merge flow

- Status: accepted
- Date: 2026-12-03

Decided by the maintainer on 2026-12-03.

## Context

The shared baseline says that a task agent pushes nothing and that pushing needs the user's request. This repo needs `main` to stay green with a linear history. The same commit that passed CI must be the one that lands on `main`, and a task agent has no remote access by design. Waiting for a request before every push also delays CI for a branch that was already reviewed.

CI has two required contexts on `main`: `checks (Linux)` and `macos`. Pull requests from forks run the macOS job on GitHub's runner. Everything else runs it on a self-hosted runner that has no sudo and no Docker, and that must not get global installs.

## Decision

- **Task agents never push.** They commit on their own branch and report the HEAD hash on which the checks passed.
- **The coordinator pushes a reviewed task branch** to `origin` so CI runs, without a separate request. It reviews the diff first. It never pushes `main` this way.
- **Merging into `main` needs the user.** It is fast-forward only, after green CI on that branch, so the same commit keeps its status. If a branch's commits do not build one by one, the coordinator squashes them by feature instead.
- **One workflow, `.github/workflows/check.yml`,** holds the jobs `checks (Linux)` and `macos`. Both names stay as they are, because the branch ruleset requires them. CI logic stays in `scripts/`, so moving to another Git server replaces only this thin wrapper.
- **The macOS job keeps its `runs-on` expression, its `timeout-minutes` and its self-hosted tool steps.** Fork pull requests go to GitHub's runner. Nothing is installed globally on the self-hosted one.
- **Tags, releases and pushes of `main`** follow the baseline: only when the user asks.

## Consequences

CI starts earlier, and the user decides only about merging. The rule differs from the baseline block, which is why it is written here and linked from `AGENTS.md`. A push of a branch is visible outside the machine, so the review before it must be real, and nothing private may be in the branch (the neutrality checks run on every commit). If the repo gets other contributors who push their own branches, revisit this rule.
