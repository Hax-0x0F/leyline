# 0011: Connectors run in Leyline

- Status: proposed
- Date: 2026-12-01
- Updated: 2026-12-02

## Context

Connector settings kept in each AI client repeat the same secrets and rules.
They also change with the account or model in use. One place should decide
which tools are available, which secrets they get and what needs approval.

## Decision

- **Leyline is the only MCP server that its Claude Code sessions load.** It runs connectors for devices and for other services behind it, as separate processes. Claude Code is one client. Another client that supports MCP can be tested later. MCP does not standardise login, images or model quality. A model available only through an API would also need its own agent loop.
- Connectors from a vendor's AI account, such as claude.ai, are not used.
- A session gets only the tools that match its scope, plus a way to find others in the same scope.
- Each connector gets only its own secrets, from a vault, and a profile for one space. Remote services use their own OAuth login or a token. Leyline keeps it in a vault or the system keychain, never in shared data.
- **For services other than devices, Leyline connects only to task trackers, and this is optional.** The user can open a task from a link or a simple list of their own tasks. Its text and comments can be a starting point for a thread, after the user confirms the space. Comments and status changes are drafted first, and sent only after approval. Once the connector is ready, all of this also works without Claude. Until then, the user copies the text by hand.
- **Planned exception, after the MVP: Google Workspace administration.** A read-only connector for the Admin SDK Directory and Reports APIs, then narrow approved writes, because an organisation's Google Workspace is a managed target like a device. It uses one OAuth client in each organisation's own project, a token per space and no domain-wide delegation ([ADR 0021](0021-google-sign-in-and-workspace.md#part-2-google-workspace-administration-after-the-mvp)). The content of mail, Drive and Calendar stays out of scope.
- **Mail, chat, calendars, and collecting or ranking tasks from many services are out of scope.** Users can do that in other tools, then paste a link or describe the work.
- Optional work summaries can be copied to a tracker. Sending them, or time entries, is not part of the first version ([ADR 0019](0019-work-summaries.md)).
- **Leyline's own tracker is one more tracker target.** Reports about problems in Leyline go to the tracker and project that the user set locally for them, for example the tracker of the repository they install from, after approval ([ADR 0006](0006-gateway-and-plans.md#help-with-leyline-itself)). There is no default, and shared data cannot set it.
- Leyline does not copy or synchronise task lists. It keeps only a link to the task being worked on. Publishing follows [ADR 0006](0006-gateway-and-plans.md).

### Keeping token use low

The gateway does not save tokens by itself. Large results usually cost more
than tool definitions, because Claude Code's tool search is on by default and
loads definitions only when they are needed. Low use is therefore a
requirement that gets measured. **The numbers below are starting values, and
prototype 11 sets the final ones.**

#### Tools

- A session sees only the tools for its scope. They have clear names with one prefix, and always come in the same order, so prompt caching keeps working.
- At the start, tool search loads only tool names and the server's instructions. The instructions have at most 1,500 characters and do not change during a session. They start with the words that a task would use, and hold the rules that all tools share. Prototype 1 checks that tool search works with `--restricted` and an explicit `--tools` list. If not, fewer tools are offered at the start.
- Each tool's description starts with what it is for. **Every safety warning stays with its tool**, because Claude may see only that description. A definition above 8,000 characters needs a recorded reason.
- Related **read** tools can be combined. Writes with different risks are never combined, because each needs its own rules, approval and log entries.
- The hub can shorten a connector's definitions for Claude, but never removes its safety warnings or input checks. The person reviewing a connector sees the original.

#### Results

- **A summary comes first,** with the fields that usually answer the question, names next to ids, and filters. `detail` is `summary` by default, or `full`. A list returns about 50 records, a way to get the next page, and a short hint on how to narrow it down. Claude can ask for only what changed since its last read.
- **Structured data is compact JSON without indentation, with at most 40,000 characters.** This stays below the 50,000 at which Claude Code saves a text result to a file by default. A tool can have a higher limit only if it also sets `anthropic/maxResultSizeChars`, and for a recorded reason.
- **A long result is cut between whole records,** so it stays valid. The data starts by saying that something was left out, how much was returned and how to get the rest. A note outside the data is not enough: an open, unconfirmed report says that Claude Code drops text blocks when a result also has `structuredContent` ([issue](https://github.com/anthropics/claude-code/issues/79944), read only through an earlier summary).
- **Errors start with what is wrong and how to fix it.** They have at most 4,000 characters and keep their cause. Claude Code shortens error text above about 11,000.
- **Large text, such as a log, goes to a file** for this session, and Claude gets a short description and the path. It can search the file with the file tools or Bash instead of reading all of it. Known secrets are hidden before the file is written. The file can be read only by this user, cannot be reached from another session, and is deleted at the end of the thread. Claude Code can also keep its own copies.
- **Web pages:** an index, a Markdown version or the relevant section comes first, if there is one. **Views:** text first, then a crop, and a full image only when it is needed ([ADR 0012](0012-shared-views.md)).

**Safety comes first.** The approval screen and the live view always show the
full command, target and change. Claude can always ask for more of a shortened
result, within its grant. No other model summarises results by default, because it can miss
the cause and uses tokens itself.

**Measuring:** CI checks the size of the instructions, each definition, the
whole list of tools, and results made from synthetic data. Dividing characters
by four can count too few tokens in JSON. Prototype 11 therefore records the
usage that Claude Code reports.

Claude Code facts are from the [MCP page](https://code.claude.com/docs/en/mcp.md),
checked 2026-12-01, except the open issue above. The page also says that Claude
Code warns about an MCP result above 10,000 tokens, and that
`MAX_MCP_OUTPUT_TOKENS` sets the maximum. Earlier measurements of other MCP
servers helped to choose the starting values, but are not a test of Leyline.

### Adding a connector

The user selects a Claude Code configuration file, at user or project scope,
or adds a connector by hand. Leyline lists the servers it finds **without
showing secret values**. The user chooses which to import, reviews the
executable, arguments and tools, and links secrets from a vault. Leyline does
not copy secret values, change the source file or watch it afterwards. A shared
workspace can only name a connector ([ADR 0003](0003-workspace-data.md)).

### Readiness

Readiness is set **locally, per tool and connector version**. A new or changed
version starts at level 0.

| Level | Allows | Needs |
|---|---|---|
| 0. Off | nothing | the default |
| 1. Lab reads | reads from lab targets | a review of the tool; no access to other connectors' secrets |
| 2. Reads | reads from real targets, under a grant | a test on that type and version of system |
| 3. Lab writes | approved changes on lab targets | no bypass of approval and no repeated write |
| 4. Writes | approved changes on real targets | rollback tests, or a documented reason why there is no rollback, and the user's explicit decision |

"Approved changes" means a plan, or delegated work that names the connector
([ADR 0006](0006-gateway-and-plans.md)). A tool's level does not turn on
delegated changes by itself: they also need prototype 2 and the delegation
tests in prototype 11 to pass.

For services other than devices, the same levels use test accounts and cover
reading and publishing. A delegation never covers publishing. `leyline connector check` will run shared tests for
schemas, errors, interrupted calls, confirm tokens and secrets. It does not
replace a review or tests on real systems.

A missing connector does not block work. Leyline has its own SSH and web tools,
and can add PowerShell over WinRM later.

### Order

RouterOS on a virtual router comes first. Then come a small set of task tools
(read a task and its comments, draft a comment and a status change), with
ClickUp as the first candidate. Other trackers can follow in the same way. After that: Proxmox, switches and Omada, then
Synology, iDRAC and StoneOS as needed. Before each one, check its login, rate
limits and terms. Google Workspace administration comes after the MVP, read-only
first ([ADR 0021](0021-google-sign-in-and-workspace.md)).

An idea for later only: a Windows connector (MCP) that could reduce the use of RDP. It is not designed, and it is separate from PowerShell over WinRM unless a later decision joins them.

### Outside Leyline

MCP servers stay ordinary programs that other clients can use. A client that
can reach devices directly bypasses Leyline. Connecting clients from outside
the app is not in the MVP.

## Rejected alternatives

- **Connectors in each AI client:** settings and approvals would be repeated, and change with the client.
- **Devices in Leyline, other services in the client:** Leyline could not ensure that the user approves what is published.
- **Synchronising with a client's configuration:** Leyline would depend on that client's file format.

## What acceptance waits for

- **Prototypes that gate acceptance:** [prototype 11](../prototypes/6-to-11.md#11-connector-hub-gates-adr-0011). It sets the final numbers for tool definitions and results, and the token limits are chosen before the test. It also tests imports, changed connectors, readiness levels, the web tools, the size of results and task services with a test workspace. [Prototype 1](../prototypes.md#1-claude-code-session-gates-phase-4) checks that tool search works with `--restricted` and an explicit `--tools` list. If it does not, fewer tools are offered at the start.
- **Parts that stay off until their own tests pass:**
  - delegated connector changes: prototype 2 and the delegation tests in prototype 11, as separate tests. A failure keeps only them off,
  - each connector: its readiness level, locally, starting at level 0,
  - the task tracker connector: its login, limits and terms are checked first,
  - Google Workspace administration: after the MVP, with a test organisation ([ADR 0021](0021-google-sign-in-and-workspace.md)).
- **Questions for a maintainer:** none. The task tracker connector was decided on 2026-12-04: for each tracker, the vendor's official server, after its login, limits and terms are checked. A small separate connector is written only for a tracker whose official server fails those checks.
- **Other ADRs:** it depends on [ADR 0005](0005-claude-code-sessions.md) (proposed) for the sessions that load only the gateway, and on [ADR 0006](0006-gateway-and-plans.md) (proposed) for approval, plans and delegation. It points to [ADR 0012](0012-shared-views.md) for views, [ADR 0019](0019-work-summaries.md) for work summaries and [ADR 0021](0021-google-sign-in-and-workspace.md) for the planned exception. ADRs 0019 and 0021 are accepted, except that Part 2 of ADR 0021 (Google Workspace administration) still needs its own decision. ADRs 0005, 0006 and 0012 are proposed.
- **Ready now?** No. It waits for prototype 11.
