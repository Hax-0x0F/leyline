# Roadmap

**Start every session here.** This file gives the order of work. Decisions
live in [adr/](adr/).

Status as of 2026-12-02:

- **Phase 0.** ADRs 0001-0004 and 0013-0021 are accepted. ADRs 0005-0012 are proposals that list what they wait for, and 0005 also waits for decisions on its open findings. Parts of 0015-0017 stay off until prototypes 12-14 pass.
- **No prototype has passed as a whole.** [Prototype 5](../prototypes/05-kdbx/README.md) tested KDBX, `bw` isolation and the choice of logins on macOS, enough to accept [ADR 0004](adr/0004-secrets.md). Its `sudo` shortcut stays off, no way of adding KeePassXC entries has passed, and KeeShare is not tested. The [CHR lab](../labs/chr/README.md) ran steps 1 to 6 of [prototype 3](../prototypes/03-same-address/README.md) on Linux, without R10 and part of R12; macOS is not started. [Prototype 16](../prototypes/16-terminal/README.md): libghostty-vt is chosen on macOS, its manual tests are open. The [test kit for prototype 1](../prototypes/01-claude-session/README.md) ran its tests 1 and 3 over SSH in the test account on 2026-12-02.
- **Core:** the [Rust core](../core/README.md), with a `leyline` command, reads, checks and searches folder and `.leyline` workspaces. It writes notes in folder workspaces, with version and secrets checks, the Trash, drafts and reported conflict copies, but not during a git operation or over conflict markers. Secret references, bindings, `leyline-sealed` and local state in the keychain are merged. Logins from vaults, routes, other writes and phase 2's git conflict test are not.
- **Shells:** the [macOS shell](../platform/macos/README.md) opens a workspace folder through the core, with UniFFI, to browse, search and edit notes; it makes no connections. No GNOME or KDE shell yet.

