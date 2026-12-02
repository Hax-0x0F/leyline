# 0001: Rust core, native UI per platform

- Status: accepted
- Date: 2026-12-01
- Note: a Qt shell for KDE is now also required. [ADR 0010](0010-qt-shell-for-kde.md) (proposed) changes the Linux shell and "both shells" rules below: macOS and GNOME come first, then KDE. [ADR 0012](0012-shared-views.md) (proposed) adds views that each shell must provide.

## Context

The app must feel native on macOS and Linux. Its safety rules must exist once,
not once per platform.

## Decision

- **Rust core:** workspace data, search, secrets, routes, the gateway, plans and audit. It has no UI code.
- **macOS shell:** Swift with AppKit first, calling the core through UniFFI.
- **Linux shell:** gtk4-rs and libadwaita, linking the core crate directly.
- Both shells are built together. Every phase is done on both.
- Long work runs on core workers. A shell's main thread never waits on I/O.
- Complex parsers (RDP) and connectors run in helper processes, never in the process that can read vaults.
- The CLI uses the same core and cannot approve plans.

## Clarifications (2026-12-02)

- **External programs:** the core's API never assumes that it can start external programs. Starting `ssh`, `bw`, Claude Code and other programs belongs in separate adapters, so the core also works on a platform where those programs cannot run.
- **macOS shell:** AppKit for windows, split layouts, detached panels, the sidebar outline, session tabs, the views inside sessions, menus, focus and the keyboard. SwiftUI, hosted in AppKit, for forms and panels: approval screens, the help sheet, the Info and Claude panels, the status strip and settings.
- **Approval screens** are drawn from the core's typed model, so every shell, now or later, shows the same required fields ([ADR 0010](0010-qt-shell-for-kde.md)).

## Rejected alternatives

- **One cross-platform toolkit or a web view shell:** not native on either system.
- **Swift only:** the core would have to be rewritten for Linux.
