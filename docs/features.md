# Feature matrix

The Royal TSX column comes from version 6.4.5: its release notes, scripting
dictionary, declared file types and installed plug-ins. **Seen** means one of
those sources shows it. **Check** means it still has to be checked in the UI
or documentation. Nothing here comes from decompiling.

| Area | Feature | Royal TSX | Leyline |
|---|---|---|---|
| Organise | Folders and documents | Seen | Phase 2 |
| | Add a space with a wizard, for private use and for organisations | Not researched | Phase 3 |
| | Simple network scan, with one review | Not researched | Phase 3, if prototype 14 passes |
| | Find devices in RouterOS data (DHCP, ARP, neighbours) | Not researched | Phase 3, if prototype 14 passes |
| | Find devices in other sources, such as directories and hypervisors | Not researched | Later, also without Claude |
| | Links between resources in different spaces | Not researched | Phase 3, for information only |
| | Stable object ids | Seen | Phase 2 |
| | Inherited settings | Check | Phase 2, always showing where a value comes from |
| | Tags, favourites, recent items | Check | Phase 3 |
| | Fuzzy search | Seen | Phase 3, in a command palette ([ADR 0020](adr/0020-main-window.md)) |
| | Ad hoc connection | Seen | Phase 3 |
| | Tabs and split view | Check | Phase 3, in tab groups ([ADR 0020](adr/0020-main-window.md)) |
| Connect | Web | Seen | Phase 3, with a separate store per resource by default |
| | Sign in with Google on web panels, with the sign-in shared within one space and never across spaces | Not researched | Phase 3, by the approach that prototype 4 selects ([ADR 0021](adr/0021-google-sign-in-and-workspace.md)) |
| | Sign out of a space's web sign-ins in one command | Not researched | Phase 3 |
| | Terminal (SSH) | Seen | Phase 3 |
| | SFTP in the terminal, with the system's `sftp` and the SSH tab's host key and login rules | Seen | Phase 3 |
| | Telnet in the terminal, with Leyline's own client: plain text, a warning before each connection, the login typed by the person | Check | Phase 3 |
| | RDP | Seen | Phase 3, embedded with FreeRDP 3 if prototype 6 passes, otherwise an external program for a person only |
| | WinBox | Check | Later, not in the manual MVP (decided on 2026-12-02) |
| | VNC in macOS Screen Sharing, outside Leyline, for a person only | Seen | Phase 3 |
| | VNC embedded in Leyline | Seen | Phase 6, after a licence check of the library |
| | Graphical file transfer | Seen | Phase 6 |
| | Jump hosts for SSH as a fallback, also in another space | Check | Phase 3, confirmed for each connection, if prototype 15 passes |
| | Jump host as the normal route | Check | Not in the first version |
| | Jump hosts for web and RDP | Check | Later, each after its own tests |
| | Route check before connecting, for any VPN and local network | Check | Phase 3 |
| | VPN peer check (WireGuard and NetBird first) | Check | Phase 3, where prototype 3 passes |
| | Simple check of the VPN and its endpoint when a route fails | Not researched | Phase 3, for each VPN where its test in prototype 3 passes |
| | Warn about overlapping VPNs and local networks, and show the path in use | Check | Phase 3 |
| | Recognise saved local networks | Check | Phase 3, where prototype 3 passes |
| | Route switching and restoring, each after confirmation (NetBird first) | Check | After its own tests |
| | RouterOS WebFig as the default view | Check | Phase 3 |
| Secrets | Credential objects | Seen | References only |
| | Personal and shared accounts, with a password, a key or both | Check | Phase 2 |
| | SSH login with an existing Kerberos ticket or SSH certificate | Check | Phase 3, each only where it passes prototype 5 |
| | Get or renew Kerberos tickets and SSH certificates | Check | Not planned yet |
| | Emergency access that is never automatic | Check | Phase 3 |
| | Login by auto, picker or manual entry | Check | Phase 3 |
| | Fill in web logins, which a person submits by default | Check | Phase 3, if prototype 4 passes |
| | Learned HTTPS logins that Leyline submits | Check | Phase 3, which waits for their tests in prototype 4 |
| | Insert the account password for `sudo` with a shortcut | Check | Phase 3 |
| | KeePass files | Seen (file type) | Phase 2, read-only |
| | Vaultwarden through `bw` | Check | Phase 2 |
| Team | Shared documents | Check | Phase 2: git, a shared folder, or a `.leyline` file for one editor at a time |
| | Single working file | Seen (file types) | Phase 2, [ADR 0015](adr/0015-single-file-workspace.md) |
| | Readable diff, conflict handling | Check | Phase 2 |
| | Server product | Not researched | Non-goal |
| Knowledge | Simple Markdown notepad, with search and links to resources | Check | Phase 3 |
| | Space overview, opened from the tree: the front page (`notes/README.md`), notes, procedures, warnings, recent history and running threads with Claude; a location's overview is narrowed to it | Not researched | Phase 3; threads with Claude appear from phase 4 |
| | Turn text from a note into an existing field | Not researched | Phase 3 |
| | Local ideas for new fields, never sent automatically | Not researched | Phase 3 |
| | Wiki, or synchronising notes with other applications | Not researched | Out of scope |
| | Procedures matched to a resource | Check | Phase 3 |
| | Current state next to a session, compared with its specification | Not researched | Phase 3 for RouterOS and Linux, then with each connector |
| | Status strip under an SSH or RouterOS session: load or CPU, memory, disk, uptime and the time of the reading | Not researched | Phase 3, without Claude; for each device type with a reviewed read or connector |
| | Change history, with proposed changes to facts | Not researched | Phase 3, proposals from readings if prototype 13 passes |
| | Warning about a problem | Not researched | Phase 3 |
| | Task drafted for approval | Not researched | Copied by hand in phase 3, sent through a connector in phase 5 |
| Automate | Scripting | Seen (AppleScript) | Phase 2, CLI with JSON output |
| | Command or key sequence tasks | Check | Not from shared data; reconsider after phase 5 |
| | Import `rjson`, CSV, `.rdp` | Seen (file types) | Phase 6 |
| | Import `rtsz` | Seen (file type) | Not planned; export to `rjson` first |
| Claude | Session scoped to a resource or space | Not found | Phase 4 |
| | Ask Claude for help from any open session, without a task: includes SSH diagnosis, and offers the session's terminal only after the user confirms that nothing confidential is visible | Not found | Phase 4 |
| | Choose how much Claude helps with SSH, in four stages, and go back or stop at any time | Not found | Stages 1 and 2 in phase 4; stages 3 and 4 in phase 5, each delegated method after its own tests |
| | See one chosen terminal, only on request and after the user confirms that nothing confidential is visible | Not found | Phase 4, if its tests in prototype 10 pass |
| | Insert a command that Claude suggests in a chosen terminal, without Enter | Not found | Phase 4, with its own tests |
| | Take over and fix, in one approved plan | Not found | Phase 5 |
| | Delegated work within limits that the user approved at the start | Not found | Phase 5 at the earliest, after prototype 2; each method only after its own tests |
| | Keep working without the user, within limits | Not found | Reads in phase 4, approved plans in phase 5 |
| | Show subscription limits, and stop safely | Not found | Phase 4, if prototype 1 passes |
| | Session isolated from the user's own Claude Code setup | Not found | Phase 4, if prototype 1 passes |
| | Read web documentation, with approved domains | Not found | Phase 4, if prototype 11 passes |
| | Web search, asked each time | Not found | Built-in WebSearch behind a hook, after prototype 1 ([ADR 0005](adr/0005-claude-code-sessions.md#web-access)) |
| | Summaries first, with measured token use | Not found | Phase 4 |
| | Connectors in one place, with readiness levels | Not found | Phase 4 |
| | Open a task from a tracker, also without Claude | Not found | Phase 4, when its connector is ready |
| | Explore a space: chosen data, starting points and scans | Not found | Phase 4, if prototype 14 passes |
| | Device reads and SSH diagnosis | Not found | Phase 4 |
| | See the open web panel, console and RDP tabs in scope, without sending every frame | Not found | Phase 4, if prototype 10 passes |
| | Local OCR of console and RDP screens, so Claude gets text instead of an image where that is enough | Not found | Phase 4 with views: macOS Vision; GNOME and KDE open ([ADR 0012](adr/0012-shared-views.md#local-text-recognition-ocr)) |
| | Suggest a tab to open | Not found | Phase 4 |
| | Leyline help in the Help menu, without Claude or a network | Check | Phase 4, also without Claude |
| | Answer questions about Leyline from Leyline help, naming the page | Not found | Phase 4 ([ADR 0006](adr/0006-gateway-and-plans.md#help-with-leyline-itself)) |
| | Navigate the app: open overviews, show resources, find procedures and notes; a connection only after the user's click | Not found | Phase 4 |
| | Draft a report about a problem in Leyline, without workspace data, approved before sending to a tracker set locally | Not found | Phase 4; copied by hand until publishing through the connector is ready |
| | Crash reports or usage data sent automatically | Not researched | Never |
| | Watch a console and resume the work | Not found | Phase 4 if prototype 10 passes, otherwise notifications |
| | Several threads, and research helpers | Not found | Phase 4 with built-in subagents; separate sessions in phase 6 |
| | Control a web panel or console in an approved plan | Not found | Phase 5 |
| | Control RDP in an approved plan | Not found | Phase 5, if its own tests in prototype 10 pass |
| | Control web panels, consoles and RDP in delegated work | Not found | After delegated work, each method after its own tests in prototype 10 |
| | Tracker comments and statuses approved before sending | Not found | Phase 5 |
| | Local work summary to copy, with the time of people and Claude kept apart | Not researched | Optional, after the first manual version |
| | Send a summary or time entry to a tracker | Not researched | Not decided; after the connector checks and a change to ADR 0019 |
| | Boards, timesheets, invoices and performance reports | Not researched | Out of scope |
| | Mail, chat, and tasks collected from many services | Not researched | Out of scope |
| | Google Workspace administration: read the directory and reports, then narrow approved writes | Not researched | After the MVP, read-only first ([ADR 0021](adr/0021-google-sign-in-and-workspace.md)) |
| | Google mail, Drive and Calendar content | Not researched | Out of scope |
| | Record a found host, with evidence and duplicate checks | Not found | Phase 4 |
| | Create its Vaultwarden item in the same review | Not found | Phase 4 |
| | Add its KeePassXC entry in the same review (database edited by hand) | Not found | Phase 4, by the method prototype 8 selects |
| | Link entries that people added to a vault by hand | Not found | Phase 4 |
| | Draft a change for a generated inventory or database | Not found | Phase 4 |
| | Approved device changes | Not found | Phase 5 |
| | Typed SSH steps, and `sudo`, in an approved plan | Not found | Phase 5; `sudo` with a password only if prototype 2 passes |
| | Passwordless `sudo` in delegated work, if the user allowed it | Not found | Phase 5, with delegated SSH changes; never with a password |
| | Change a password on a device and in its vault | Not found | Phase 6 |

## Reference scenarios

**Small:** one user, with one site or a few, such as a home lab and servers at
hosting providers, and existing infrastructure-as-code.
**Shared:** a team, several spaces whose address ranges overlap, and a shared
vault. Together they must cover:

- Hypervisors, virtual machines, a NAS, routers, switches, access points, management controllers (BMC) and container hosts.
- Web panels with a private CA, SSH, Windows hosts, and WinBox.
- Personal and shared vaults, including KeePass databases that are generated and ones that are edited by hand.
- Existing infrastructure-as-code stays the source of truth for configuration. Leyline links to it and never becomes a second place to change it. A procedure can say that the change belongs there.
- Inventory is imported or generated from what exists, not typed in twice.

**Escalation from end-user support** (decided on 2026-12-02): a person in
support handles a user's problem, such as a printer, a login or a share. When
the cause is in the infrastructure, such as DHCP, a VPN, permissions on a file
server, a domain controller or a router, the work moves to a server or network
device. There Leyline opens the right connection and shows the resource's
notes and history, and Claude can help with the diagnosis. A thread can start
from the task in the tracker, and a summary goes back to that task after a
person approves its exact content.

- Leyline is not a ticketing system or a helpdesk. It does not connect to or manage the end user's computer, and offers no remote support for end users.
- Leyline is not a device management (MDM) system either. An MDM's admin panel or server is an ordinary resource that a person opens and configures through Leyline, like any other web panel or server.
