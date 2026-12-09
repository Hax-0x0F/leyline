# 0027: Approvals in herdr panes only for guarded GUI loops on synthetic data

- Status: accepted
- Date: 2026-12-09

## Context

AGENTS.md kept approvals out of herdr panes, because a process that reaches
herdr's socket can type into them. That also kept task agents from running
the GUI loops in `platform/macos/scripts/ui-*.sh`. Those loops confirm sheets
in the Debug app, such as the commit and push sheets in `ui-git.sh`. They
work on copies in `.build/ui` or in `$TMPDIR/leyline-ui-*`, with synthetic
fixtures and stand-in remotes. The shared baseline (21a26d9) lets test vaults
and lab credentials run in panes, and real secrets never.

Checked on 2026-12-09 in the source:

- Every launch in the seven `ui-*.sh` scripts passes `--logins-state`. A Debug
  build then keeps local state in memory (`MemoryLocalState`) and turns quick
  unlock off (`QuickUnlockHub`), so it reads and writes no Keychain item.
- Nothing enforces this. Each script passes the flag itself. A Debug launch
  through `ui.sh launch` without the flag uses the person's login keychain.
  No check refuses a real workspace, vault or `~/.ssh` path.

## Decision

A task agent may approve sheets in a herdr pane only in a GUI loop that runs
the Debug app on synthetic data, and only when code enforces that boundary:

1. One shared guard function runs before every launch of the Debug app in a
   GUI loop. It refuses to start unless local state is in memory
   (`--logins-state`) and every workspace, store and state path is under
   `.build/ui` or `$TMPDIR/leyline-ui-*`. It refuses a path in a real
   workspace, a vault file or `~/.ssh`.
2. In that mode the Debug app reads and writes no item in the login
   keychain. The login keychain itself stays unlocked as usual.
3. A test fails when a GUI loop script launches the app without the guard.

Approvals on real data stay out of herdr panes. Until all three parts are on
`main`, the old ban applies to GUI loops too.

## Consequences

- Task agents can run and fix GUI loops such as `ui-git.sh` without the
  coordinator or the person.
- Review no longer decides whether a script's data are synthetic. The guard
  and its test do. A new GUI loop has to use the guard.
- A process with access to herdr's socket can still approve a sheet in the
  Debug app, but only on synthetic data.
- Revisit if a GUI loop needs a real service, or if the Debug app gains
  another store of secrets.
