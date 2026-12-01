# 0005: Claude Code sessions with a sandboxed Bash

- Status: proposed
- Date: 2026-12-01

## Context

Users should be able to open Claude Code with one click and the app's context,
on their own subscription and without a separate API key. These sessions
include Bash in a sandbox from the start. Bash is what makes a bypass of
Leyline possible.

Claude Code facts were checked on 2026-12-01 against local help (2.1.333) and
the [documentation](https://code.claude.com/docs/en/sandboxing.md), some of it
read only as summaries. No session has been run. **Prototype 1 decides whether
this ADR can be accepted.**

## Decision

### Start

- The button opens the user's own installed, unmodified, interactive `claude` in the app's terminal. Leyline never handles the login, and does not use `--bare` (which ignores subscription login) or `apiKeyHelper`.
- Some credentials, such as `ANTHROPIC_API_KEY`, come before the subscription. Leyline warns when it detects one in the environment but does not remove it.
- The scope is a resource, a space or the whole workspace. Each has a permanent session directory **outside any git repository**, so each gets its own history and memory. `--continue` and `--resume` work per scope. The user's global `CLAUDE.md` still loads.
- A short generated brief describes the scope. Current resources, notes and procedures come from the gateway.
- Workspace files are added through `permissions.additionalDirectories`, **not `--add-dir`**: the flag also loads skills, commands, agents and plug-in settings from that directory. A space scope gets that space and the shared procedures. **These files are read-only in the session.** Claude changes them only through change sets ([ADR 0009](0009-assisted-entries.md)), so nothing skips the review.
- `--mcp-config` with `--strict-mcp-config` loads only the gateway. The documentation does not say whether this excludes claude.ai connectors. A deployed `managed-mcp.json` makes Claude Code exit, and Leyline explains why.
- All settings are passed with `--settings`. Leyline never edits the user's configuration.

### Sandbox

| Setting | Value | Reason |
|---|---|---|
| `sandbox.enabled` | `true` | Off by default |
| `sandbox.failIfUnavailable` | `true` | Otherwise commands run without a sandbox |
| `sandbox.allowUnsandboxedCommands` | `false` | Removes the retry outside the sandbox |
| `sandbox.autoAllowBashIfSandboxed` | `false` | Does not let the sandbox setting approve Bash by itself; the permission mode and the user's own rules still apply |
| `sandbox.network.strictAllowlist` | `true` | Refuses other hosts instead of asking |
| `sandbox.network.allowedDomains` | empty | Bash needs no network by default |
| `sandbox.network.allowAllUnixSockets` | `false` | Blocks agent and container sockets where the platform enforces it |
| `sandbox.allowAppleEvents` | `false` | Apple Events would remove code-execution isolation |
| `sandbox.enableWeakerNestedSandbox`, `sandbox.allowNestedUserNamespaces` | `false` | Keeps the strict Linux sandbox |
| `sandbox.filesystem.disabled` | `false` | Keeps file isolation on |
| `sandbox.filesystem.denyRead` | the home directory and secret locations | By default commands can read most files, including `~/.ssh` |
| `sandbox.filesystem.allowRead` | the session directory and the scoped files | The narrower path wins |
| `sandbox.filesystem.denyWrite` | the workspace | Added directories are writable by default |
| `sandbox.credentials.envVars` | deny known secret variables | There is no built-in list |

Leyline also removes `BW_SESSION`, `SSH_AUTH_SOCK` and all `HERDR_*` variables
from the session's environment. Removing the variables is not enough: **through
herdr's socket, a sandboxed command could type into a pane that has no
sandbox.** The same applies to other terminal multiplexers and to SSH control
sockets, so the sandbox must block their socket paths. `permissions.deny` covers the same secret locations for the
built-in file tools, and denies all edits to the workspace. On Linux
the sandbox needs `bubblewrap` and `socat`. Its seccomp filter, which blocks
Unix sockets, is optional in Claude Code and **required by Leyline**.

### Known gap: lists merge

Claude Code **combines lists** from every settings source. A user's own
`excludedCommands` run **outside the sandbox**, and their `allowRead`, `allowWrite`,
`allowedDomains`, `allowUnixSockets` or `allowMachLookup` entries may reopen a
path that this session closes. No setting that clears these lists was found
outside managed settings. Therefore:

1. Before starting, Leyline checks the settings sources it can read, shows any entry that widens the sandbox and **refuses to start a gateway session** until it is removed. It never edits it. Managed settings must be checked too.
2. If a source cannot be checked, the session does not start.
3. `--setting-sources` could leave out the user's settings. It is the first fallback to test, at the cost of the user's own hooks and preferences.
4. Settings can change while a session runs. Prototype 1 must show whether Claude Code reloads them, and how Leyline can stop the gateway session if it does.

Hooks, local MCP servers, plug-in monitors, LSP servers and the status line run
outside the sandbox. Leyline's own MCP helper is one of them, and holds no
secrets.

### If prototype 1 fails

Gateway sessions start **without any shell tool**, using an explicit `--tools`
list, after that configuration passes the same tests. If it also fails,
phases 4 and 5 stop.

## Outside Leyline

The user's normal Claude Code keeps working and is not restricted. These
protections do not cover it.

## Terms

Each person installs Claude Code and signs in with their own account. The
[legal page](https://code.claude.com/docs/en/legal-and-compliance) allows a
user to sign in to the unmodified binary with their subscription. It also sets
conditions for "running Claude Code in your products or services", and does
not say whether a launch button counts. Maintainers must clarify this with Anthropic before the feature is released.
Users must check that their plan and its data settings allow their use. This
is not legal advice. Later use of `claude -p` needs its own check.

## Rejected alternatives

- **Own agent loop:** needs API access and more work.
- **`claude -p` as the main interface:** we would have to rebuild the chat, and it skips the workspace trust dialog. Reconsider it later for small jobs without device access.
- **ACP or the Agent SDK:** ACP permission requests are advisory, and the SDK has its own authentication limits.
- **Unsandboxed Bash:** Leyline could not promise that writes are approved.
