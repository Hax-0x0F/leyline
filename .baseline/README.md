# Baseline checks

Managed files: do not edit them here. The maintainer changes the baseline and re-applies it, and
`check_repo.py` fails when a file in this folder no longer matches the hash in `.baseline.json`.

| File | Runs from | Checks |
|---|---|---|
| `check_repo.py` | `scripts/check.sh`, `pre-commit` | managed files, `CLAUDE.md`, forbidden files, handoff, originals, local paths, neutrality, file size; in a full run, ignored output in `config.artifacts` (20 GB, version series, repo copies without `.git`); with `--skips LOG`, the test skips against `config.skips` |
| `docs_lint.py` | `scripts/check.sh`, `pre-commit`, agent hooks | Markdown size limits, tone, links and anchors, ADR and findings format |
| `commit_lint.py` | `commit-msg`, CI on pull requests | Conventional Commits, subject length, AI attribution |
| `test_run.py` | a test step in `scripts/check.sh`: `test_run.py swift <folder>` or `test_run.py cargo <folder> <arguments>` | a `swift test` or `cargo test` run that ends early with exit code 0, so later tests never start |
| `agent_hook.py` | Claude Code hooks, the pi extension in `.pi/extensions/baseline/` | protects managed files and lints Markdown after each edit, also through Bash; guards glossary Avoid words and the brief's model; warns when the context is large; names missing setup at session start |

Project settings go in the `config` object of `.baseline.json`, which re-applying keeps. The keys and their
defaults are in `common.py` (`DEFAULTS`, `DEFAULT_BUDGETS`).

Private terms that must never be committed go one per line in
`$(git rev-parse --git-common-dir)/info/neutral-denylist`. Git never commits that file, every worktree shares
it, and the checks never print its terms.
