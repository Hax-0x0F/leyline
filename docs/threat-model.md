# Threat model

Scope: what Leyline protects, what it does not, and which control does it.
Ordinary data in a session's scope, such as addresses and notes, can reach
Claude. Users who cannot allow this should not use the Claude features. The priorities are **leaked secrets** and **costly mistakes**.

| Threat | Control | Kind |
|---|---|---|
| A pulled change sends a password to another host | Local binding of each secret to its target; any change asks again ([0004](adr/0004-secrets.md)) | Enforced by the core |
| A shared user name is used with someone's personal password, or Leyline switches to another account | Logins are used as a whole; local choices; no automatic switch ([0004](adr/0004-secrets.md)) | Enforced by the core |
| Repeated login attempts lock an account | One attempt with one login, then the picker ([0004](adr/0004-secrets.md)) | Enforced for automatic logins; **a person, the server's own rules or another program can still lock it** |
| A Kerberos ticket is forwarded, or the wrong principal, key or certificate is used | One chosen method and identity; delegation off; the host key check stays ([0004](adr/0004-secrets.md)) | To be proved by prototype 5; until then the method is off |
| Kerberos traffic for a service ticket goes to a KDC on another network | The system's Kerberos configuration chooses the KDC | **Not covered by the target's route check** |
| Claude's Bash uses a Kerberos ticket or an SSH certificate | Variables removed, caches and keys blocked ([0005](adr/0005-claude-code-sessions.md)) | **Depends on Claude Code; prototype 1 must pass** |
| Emergency access is used routinely, or shared data removes its mark | Never automatic, confirmed each time, and the mark is remembered locally ([0004](adr/0004-secrets.md)) | Enforced by the core for marked logins; **not for other vault items, typed passwords, other programs or a computer that never saw the mark** |
| A fake `sudo` prompt, or another host or account inside the session, gets the password | Only the user inserts it, without Enter; the original target and account are shown ([0004](adr/0004-secrets.md)) | **The user's decision: Leyline cannot know which program reads it** |
| Earlier diagnosis replaces `sudo` on an account and takes the password later | Recognised changes refused; a warning, the command history and separate consent ([0006](adr/0006-gateway-and-plans.md)) | **Best effort: Leyline cannot detect every change, and typing the password does not help** |
| A password for `sudo` in a plan reaches the wrong program | Not sent until prototype 2 passes ([0006](adr/0006-gateway-and-plans.md)) | Enforced by the core; **a compromised server or account can still take it** |
| Two devices share an IP address | Stable ids, route and identity checks, separate web stores; refuse when unsure ([0008](adr/0008-sessions-and-routes.md)) | Enforced by the core |
| A pulled change runs code | No command fields; git hooks and filters off; connectors approved locally ([0003](adr/0003-workspace-data.md)) | Enforced by the core |
| Claude makes a typed change or publishes without consent | Claude can only propose; approval and the executor are not on its channel ([0006](adr/0006-gateway-and-plans.md)) | Enforced by the core |
| An SSH diagnosis command changes something | Instructions, the auto mode classifier, live output, Stop, a log ([0006](adr/0006-gateway-and-plans.md)) | **Not enforced: Leyline cannot tell whether a command only reads** |
| Claude uses `sudo` without an approved plan | No password in diagnosis; recognised commands are refused ([0006](adr/0006-gateway-and-plans.md)) | No password is enforced by the core; **with `NOPASSWD`, only the server can prevent it** |
| A click or key in an approved web or console step does something else | Limits on resource, session and time; frame checks; take-over; a check after each action ([0012](adr/0012-shared-views.md)) | **Scope is enforced; the effect is not** |
| A secret on screen reaches Claude, or stays in saved session data | A visible marker, a pause shortcut, resized images ([0012](adr/0012-shared-views.md)) | **The user's responsibility; images are not masked** |
| A destructive click is not recognised | The plan names such actions, Claude stops and a person does them ([0012](adr/0012-shared-views.md)) | **Best effort: Claude can miss one, and Leyline cannot reliably detect it** |
| RDP control affects other programs, or Claude acts on an administrator prompt | An approved plan for one tab, redirection off, a warning; a person handles prompts ([0012](adr/0012-shared-views.md)) | The session and redirection are enforced by the core, once prototype 10 passes; **the effect and recognising prompts are not** |
| Claude works for too long without the user, or no answer is taken as consent | Limits on time and grants; approval only in the native UI ([0006](adr/0006-gateway-and-plans.md)) | Enforced by the core; **diagnosis and approved plans can still cause harm before the user returns** |
| The subscription limit runs out during interactive control | A warning, and a stop before the next action ([0005](adr/0005-claude-code-sessions.md)) | **Only if Claude Code reports current limits; a wrong or old value can still be missed** |
| A secret or private detail is saved in a note | A check before each save, and the place of saving is shown ([0018](adr/0018-notes.md)) | **Best effort: anyone with access, and old copies, can keep it** |
| Work summaries are used to monitor people, or a wrong time is recorded | Off by default, local, without content; a person edits each one and nothing is sent automatically ([0019](adr/0019-work-summaries.md)) | Limits are enforced by the core; **the time is only a suggestion, and what people copy elsewhere is outside Leyline** |
| Automatic waking uses an expired grant, or runs too often | Limits on time and count; grants are rechecked ([0012](adr/0012-shared-views.md)) | Enforced by the core; prototype 10 must pass |
| Traffic takes another VPN peer or local network to a site with the same addresses | Checks of the system route, overlaps, and the required peer or saved network, then a device identity check ([0008](adr/0008-sessions-and-routes.md)) | Checked before connecting, but **the check does not tie the connection to that route or peer, and either can change afterwards**. WinBox has no identity check |
| A required VPN peer cannot be read | Consent for each connection, and only for a device whose identity was already confirmed; no plans ([0008](adr/0008-sessions-and-routes.md)) | Enforced by the core; **the peer stays unknown** |
| A forged or similar local network is taken for a saved one | Several features together; a saved network never counts as device identity ([0008](adr/0008-sessions-and-routes.md)) | **Helps to avoid mistakes; all of the features can be forged** |
| A process that reads WireGuard peers also gets the private key | A small, separate helper that never returns private or preshared keys ([0008](adr/0008-sessions-and-routes.md)) | To be decided by prototype 3; **a compromised helper can read the key** |
| Switching routes cuts off other networks, or cannot be undone | Exact changes, asked every time, also when restoring; never a command that replaces the whole selection ([0008](adr/0008-sessions-and-routes.md)) | Consent is enforced by the core; **other programs can be cut off, and an exact restore may not be possible** |
| The check of a failed VPN misleads the user, or sends packets to the wrong place | Findings are kept apart from the likely cause; the endpoint comes only from local VPN state, with a few pings and no login; the result never allows a connection ([0008](adr/0008-sessions-and-routes.md)) | The limits are enforced by the core; **the cause is only a suggestion, and local VPN state or DNS can be wrong** |
| A jump host reads or changes traffic, or leads to another device with the same address | Separate checks of both hosts, SSH encrypted from end to end, no forwarding of agents or tickets ([0008](adr/0008-sessions-and-routes.md)) | Enforced by the core, once prototype 15 passes; **the path beyond the jump host is not checked, and it can read and change plain HTTP** |
| Another local user or program uses a tunnel through a jump host | Protected tunnels for each resource ([0008](adr/0008-sessions-and-routes.md)) | To be proved by prototype 15; until then, only SSH |
| A scan reaches the wrong network or disturbs devices | Limits, exclusions, a confirmed route that is checked again, gentle profiles and Stop ([0017](adr/0017-adding-and-exploring-spaces.md)) | Limits are enforced by the core, once prototype 14 passes; **a late route change can be missed, sent packets cannot be taken back, and Leyline cannot check that the person responsible for the network agrees** |
| A found device gets a login that was not meant for it | No access by default, no guessing; passwords confirmed for each device; one attempt ([0017](adr/0017-adding-and-exploring-spaces.md)) | Enforced by the core; **a person can still confirm the wrong device** |
| Files or tasks that the user chose give secrets or personal data to Claude | A local search for secrets, and parts held back ([0017](adr/0017-adding-and-exploring-spaces.md)) | **Best effort; the user decides what may be shared** |
| A page sends a filled-in password somewhere else | Route, identity, origin and binding checks before filling; no filling of other origins' frames; a person submits, except for a learned HTTPS login that the user turned on ([0004](adr/0004-secrets.md)) | Checks are enforced by the core; **the page can read and send the password as soon as it is filled in** |
| A plain HTTP password reaches another device with the same address | Auto only through a confirmed VPN peer, after consent; otherwise a choice for each connection ([0004](adr/0004-secrets.md)) | Conditions are enforced by the core; **the device is not identified, and HTTP is not encrypted beyond the VPN** |
| A changed shared fingerprint or peer points to an attacker | Expected values never grant trust; each user confirms a change locally | Enforced by the core; the person can still be misled |
| A connector changes after its review | Local approval of the executable and tool definitions; a new version is off ([0011](adr/0011-connector-hub.md)) | Enforced by the core |
| A harmful `.leyline` file uses too many resources or names files outside the archive | Limits and full checks, without extracting to disk ([0015](adr/0015-single-file-workspace.md)) | Enforced by the core; prototype 12 must pass |
| Another program changes a `.leyline` file during a save | A hash check, backup, exchange and comparison by object | **Detects many conflicts; cannot prevent every loss** |
| Data or private connector code is added to the application repository | Separate repositories, checks and review ([0013](adr/0013-repository-boundaries.md)) | Checks and review; not a guarantee |
| Claude changes shared data without review | Change sets only ([0009](adr/0009-assisted-entries.md)); direct edits are blocked by the sandbox and deny rules | Change sets enforced by the core; **direct edits depend on Claude Code and prototype 1** |
| A false or misleading find becomes a trusted entry | Status `discovered`, evidence, matching within the space, review; no automatic secret use | Review enforced by the core; the person can still be misled |
| A new secret is stored in the wrong collection | Local mapping, shown in the review | Enforced by the core, within the user's vault permissions |
| A vault timeout creates a duplicate item | Operation id and lookup; never an automatic second create | Enforced by the core |
| The plan changes after approval, or is replayed | Single-use approval bound to a digest, short expiry, recheck | Enforced by the core |
| A lost connection causes a second write | State `unknown`, then a read; never an automatic retry | Enforced by the core |
| The user's own settings, hooks, plug-ins, skills or MCP servers weaken a session | An isolated session with only Leyline's settings and gateway ([0005](adr/0005-claude-code-sessions.md)) | **Depends on Claude Code; prototype 1 must pass. Managed settings still apply, and this is not isolation by the operating system** |
| Managed settings or Leyline's own file weaken a running session | Access is cut off and no further step starts ([0005](adr/0005-claude-code-sessions.md)) | **Claude may have used the weaker protection before it was noticed, and Bash can still run until the session closes** |
| A web tool reaches a device or a service on this computer | No connections to non-public addresses, checked for each connection and redirect ([0005](adr/0005-claude-code-sessions.md)) | Enforced by the core; prototype 11 must pass |
| A web address or search query gives away data | Approved domains, questions with the full address or query, and a search for known secrets ([0005](adr/0005-claude-code-sessions.md)) | **Best effort: an approved domain can also get data** |
| A shortened result or definition hides something important | Whole records, a note inside the data, a way to get the rest, and warnings kept with each tool ([0011](adr/0011-connector-hub.md)) | Limits are enforced by the core; prototype 11 must pass. **Claude can still miss something** |
| Large results stay on disk | Known secrets hidden, private files, deleted at the end of the work ([0011](adr/0011-connector-hub.md)) | **Best effort: unknown secrets can remain, and Claude Code can keep copies** |
| Claude bypasses Leyline through Bash | Claude Code's sandbox, configured per session ([0005](adr/0005-claude-code-sessions.md)) | **Depends on Claude Code; prototype 1 must pass** |
| A wrong or forged reading becomes a fact | Route, identity and serial checks, two matching reads, a person's approval, a history event and undo ([0016](adr/0016-current-state-and-history.md)) | Checks and approval are enforced by the core; **the person can still approve a wrong reading** |
| A mistake on a device becomes the intended state | `facts` and `intended` are separate; readings never change `intended` | Enforced by the core |
| A false alarm or text from a device reaches others as a task | Thresholds over time, a search for duplicates, approval of the exact text | Approval is enforced by the core; the person can still be misled |
| History shows details about infrastructure to everyone with access | Selected fields only; readings such as CPU stay local | **Depends on workspace access; old copies keep the history** |
| Claude leaves the sandbox through a herdr, tmux or SSH control socket | Sockets blocked by the sandbox; variables removed ([0005](adr/0005-claude-code-sessions.md)) | **Depends on Claude Code; prototype 1 must pass** |
| Claude reads secret files with its built-in tools | Deny rules | **Claude Code setting, not OS isolation** |
| Instructions hidden in device output, notes or web pages | Treated as data; every write still needs approval | Limits harm, does not prevent it |
| A secret appears in device output | Selected fields only, no full configuration exports by default, known values redacted, also in some encoded forms | **Best effort** |
| A connector or RDP parser is compromised | Separate processes without vault access | To be proved by prototype 6 |

## Not protected against

- A malicious program running as the same user.
- Claude Code started outside Leyline, or with its sandbox off. If it has SSH keys, `bw` or other MCP servers, it can bypass Leyline.
- Managed hooks and plug-ins, which can run outside the sandbox. They must be trusted.
- Commands that a person types after `!`. They normally run outside the sandbox, and Claude can see their output.
- A password pasted into the conversation. It is already in the transcript and must be changed.
- A person who approves a wrong plan or change set. One local approval is not two-person control.
- A workspace reader who keeps a clone after losing access.
- Tampering with the local audit log by the same user.
- A small race between the last check and a write, on devices without a lock or conditional write. The approval screen says so.
