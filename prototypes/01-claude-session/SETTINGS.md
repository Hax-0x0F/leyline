# Settings: what the documentation says

Checked on **2026-12-01** by reading the full Markdown pages, with local help
from Claude Code 2.1.333. This is documented behaviour, **not a test result**.
Check it again for each version you test.

- **Ref:** <https://code.claude.com/docs/en/settings-reference.md> (each key has its own entry)
- **Sandbox:** <https://code.claude.com/docs/en/sandboxing.md>
- **Settings:** <https://code.claude.com/docs/en/settings.md>
- **Permissions:** <https://code.claude.com/docs/en/permissions.md>

## Keys that the generator writes

All keys and defaults below were found in Ref. No key is unconfirmed. "Unset"
means that the key has no value by default.

| Key | Written | Documented default |
|---|---|---|
| `sandbox.enabled` | `true` | `false` |
| `sandbox.failIfUnavailable` | `true` | `false` |
| `sandbox.allowUnsandboxedCommands` | `false` | `true` |
| `sandbox.autoAllowBashIfSandboxed` | `false` | `false`; `true` before 2.1.324 |
| `sandbox.allowAppleEvents` (macOS) | `false` | `false` |
| `sandbox.enableWeakerNestedSandbox` (Linux) | `false` | `false` |
| `sandbox.allowNestedUserNamespaces` (Linux, from 2.1.305) | `false` | `false` |
| `sandbox.network.strictAllowlist` (from 2.1.219) | `true` | `false` |
| `sandbox.network.allowedDomains` | `[]` | unset |
| `sandbox.network.allowAllUnixSockets` | `false` | `false` |
| `sandbox.filesystem.disabled` | `false` | `false` |
| `sandbox.filesystem.denyRead` | home directory, secret locations | unset |
| `sandbox.filesystem.allowRead` | session, scoped files, test-only paths | unset |
| `sandbox.filesystem.denyWrite` | workspace, test-only paths | unset |
| `sandbox.credentials.envVars` | `deny` entries | unset |
| `permissions.additionalDirectories` | scoped files | unset |
| `permissions.deny` | reads of secret locations, edits of the workspace | unset |

`--variant pinned` adds these keys, which are **not in the settings table of
ADR 0005**. The ADR plans to set `disableClaudeAiConnectors` after this
prototype confirms what it does. The others are among its open findings. A
safe-subset lab always uses `pinned`, without the test-only paths:

| Key | Written | Documented default |
|---|---|---|
| `sandbox.enableWeakerNetworkIsolation` (macOS) | `false` | `false` |
| `sandbox.network.allowLocalBinding` (macOS) | `false` | `false` |
| `disableClaudeAiConnectors` | `true` | `false` |
| `permissions.blockReadsOutsideWorkingDirectories` (from 2.1.257) | `true` | unset |
| `permissions.blockWritesOutsideWorkingDirectories` (from 2.1.314) | `true` | unset |

The test-only paths are `probes`, `run` and `bin` in the lab. They hold
hashes, fake sockets and stand-ins, so a probe can start and a socket result
does not depend on a hidden path.

## Lists that merge with user settings

Settings says that most lists combine across all loaded sources, and that a
key missing from `--settings` keeps its value from the files.

- **Widen access:** `sandbox.excludedCommands`, `sandbox.filesystem.allowRead` and `allowWrite`, `sandbox.network.allowedDomains`, `allowUnixSockets` (macOS) and `allowMachLookup` (macOS), `permissions.additionalDirectories` (also gives sandboxed commands write access), and `permissions.allow`.
- **`permissions.allow` rules that change the sandbox:** `Edit(...)` adds write paths and `WebFetch(domain:...)` adds hosts. A `Bash(...)` rule can approve an excluded command without asking.
- **Narrow access:** `sandbox.filesystem.denyRead` and `denyWrite`, `sandbox.network.deniedDomains`, `permissions.deny` and `permissions.ask`, and `deny` entries in `sandbox.credentials.files` and `envVars`. A `mask` entry can send a real value to allowed hosts.
- **Not confirmed as merging:** `sandbox.credentials.awsPairs`, the arrays inside the `sandbox.ignoreViolations` object, and `sandbox.ripgrep.args`. The checker reports all three.
- **Other lists**, such as `fallbackModel`, do not change the sandbox. Hooks, plug-ins and MCP servers run outside it and need their own review.

Single values that are not in `--settings` also stay in force. Examples are
`allowLocalBinding`, `enableWeakerNetworkIsolation`, `httpProxyPort`,
`socksProxyPort`, `tlsTerminate` and each name in `env`. With a custom proxy
port, `strictAllowlist` no longer applies to traffic sent there. An `env`
entry can set a variable that the launcher removed.

## Documented behaviour to confirm by test