**Current focus** (decided on 2026-12-02): a macOS app that is useful for
manual work and connects to devices, in this order: SSH with a login from a
vault, web panels ([prototype 4](prototypes.md#4-web-panels), WebKit on macOS
first), then RDP. A prototype goes only as far as the decision it gates needs;
prototype 3 stops at R12 until routes are built. The GNOME shell and the
Linux engines follow the first useful macOS app. Tests of the two promises in
[AGENTS.md](../AGENTS.md#two-promises), such as prototype 1 and the review of
secrets, keep their full depth.

| Phase | Result | Done when |
|---|---|---|
| **0. Foundation** | ADRs, schema v0, threat model, feature matrix | the ADRs and the MVP scope are reviewed, and each ADR is accepted or lists what it waits for |
| **1. Prototypes** | the tests in [prototypes.md](prototypes.md), on macOS and Linux, including GNOME and KDE | each has a recorded pass, or a fallback chosen in an ADR |
| **2. Core and data** | git, folder and `.leyline` workspaces, search, secrets, routes, CLI | two people edit one git workspace and a conflict loses nothing; folder and `.leyline` conflicts that Leyline detects are never overwritten silently, and the remaining risks are documented |
| **3. Manual work** | **first working version:** the macOS and GNOME shells, with web (including WebFig, learned HTTPS logins and Google sign-in shared within one space), SSH, SFTP and Telnet in the terminal, RDP, VNC in the system's viewer, route and peer checks, a simple check when a VPN fails, notes, procedures and vaults, adding a space, a simple scan and device data from RouterOS, SSH through jump hosts as a fallback, and the current state of RouterOS and Linux resources with change history and a status strip under their sessions | a pilot on synthetic data passes, then one on a small real workspace |
| **4. Claude reads and entries** | scoped sessions, gateway and connector hub, RouterOS reads, the first two stages of SSH help (viewing one chosen terminal on request, and reviewed and free SSH diagnosis), Insert for commands that Claude suggests, views and watches, exploring a space, tasks from a tracker as context, task drafts for problems; help with Leyline itself (answers from Leyline help, which also works without Claude, navigation tools, and drafts of reports about Leyline, [ADR 0006](adr/0006-gateway-and-plans.md#help-with-leyline-itself)); reviewed entries with Vaultwarden items, and KeePassXC entries in databases edited by hand, by the method prototype 8 selects | secret, wrong-target and injection tests pass; a found host is recorded in one review, with no duplicate and no secret visible to Claude |
| **5. Claude changes** | plans, approval, executor, with typed SSH steps including `sudo`; RouterOS on a virtual router; control of web panels, consoles and RDP in a lab; publishing after approval; then delegated work, one method at a time, which the phase does not wait for | no repeated typed write, and none outside an approved plan or delegation; every interactive action stays in its approved session, and stops when the user takes over; a delegation never goes past its limits or time |
| **6. Expansion** | more connectors (Proxmox, switches and Omada, then others, and Google Workspace administration, read-only first), PowerShell over WinRM, separate helper sessions, other models, a catalogue of reusable SSH command templates, imports, graphical file transfer, embedded VNC, WinBox | each write feature passes the phase 5 tests |

Manual work comes first. Each shell is useful without Claude. Prototypes that
affect the core are still done before the code that depends on them.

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

## Open decisions

- **KeePassXC writes:** adding entries to a database edited by hand is required. Prototype 8 decides how ([ADR 0009](adr/0009-assisted-entries.md)).
- **ADRs 0005 to 0012** are proposals. Phase 0 ends when each is accepted or lists what it waits for. ADR 0005 also waits for decisions on its open findings.
- **SSH host certificates:** whether a user can trust a CA for them ([ADR 0008](adr/0008-sessions-and-routes.md)). User certificates are in [ADR 0004](adr/0004-secrets.md).
- **Google sign-in on web resources:** the embedded view, the system browser with a profile per space, or another mechanism that a test shows to work. Prototype 4 decides, for each shell and service ([ADR 0021](adr/0021-google-sign-in-and-workspace.md)). Working around Google's detection is ruled out.
- **Google Workspace administration:** not accepted with ADR 0021 and needs its own decision. A read-only Admin SDK connector after the MVP, then narrow approved writes, with no domain-wide delegation ([ADR 0021](adr/0021-google-sign-in-and-workspace.md#part-2-google-workspace-administration-after-the-mvp)). It needs a test organisation.
- **Links in notes, before phase 3's procedures:** notes promise links to other notes and resources ([ADR 0018](adr/0018-notes.md)), but no syntax is decided, and the macOS shell opens only web and mail links. Relative Markdown links to a file path also work in other Markdown editors and in a Git server's file view, but a link by path breaks when a file is renamed, while references elsewhere use the `id`. Decide the syntax for links to notes and to resources, and whether a workspace must stay readable, with working links, in an ordinary Markdown editor.
- **Knowledge about one application across spaces:** a shared procedure applies to a resource only by its id or its `platform`, and `applies_to.tags` does not narrow ([data model](data-model.md)). Knowledge about a desktop application used in many spaces, such as known problems and the fix that usually works, has no way to reach the resources that run it. Decide whether a resource can list the applications it runs, or whether shared procedures and search are enough.
- **Kerberos** for RDP and web panels, after SSH.
- **Terminal for the GNOME and KDE shells:** libghostty is the first candidate, with Leyline's own drawing, and VTE and the Konsole KPart or QTermWidget are the fallbacks. Prototype 16 decides ([ADR 0008](adr/0008-sessions-and-routes.md#terminal)). Each must be compatible with GPL-3.0-or-later ([ADR 0014](adr/0014-licence.md)). macOS is settled: libghostty-vt with Leyline's own drawing, chosen on 2026-12-02 before its manual tests were run.
- **Scanner:** its licence, and the permissions that it needs on each system ([ADR 0017](adr/0017-adding-and-exploring-spaces.md)).
- **Jump hosts for WinBox** ([ADR 0008](adr/0008-sessions-and-routes.md)).
- **Work summaries:** whether the local version is useful enough to add sending ([ADR 0019](adr/0019-work-summaries.md), accepted without sending). They must not delay phase 3.
- **Task tracker connector:** check the login, limits and terms of the official server, and compare it with a small separate connector.
- **Encryption of `.leyline` files**, and whether it is needed.
- **Full security tests on macOS** will use a separate account, mostly over SSH ([testing.md](testing.md)). It exists, and Claude Code is signed in there. An everyday account can only run the safe subset.
- **Web search service:** its terms, privacy and cost ([ADR 0005](adr/0005-claude-code-sessions.md)).
- **Linux test hosts** for Windows, Fedora, Silverblue and Bazzite. An x86-64 host with KVM is available for the [CHR lab](../labs/chr/README.md).
- **Linux delivery** on Silverblue and Bazzite ([ADR 0007](adr/0007-platforms-and-packaging.md)), after prototype 7. Also the supported Fedora releases, CPU architectures and Bazzite desktops.
- **macOS:** a stable signing identity. The minimum version is macOS 26 ([ADR 0020](adr/0020-main-window.md), accepted on 2026-12-02).
- **Claude Code terms** before the session feature is released ([ADR 0005](adr/0005-claude-code-sessions.md)).
- **Repository host:** Gitea for now, and GitLab later.
- **Local OCR on GNOME and KDE:** an equivalent of macOS Vision, such as Tesseract, PaddleOCR or ocrs, or a note that OCR is macOS-only ([ADR 0012](adr/0012-shared-views.md#local-text-recognition-ocr)).
- **Windows connector (MCP):** only an idea for later, to use RDP less. It is not designed, and is separate from PowerShell over WinRM ([ADR 0011](adr/0011-connector-hub.md)).

## Ideas for later

Not planned, not a priority and not part of the MVP. Each needs its own
decision before any work starts.

- **Companion app for iPadOS and iOS:** a remote control for work that runs on the user's Mac. It would answer Claude's questions and approve its plans and destructive steps while the user is away from the computer, and show notes, procedures and history. Sessions, SSH, vaults and Claude Code stay on the Mac. Approving from a second device is a new attack surface. It needs its own ADR on pairing devices, on binding an approval to a device, and on whether promise 1 in [AGENTS.md](../AGENTS.md#two-promises) covers a paired device. Approval screens built from the core's typed model ([ADR 0001](adr/0001-rust-core-native-ui.md)) keep this possible.
- **Talking to Claude by voice**, for example at a rack with busy hands: the person speaks and hears answers in a thread. Voice follows the rules for typed input and **never approves anything**: approvals stay in the native UI, with a click or a key. The microphone is on only after the person's own action, with a visible indicator, and turns off by itself. Holding a key does not fit busy hands, so how to start it hands-free is open: for example a foot switch, or a mode turned on by a click that ends after silence or a time limit. A local wake word would mean listening all the time. First check whether Claude Code offers voice with a subscription, or whether local speech recognition, such as on-device dictation, would turn speech into text before it reaches Claude.

Local machine learning, on this computer and with no data sent anywhere. None
of it is a safety measure ([ADR 0012](adr/0012-shared-views.md#local-text-recognition-ocr)):

- **Search by meaning** with local embeddings, so that "restart tunnel" finds "Check a failed VPN tunnel".
- **Local grouping of notes** to suggest new fields, beyond the simple rules in [ADR 0018](adr/0018-notes.md#ideas-for-new-fields).
- **Smarter local detection of screen changes** ([ADR 0012](adr/0012-shared-views.md#saving-tokens)). Simple frame comparison may be enough.
- **A local language model**, such as Apple Foundation Models on macOS 26 or later, for drafts of work summaries ([ADR 0019](adr/0019-work-summaries.md)) or help without Claude. It is another model ([ADR 0011](adr/0011-connector-hub.md)), so it needs its own decision.
