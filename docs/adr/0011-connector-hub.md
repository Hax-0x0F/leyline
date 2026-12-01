# 0011: Connectors run in Leyline

- Status: proposed
- Date: 2026-12-01

## Context

Connector settings kept in each AI client repeat the same secrets and rules.
They also change with the account or model in use. One place should decide
which tools are available, which secrets they get and what needs approval.

## Decision

- **Leyline is the only MCP server that its Claude Code sessions load.** It runs connectors for devices and for other services behind it, as separate processes. Claude Code is one client. Another client that supports MCP can be tested later. MCP does not standardise login, images or model quality. A model available only through an API would also need its own agent loop.
- Connectors from a vendor's AI account, such as claude.ai, are not used.
- A session gets only the tools that match its scope, plus a way to find others in the same scope.
- Each connector gets only its own secrets, from a vault, and a profile for one space. Remote services use their own OAuth login or a token. Leyline keeps it in a vault or the system keychain, never in shared data.
- **For services other than devices, Leyline connects only to task trackers, and this is optional.** The user can open a task from a link or a simple list of their own tasks. Its text and comments can be a starting point for work, after the user confirms the space. Comments and status changes are drafted first, and sent only after approval. Once the connector is ready, all of this also works without Claude. Until then, the user copies the text by hand.
- **Mail, chat, calendars, and collecting or ranking tasks from many services are out of scope.** Users can do that in other tools, then paste a link or describe the work.
- Leyline does not copy or synchronise task lists. It keeps only a link to the task being worked on. Publishing follows [ADR 0006](0006-gateway-and-plans.md).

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

For services other than devices, the same levels use test accounts and cover
reading and publishing. `leyline connector check` will run shared tests for
schemas, errors, interrupted calls, confirm tokens and secrets. It does not
replace a review or tests on real systems.

A missing connector does not block work. Leyline has its own SSH and web tools,
and can add PowerShell over WinRM later.

### Order

RouterOS on a virtual router comes first. Then come a small set of task tools
(read a task and its comments, draft a comment and a status change), with
ClickUp as the first candidate. Other trackers can follow in the same way. After that: Proxmox, switches and Omada, then
Synology, iDRAC and StoneOS as needed. Before each one, check its login, rate
limits and terms.

### Outside Leyline

MCP servers stay ordinary programs that other clients can use. A client that
can reach devices directly bypasses Leyline. Connecting clients from outside
the app is not in the MVP.

## Rejected alternatives

- **Connectors in each AI client:** settings and approvals would be repeated, and change with the client.
- **Devices in Leyline, other services in the client:** Leyline could not ensure that the user approves what is published.
- **Synchronising with a client's configuration:** Leyline would depend on that client's file format.
