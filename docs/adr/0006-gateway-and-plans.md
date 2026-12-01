# 0006: Gateway, plans and approval

- Status: proposed
- Date: 2026-12-01

## Context

People should be able to hand Claude a larger piece of work without approving
every click. They can see what it does and can stop it. Some MCP servers also
return a confirm token after a dry run. It binds a write to its arguments, but
**the model can redeem it, so it is not human consent.**

## Decision

### Work

**Manual work comes first. It needs no task and no Claude.** A piece of work
with Claude is a conversation with a goal, a scope and its grants. It can
start from a resource, a request or a task read through a connector
([ADR 0011](0011-connector-hub.md)). Leyline has no task list of its own.
Incoming text can suggest work, but cannot start it or grant anything.

Several pieces of work can run at once, and the app shows which are running,
waiting or finished. **Only one at a time can change a given resource.** This
cannot detect every dependency between resources. No resource class has extra
protection: every planned change follows the same rules.

### Asking for help and taking over

Every open session has an **Ask Claude for help** button. A task is optional.
After the session checks in [ADR 0005](0005-claude-code-sessions.md), one click
gives Claude, for that resource:

- its open tabs ([ADR 0012](0012-shared-views.md)), saved data and notes,
- allowed reads, and SSH diagnosis over a **separate connection**, with the usual login rules.

Older terminal history and other resources are added separately. The scope is
always visible, and the user can withdraw it at any time. Like every grant, it
ends with the work, **after 8 hours at most**. The click never approves a
change, emergency access or an unconfirmed identity.

To change something, Claude proposes **Take over and fix**. One screen shows
the plan and its draft history event: exact commands for typed steps, and the
goal, resource, session and time limit for a panel, console or RDP. **Approve
and take over** approves that plan. Claude then continues in the same panel,
console or RDP tab. The executor runs the approved SSH commands over its own
connection, never in the user's terminal. If the user clicks or types in a tab
that Claude controls, they take over again.

### Working without the user

There are no work modes. In any conversation, the user can choose **Keep
working without me**, for 2 hours by default and 8 at most. It never extends a
grant or a plan, and the user can end it at any time.

- Claude can then open tabs for resources in the grant, if no choice or confirmation is needed. **A person always opens a new RDP connection**, because it can disconnect someone else. Claude never chooses an account, confirms an identity or logs in to a web panel. The user can log in to the panels before leaving.
- **Changes still need an approved plan.** The user can approve one before leaving. Destructive steps always wait for the user.
- When Claude needs a person, the question or plan **waits in the same conversation**, with a notification. There is no separate task board. Claude can continue with other parts of the same work, but can be wrong about what is independent. Two plans still cannot change the same resource at the same time.
- **No answer is never approval.** After an answer, Leyline checks the state again. If something has changed or the approval has expired, a new one is needed.
- At the time limit, no new step, read or connection starts. A step that is already running may finish. The computer, Leyline and the session must stay on. Limits on the subscription are in [ADR 0005](0005-claude-code-sessions.md).

### Channel

Claude Code starts a small stdio MCP helper that connects to the app over a
local socket, with a short-lived token for one session. **Nothing on this
channel can approve anything or run an approved plan or change set.** Claude
gets search, reads, SSH diagnosis and views
([ADR 0012](0012-shared-views.md)), and proposes:

- device changes with `propose_plan` and `get_plan_status`,
- workspace and vault changes ([ADR 0009](0009-assisted-entries.md)),
- comments and status changes in a task tracker.

Every device call names one resource. A plan covers one space.

### Reads

- A read grant names resources and tools. It ends with the work, **after 8 hours at most**, and can be revoked at any time.
- The user chooses the resources at the start, and Leyline suggests those related to the work. If Claude needs another one, it asks with a short reason, and **the user adds it with one click in the native UI**. Other work goes on in the meantime. Claude cannot add one itself.
- Exploring a new space has its own grant, for chosen data, starting points and scan limits ([ADR 0017](0017-adding-and-exploring-spaces.md)). It gives no access to the devices that are found.
- A grant for a resource behind a jump host lets its connections pass through that host, after the user's confirmation ([ADR 0008](0008-sessions-and-routes.md)). It allows no commands on the jump host.
- **Reviewed reads** are typed tools that build a fixed command from validated arguments, for example the state of a service. They are limited in time and output. Leyline includes a catalogue. Users can add reads **locally** after reviewing the template and its arguments, and testing it. Claude can suggest one. Workspace data can never add or change one.
- MCP annotations such as `readOnlyHint` never classify a tool. Unknown tools are off.
- Full configuration exports are off by default. Ping, DNS, URL fetches and file transfers can carry data out, so each needs its own review.

