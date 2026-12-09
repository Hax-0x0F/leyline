---
name: verify
description: Use before committing a change to the app's behaviour, to run the app and exercise the change end to end. Covers starting the app, reaching the changed flow, the evidence to collect and the report.
---

# Verify a change in the running app

Tests show that the code does what its tests say. This run shows that the feature works for a user.

Leyline's macOS shell is driven by the GUI loops in `platform/macos/scripts/`. A change in `core/` only is
verified through the shell that uses it, or through `leyline-cli` when no shell uses it yet. GNOME and KDE
shells do not exist yet.

1. Start the app: `platform/macos/run.sh --debug --build-only`, then `platform/macos/scripts/ui.sh launch`
   with the arguments the loop for the area uses (`--open-example`, `--logins-state <file>`). Only
   `ui.sh launch` starts it: `launch-guard.sh` refuses real paths, vaults and unknown arguments
   ([testing](../../../docs/testing.md#gui-loops-of-the-macos-debug-app)). It is ready when
   `ui.sh state` answers. Never launch the Debug app another way, and never with real workspaces or vaults.
2. Reach the change: synthetic data only, from `schema/*/examples/` or a `fixtures` directory, copied
   under `platform/macos/.build/ui` or `$TMPDIR/leyline-ui-*`. Run the loop for the area if there is one
   (`ui-ssh.sh`, `ui-web.sh`, `ui-terminal.sh`, `ui-notes.sh`, `ui-objects.sh`, `ui-git.sh`,
   `ui-leyline.sh`, and `ui-rdp.sh` where it exists), or drive the flow step by step with `ui.sh`
   (`ui.sh` with no command lists them: `select`, `ssh-open`, `alert`, `alert-press`, `ax tree`, …). A
   loop that needs a disposable server (Docker, the stand-in RDP helper) starts and removes it itself.
   Lab machines need the user's consent first.
3. Exercise the changed flow as a user would, and one way it can fail: a refused target, a wrong
   password, a closed tab, a locked vault. Keep evidence of each step: the loop's PASS and FAIL lines,
   `ui.sh state` or `ui.sh alert` output, and `ui.sh snapshot --window` paths. Check EN and, for new
   interface text, PL (`-- -AppleLanguages '(pl)'`).
4. Stop what you started: `ui.sh quit`, and any server the loop did not remove.

Report the steps you ran and what each one showed. Do not report success without them. If the app cannot
start, report that and why: it is a result too.