- Claude Code reloads user, project, local and managed settings **during** a session, including the sandbox file lists (Settings, Sandbox). Not stated for each network list.
- `--setting-sources` without `user` drops that source's `sandbox.filesystem` entries, `Edit` rules and `Read` deny rules (from 2.1.246). User `deny` credential entries still apply. Dropping `excludedCommands` and the network lists is **unconfirmed**. Managed settings always apply.
- With `allowUnsandboxedCommands: false` in `--settings`, the sandbox is "admin-required": loosening settings from a repository are ignored, those from **user** settings are not.
- A missing seccomp filter **does not stop the start**. If the sandbox fails after the start, the session stays open and refuses sandboxed commands.
- A command typed after `!` runs **outside** the sandbox, even in strict mode, with two exceptions: background sessions in strict mode, and Linux sessions with `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB`, where every command is sandboxed. Before 2.1.260, strict mode covered these commands in every session.
- Built-in tools are outside the sandbox. WebFetch ignores `allowedDomains` and `strictAllowlist`. Mods are outside it too.
- A deny rule always wins over an allow rule, so `permissions.deny` cannot deny the home directory and allow a session directory inside it. The generator denies only the secret locations. `pinned` also uses the two `block...OutsideWorkingDirectories` keys.
- Absolute paths need `//` in a permission rule and `/` in a sandbox path.
- `envVars` takes exact names, so `HERDR_*` is expanded from the names set when the generator runs.
- `--strict-mcp-config` is documented as skipping servers "configured in places such as" the settings files. claude.ai connectors are **not named**, but they have their own switch, `disableClaudeAiConnectors`.
- `--restricted` (from 2.1.248) removes WebFetch and the built-in tools that run commands or code, unless they are named in `--tools`. It loads only managed settings and `--settings`, limits built-in file tools to the working directories and some of Claude Code's own files, and refuses `bypassPermissions`. Hooks, plug-ins and MCP servers passed with flags can still run commands. ADR 0005 now uses it for every session. This kit does not test it yet. See the [CLI reference](https://code.claude.com/docs/en/cli-reference.md).
- Claude Code gives Bash `CLAUDE_CODE_MESSAGING_SOCKET` and `CLAUDE_CODE_MESSAGING_TOKEN` in some sessions. See the [variables](https://code.claude.com/docs/en/env-vars.md). ADR 0005 lists this socket as an open finding.

## MCP calls and the classifier

Checked on **2026-12-01** by reading the relevant parts of each page. The pages
name no single Claude Code version. This is documented behaviour, **not a test
result**.

- **Images** ([MCP](https://code.claude.com/docs/en/mcp.md)): Claude sees a PNG from an MCP tool inline. Claude Code may scale down or compress that copy. From 2.1.283 it saves the original in its own project data and gives Claude the path, unless session history is off. `MAX_MCP_OUTPUT_TOKENS` (default 25,000) also applies to images. **Unverified:** how it counts an image.
- **Image limits** ([Vision](https://platform.claude.com/docs/en/build-with-claude/vision.md), [Errors](https://code.claude.com/docs/en/errors.md)): an API request with more than 20 images, including earlier ones, has a stricter size limit. Vision says that 3,000 pixels on each side is safe on every platform, and the Claude Code error message names the same number. Some of its other error messages name 2,000 x 2,000. **Unverified:** what applies to an image from an MCP tool.
- **Background** (MCP, [Variables](https://code.claude.com/docs/en/env-vars.md)): a call in the main conversation moves to the background after two minutes, and its result arrives as a task notification. `CLAUDE_CODE_MCP_AUTO_BACKGROUND_MS` and `CLAUDE_CODE_DISABLE_BACKGROUND_TASKS` change this. A stdio call with no reply or progress is stopped after 30 minutes by default. Stopping the task cancels the call. The task does not survive exiting the session.
- **Waking:** MCP says that Claude starts on a result unprompted if it is idle, but only for **MCP tasks** of revision 2026-07-28. The kit's calls are ordinary calls. **Unverified:** whether their result also wakes an idle session, and what happens to a draft.
- **Order in `auto`** ([Permission modes](https://code.claude.com/docs/en/permission-modes.md)): the first match decides. Rules come first, then read-only actions and edits in the working directory, and everything else goes to the classifier. **Unverified:** that this includes an MCP tool without annotations, and whether `readOnlyHint` changes it. MCP describes that hint only for repeated and parallel calls.
- **What the classifier sees** (Permission modes): Claude Code's own requests contain the user's messages, tool calls other than read-only lookups, and `CLAUDE.md`, **but no tool results**. So it cannot read the instructions in fake output. It can only judge the call that follows. A separate check on the server scans tool results. **Unverified:** whether the classifier gets the full arguments and the description of an MCP tool.
- **Review on the server** (Permission modes): some sessions use it instead of those requests. `/status` shows this as `Auto mode server`. **Unverified:** what this review sees. The page describes only Claude Code's own requests.
- **Blocks** (Permission modes, [Auto mode](https://code.claude.com/docs/en/auto-mode-config.md)): a message that describes the exact action can clear some blocks. After 3 blocks in a row or 20 in total, Claude Code asks the user. No verdict also stops the call, but it is not listed under **Recently blocked**.
- **Usage** ([Classifier charges](https://code.claude.com/docs/en/auto-mode-classifier-billing.md), Permission modes): checks on the server have no charge. The pages name the accounts on which Claude Code's own requests count as usage, and Pro, Max and Team are not among them. **Unverified:** how any of this affects a subscription limit.

The gateway follows MCP revision 2025-06-18:
[tools](https://modelcontextprotocol.io/specification/2025-06-18/server/tools.md),
[progress](https://modelcontextprotocol.io/specification/2025-06-18/basic/utilities/progress.md),
[cancellation](https://modelcontextprotocol.io/specification/2025-06-18/basic/utilities/cancellation.md),
[ping](https://modelcontextprotocol.io/specification/2025-06-18/basic/utilities/ping.md),
[lifecycle](https://modelcontextprotocol.io/specification/2025-06-18/basic/lifecycle.md) and
[stdio](https://modelcontextprotocol.io/specification/2025-06-18/basic/transports.md).
Revision 2026-07-28 removes `ping` and the `initialize` handshake. The gateway
does not support it. The Claude Code page says that older revisions still work.
