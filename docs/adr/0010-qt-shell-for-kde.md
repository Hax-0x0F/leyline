# 0010: A third shell: Qt for KDE

- Status: proposed
- Date: 2026-12-01
- Updated: 2026-12-02
- Amends: [0001](0001-rust-core-native-ui.md)

## Context

Leyline must feel native on both major Linux desktops, GNOME and KDE Plasma,
so **a Qt shell is required**. One Linux
shell, as in ADR 0001, is not enough. The requirement is decided, but the
technical choices below are proposals.

The web searches on 2026-12-01 were short and read only as summaries. They
mentioned Qt 6.12 LTS, a "Qt Bridge for Rust 0.3 Beta" with CXX-Qt
compatibility, and QTermWidget under GPL-2.0-or-later. They did not establish
the current CXX-Qt version, or whether Qt WebEngine can use a different proxy
for each profile. Check these again in prototype 9.

## Decision

### Three shells, one core

| Shell | For | Technology |
|---|---|---|
| macOS | macOS | Swift, AppKit first |
| GNOME | GNOME | gtk4-rs, libadwaita |
| KDE | Plasma | Qt 6 and KDE Frameworks |

- Each shell follows its own platform's guidelines (Apple, GNOME, KDE). They share behaviour, not a look. [ADR 0020](0020-main-window.md) describes the main window's behaviour.
- **The GTK and Qt shells are separate programs.** GTK and Qt are never loaded into one process. Both can be installed, and users can choose either on any desktop.
- **Anything that decides what is safe lives in the core:** validation, bindings, route checks, plans, change sets and approvals. Each shell draws the approval screen from the same typed model, which lists every field that must be shown. A shell that does not support a field or a model version cannot approve.
- The core also owns actions, search, inheritance and session state. Shells draw, handle platform integration and embed sessions.
- The core's API does not depend on UniFFI, GTK or Qt. Each shell has a thin adapter.
- Shared fixtures test that each shell shows every required approval field, warning and error. EN and PL texts come from one source, converted to each platform's format.

### Shared state on one computer

Two shells, or a shell and the CLI, can run at the same time for one user.
Locks for routes, plans, vault writes and local state are therefore **per
user, not per process**, and are released after a crash. Each Claude Code
session belongs to the shell that started it.

### Choices for prototype 9

- **UI toolkit:** Qt Widgets with KDE Frameworks, or Kirigami with QML. Widgets is the first candidate, because the app is a dense desktop tool with a tree, tabs and split views.
- **Connection to Rust:** a small C++ shell over a narrow adapter, CXX-Qt, or Qt Bridge for Rust. A beta bridge needs a fallback. Generated bindings must not shape the core's API.
- **Terminal:** **libghostty first** ([ADR 0008](0008-sessions-and-routes.md#terminal)), then the Konsole KPart or QTermWidget. libghostty can be embedded through [Kwi](https://invent.kde.org/utilities/kwi), a KDE terminal on libghostty-vt with a QML module and a KPart, or with Leyline's own drawing on libghostty-vt. Kwi is young (0.1.0, tagged 2026-11-20) and its libraries are under LGPL-2.1-only OR LGPL-3.0-only (checked 2026-12-02), so it is a way to test, not a chosen dependency. The licence of each candidate must be compatible with GPL-3.0-or-later ([ADR 0014](0014-licence.md)).
- **Web:** Qt WebEngine with a separate profile per resource. If a profile cannot have its own proxy, each route uses a **separate helper process**. Certificate errors, client certificates and pinned certificates need tests.
- **RDP:** the same helper as in the GNOME shell, with a Qt view.
- **Secrets:** the Secret Service D-Bus API, tested with GNOME Keyring, KWallet and KeePassXC as the provider. Leyline does not use a desktop-specific API unless a test shows it is needed, and reports a missing or locked provider clearly.

### Packages

The core, helpers and CLI are shared. The GNOME and KDE shells are separate
packages, so neither brings in the other's toolkit
([ADR 0007](0007-platforms-and-packaging.md)). Both are tested on Wayland.

## Consequences

- There are three shells to build, test and translate. A feature is complete only when each shell in its phase has it or the roadmap says it does not.
- Two web engines on Linux mean two sets of security updates and isolation tests.
- Each shell needs its own accessibility, keyboard, scaling and drag-and-drop tests.

## Order of work

All three shells are prototyped in phase 1,
so the core's API fits Qt from the start. **The macOS and GNOME shells are
built first. The KDE shell follows, and must have the same features before
the first stable release.**

## Rejected alternatives

- **GTK on KDE:** it works, but it is not native there, which is the requirement.
- **Qt on both Linux desktops:** less work, but not native on GNOME.
- **Qt everywhere, including macOS:** it reverses ADR 0001.

## What acceptance waits for

- **Prototypes that gate acceptance:** [prototype 9](../prototypes/6-to-11.md#9-qt-shell-for-kde-gates-adr-0010). It compares Qt Widgets with Kirigami, and the ways to connect to Rust (a small C++ shell over a narrow adapter, CXX-Qt, or Qt Bridge for Rust, which needs a fallback while it is a beta). It also checks the current CXX-Qt version, and whether Qt WebEngine can use a different proxy for each profile, which the earlier searches did not establish. It tests the Secret Service with GNOME Keyring, KWallet and KeePassXC, the locks across processes, and that no shell can approve with missing approval data.
- **Parts that stay off until their own tests pass:** prototype 9 runs these in the Qt shell:
  - the terminal ([prototype 16](../prototypes/12-to-16.md#16-terminal-gates-the-terminal-in-adr-0008)), with libghostty first and then the Konsole KPart or QTermWidget,
  - the web view ([prototype 4](../prototypes.md#4-web-panels)) in Qt WebEngine, with a helper process for each route if profiles cannot have their own proxy.

  The packages need [prototype 7](../prototypes/6-to-11.md#7-linux-packages), and RDP needs [prototype 6](../prototypes/6-to-11.md#6-rdp-and-helper-isolation) with a Qt view.
- **Questions for a maintainer:** may Kwi be used to embed libghostty in the KDE shell, or only Leyline's own drawing on libghostty-vt? Using Kwi needs its own decision in this ADR. It is young (0.1.0), and its licence must be compatible with GPL-3.0-or-later ([ADR 0014](0014-licence.md)).
- **Other ADRs:** it amends [ADR 0001](0001-rust-core-native-ui.md) (accepted). [ADR 0007](0007-platforms-and-packaging.md) (proposed) sets the separate packages. [ADR 0008](0008-sessions-and-routes.md) (proposed) sets the first terminal candidate and the web engines. [ADR 0020](0020-main-window.md) (proposed) maps the main window to the KDE HIG.
- **Ready now?** No. It waits for prototype 9.
