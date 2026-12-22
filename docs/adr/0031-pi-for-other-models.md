# 0031: pi runs sessions with other models, read-only behind the gateway at first

- Status: superseded by 0034
- Note: [0034](0034-own-agent-loop-over-an-api.md) gives other models Leyline's own agent loop instead of pi.
- Date: 2026-12-14
- Amends: [0002](0002-product-scope.md) (non-goals), [0005](0005-claude-code-sessions.md) (rejected alternatives)

## Context

On 2026-12-14 the user set a new premise: Leyline supports [pi](https://github.com/earendil-works/pi), an open-source terminal coding agent, as the way to use models that Claude Code does not serve. That means models of other providers and local models. Claude Code stays the program for Claude ([ADR 0005](0005-claude-code-sessions.md)). pi does not replace it and is not a second way to run Claude.

[ADR 0002](0002-product-scope.md#non-goals) lists "providers other than Anthropic in the MVP" as a non-goal and says that other clients can be assessed later, because the gateway speaks standard MCP. This ADR is that assessment for one client.

### What pi is

Facts from pi's own documentation, read on 2026-12-14 for v1.10.0 (released 2026-12-11, MIT licence). The pages are under [`packages/coding-agent/docs`](https://github.com/earendil-works/pi/tree/main/packages/coding-agent/docs) in the repository, and the file is named after each fact.

- **Start.** The program is `pi`, installed by the person with npm (`@earendil-works/pi-coding-agent`, Node.js 22.19 or later). Its configuration directory is `~/.pi/agent`, and `--agent-dir` moves it. Sessions are JSONL files under that directory or `--session-dir`, and `-c` and `-r` continue one (`cli.md`, `sessions.md`).
- **Models.** API keys for many providers, sign-in for some subscriptions, and local models: llama.cpp is built in, and Ollama, LM Studio and similar servers are endpoints in `models.json`. Keys and tokens are in `auth.json` in the configuration directory, in the environment, or come from a command (`providers.md`, `models.md`).
- **Tools.** `read`, `bash`, `edit` and `write` by default. `--no-builtin-tools` turns them off, and `--tools` picks a list (`cli.md`).
- **MCP** is built in since v0.99.0: servers over stdio or HTTP from `mcp.json`, and `--no-mcp` turns it off. `--tools` does not remove MCP tools (`mcp.md`, `cli.md`).
- **No permission system and no sandbox.** `security.md` says that pi "does not ask for approval before every tool call", that the "lack of a built-in sandbox" is outside its security boundary, and that running it "entirely inside a container, virtual machine, or sandbox" is "usually the strongest practical option".
- **Extensions** are TypeScript that runs inside pi with the person's permissions. An extension can add a tool and block a tool call. `--no-extensions`, `--no-skills`, `--no-prompt-templates`, `--no-context-files` and `--no-approve` turn off what the person's own setup and the working directory would add (`extensions.md`, `cli.md`).
- **Releases.** Between 4 and 17 a month in 2026, and minor releases after 1.0 list breaking changes (the repository's release list).

### What Leyline relies on in Claude Code, and what pi has of it

| Leyline relies on | In Claude Code (ADR 0005) | In pi v1.10.0 |
|---|---|---|
| The session sees only what Leyline gives it | `--restricted`, `--settings`, checked managed settings | Its own `--agent-dir` and the `--no-…` options. Simpler. Like `--restricted`, it is a setting of the program, and the operating system isolates nothing |
| Only the gateway's tools load | `--mcp-config` with `--strict-mcp-config` | The gateway as the only server in the session's `mcp.json` |
| A shell that cannot reach keys, vaults, the network or the workspace | The built-in sandbox for Bash | Nothing. `bash` runs as the person |
| File tools kept out of secrets and workspace files | Deny rules | Nothing |
| A check on each SSH diagnosis command | The auto mode classifier | Nothing |
| A stop for unattended work near the usage limit | `rate_limits` in the status line | Nothing. Token and cost figures only |

The core's own checks do not depend on the program: approvals in the native interface, plan digests, the check of a delegation on every gateway call, and secrets bound to their target ([threat model](../threat-model.md)).

If a pi session got the tools of a Claude Code session, both [promises](../../AGENTS.md#two-promises) would fail. Its `bash` could run `ssh` with the person's keys, read vault files, edit workspace files past change sets and print the provider's key with `pi auth print-api-key`.

## Decision

### 1. pi is for models that Claude Code does not serve

A pi session uses a model of another provider or a local model. Leyline refuses to start a pi session whose model comes from an Anthropic provider and says that Claude runs in a Claude Code session. Anthropic's terms do not allow other programs to use its subscription logins ([legal and compliance](https://code.claude.com/docs/en/legal-and-compliance), read 2026-12-14), and one program per model family keeps the tested combinations few.

The non-goal in ADR 0002 changes from "providers other than Anthropic in the MVP" to "providers other than Anthropic, except through pi as this ADR limits it". "Our own LLM chat or agent loop" stays a non-goal.

### 2. A pi session starts with the gateway's read tools and nothing else

| Option | For | Against |
|---|---|---|
| **A. Read-only behind the gateway, no built-in tools** (recommended) | The model has no tool that reaches anything except through the gateway, where the core checks each call. No sandbox to build. It reuses the gateway of v0.6.0 as it is | No shell and no local files, so no local work on large results. The limit rests on pi honouring its options, which is a setting, as `--restricted` is |
| B. A, then a shell, with the whole pi process in a sandbox of the operating system | Closest to a Claude Code session, with a limit that Leyline controls | Leyline owns sandbox profiles on two systems and a local proxy that keeps the provider's key out of the sandbox. `sandbox-exec` is deprecated on macOS. It needs tests as deep as prototype 1 |
| C. pi over its RPC mode under a chat panel of Leyline's own | Full control of the session and its events | A chat interface of our own, which ADR 0002 rules out, and TypeScript kept current against a program that changes weekly |

With option A:

- Leyline opens the person's own `pi` in the app's terminal tab, as it does `claude`. Leyline never installs, updates or downloads pi.
- Each scope has its own configuration directory, outside the workspace and outside git, written by Leyline before each start: `--agent-dir` and `--session-dir`, with `--no-builtin-tools`, `--no-extensions` with only the built-in MCP extension loaded, `--no-skills`, `--no-prompt-templates`, `--no-context-files`, `--no-approve` and `--offline`.
- The directory's `mcp.json` names one server: Leyline's gateway helper, the same program and per-session token as for Claude Code ([ADR 0006](0006-gateway-and-plans.md)), with its tools exposed directly.
- The brief of ADR 0005 goes in with `--append-system-prompt`.
- The session gets the read tools of Leyline's own data that v0.6.0 gives Claude Code. Workspace changes still go only through change sets that a person approves ([ADR 0009](0009-assisted-entries.md)).

### 3. What a pi session does not get

No shell, no file tools, no web search or page tool, no SSH diagnosis, no plans with interactive steps and no delegation. [ADR 0006](0006-gateway-and-plans.md) already says that a model without a tested equivalent of the classifier does not get SSH diagnosis. Each of these needs its own decision later, with its own tests. Option B is the path to a shell.

Unattended work is not offered in a pi session, because nothing replaces the stop at the usage limit.

### 4. Leyline reads no model credentials

The person signs in to a provider in pi, or points pi at a local model. Because each scope has its own configuration directory, Leyline links the person's `auth.json` and `models.json` into it and never reads them. The model has no file tool, so it cannot read them either.

| Option | For | Against |
|---|---|---|
| **The person's own pi login** (recommended) | Leyline holds no new secret. Nothing to build | A second place where a key lives, outside Leyline's vaults |
| Keys in a vault, behind a local proxy | The key never reaches pi | A new component that holds a secret and speaks each provider's protocol |

Before the first session with a provider, Leyline says once that the conversation, and whatever the read tools return, goes to that provider under the person's agreement with it. A local model sends nothing out.

### 5. A prototype gates the code

Prototype 17 runs first, on a synthetic workspace, for one pinned version of pi. It must show that:

1. with the options of section 2 the model is offered only the gateway's tools: no built-in tool, no `codemode` or tool search, no tool from the person's own extensions, packages or `~/.pi/agent`.
2. no context file (`AGENTS.md`, `CLAUDE.md`) from the working directory, its parents or the person's configuration reaches the model.
3. the `/mcp` command and other commands typed in the session cannot add a server or a tool that lasts past the next start, or Leyline detects it and refuses to start.
4. a session continues with `-c` in its scope and never sees another scope's history.
5. a local model and one cloud provider both work with the gateway's tools, and what happens with a model that calls tools badly.
6. `auth.json` and `models.json` linked from the person's own configuration work, and pi writes nothing else through the links.

Leyline starts only versions of pi in a range that passed these tests and refuses others with the reason. A new range needs a new run.

### 6. Names

The core names the kind of session by its program, in an adapter, as [ADR 0001](0001-rust-core-native-ui.md) does for other external programs. No interface text changes until the terms are decided: "Ask Claude for help" and "thread with Claude" name Claude, and a session with another model needs its own wording in the [glossary](../glossary.md).

## Consequences

- People who cannot or will not send data to Anthropic, or who run local models, get the read side of Claude's help. They do not get changes, diagnosis or a shell.
- Promise 1 holds as before, because the core checks every gateway call. Promise 2 holds while the model has no tool besides the gateway's. That rests on pi's options, so it is a tested setting and never a guarantee. The threat model gets a section for it.
- The gateway's limits on tool descriptions and result sizes ([ADR 0011](0011-connector-hub.md)) were set for Claude. Other models have other context sizes, and some read no images, so views ([ADR 0012](0012-shared-views.md)) are text only for them.
- Leyline tracks a program that changes often. The version range and prototype 17 are the cost.
- Order: after v0.6.0, because it reuses that release's read tools and gateway.
- Revisit if pi gains a permission system or a sandbox, if its options stop isolating a session, or if option B is wanted.

## Open questions for the user

1. Which release takes prototype 17 and the first pi session: v0.7.0, or later?
2. Local models only at first, or any provider that pi supports?
3. A shell for pi: never, or after a prototype of option B?
4. The interface terms for a session with another model.
