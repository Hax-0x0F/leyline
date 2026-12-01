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
- A command typed after `!` runs **outside** the sandbox, even in strict mode.
- Built-in tools are outside the sandbox. WebFetch ignores `allowedDomains` and `strictAllowlist`. Mods are outside it too.
- A deny rule always wins over an allow rule, so `permissions.deny` cannot deny the home directory and allow a session directory inside it. The generator denies only the secret locations. `pinned` also uses the two `block...OutsideWorkingDirectories` keys.
- Absolute paths need `//` in a permission rule and `/` in a sandbox path.
- `envVars` takes exact names, so `HERDR_*` is expanded from the names set when the generator runs.
- `--strict-mcp-config` is documented as skipping servers "configured in places such as" the settings files. claude.ai connectors are **not named**, but they have their own switch, `disableClaudeAiConnectors`.
- `--restricted` (from 2.1.248) removes the shell tools and WebFetch, ignores user, project and local settings, and limits file tools to the working directories. ADR 0005 lists it as a possible fallback, not yet tested. See the [CLI reference](https://code.claude.com/docs/en/cli-reference.md).
- Claude Code gives Bash `CLAUDE_CODE_MESSAGING_SOCKET` and `CLAUDE_CODE_MESSAGING_TOKEN` in some sessions. See the [variables](https://code.claude.com/docs/en/env-vars.md). ADR 0005 lists this socket as an open finding.
