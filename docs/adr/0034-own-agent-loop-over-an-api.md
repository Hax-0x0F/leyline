# 0034: Leyline runs its own agent loop over an API, next to Claude Code

- Status: accepted
- Date: 2026-12-21
- Amends: [0002](0002-product-scope.md) (non-goals), [0005](0005-claude-code-sessions.md) (rejected alternatives), [0006](0006-gateway-and-plans.md) (who calls the tools, and SSH commands without a classifier)
- Replaces: [0031](0031-pi-for-other-models.md)

## Context

On 2026-12-21 the user decided that Leyline must not depend on one AI program. Two ways are wanted: Claude Code stays, and a person can also paste an API key or an address and use a model of their choice inside Leyline.

Until now every plan for AI help went through a program that Leyline does not control: Claude Code ([ADR 0005](0005-claude-code-sessions.md)) or pi (ADR 0031). Such a program brings its own shell, file tools and settings. Most of ADR 0005 and prototype 1 exists to contain them, and pi has no sandbox to contain them with. No code runs an AI session yet, so only documents have to change.

Billing keeps both ways useful. Anthropic's [legal page](https://code.claude.com/docs/en/legal-and-compliance) (read 2026-12-21) does not let another application use a person's Claude subscription, and does let the person sign in to the unmodified Claude Code with it. So Claude in Leyline's own chat needs a paid API key, and the subscription works only in Claude Code.

## Decision

### 1. Two ways to a model, one set of tools

| | Own loop | Claude Code |
|---|---|---|
| What runs | Leyline's code, in a native chat | The person's own unmodified `claude`, in a terminal tab |
| Models | Any that the person's key or address offers, with tool calling | Claude |
| Paid by | API key, per token; a local model costs nothing per token | The person's subscription or key |
| Tools of the model | Only Leyline's | Leyline's, and Claude Code's own inside its sandbox |
| Gate | A short trial (section 7) | Prototype 1 and the question about terms, as in ADR 0005 |

Both call the same tools in the core. That layer does not know which model or program asks, returns no secret, and makes every check itself. Claude Code reaches it through the gateway over MCP. The own loop calls it inside the app.

### 2. The person chooses the provider

- Two kinds of connection: **Anthropic**, and **OpenAI-compatible** with an address, an optional key and a model name. The second covers other cloud services and local models. Claude does not go through it: Anthropic calls its own compatible endpoint "not considered a long-term or production-ready solution", and it has no prompt caching ([page](https://platform.claude.com/docs/en/cli-sdks-libraries/libraries/openai-sdk), read 2026-12-21).
- The choice is a local setting. **Workspace data can never set a provider, an address or a model**, because a shared workspace could then send a colleague's data elsewhere.
- Before the first message to a provider, Leyline says that the conversation and whatever the tools return go to it. The thread always shows the provider and the model.

### 3. The API key is a secret with one target

The key is kept in the keychain and bound to the exact scheme, host and port of its provider. It goes there and nowhere else, redirects are not followed, and another address needs the key again. Plain HTTP is allowed only to this computer, for local models. A model on another computer needs HTTPS. The key never enters workspace data, a log, an error or the model's context. The code that sends it is separate from the tools, so no tool can reach it.

### 4. The first version only reads, for one connection

A thread starts from a connection and gets three tools, fixed to it: its resource, its notes and its connection history. There is no shell, file, web, SSH or write tool. Without them, planted instructions in a note can cause a wrong answer, but cannot reach another connection's data or change anything. Replies load no remote images and open no links by themselves.

The person sees the reply as it arrives, can stop it, and sees the tokens used. At the model's context limit the thread stops and offers a new one.

### 5. Later, SSH commands run in a manual or an automatic mode

The first version has no SSH tool. When the own loop gets one, the person chooses a mode for each thread (the user's direction of 2026-12-21):

| | Manual (the default) | Automatic |
|---|---|---|
| A command | Waits for the person, who sees the target and the exact command | Runs without asking, shown live with its output |
| Where | The thread's connection | Only the connections and accounts that the person picked |
| How long | Until the thread ends | 2 hours by default, 8 at most, as a delegation in ADR 0006 |
| Recognised `sudo` or destructive command | Waits | Waits |

Each tool also has a permission: off, ask, or allowed in automatic mode. Modes and permissions are local settings that only the person changes, in the native interface. Workspace data and the model cannot change them. Stop works in both modes.

ADR 0006 gives SSH diagnosis only to a model with a tested equivalent of Claude Code's classifier, and the own loop has none. In manual mode the person takes its place. **In automatic mode nothing does:** Leyline cannot always tell a command that reads from one that changes something, so the approval of this mode covers changes too, like a delegation, and says so. An account with few rights on the target is the only dependable limit. Automatic mode therefore stays off until its own tests pass.

Plans, approvals and delegations of ADR 0006 hold for both ways to a model, because the core enforces them. No mode ever allows a vault change, a workspace change, publishing or emergency access.

### 6. Names do not name one model

Decided by the user on 2026-12-21. A conversation stays a [thread](../glossary/claude.md#thread), with any model, and shows the provider and the model. The button is **Ask AI for help** (`Poproś AI o pomoc`) instead of "Ask Claude for help". Older ADRs say "Claude" where they mean the model in a thread. Their rules hold for every model, except where they rely on Claude Code itself.

### 7. A trial comes before the code

It runs on synthetic data, against Claude, one cloud service that is OpenAI-compatible and one local model. It must show streaming, a tool call and its result, cancelling, and a clear error for a bad tool call. The first candidate is the [`genai`](https://github.com/jeremychone/rust-genai) crate behind a small interface of Leyline's own. If it fails, the fallback is Anthropic's [Rust SDK](https://platform.claude.com/docs/en/cli-sdks-libraries/sdks/rust) (beta) with a small adapter for the rest.

### 8. Order

1. **v0.7.0:** the shared tools and the own loop as in section 4. Of prototype 11, only the parts on result sizes, one connection's scope and planted instructions are needed first.
2. **Next:** Claude Code in a terminal tab over MCP with the same tools, once prototype 1 has passed and the terms are clear.
3. pi is not integrated, since the own loop covers other models. Prototype 17 is dropped.

## Alternatives

- **Only Claude Code, or Claude Code and pi (the plan so far):** less to build in the app, but every model depends on a program with its own shell, and each needs its own isolation tests.
- **Claude Code first:** people with a subscription would not pay per token in v0.7.0. It waits for prototype 1, which has not run, while the own loop does not.
- **Only an MCP server for any program:** the least work. The program's shell stays outside Leyline's checks, so ADR 0005 refuses the gateway to a session that is not isolated. That rule stays.
- **Only the own loop:** drops the subscription, which the user wants to keep.

## Consequences

- A person can use another provider or a local model, and Leyline's tools are the only ones the model has.
- Leyline now maintains a chat, a loop and two provider adapters. The native chat is the largest part, and each later shell needs its own.
- The core gets an HTTP client, which it does not have today.
- Someone with a Claude subscription pays per token for Claude in the own loop until Claude Code is added. This is the strongest argument against the order.
- Weaker models call tools badly. The core refuses wrong arguments and never widens the scope to help.
- Revisit if the trial fails with both libraries, or if most people turn out to want only the subscription.