### SSH diagnosis

Under a read grant, Claude can also choose SSH commands itself, on a normal
account. It is told not to change anything. **Leyline cannot tell whether a
command only reads, so it cannot enforce this.** Reviewed reads are a
convenience here, not a boundary. These controls reduce the risk:

- The target and the full command are shown live, with the output. Stop and take-over are always available. Stop cannot undo a command, and may not end one that already runs on the host.
- Claude Code's auto mode classifier can judge the call if no permission rule decides it first. Leyline never adds this tool to an `allow` rule, and refuses to offer it when an existing rule would allow it ([ADR 0005](0005-claude-code-sessions.md)). Prototype 1 must show that the classifier judges these calls.
- Diagnosis can log in with a vault password only to a resource in the grant, with the account that the user has already bound to it. The route, host key and binding are checked first, and no new confirmation is needed while the binding is unchanged. The SSH server gets the password, and Claude gets only the output of commands. After one rejected login, diagnosis of that resource stops and the picker opens. This does not cover `sudo` or emergency access.
- Leyline refuses commands in which it recognises a change to shell startup files, `BASH_ENV` or the `sudo` configuration, or a new definition of `sudo`. **This is best effort:** a command can hide such a change, and a harmless command can be refused.
- A command that is meant to change something belongs in a plan. **So does every command that uses `sudo`**, even one that only reads or needs no password. Claude can put several such reads in one short plan, so the user sees every exact command and approves them together.
- Leyline never uses a password for `sudo` in diagnosis, and refuses commands in which it recognises `sudo`, `su` or `doas`. **This is best effort:** a script can still run them, for example with `NOPASSWD`. Only the server can prevent that, for example with a separate account without `sudo` rights.
- A read grant never selects emergency access. If a person chooses it for this work, they confirm each new connection ([ADR 0004](0004-secrets.md)).
- A model without a tested equivalent of the classifier does not get this tool.

### Plans

1. Claude proposes steps. The gateway resolves the target, checks its state and stores the plan. **A plan can have a single step.**
2. The approval screen is built **from the stored plan, not from Claude's message**. Each step is *typed* (an exact tool call or command) or *interactive* (control of one named web panel or console, with a stated goal and limits). It also shows checks and rollback, or says that there is no rollback. **A person confirms each destructive typed step again just before it runs**, with its exact command. An interactive step must state any destructive effect it intends. Claude stops before that action, and **the person does it themselves**. Claude can fail to recognise such an action, and Leyline cannot reliably detect this. The user approves once for the whole plan, not for each click.
3. The approval is single-use, expires quickly and is bound to a digest of the target (space, resource, address, port, route, peer, identity, account, login method, emergency mark and secret binding), the connector, tool and policy versions, and the ordered steps with their arguments, starting state, checks and rollback.
4. The executor rechecks all of it, claims the plan atomically, and only then reads secrets. **Any difference cancels the approval.** A plan does not run if a required VPN peer cannot be confirmed ([ADR 0008](0008-sessions-and-routes.md)), and never uses a password for a target without a verifiable identity ([ADR 0004](0004-secrets.md)). For interactive steps, Claude acts through the view tools, only while the claimed plan is active.
5. **When something does not go as planned, the plan stops.** Claude can keep diagnosing within its read grant. It then proposes only the new steps, next to what was already done, and the user approves them. Short plans make improvising quick.
6. If the outcome of a write is uncertain, the state is `unknown`. Claude reads the device before it proposes anything else. Leyline **never retries a write automatically**.

### `sudo` in plans

