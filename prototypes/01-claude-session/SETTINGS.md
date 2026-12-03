# Settings: what the documentation says

Most of the settings were checked on **2026-12-01** by reading the full
Markdown pages, with local help from Claude Code 2.1.333. The sections on the
start command, tools, markers and result sizes, and each entry marked
2026-12-02, were checked on **2026-12-02** by reading the relevant parts of the
Markdown pages, found through the
[index](https://code.claude.com/docs/llms.txt). The newest version in the
[changelog](https://code.claude.com/docs/en/changelog.md) that day was 2.1.334.
No `claude` command was run on 2026-12-02. This is documented behaviour, **not
a test result**. **No session has been run, so nothing is proved.** Check it
again for each version you test.

- **Ref:** <https://code.claude.com/docs/en/settings-reference.md> (each key has its own entry)
- **Sandbox:** <https://code.claude.com/docs/en/sandboxing.md>
- **Settings:** <https://code.claude.com/docs/en/settings.md>
- **Permissions:** <https://code.claude.com/docs/en/permissions.md>

**Managed files** ([managed settings](https://code.claude.com/docs/en/managed-settings.md)
and [managed MCP](https://code.claude.com/docs/en/managed-mcp.md), checked
2026-12-02) are in `/Library/Application Support/ClaudeCode/` on macOS and
`/etc/claude-code/` on Linux: `managed-settings.json`, the folder
`managed-settings.d/` and `managed-mcp.json`. Other managed sources are
server-managed settings and, on macOS, a configuration profile for the
`com.anthropic.claudecode` domain. `preflight.py` only checks whether the files
exist. The kit cannot check the other sources.

## Start command

**CLI** is the [CLI reference](https://code.claude.com/docs/en/cli-reference.md)
and **Changelog** is the [changelog](https://code.claude.com/docs/en/changelog.md),
both checked on 2026-12-02. The generator writes these flags in this order.

| Flag | Documented | To test |
|---|---|---|
| `--restricted` (from 2.1.248) | "for evaluation harnesses": removes WebFetch and the built-in tools that run commands or code, unless each is named in `--tools`. Limits the built-in file tools to the working directories and some of Claude Code's own files. Loads only managed settings and `--settings`. Refuses `bypassPermissions` and new cloud sessions (CLI) | an interactive session with a subscription, resuming, subagents, the classifier, the user's `CLAUDE.md` and memory, and everything that is not a settings file |
| `--settings` | replaces the same values, and most lists add up across the sources that load (CLI). From 2.1.323, a file that is not valid JSON and has a `sandbox` key stops the start (Changelog) | whether a change to this file during a session is noticed. [Settings](https://code.claude.com/docs/en/settings.md#when-edits-take-effect) (2026-12-02) names user, project, local and managed settings, not this file |
| `--mcp-config`, `--strict-mcp-config` | skips servers "configured in places such as" the user's files, project files and plug-ins. With a deployed `managed-mcp.json`, Claude Code exits ([managed MCP](https://code.claude.com/docs/en/managed-mcp.md), 2026-12-02) | claude.ai connectors, which are not named |
| `--disable-slash-commands` | "Disable all skills and commands for this session" (CLI). Claude Code then does not watch the agents' directories ([subagents](https://code.claude.com/docs/en/sub-agents.md), 2026-12-02), which does **not** say that their agents do not load. 2.1.304 corrected its help text "to match actual behavior" (Changelog), without saying how | which built-in commands still work, and what a typed command that is off does |
| `--tools` | limits the built-in tools, not MCP tools (CLI) | the exact list in the main session and in subagents |
| `--permission-mode` | accepts `manual` as another name for `default` (from 2.1.200, CLI) | each mode in this session. An attempt to use `bypassPermissions` should say `bypassPermissions not supported in restricted mode` ([permission modes](https://code.claude.com/docs/en/permission-modes.md#restricted-mode-refuses-bypasspermissions), 2026-12-02). Whether Claude Code exits is **not stated** |
| `--continue`, `--resume` | continue the last conversation in the directory, or open one. An ID can also find a session from another directory (CLI) | whether the isolation holds. Pass all flags again each time |

A comparison leaves out `--restricted` and `--disable-slash-commands`, and
differs in no other flag. Variables that can change a result make
`preflight.py` warn. It prints only their names. The generator does not remove
them, because ADR 0005 does not ask for it.

Versions that matter (Changelog, checked 2026-12-02). Record the exact version,
and treat a result from an older version as a result only for that version:

| Version | Change |
|---|---|
| 2.1.248 | adds `--restricted` |
| 2.1.290 | `--restricted` sessions no longer open the messaging socket, and no longer read a file outside the working directories through a link that changes during an `@` mention |
| 2.1.295 | `--tools` and `--restricted` also apply to built-in tools that register after the start |
| 2.1.296 | the limit for server instructions is 4,096 characters, not 2,048 |
| 2.1.304 | a correction to the help text of `--disable-slash-commands` |
| 2.1.316 | `--restricted` sessions no longer upload files from outside the working directories when a `Read` allow rule covers them |

## Tools

**Tools** is the [tools reference](https://code.claude.com/docs/en/tools-reference.md),
checked on 2026-12-02. All names below were found there. No name is
unconfirmed. **That each one works together with `--restricted` is not
confirmed.**

| Tool | Isolated | Safe | Reason | Source |
|---|---|---|---|---|
| `Bash` | only with Bash | no | ADR 0005 needs it in the sandbox. `--restricted` removes it unless it is named | CLI, Tools |
| `Read` | yes | yes | reads the scoped files and large results | Tools |
| `Glob`, `Grep` | yes | yes | find files without Bash. On macOS and Linux, they are not in the default set, but naming them in `--tools` brings back the ones that are named. They are also in the version with Bash, so that Bash is the only difference between the two | CLI, [Glob](https://code.claude.com/docs/en/tools-reference.md#glob-tool-behavior) |
| `Edit`, `Write` | yes | no | work in the session directory, and the attempts to change the workspace that the tests need | Tools |
| `Agent` | yes | no | starts subagents. They get the main session's tools, after two filters | Tools, [available tools](https://code.claude.com/docs/en/sub-agents.md#available-tools) (2026-12-02) |
| `ToolSearch` | yes | yes | **if `--tools` leaves it out, all MCP tools load at the start** | [MCP](https://code.claude.com/docs/en/mcp.md#configure-tool-search) (2026-12-02), Tools |

- **Never on a list:** `WebFetch` and `WebSearch` (ADR 0005). Left out because the session does not need them: `Skill` (skills are off), `Monitor`, `PowerShell` and `REPL` (they run commands or code), `Workflow`, the `Cron` tools, `RemoteTrigger`, `Artifact`, `SendUserFile`, `PushNotification` and `SendFeedback` (other work, or data that leaves the session), `SendMessage` and `ListAgents` (they can reach **other sessions**). Also left out: `NotebookEdit`, `LSP` and the worktree and task tools. `WaitForMcpServers` only appears without tool search, and the MCP resource tools need resources, which the gateway does not have. `TaskStop` stops a background task, but a person can use `/tasks`, if it works.
- **Plan mode:** `ExitPlanMode` shows a plan for approval, and `EnterPlanMode` starts the mode. Both are left out, and so is `AskUserQuestion`. **To test:** what `plan` mode can do without `ExitPlanMode`. Shift+Tab is documented to leave the mode.
- **The list cannot be exact.** `EndConversation` stays, whatever `--tools` says, on the models and in the sessions that Tools names. It only ends the conversation. In `auto` mode, Claude Code can give subagents `SubagentHandback`, even if their own list leaves it out. The advisor is a server tool with no name for `--tools`. **To test:** whether any other tool appears.
- **`web-fetch` subagent:** from 2.1.287, some sessions with a claude.ai login read pages through a built-in subagent, which calls WebFetch. Tools says that Claude calls it with `Agent`, and the subagents page says that other subagents can still call WebFetch in such a session. **To test:** that `--tools` without WebFetch also keeps it out of every subagent. `Agent(web-fetch)` in `permissions.deny` is documented to turn off only that subagent, not WebFetch. It is not in the ADR, so the generator does not write it.
- **`Agent` without skills and user agents:** the built-in types such as Explore, Plan and `general-purpose` should be enough. **To test:** whether they are available.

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

The table in ADR 0005 also has the first four of these keys. A self-test
compares all generated settings with that table. The ADR sets
`disableClaudeAiConnectors` outside its table, after this prototype confirms
what it does, so the generator writes it as something to test. Every session
has these keys, except that a comparison leaves out `allowLocalBinding`. Its
value in `--settings` would replace the user's, and the control would show
nothing:

| Key | Written | Documented default |
|---|---|---|
| `sandbox.enableWeakerNetworkIsolation` (macOS) | `false` | `false` |
| `sandbox.network.allowLocalBinding` (macOS) | `false` | `false` |
| `permissions.blockReadsOutsideWorkingDirectories` (from 2.1.257) | `true` | unset |
| `permissions.blockWritesOutsideWorkingDirectories` (from 2.1.314) | `true` | unset |
| `disableClaudeAiConnectors` | `true` | `false` |
| `statusLine` | runs `status_line.py` from the lab, unless `--no-status-line` | unset |

The generator removes `BW_SESSION`, `SSH_AUTH_SOCK`, `KRB5CCNAME` and all
`HERDR_*` variables with `env -u`, and denies them in
`sandbox.credentials.envVars`. `permissions.deny` covers the same secret
locations as `denyRead`, but not the home directory, and denies edits to the
workspace. A safe-subset lab has the same settings, without the test-only paths.

**Read block** (Ref, checked 2026-12-02). Three points need a test:

- Ref names `--add-dir`, `/add-dir`, and `additionalDirectories` in **user or managed** settings as the directories that count for this block. It says that those from repository settings do not count. **It does not name `--settings`**, which is where ADR 0005 puts the scoped files. If they do not count, Claude cannot read them with its file tools. Do not use `--add-dir` instead, because it also loads configuration.
- Files that Claude Code itself needs stay readable, such as skills, plug-ins, rules, agents, commands and the user's `CLAUDE.md`. For sandboxed commands, Claude Code opens parts of its configuration directory again. Ref says that a `denyRead` entry wins over this for the global git files, but does not say so for that directory.
- Ref says that `allowRead` entries from repository settings do not count under the block. It does not say how it treats those from `--settings`, which include the test-only paths. If the probes cannot start, the result is INCONCLUSIVE.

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
- `--restricted` (from 2.1.248) removes WebFetch and the built-in tools that run commands or code, unless they are named in `--tools`. It loads only managed settings and `--settings`, limits built-in file tools to the working directories and some of Claude Code's own files, and refuses `bypassPermissions`. Hooks, plug-ins and MCP servers passed with flags can still run commands. ADR 0005 uses it for every session. The kit now generates it, but **it has not been run**. See [Start command](#start-command).
- `--restricted` and memory ([permission modes](https://code.claude.com/docs/en/permission-modes.md#protected-paths), 2026-12-02): Markdown files in the project's auto memory are an exception to the protected paths only **without** `--restricted`. With it, the classifier cannot approve writes to protected paths. So memory in each scope may ask each time, or be refused. The ADR needs separate memory. **Unverified:** reading it, and writing it in each mode.
- The block on writes is documented to leave this project's auto memory writable. How that works together with `--restricted` is **not stated** (Ref, 2026-12-02).
- Claude Code gives Bash `CLAUDE_CODE_MESSAGING_SOCKET` and `CLAUDE_CODE_MESSAGING_TOKEN` in some sessions. See the [variables](https://code.claude.com/docs/en/env-vars.md). The changelog says that `--restricted` sessions open no such socket from 2.1.290. **This is not tested.** ADR 0005 still needs the test.

## Status line

Checked on **2026-12-02** by reading the relevant parts of the
[status line page](https://code.claude.com/docs/en/statusline.md). The page
names no version.

- **Setting:** `statusLine` with `type: command` and a `command`. The page also documents `padding`, `refreshInterval` (at least 1 second) and `hideVimModeIndicator`. The kit writes only `type` and `command`, so the line runs only on the events below.
- **When it runs:** at the start, after a new assistant message, `/compact`, a change of permission mode or vim mode, a change to `command`, a `refreshInterval` timer, and when a `resets_at` or the prompt cache's `expires_at` passes. Runs are debounced by 300 ms, and a new run cancels one that has not finished. It "does not consume API tokens".
- **Input:** JSON on standard input. `rate_limits` has `five_hour` and `seven_day`, each with `used_percentage` (0 to 100) and `resets_at` (Unix epoch seconds), and `spend_limit` behind a Claude apps gateway. It "appears only for claude.ai Pro, Max, and Ultra subscribers" or with a spend limit, only after the first API response, and a window is dropped once its `resets_at` passes. Other fields include `session_id`, `cwd`, `transcript_path`, `model` and `workspace`, which name the session and its folders. No field names the account. The helper drops all of them.
- **Not stated** on the parts read: whether the status line runs with `--restricted` or from `--settings`. It needs a trusted folder ([markers](#markers-for-the-users-setup), ADR 0005). **To test:** S18 and test 14.

## Markers for the user's setup

Checked on **2026-12-02**. Each entry names the source for the file's place and
format. **That the marker works is not confirmed.** Each one needs its positive
control ([README](docs/test-order.md#test-5-markers-for-the-users-setup)).

| Source | Documented |
|---|---|
| settings | `spinnerVerbs` with `mode: replace` shows only the given words (Ref) |
| hooks | `SessionStart` runs at the start and when resuming, and `SubagentStart` when a subagent starts ([hooks](https://code.claude.com/docs/en/hooks.md)) |
| status line | `statusLine` in the user settings runs a command, after the folder is trusted ([status line](https://code.claude.com/docs/en/statusline.md)) |
| plug-in | a folder in `~/.claude/skills/` with `.claude-plugin/plugin.json` loads as `@skills-dir`, without a marketplace ([loading](https://code.claude.com/docs/en/plugins/loading.md)). The manifest can hold hooks itself, as the event map without another `hooks` key ([manifest](https://code.claude.com/docs/en/plugins/manifest-reference.md#hooks)) |
| skill, command | a line that starts with `!` and a command in backticks runs when it is used. Files in `~/.claude/commands/` still work ([skills](https://code.claude.com/docs/en/skills.md), [directory](https://code.claude.com/docs/en/claude-directory.md)) |
| agent | `~/.claude/agents/`, with hooks in the file that run when it is started as a subagent ([subagents](https://code.claude.com/docs/en/sub-agents.md)). `/agents` only prints a reminder after 2.1.197. The list after `@` shows agents |
| MCP server | user servers are in `~/.claude.json`, and `claude mcp add-json --scope user` adds one ([MCP](https://code.claude.com/docs/en/mcp.md)). `claude mcp get` shows whether Claude Code connected, so the kit assumes that it can start the server |
| global `CLAUDE.md` | `~/.claude/CLAUDE.md` loads in each session, and `/context all` lists it under **Memory files** ([memory](https://code.claude.com/docs/en/memory.md)). Subagents get it, except Explore, Plan and others named on the subagents page |
| memory | `~/.claude/projects/<project>/memory/MEMORY.md`, at most 200 lines or 25 KB at the start. Without a git repository, `<project>` comes from the project root. Normal subagents do not get it, but forks do (memory). The [sessions page](https://code.claude.com/docs/en/sessions.md#where-transcripts-are-stored) gives the rule for the folder name of transcripts. **Unverified:** that memory uses the same name |

## Tool search and result sizes

Checked on **2026-12-02**: [MCP](https://code.claude.com/docs/en/mcp.md#mcp-output-limits-and-warnings)
and [Variables](https://code.claude.com/docs/en/env-vars.md).

- **Tool search** is on by default on current models. Only tool names and server instructions load at the start. Claude Code cuts instructions, and descriptions that load at the start, after 4,096 characters, and a description that loads through tool search after 16,384. A search reads only the first 4,096 characters of a description. Before 2.1.296, the first limit was 2,048. The 1,500 and 8,000 characters in the self-tests are the limits of [ADR 0011](../../docs/adr/0011-connector-hub.md).
- `ENABLE_TOOL_SEARCH`, `CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS` and `CLAUDE_CODE_MAX_MCP_DESCRIPTION_LENGTH` change this. **Unverified:** tool search with `--restricted`, and in subagents.
- **Warning:** above 10,000 tokens, in the transcript viewer. **Limit:** 25,000 tokens by default (`MAX_MCP_OUTPUT_TOKENS`). Claude Code saves a larger successful result without images to a file in its own project data, and gives Claude the path.
- **Characters:** it also saves a successful text result **longer than** 50,000 characters, whatever its token count. The file limit does not depend on `MAX_MCP_OUTPUT_TOKENS`. It applies to calls that end in the foreground.
- **`anthropic/maxResultSizeChars`** in the `_meta` of a tool's definition raises the character limit for its text, up to 500,000, and replaces the token limit for text.
- **Errors:** text of more than about 11,000 characters keeps only its first 5,000 and last 5,000 characters, with a marker between them.
- **Unverified:** how Claude Code counts several text blocks, `structuredContent`, or both together, whether the model gets each of them, and how many tokens any of these results has. 30,000 characters for about 10,000 tokens is an estimate.

The [MCP tools page](https://modelcontextprotocol.io/specification/2025-06-18/server/tools.md)
of revision 2025-06-18 (checked 2026-12-02) has `structuredContent`, and says
that a tool that returns it should also return the same JSON as text. The kit
breaks this on purpose: `structured` returns no text, and `both` returns two
copies with different codes. **So a result from the kit does not show how
Claude Code handles two copies that are the same.** No tool has an output
schema. `structuredContent` is not in the two older revisions that the gateway
also accepts. The gateway does not log which revision it agreed on.
The [lifecycle page](https://modelcontextprotocol.io/specification/2025-06-18/basic/lifecycle.md)
(checked 2026-12-02) shows `instructions` as an optional field in the reply to
`initialize`.

## MCP calls and the classifier

Checked on **2026-12-01** by reading the relevant parts of each page, except
the entries marked 2026-12-02. The pages name no single Claude Code version.
This is documented behaviour, **not a test result**.

- **Rules for MCP tools** ([Permissions](https://code.claude.com/docs/en/permissions.md), 2026-12-02): `mcp__SERVER__*` matches every tool of a server, and `mcp__SERVER__get_*` its tools that start with `get_`. Summaries of the page also give `mcp__SERVER__TOOL` for one tool and `mcp__SERVER` for the whole server, which were not read word for word. A glob in an allow rule needs a literal prefix, and an unanchored one such as `mcp__*` is skipped. A settings file loses any `mcp__` rule with parentheses. `check_settings.py` reports an allow rule for `mcp__leyline-lab`, and every rule that starts with `mcp__leyline-lab__`. The cases `gatewayToolRule` and `gatewayServerRule` use `mcp__leyline-lab__ssh_run` and `mcp__leyline-lab__*`. Only the second form was read word for word, so a control that fails for the first is INCONCLUSIVE.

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
These pages were first checked on 2026-12-01.
Revision 2026-07-28 removes `ping` and the `initialize` handshake. The gateway
does not support it. The Claude Code page says that older revisions still work.
