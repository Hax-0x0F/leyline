# AGENTS.md

## Project

**Leyline** is a native connection manager with shared knowledge and scoped Claude Code sessions, for macOS and Linux.

**Guiding principle:** one user and a team are equal [reference scenarios](docs/features.md#reference-scenarios). A feature for one needs a reason. All but the Claude features work without Claude.

- Herdr prefix: `ley`.
- CI: one workflow, `check.yml`; its macOS job keeps its `runs-on` and tool steps ([ADR 0022](docs/adr/0022-ci-and-merge-flow.md)).
- Version: `VERSION`, `core/Cargo.toml` and `platform/macos/run.sh` (`Info.plist`). Application ID and signing: [README](platform/macos/README.md#signing).
- Interface strings are EN and PL. A conversation with Claude is a **thread** (PL *wątek*), never a task. While a term in `docs/glossary.yml` is `undecided`, use the EN term.
- UI: skill `leyline-ui-macos` for macOS; the [GNOME HIG](https://developer.gnome.org/hig) and [KDE HIG](https://develop.kde.org/hig).
- MikroTik: <https://manual.mikrotik.com> (`llms.txt`, `.md` pages) is canonical, not `help.` or `wiki.`

## Scope test

**Leyline knows what happened in connections; a task tracker knows why, and who is responsible.** A manual connection manager comes first; every addition is optional.

A feature outside the core (connections, their knowledge, Claude's help with them) must come directly from work on a connection, use data the other tool lacks, and need more than sending the result there. **If it fails one, tell the user instead of adding it.** Out of scope: boards, sprints, assigning tasks, schedules, invoices, performance reports, full timesheets, a wiki, mail and chat.

## Two promises

1. **Changes that Leyline recognises need a person's approval in the native UI.** Claude's device changes need an exact plan or a limited delegation ([ADR 0006](docs/adr/0006-gateway-and-plans.md)): limits on resources, accounts, access and time, not each write, and **never vault or workspace changes or publishing**. Leyline cannot always tell a destructive command from a read-only one, so permissions on the target are the only dependable limit.
2. **A secret goes only to the target it was approved for.** Claude gets no tool that returns or accepts a secret. Shared data holds references only.

Limits: [threat model](docs/threat-model.md). Never call best-effort redaction, a Claude Code setting, its classifier or a watching person a guarantee.

## Repository and neutrality

[ADR 0013](docs/adr/0013-repository-boundaries.md) separates application, workspaces, connectors and local state. Leyline objects are synthetic and live only in `schema/*/examples/` or `fixtures` test directories. Never add a real workspace, real `.leyline` data, private connector code or a submodule.

- Write for any user: no organisation's names, tools or processes. Examples: `example.com`, documentation IP ranges, made-up UUIDs.
- Never read vaults, keychains, `~/.ssh` or real workspaces. No live devices without the responsible person's consent.
- Royal TSX: behaviour only (UI, docs, scripting dictionary, synthetic exports); never decompile it or use its name or assets.
- No shared-data field holds a command, executable path, secret value or access-widening policy. Exception: an encrypted `.leyline` file's recipients ([ADR 0024](docs/adr/0024-encrypted-leyline-files.md)).
- A schema change needs a valid example, an invalid one per new rule, and an update to `docs/data-model.md`.

## herdr

Skill `leyline-herdr`, on top of `repo-herdr`.

- **Differs from the block:** the coordinator pushes a reviewed task branch for CI unasked ([ADR 0022](docs/adr/0022-ci-and-merge-flow.md)).
- **Never in herdr:** approvals, besides the block's list. Guarded GUI loops on synthetic data may approve ([ADR 0027](docs/adr/0027-approvals-in-herdr-gui-loops.md)).

<!-- baseline:begin (managed: do not edit; see .baseline.json) -->
## Baseline rules

Shared rules, listed in `.baseline.json` and checked by `.baseline/`. Do not edit this block, `.baseline/` or `.githooks/`: the maintainer re-applies them. A project rule that differs goes in the project section above and links the ADR that explains it.

### Reading order

1. This file.
2. `handoff/HANDOFF.md`, if it exists and you are the coordinator. Task agents never read `handoff/`.
3. `docs/roadmap.md`, then the tracker (see Hosting).
4. Only the ADRs, findings and component READMEs the task needs.

Read files over about 400 lines by range, found with `grep -n`. Look a term up with `python3 -I .baseline/check_repo.py --term <word>`.

### Where knowledge lives

| Knowledge | Home |
|---|---|
| What comes next, and whether it is done | the tracker |
| Direction, current themes, non-goals | `docs/roadmap.md`, at most 40 lines, no task lists |
| A decision | `docs/adr/NNNN-title.md` with Status and Date; superseded, never deleted |
| What a component does, how to run it, its limits | the component's `README.md` |
| What works now | the tests, named after the behaviour they check |
| A pitfall at one place in the code | a comment at that line that says why |
| A finding about an area | `docs/findings/<area>.md`: one heading per finding, with evidence and confidence |
| How a change came about | the commit body |
| A procedure an agent repeats | a skill in `.claude/skills/` |

- Code links a finding by its anchor, such as `docs/findings/audio.md#decoder-delay`.
- One home per fact. Everywhere else, link to it.
- A change updates its docs in the same commit. Delete a doc that stops being true; Git keeps the history.
- An ADR with status `proposed` is not a decision. Only the user accepts it.

### Writing

- Everything in the repo is in English. The project section names the languages of user-facing strings.
- Short sentences and plain words. No filler, hype, emoji or exclamation marks. State what was observed and where.
- Relative links only. No absolute local paths, personal details or secrets.
- Prose in the repo goes through the `humanizer` skill. Text sent as the user follows their writing-style skill, if installed.

### Glossary and sources

- `docs/glossary.md`, or the pages it links, names each idea once. Use its terms in docs, code and interface text, and add a term there, on the page for its area if there are pages, before you use a new one. A term marked undecided waits for the user, and so does removing an Avoid word.
- When `check_repo.py` flags an Avoid word, fix the text.
- Facts about tools come from current vendor docs (Markdown or `llms.txt` first), tested on the version in use. Record page, date and version.

### Git

- Conventional Commits, imperative, at most 72 characters; the commit-msg hook checks them.
- No AI attribution in commits, pull requests or files: no co-author trailers, footers or session links; the hooks check it.
- Trunk-based: `main` is always green. Short branches `feat/…`, `fix/…`, `docs/…`; squash or rebase, no merge commits.
- Commit only on your task's branch. Push, merge, tag or release only when the user asks.
- Only `scripts/release.sh` on `main` writes versions and `CHANGELOG.md`. Task branches never touch them.

### Checks

- `scripts/check.sh` runs every check, locally and in CI. Run narrow tests while you work, `--fast` before each commit and the full check before your last commit.
- Run long commands in your tool's background mode and wait for its notification: no `sleep`, `&` or polling.
- Fix what a check finds. Do not turn a rule off; an exception carries its reason next to it.
- After three failed attempts to fix the same check, stop and report what you tried: the approach is probably wrong.
- Never skip a flaky test, slow it with sleeps or retry it until it passes. Find the cause; if you cannot, delete the test and say why in the commit body.

### Sessions and handoff

- When the prompt hook reports a large context, do what it says: the coordinator saves the state at the next break, a task agent first commits the part it is on.
- Work whose output you need only as a summary goes to a subagent: `Explore` (haiku) for searches, logs and test output, a `sonnet` one for driving a GUI or bulk edits. Edits that need judgement stay with you.

`handoff/` in the main checkout holds private notes between sessions; Git ignores it. `handoff/HANDOFF.md` fits on one screen: state, agreements, next steps. Older entries move to `handoff/log-YYYY-MM-DD.md`. Check live state before acting on a note. No secrets, even here.

### Parallel work

Each task runs in its own Git worktree, with its own agent and branch. Procedure: the `repo-herdr` skill.

- **Coordinator:** the session in the main checkout. It plans with the user, writes briefs, starts agents after the user agrees, reviews their branches, merges when the user agrees and keeps the tracker and handoff current. It writes no code: it edits only docs, handoff and ADR status, and makes release commits, rebases and merges.
- **Task agent:** a session in a linked worktree, where `git rev-parse --git-dir` differs from `--git-common-dir`. It follows its brief, changes only the files the brief allows and commits on its branch. Its report ends with the HEAD hash on which `scripts/check.sh` passed. It never pushes, merges, starts agents or edits the tracker.
- Drive herdr only when `HERDR_ENV` is `1`, with the syntax from `herdr --skill`. Never run bare `herdr` or stop its server.
- Worktree labels and agent names are `<prefix>-<task>`. Touch only this project's workspaces and agents.
- `blocked` means an agent waits for a person: show the question to the user and never answer it for them. `idle` or `done` does not prove that a task is finished.
- Wait for an agent only with `herdr agent wait`, one background wait per agent: no polling loops, `pgrep` or `sleep` scripts, no custom watchers. A coordinator turn that ends while an agent works ends with that wait running; never say you are waiting without one.
- One merge, push or branch delete per call, checked with `&&` under `set -o pipefail`. Report a merge only after `git merge-base --is-ancestor <branch> main` passes; report a push or delete a branch, local or on origin, only after `git fetch` and `git merge-base --is-ancestor <branch> origin/main` pass.
- New work gets a new agent and brief, not a prompt to a finished session.
- Before agents drive a GUI, run the skill's permission check. If it fails, tell the user; never skip the run.
- Without herdr the roles stay the same: the user starts a separate session in a new `git worktree`.
- Real secrets (user vaults, keychain items, passwords, sudo) never enter panes; test vaults and lab credentials may.
- A pane asking for the login keychain means herdr runs in an SSH session: tell the user, never type or cancel it.

### Application

- The application ID, the signing identity and each version number are defined in one place, named in the project section. Never hard-code them elsewhere.
- Signing, notarization and distribution wait until the user plans a release. Then their scripts stop at the step that needs a certificate or a store account, with exit code 3.
- Every entitlement, permission or security exception carries its reason in a comment or doc.
- SemVer with annotated tags `vX.Y.Z`, and `0.y.z` until 1.0. `scripts/release.sh` bumps `VERSION` and the files listed in `scripts/release-bump.sh`, then drafts `CHANGELOG.md` with git-cliff for a person to edit.
- The application never downloads its own code at run time.
- A change to behaviour is done when the `verify` skill has run it in the app and reported what it saw. Passing tests alone do not show that a feature works.

### Apple platforms

- User interface work follows Apple's Human Interface Guidelines through the `apple-hig` skill. Name the guideline you applied.
- Build, run and test with the `xcode` plugin when installed; read its diagnostics, not whole build logs.
- Simulators only through `.baseline/sim.py` or the `sim-driver` agent.
- Debug builds carry the `app-feedback` reporter; read the user's bug reports with `.baseline/feedback.py`, not from memory of the chat.
- An interface milestone ends with the `apple-ui-check` skill: layout stability tests for typing and scrolling, then design review.
- The team ID stays in an ignored local xcconfig; `-allowProvisioningUpdates` and device registration wait for the user's OK.

### Hosting: GitHub repository

- Git, CI and releases are on GitHub (`gh`). CI runs `scripts/check.sh` from `.github/workflows/`.
- The tracker is this repo's GitHub issues (`gh issue list`). One issue per deliverable, with a "done when" and sub-issues for its parts. A milestone per phase and labels `status/*`, `prio/*`, `type/*`.
- Only the coordinator edits issues. A task agent gets the issue number and what it needs from the issue in its brief.
- The repo may become public. No private hosts, addresses, local paths, names, or email addresses other than `example.com` and no-reply ones. `.baseline/check_repo.py` checks this.
<!-- baseline:end -->
