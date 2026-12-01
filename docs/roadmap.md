# Roadmap

**Start every session here.** This file gives the order of work. Decisions
live in [adr/](adr/).

Status as of 2026-12-01: **phase 0.** ADRs 0001-0003 are accepted and the
others are proposals. Work on prototype 1 and the KeePass parts of prototypes
5 and 8 starts early. There is no application code.

| Phase | Result | Done when |
|---|---|---|
| **0. Foundation** | ADRs, schema v0, threat model, feature matrix | the ADRs and the MVP scope are reviewed, and each ADR is accepted or lists what it waits for |
| **1. Prototypes** | the tests in [prototypes.md](prototypes.md), on macOS and Linux, including GNOME and KDE | each has a recorded pass, or a fallback chosen in an ADR |
| **2. Core and data** | files and git, search, secrets, routes, CLI | two people edit one workspace and a conflict loses nothing |
| **3. Manual work** | the macOS and GNOME shells: web, SSH, RDP, WinBox, notes, procedures | a pilot on synthetic data passes, then one on a small real workspace |
| **4. Claude reads and entries** | scoped sessions, gateway, read tools for RouterOS, switches and Linux; reviewed entries with Vaultwarden items, and KeePassXC entries in databases edited by hand, by the method prototype 8 selects | secret, wrong-target and injection tests pass; a found host is recorded in one review, with no duplicate and no secret visible to Claude |
| **5. Claude changes on devices** | plans, approval, executor; RouterOS on a virtual router | no unapproved or repeated write in any test |
| **6. Expansion** | more connectors, planned SSH commands, imports, SFTP, VNC | each write feature passes the phase 5 tests |

The manual MVP is phase 3 and the Claude MVP is phase 5. Phase 4 cannot start
before prototype 1 passes. Saving vault items also needs prototype 8, and phase 5 cannot start before prototype 2 passes.
Using real data, physical devices and production systems each needs separate
consent from the person responsible for them. The first stable release needs
the KDE shell to have the same features as the macOS and GNOME shells ([ADR 0010](adr/0010-qt-shell-for-kde.md)).

## Open decisions

- **KeePassXC writes:** adding entries to a database edited by hand is required. Prototype 8 decides how ([ADR 0009](adr/0009-assisted-entries.md)).
- **Licence**, together with the terminal for the KDE shell, before any code is written or copied, and before choosing dependencies that constrain it.
- **Linux delivery** on Silverblue and Bazzite ([ADR 0007](adr/0007-platforms-and-packaging.md)), after prototype 7. Also the supported Fedora releases, CPU architectures and Bazzite desktops.
- **macOS:** minimum version, and a stable signing identity.
- **Claude Code terms** before the session feature is released ([ADR 0005](adr/0005-claude-code-sessions.md)).
- **Repository host:** Gitea for now and GitLab later. No remote exists yet.
