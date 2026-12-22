# Phases

The definition of each phase and the order in which work depends on prototypes. What comes next and whether it is done lives in the tracker. Direction and current focus are in the [roadmap](roadmap.md).

| Phase | Result | Done when |
|---|---|---|
| **0. Foundation** | ADRs, schema v0, threat model, feature matrix | the ADRs and the MVP scope are reviewed, and each ADR is accepted or lists what it waits for |
| **1. Prototypes** | the tests in [prototypes.md](prototypes.md), on macOS and Linux, including GNOME and KDE | each has a recorded pass, or a fallback chosen in an ADR |
| **2. Core and data** | git, folder and `.leyline` workspaces, search, secrets, routes, CLI | two people edit one git workspace and a conflict loses nothing; folder and `.leyline` conflicts that Leyline detects are never overwritten silently, and the remaining risks are documented |
| **3. Manual work** | **first working version:** the macOS shell, with web (including WebFig, learned HTTPS logins and Google sign-in shared within one space), SSH, SFTP and Telnet in the terminal, RDP, VNC in the system's viewer, route and peer checks, a simple check when a VPN fails, notes, procedures and vaults, adding a space, a simple scan and device data from RouterOS, SSH through jump hosts as a fallback, and the current state of RouterOS and Linux resources with change history and a status strip under their sessions | a pilot on synthetic data passes, then one on a small real workspace |
| **4. Claude reads and entries** | scoped sessions, gateway and connector hub, RouterOS reads, the first two stages of SSH help (viewing one chosen terminal on request, and reviewed and free SSH diagnosis), Insert for commands that Claude suggests, views and watches, exploring a space, tasks from a tracker as context, task drafts for problems; help with Leyline itself (answers from Leyline help, which also works without Claude, navigation tools, and drafts of reports about Leyline, [ADR 0006](adr/0006-gateway-and-plans.md#help-with-leyline-itself)); reviewed entries with Vaultwarden items, and KeePassXC entries in databases edited by hand, by the method prototype 8 selects | secret, wrong-target and injection tests pass; a found host is recorded in one review, with no duplicate and no secret visible to Claude |
| **5. Claude changes** | plans, approval, executor, with typed SSH steps including `sudo`; RouterOS on a virtual router; control of web panels, consoles and RDP in a lab; publishing after approval; then delegated work, one method at a time, which the phase does not wait for | no repeated typed write, and none outside an approved plan or delegation; every interactive action stays in its approved session, and stops when the user takes over; a delegation never goes past its limits or time |
| **6. Expansion** | more connectors (Proxmox, switches and Omada, then others, and Google Workspace administration, read-only first), PowerShell over WinRM, separate helper sessions, other models, a catalogue of reusable SSH command templates, imports, graphical file transfer, embedded VNC, WinBox | each write feature passes the phase 5 tests |

## Order and dependencies

Manual work comes first. Each shell is useful without Claude. Prototypes that
affect the core are still done before the code that depends on them. Decided
on 2026-12-05: phases 3 to 5 are built in the macOS shell first, and the GNOME and
KDE shells come last, before the first stable release ([roadmap](roadmap.md#releases)).

The manual MVP is phase 3 and the Claude MVP is phase 5. Phase 4 cannot start
before prototypes 1 and 11 pass, and no real connector is used before its
readiness level allows it. Proposed changes from readings need prototype 13, and a person approves each one. Views need prototype 10, and automatic waking falls
back to notifications if that part fails. Scanning and finding devices need prototype 14, and jump hosts need prototype 15. On macOS, the terminal is libghostty-vt with Leyline's own drawing ([ADR 0008](adr/0008-sessions-and-routes.md#terminal)). In the GNOME and KDE shells, SSH terminals need prototype 16, where libghostty is tested first and each shell keeps its fallback. If one fails, the rest of the phase does not wait for it. **Learned HTTPS logins are different: phase 3 waits until they pass their tests in prototype 4** ([ADR 0004](adr/0004-secrets.md)). Saving vault items also needs prototype 8, and phase 5 cannot start before prototype 2 passes. Control of web panels,
consoles and RDP also needs the control tests in prototype 10. If only the RDP
tests fail, RDP is only for viewing. Viewing a chosen terminal needs its own tests
in prototype 10. Insert has its own tests in phase 4. **Google sign-in on web resources needs an approach that prototype 4 shows to work for the services in the pilot** ([ADR 0021](adr/0021-google-sign-in-and-workspace.md)). If none works, those services open in a browser, and the rest of phase 3 does not wait.
**Delegated changes come in phase 5 at the earliest, never before prototype 2
passes, and each method only after its own tests pass.** Delegated SSH follows
SSH steps in plans in phase 5 ([ADR 0006](adr/0006-gateway-and-plans.md)).
A method that fails stays off and does not hold back the others. Manual work
does not wait for any Claude feature.
Using real data, physical devices and production systems each needs separate
consent from the person responsible for them. The first stable release needs
the KDE shell to have the same features as the macOS and GNOME shells ([ADR 0010](adr/0010-qt-shell-for-kde.md)).

## Snapshot of 2026-12-02

A dated copy of the status that the roadmap used to carry. The tracker and the component READMEs are current.

Status as of 2026-12-02:

- **Phase 0.** ADRs 0001-0004 and 0013-0021 are accepted. ADRs 0005-0012 are proposals that list what they wait for, and 0005 also waits for decisions on its open findings. Parts of 0015-0017 stay off until prototypes 12-14 pass.
- **No prototype has passed as a whole.** [Prototype 5](../prototypes/05-kdbx/README.md) tested KDBX, `bw` isolation and the choice of logins on macOS, enough to accept [ADR 0004](adr/0004-secrets.md). Its `sudo` shortcut stays off, no way of adding KeePassXC entries has passed, and KeeShare is not tested. The [CHR lab](../labs/chr/README.md) ran steps 1 to 6 of [prototype 3](../prototypes/03-same-address/README.md) on Linux, without R10 and part of R12, and macOS is not started. [Prototype 16](../prototypes/16-terminal/README.md): libghostty-vt is chosen on macOS, its manual tests are open. The [test kit for prototype 1](../prototypes/01-claude-session/README.md) ran its tests 1 and 3 over SSH in the test account on 2026-12-02.
- **Core:** the [Rust core](../core/README.md), with a `leyline` command, reads, checks and searches folder and `.leyline` workspaces. It writes notes in folder workspaces, with version and secrets checks, the Trash, drafts and reported conflict copies, but not during a git operation or over conflict markers. Secret references, bindings, `leyline-sealed` and local state in the keychain are merged. Logins from vaults, routes, other writes and phase 2's git conflict test are not.
- **Shells:** the [macOS shell](../platform/macos/README.md) opens a workspace folder through the core, with UniFFI, to browse, search and edit notes. It makes no connections. No GNOME or KDE shell yet.
