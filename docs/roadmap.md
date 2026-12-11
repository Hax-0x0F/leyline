# Roadmap

**Start every session here.** This file gives the direction. What comes next and whether it is done lives in the tracker (GitHub issues, one milestone per phase). Decisions are in [adr/](adr/).

## Direction

Leyline is a native connection manager for macOS and Linux. Manual work comes first, and each shell is useful without Claude. Claude's help is added in stages, each behind the tests of the two promises in [AGENTS.md](../AGENTS.md#two-promises). Prototypes that affect the core run before the code that depends on them.

## Current focus

Decided on 2026-12-11, after the first use of 0.4.0 on real work: v0.5.0, daily use. Every object of the data model can be created, edited and deleted in the app, resources form a tree under their parents, a resource connects from the sidebar, SSH logins say why they fail, and a new workspace can start as a folder, a file or a git repository. Each milestone ends with a walk from a fresh profile that also checks create, edit and delete for every object. Claude reads moves to v0.6.0, because it needs workspaces that people can fill. The lab is not a gate: local tests, CI and GUI loops on synthetic data.

A prototype goes only as far as the decision it gates needs. Tests of the two promises, such as prototype 1 and the review of secrets, keep their full depth.

## Releases

Decided on 2026-12-05; v0.2.0 and v0.3.0 swapped on 2026-12-08, because without editing in the app a new user cannot add a connection. One theme per release, on macOS. A release ships when its theme works; small items move to the next one. The tracker labels `release/vX.Y.0` hold what goes in.

- **v0.1.0:** SSH and web panels with logins from vaults, Telnet, SFTP, VNC, notes with links.
- **v0.2.0:** editing resources, access entries and spaces in the app; `.leyline` and git workspaces.
- **v0.3.0:** RDP.
- **v0.4.0:** first run and editing: creating a workspace, connecting from a resource, forms that explain their fields.
- **v0.5.0:** daily use: create, edit and delete every object; the resource tree; connecting from the sidebar; git init and clone.
- **v0.6.0:** Claude reads Leyline's own data, from a connection. Prototypes 1 and 11 go to their gates first.
- **Later, as direction:** routes and jump hosts; device knowledge (scan, RouterOS state); the phase 3 pilot; Claude reads devices, then Claude changes.
- **Last, before 1.0:** the GNOME shell and the Linux engines, then the KDE shell ([ADR 0010](adr/0010-qt-shell-for-kde.md)).

## Non-goals

Anything that fails the [scope test](../AGENTS.md#scope-test): boards, sprints, assigning tasks, schedules, invoices, performance reports, full timesheets, a wiki, mail and chat.

## Where the rest is

- [Phases](phases.md): the definition of phases 0 to 6, their order and a dated status snapshot.
- [Open decisions and ideas](open-decisions.md): what waits for a maintainer, and what is not planned.
- [Prototypes](prototypes.md), [features](features.md), [threat model](threat-model.md).
