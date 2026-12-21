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
- The scope is a resource, a space or the whole workspace. Each has a permanent session directory **outside any git repository**, so each gets its own history and memory. `--continue` and `--resume` work per scope. The user's global `CLAUDE.md` and the memory of other projects should not load (see below).
- A short generated brief describes the scope. Current resources, notes and procedures come from the gateway.
- Workspace files are added through `permissions.additionalDirectories`, **not `--add-dir`**: the flag also loads skills, commands, agents and plug-in settings from that directory. A space scope gets that space and the shared procedures. **These files are read-only in the session.** Claude changes them only through change sets ([ADR 0009](0009-assisted-entries.md)), so nothing skips the review.
- `--mcp-config` with `--strict-mcp-config` loads only the gateway. The documentation does not say whether this excludes claude.ai connectors. A deployed `managed-mcp.json` makes Claude Code exit, and Leyline explains why.
- `disableClaudeAiConnectors` is also set, after prototype 1 confirms what it does. Connectors from a claude.ai account are not used ([ADR 0011](0011-connector-hub.md)).
- A new session uses whichever account Claude Code is signed in to. Leyline never stores, selects or switches accounts, including after a limit is reached. Workspaces, connectors and grants belong to Leyline, not the account. Prototype 1 checks what an account change does to open and resumed sessions.
- All settings are passed with `--settings`. Leyline never edits the user's configuration.

### Isolated session

**A session uses only Leyline's settings and gateway, not the user's own
Claude Code setup.** The user's settings, and the hooks, plug-ins, skills and
MCP servers from their setup, must not load. Claude Code outside Leyline is not
changed. Settings that an organisation manages still apply.

