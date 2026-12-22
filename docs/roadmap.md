# Roadmap

**Start every session here.** This file gives the direction. What comes next and whether it is done lives in the tracker (GitHub issues, one milestone per phase). Decisions are in [adr/](adr/).

## Direction

Leyline is a native connection manager for macOS and Linux. Manual work comes first, and each shell is useful without Claude. AI help is added in stages, through Leyline's own agent loop over an API and through Claude Code ([ADR 0034](adr/0034-own-agent-loop-over-an-api.md)), each behind the tests of the two promises in [AGENTS.md](../AGENTS.md#two-promises). Prototypes that affect the core run before the code that depends on them.

## Current focus

Decided on 2026-12-17, after the user found v0.5.0 hard to use without help: v0.6.0, layout and look ([ADR 0033](adr/0033-main-window-layout-and-look.md)). Selecting, connecting and editing become separate acts, tabs stay for sessions and documents, the sidebar shows kind, colour and reachability, the terminal follows the appearance and its look can be set, first launch starts from a device, and git words leave the interface. Claude reads moves to v0.7.0. The milestone ends with a walk from a fresh profile and `apple-ui-check`.

A prototype goes only as far as the decision it gates needs. Tests of the two promises, such as prototype 1 and the review of secrets, keep their full depth.

## Releases

Decided on 2026-12-05. v0.2.0 and v0.3.0 swapped on 2026-12-08, because without editing in the app a new user cannot add a connection. One theme per release, on macOS. A release ships when its theme works, and small items move to the next one. The tracker labels `release/vX.Y.0` hold what goes in.

- **v0.1.0:** SSH and web panels with logins from vaults, Telnet, SFTP, VNC, notes with links.
- **v0.2.0:** editing resources, access entries and spaces in the app, and `.leyline` and git workspaces.
- **v0.3.0:** RDP.
- **v0.4.0:** first run and editing: creating a workspace, connecting from a resource, forms that explain their fields.
- **v0.5.0:** daily use: create, edit and delete every object. Also the resource tree, connecting from the sidebar, and git init and clone.
- **v0.6.0:** layout and look: the main window of ADR 0033, first launch from a device, git words hidden.
- **v0.7.0:** AI reads Leyline's own data, from a connection, through the own loop with the person's API key or a local model. A trial of the provider library and the needed parts of prototype 11 come first. Claude Code follows, after prototype 1.
- **Later, as direction:** routes and jump hosts, device knowledge (scan, RouterOS state), the phase 3 pilot. AI reads devices, then changes them.
- **Last, before 1.0:** the GNOME shell and the Linux engines, then the KDE shell ([ADR 0010](adr/0010-qt-shell-for-kde.md)).

## Non-goals

Anything that fails the [scope test](../AGENTS.md#scope-test): boards, sprints, assigning tasks, schedules, invoices, performance reports, full timesheets, a wiki, mail and chat.

## Where the rest is

- [Phases](phases.md): the definition of phases 0 to 6, their order and a dated status snapshot.
- [Open decisions and ideas](open-decisions.md): what waits for a maintainer, and what is not planned.
- [Prototypes](prototypes.md), [features](features.md), [threat model](threat-model.md).
