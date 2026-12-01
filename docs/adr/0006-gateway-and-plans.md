# 0006: Gateway, plans and approval

- Status: proposed
- Date: 2026-12-01

## Context

Some MCP servers return a confirm token after a dry run. It binds a write to
its arguments, but **the model can redeem it, so it is not human consent.**

## Decision

### Channel

Claude Code starts a small stdio MCP helper that connects to the app over a
local socket, with a short-lived token for one session. **Nothing on this
channel can approve or run a plan or a change set.** Claude gets:

- search and read tools for resources, notes and procedures in scope,
- typed device reads,
- `propose_plan` and `get_plan_status` for changes on devices,
- `find_matches`, `propose_changes` and `get_change_status` for workspace and vault entries ([ADR 0009](0009-assisted-entries.md)).

Even in the whole-workspace scope, every device call names one resource and a
plan covers one space.

### Reads

- The user grants resources, tools and a time limit in the app and can revoke them. The gateway also limits arguments, rate and result size.
- Only locally reviewed tools count as reads. MCP annotations such as `readOnlyHint` never grant access.
- Linux hosts without a connector use a catalogue of reviewed reads with validated arguments, such as the state of a service. The catalogue ships with the app and is never read from a workspace. Any other SSH command needs a plan.
- Ping, DNS, URL fetches and file transfers can carry data out, so each needs its own review. Full configuration exports are off by default.

### Plans

1. Claude proposes typed actions. The gateway resolves the target, checks its state and stores the plan.
2. The approval screen is built **from the stored plan, not from Claude's text**. It shows the target, exact actions, expected difference, checks and rollback, and says so when there is no rollback. Destructive actions need a second confirmation.
3. The approval is single-use, expires quickly and is bound to a digest of:
   - the space, resource, address, port, route, target identity and account,
   - the secret reference, the binding and, where the vault provides one, the revision,
   - the connector executable, tool definitions and policy versions,
   - the ordered actions with all arguments, file hashes, starting state, checks and rollback.
4. The executor rechecks all of it, claims the plan atomically, and only then reads the secret. **Any difference cancels the approval.** Rollback runs only if it was in the approved plan or is approved as a new one.
5. A failure stops the plan. If the outcome is uncertain, the state is `unknown`. Leyline reads the device, and **never retries a write automatically**.

### Connectors

- Each connector is a separate process, limited to one space and given only the secrets it needs. Users approve its executable and tool definitions locally, and a change needs a new approval.
- For servers that use confirm tokens, an adapter hides the token field, rejects a value supplied by the model, keeps tokens out of everything Claude can see, and redeems one only after approval. Unexpected output is quarantined. A restart or an expired token needs a new plan and approval. Modes that write without a dry run are refused.
- The target design has separate plan and apply operations, with separate read and write accounts on the device where possible.
- If writes cannot be gated, the connector is read-only. If that cannot be enforced either, it is off.

### Audit

Requests, decisions and results go to a local log without raw device output.
If the record cannot be written, the write does not run. The log does not
protect against the same user. A note or a procedure change reaches the
workspace only in a change set that the user approves.