`sudo` is available only for **typed** SSH steps of an approved plan. Each
such step is marked, and its exact command is shown. Claude never receives the
password.

- **Automatic check:** before the approval screen opens, Leyline checks whether each `sudo` command needs a password. The check is fixed, built by the core and must not run the command. Claude cannot change it, run it separately or see its raw output. It goes through the same route, identity and account checks, with limits on time and number of attempts. The result is kept locally, only as a hint for the same target, account and command.
- The first candidate is `sudo -n -l` with the exact command. **Its result is not proof.** Listing and running can have different password rules, and `NOPASSWD` can cover only some commands. A failed check can also be logged or raise an alert, so the user can turn it off for an access entry. The setting is then `passwordless` or `password`. Prototype 2 decides whether this check is reliable enough. If not, the user chooses the setting.
- **Passwordless:** the executor uses `sudo -n`, which never asks for a password. If `sudo` still needs one, the plan stops.
- **With a password:** the approval screen says which steps can use the account's password, and the approval covers that use and its binding. An unexpected need for a password stops the plan, and using it needs a new approval. If the user chose manual entry, they type the password in the native UI, never in the conversation.
- **Earlier diagnosis:** a command that Claude ran on the same account may have replaced `sudo` for later logins, for example through `~/.bashrc`, because of an instruction hidden in a log. Leyline cannot detect every such change. Before a plan can use the account's password, the approval screen warns about this, lists Claude's commands on that account from the local log, and **asks for separate consent to use the password**. Commands from other programs are not in that log. Typing the password by hand does not prevent this attack. A separate account without `sudo` rights for diagnosis lowers the risk.
- **First candidate for passing a password:** run `sudo` by its full path, with a random prompt. Send the password once, only after that exact prompt, and never after a random start marker. That marker is printed only when `sudo` has started the command, whose input is empty. With `NOPASSWD` there is no prompt, so no password is sent. The prompt, the marker and the full path **do not protect against a compromised account or login shell**. A missing marker alone does not prove that the command did not run.
- **Until prototype 2 shows a safe way to pass it, the executor never sends a password to `sudo`.** The user runs these commands in their own terminal. Simply writing the password to the input of `sudo -S` is not safe: if `sudo` does not ask, the command itself can read it. Arguments, environment variables and files are not allowed either.
- An exit status alone may not show whether `sudo` refused or the command ran and failed. **If it is not certain that the command did not run, the state is `unknown`, and Leyline never retries it automatically.**

**Leyline enforces exact typed steps. For interactive steps, it enforces the
resource, the session and the time, but cannot know what every click or key
will do.** The approval screen says so.

### Publishing

This covers task trackers only ([ADR 0011](0011-connector-hub.md)). Claude can
prepare comments and status changes. The user can edit them, and approves their
exact content and the task together, before anyone else can see them. Approval of a device plan does not cover them, unless the plan
already shows that exact content.

### Connectors

Connectors run inside Leyline as separate processes
([ADR 0011](0011-connector-hub.md)). For servers that use confirm tokens, an
adapter hides the token field, rejects a value supplied by the model, keeps
tokens out of everything Claude can see, and redeems one only after approval.
Unexpected output is quarantined. A restart or an expired token needs a new
plan and approval. Modes that write without a dry run are refused. The target
design separates plan and apply operations, with separate read and write
accounts where possible. If writes cannot be gated, the connector is
read-only. If that cannot be enforced either, it is off.

### Hiding known secrets

Before output from a connection reaches Claude, Leyline hides the secrets used
for that connection, also as base64 (in all three alignments), hexadecimal or
URL-encoded text. **This is best effort.** It misses other forms, parts of a
secret, and secrets that Leyline does not know.

### Audit

Requests, SSH diagnosis commands, decisions and outcomes go to a local log,
without raw device output, images or text typed into views. A command can
itself contain sensitive data, so the log is private to the user. If the
record cannot be written, the action does not run. The log does not protect
against the same user.

## Rejected alternatives

- **Approval for every click or command:** people would approve by habit, and it would slow the work down.
- **Unlimited standing approval for writes:** it would remove the plan.
- **Letting Claude decide what is a small deviation:** the approval would no longer match what runs.
