# Open decisions and ideas

Decisions that wait for a maintainer, and ideas that are not planned. Each needs its own decision before work starts. An accepted decision moves to an ADR and leaves this list.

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
- **Web logins over plain HTTP:** never filled until the route checks of [ADR 0008](adr/0008-sessions-and-routes.md) exist, which the plain HTTP rules of [ADR 0004](adr/0004-secrets.md#plain-http-and-other-targets-without-a-verifiable-identity) need.
- **Work summaries:** whether the local version is useful enough to add sending ([ADR 0019](adr/0019-work-summaries.md), accepted without sending). They must not delay phase 3.
- **Task tracker connector:** check the login, limits and terms of the official server, and compare it with a small separate connector.
- **Encryption of `.leyline` files**, and whether it is needed.
- **Full security tests on macOS** will use a separate account, mostly over SSH ([testing.md](testing.md)). It exists, and Claude Code is signed in there. An everyday account can only run the safe subset.
- **Web search service:** its terms, privacy and cost ([ADR 0005](adr/0005-claude-code-sessions.md)).
- **Linux test hosts** for Windows, Fedora, Silverblue and Bazzite. An x86-64 host with KVM is available for the [CHR lab](../labs/chr/README.md).
- **Linux delivery** on Silverblue and Bazzite ([ADR 0007](adr/0007-platforms-and-packaging.md)), after prototype 7. Also the supported Fedora releases, CPU architectures and Bazzite desktops.
- **macOS:** a stable signing identity. The minimum version is macOS 26 ([ADR 0020](adr/0020-main-window.md), accepted on 2026-12-02).
- **Claude Code terms** before the session feature is released ([ADR 0005](adr/0005-claude-code-sessions.md)).
- **Local OCR on GNOME and KDE:** an equivalent of macOS Vision, such as Tesseract, PaddleOCR or ocrs, or leaving OCR macOS-only ([ADR 0012](adr/0012-shared-views.md#local-text-recognition-ocr)).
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