- It starts with `--restricted` (from 2.1.248), Leyline's `--settings`, the MCP options above and `--disable-slash-commands`. An explicit `--tools` list names every built-in tool. It includes Bash, which `--restricted` removes unless it is named. It includes WebSearch, behind Leyline's hook ([Web access](#web-access)), and leaves out WebFetch. Prototype 1 decides the exact list, including the tools for subagents and for finding MCP tools.
- The [CLI reference](https://code.claude.com/docs/en/cli-reference.md) (checked 2026-12-01) says that `--restricted` loads only managed settings and `--settings`, keeps the built-in file tools in the working directories and some of Claude Code's own files, and refuses `bypassPermissions`. It describes a mode "for evaluation harnesses". **Interactive use with a subscription, resuming and subagents are not confirmed.**
- `--disable-slash-commands` is documented as turning off all skills and commands. Prototype 1 checks whether the built-in commands that people need still work, such as those for login and status. If they do not, skills need to be turned off in another way.
- **The documentation read does not say whether `--restricted` loads the user's `CLAUDE.md` or memory.** `claudeMdExcludes` can leave out `CLAUDE.md` files, except managed ones. If prototype 1 cannot keep the global file and the memory of other projects out, this needs a new decision. Each scope should still have its own history and memory.
- **SSH and device access always go through Leyline.** Local Bash is for work such as processing files and data, and has no network.

**This is not isolation by the operating system.** Claude Code itself still
runs as the user, needs their login, and has the user's rights. Its own
settings enforce these limits. The sandbox covers only the commands that
Claude runs.

- **Commands that a person types after `!`** normally run outside the sandbox, and Claude can see their output. They are the user's responsibility. There are two documented exceptions: background sessions in strict sandbox mode, and Linux sessions with `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB`, where every command is sandboxed ([sandboxing](https://code.claude.com/docs/en/sandboxing.md), checked 2026-12-01). Leyline uses that variable on Linux only if prototype 1 shows that it works and breaks nothing. The pages read describe no such setting for a normal macOS session.
- **Managed hooks and plug-ins** can also run outside the sandbox. Leyline shows those that it finds, but cannot promise that they are safe.

### Subscription limits

Leyline shows how much of the 5-hour and 7-day limits is used, and when each
one resets. **It never reads the login.** Claude Code passes these values
(`rate_limits`) to its status line command
([status line](https://code.claude.com/docs/en/statusline.md), checked
2026-12-02). Running this command uses no tokens.

- The status line set by Leyline runs a small helper, which passes on only these values. Like any status line, it runs outside the sandbox. It also needs the workspace to be trusted. Prototype 1 checks that it works with `--restricted`, after an account change and on different plans.
- The limits belong to the account that the session uses, so work outside Leyline can also use them. Each value shows its age. **If it is missing or old, Leyline says so, and the automatic stop does not work.** Leyline never guesses a value.
- Leyline warns at 80%. At 95%, **work without the user and delegated work** start no new part or action, and control of a panel, console or RDP stops before the next action. Delegated work stops in this way also when the user is there. Stopping can leave a change half done. Leyline shows what is left and when the limit resets. Otherwise, when the user is working with Claude, it only warns. The limits can be changed locally.
- Approved typed steps do not need Claude, so they can finish. Interactive steps and delegated work need it. The approval screen warns if a limit is close, and says when the automatic stop does not work.

### Web access

Built-in WebFetch is off. Leyline has its own read-only tool for pages, and gates the built-in WebSearch:

- **Pages:** Claude can read documentation domains that the user approved on their own computer, without asking. For any other page, or a redirect to a domain that is not approved, Leyline shows the full address and asks. Workspace data cannot approve a domain.
- **Searches** (decided on 2026-12-04): the built-in WebSearch, which runs on Anthropic's search backend and returns titles and addresses only, so it never reaches the user's networks. A `PreToolUse` hook in Leyline's settings sends each query to Leyline, which shows it in the native UI, looks for known secrets in it and asks each time. Without an answer nothing is searched. WebSearch is not available on Amazon Bedrock, and prototype 1 may show that the hook does not work. In those cases the person can set their own search service in local settings: a SearXNG instance, or an API with a key in a vault. Without one there are no searches. WebSearch is in the subscription, API and Google Cloud lists, not Bedrock's; the API charges per search ([tools reference](https://code.claude.com/docs/en/tools-reference.md), [feature availability](https://code.claude.com/docs/en/feature-availability.md), [hooks](https://code.claude.com/docs/en/hooks.md), checked on 2026-12-04).
- **An address or query can give away data, also to an approved domain.** Leyline looks for known secrets in them, but this is best effort. Page content is data, never instructions.
- The tools use HTTPS and only read. They send no cookies, login, client certificate or data from Claude other than the address or query. Size, time and the number of redirects are limited.
- **They never connect to loopback, private, shared (RFC 6598), link-local, multicast or other non-public addresses, in IPv4 or IPv6, also if the user agrees.** Leyline checks the address that it connects to, for each redirect as well. A public name cannot hide a private address. A proxy must not get around this check. Otherwise, hidden instructions could make Leyline open a router's panel without a grant, a route check or approval. Even a simple request can change something on a badly protected device.
- This limits only these tools. Devices, web panels and internal documentation are resources, with their usual rules. A user can show internal documentation to Claude in a web tab ([ADR 0012](0012-shared-views.md)).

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
| `sandbox.network.allowLocalBinding`, `sandbox.enableWeakerNetworkIsolation` (macOS) | `false` | Keeps the strict network isolation |
| `permissions.blockReadsOutsideWorkingDirectories`, `permissions.blockWritesOutsideWorkingDirectories` | `true` | Also limits the built-in file tools, because deny rules cannot cover the whole home directory |

Leyline also removes `BW_SESSION`, `SSH_AUTH_SOCK`, `KRB5CCNAME` and all
`HERDR_*` variables from the session's environment. Removing the variables is not enough: **through
herdr's socket, a sandboxed command could type into a pane that has no
sandbox.** The same applies to other terminal multiplexers and to SSH control
sockets, so the sandbox must block their socket paths. **It must also block
Kerberos ticket caches and SSH certificates with their private keys.** A cache
can be a file or directory outside the home directory, a kernel keyring, or a
system service such as KCM or the macOS cache. File rules alone do not cover
all of these. If prototype 1 shows that a command can use a ticket, a Claude
session with a shell does not start while that cache can be reached.
`permissions.deny` covers the same secret locations for the
built-in file tools, and denies all edits to the workspace. On Linux
the sandbox needs `bubblewrap` and `socat`. Its seccomp filter, which blocks
Unix sockets, is optional in Claude Code and **required by Leyline**.

### SSH and the auto mode classifier

Bash in the sandbox has no network by default. SSH diagnosis uses a gateway
tool whose call shows the target and the full command
([ADR 0006](0006-gateway-and-plans.md)). Documentation says that actions
matching an `allow` rule are decided before the classifier. **Leyline therefore
adds no `allow` rule for this tool**, and does not offer it when any rule that
it can find would allow it, including a rule for the whole server. It does not
offer the tool in a permission mode that skips the classifier, unless a person
must approve each call. Prototype 1 must show that the classifier sees the
tool's arguments, and what happens when the permission mode changes during a
session. **The tools for delegated SSH commands and connector changes follow
the same rules** ([ADR 0006](0006-gateway-and-plans.md)). The classifier can
judge a call, but it is never a guarantee.

### Settings that still apply

Claude Code **combines lists** from every settings source that it loads. In a
normal session, the user's own `excludedCommands`, `allowRead`, `allowWrite`,
`allowedDomains`, `allowUnixSockets` or `allowMachLookup` entries could open a
path that Leyline closes. **An isolated session should not load them**, and
prototype 1 must prove this for each list. Managed settings always apply, and
Leyline cannot replace them.

1. Before starting, Leyline checks its own files, the start environment and the managed settings. If they weaken a protection, **the gateway session does not start**, and Leyline shows why. This includes bringing back removed variables such as `SSH_AUTH_SOCK` or `KRB5CCNAME`. Leyline never edits managed settings.
2. If a managed source applies but cannot be checked, the session does not start. Prototype 1 decides how to find sources that are not files, such as MDM and server settings.
3. **On Linux, the session starts with Bash only if Leyline has confirmed that the seccomp filter works.** Claude Code itself starts without it.
4. Bash must not be able to connect to Claude Code's own messaging socket or use its token. If it can, the session has no Bash.
5. Settings can reload during a session. If Leyline finds that managed settings, or its own file, now weaken a protection, it **cuts off the session's access to devices, gateway data, views and plans at once, and ends its delegations**. It shows the change and offers to close the session. A step that is already running may finish, but no further step or action starts. Until the session is closed, Bash may still run with the weaker protection. Claude may also have used it before Leyline noticed. Work continues only in a new session that has been checked.

Leyline's own MCP helper runs outside the sandbox and holds no secrets.

### If prototype 1 fails

1. **If only Bash fails,** the isolated session runs without it, after that configuration passes the same tests.
2. **If the isolation itself fails,** no session gets access to the gateway until there is a new decision. Phases 4 and 5 wait. Leyline does not fall back to the user's own setup.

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

- **Sessions with the user's own setup:** more settings can weaken the protection, and each user's session would behave differently.
- **A separate `CLAUDE_CONFIG_DIR`:** it needs a second login, stores another credential, and does not isolate the rest of the account.
- **Own agent loop:** rejected here at first, because it needs API access and more work. Since 2026-12-21 it exists next to these sessions ([ADR 0034](0034-own-agent-loop-over-an-api.md)).
- **`claude -p` as the main interface:** we would have to rebuild the chat, and it skips the workspace trust dialog. Reconsider it later for small jobs without device access.
- **ACP or the Agent SDK:** ACP permission requests are advisory, and the SDK has its own authentication limits.
- **Unsandboxed Bash:** Leyline could not promise that writes are approved, or that they stay within a delegation.

## What acceptance waits for

- **Prototypes that gate acceptance:** [prototype 1](../prototypes.md#1-claude-code-session-gates-phase-4) decides whether this ADR can be accepted. **No session has been run**, and the test kit has not yet been used in a Claude Code session. Prototype 1 must check every rule above, and these open findings:
  - whether `--restricted` works in an interactive session with a subscription, with the gateway, resuming, subagents, the auto mode classifier and tool search,
  - whether it keeps out the user's `CLAUDE.md`, other projects' memory, `Edit` and `WebFetch` rules, and proxy and TLS termination settings,
  - whether an `env` block or another source can bring back removed variables,
  - how to find managed settings that are not files, and how quickly a change is noticed,
  - whether the status line reports subscription limits in an isolated session, and how old the values can be,
  - how to confirm the seccomp filter, and what `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB` changes,
  - whether a `PreToolUse` hook from Leyline's `--settings` file gates WebSearch, sees its `query` and domain lists, and that no search runs without its answer.
- **Parts that stay off until their own tests pass:** none. The ADR says what happens if prototype 1 fails ([above](#if-prototype-1-fails)).
- **Questions for a maintainer:**
  Questions 1 and 2 were answered on 2026-12-04: no replacement is chosen in advance. If prototype 1 fails either way, a new decision follows from what exactly failed, and until then the rules above hold (no gateway for any session, phases 4 and 5 wait, no fallback to the user's own setup).
  1. If prototype 1 cannot keep the user's global `CLAUDE.md` and the memory of other projects out of an isolated session, what replaces `--restricted` for this? The ADR says this needs a new decision. The only tool it names is `claudeMdExcludes`, which cannot leave out managed files.
  2. If the isolation itself fails, what replaces it? The ADR says that no session gets access to the gateway until there is a new decision, that phases 4 and 5 wait, and that Leyline does not fall back to the user's own setup.
  3. Which web search service does Leyline use? Answered on 2026-12-04: the built-in WebSearch behind Leyline's hook, with the person's own service as the fallback ([Web access](#web-access)).
  4. Before release, not before acceptance: does Anthropic's legal page allow a launch button for Claude Code? Maintainers must clarify this with Anthropic before the feature is released.
- **Other ADRs:** [ADR 0006](0006-gateway-and-plans.md) (proposed) sets the gateway tools and the rules for delegated tools that the classifier tests here cover. [ADR 0011](0011-connector-hub.md) (proposed) relies on prototype 1 for tool search.
- **Ready now?** No. It waits for prototype 1.
