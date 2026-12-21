# 0006: Gateway, plans and approval

- Status: proposed
- Date: 2026-12-01
- Note: [0034](0034-own-agent-loop-over-an-api.md) lets Leyline's own agent loop use the same tools, with a manual and an automatic mode for SSH commands, and renames "Ask Claude for help" to "Ask AI for help".

## Context

People should be able to hand Claude a larger part of the work without approving
every click. They can see what it does and can stop it. Some MCP servers also
return a confirm token after a dry run. It binds a write to its arguments, but
**the model can redeem it, so it is not human consent.**

## Decision

### Threads

**Manual work comes first. It needs no task and no Claude.** A **thread** is a
conversation with Claude about one matter, with a goal, a scope and its
grants. It can start from a resource, a request or a task read through a
connector ([ADR 0011](0011-connector-hub.md)). A thread is not a task: Leyline
has no task list of its own ([glossary](../glossary/claude.md#thread)).
Incoming text can suggest a thread, but cannot start one or grant anything.

Several threads can run at once, and the app shows which are running,
waiting or finished. **Only one at a time can change a given resource.** This
cannot detect every dependency between resources. No resource class has extra
protection: every planned or delegated change follows the same rules.

### How much Claude helps with SSH

The user chooses the stage:

| Stage | What Claude can do |
|---|---|
| 1. View on request | after the user confirms that nothing confidential is visible, sees **the one terminal that the user chose**, explains it and suggests commands ([ADR 0012](0012-shared-views.md)) |
| 2. Diagnosis | runs any command over **its own SSH connection**, under a read grant. **Ask Claude for help** includes it ([SSH diagnosis](#ssh-diagnosis)) |
| 3. Approved plan | proposes steps, and the executor runs the steps that the user approved ([Plans](#plans)) |
| 4. Delegated work | solves a problem on its own, within limits that the user approved at the start ([Delegated work](#delegated-work)) |

- These are steps within one thread, not separate work modes or a task queue. The user can start at any stage, and go back or stop at any time. No stage needs an earlier one.
- **Claude never moves to a higher stage or widens its scope by itself.** It can only suggest it in the conversation.
- Going back ends the access of the higher stage. A step that is already running may finish.
- **Claude never types in the user's terminal, at any stage.** Only the user can insert a command that Claude suggests ([below](#inserting-a-suggested-command)).

### Asking for help and taking over

Every open session has an **Ask Claude for help** button. A task is optional.
After the session checks in [ADR 0005](0005-claude-code-sessions.md), one click
gives Claude, for that resource:

- its open web panel, console and RDP tabs ([ADR 0012](0012-shared-views.md)), saved data and notes,
- allowed reads, and SSH diagnosis over **Claude's own connection**, with the usual login rules. **Diagnosis can run any command, and Leyline cannot tell whether a command only reads** ([below](#ssh-diagnosis)). The user can leave it out before the click, or withdraw it later.

**The click alone never shares a terminal.** It also offers the terminal of
that session (stage 1), but first Leyline asks in the native UI, naming that
terminal, whether the user has checked that nothing confidential is visible in
it, such as passwords, tokens or private data. Only after the user confirms
does Claude see that one terminal ([ADR 0012](0012-shared-views.md)).

- A terminal is never shared without this confirmation.
- It covers what is on the screen now and what appears later in that terminal. **If the terminal's connection drops and comes back, Leyline asks again** before Claude sees it. Older history still needs its own consent. The user can stop sharing at any time, and pausing works as before.
- **This is the user's check.** Leyline cannot find secrets on the screen reliably, and the question does not make sharing safe.

Other resources are added separately. The scope is always visible, and the user can withdraw it at any
time. Like every grant, it ends with the thread, **after 8 hours at most**. The
click never approves a change, emergency access or an unconfirmed identity.

To change something, Claude proposes **Take over and fix**. One screen shows
the plan and its draft history event: exact commands for typed steps, and the
goal, resource, session and time limit for a panel, console or RDP. **Approve
and take over** approves that plan. Claude then continues in the same panel,
console or RDP tab. The executor runs the approved SSH commands over its own
connection, never in the user's terminal. If the user clicks or types in a tab
that Claude controls, they take over again.

### Inserting a suggested command

Claude proposes a command through a Leyline tool, `suggest_command`, with the
command and a short reason. Leyline shows exactly that text in the native UI.
The user can choose a terminal and click **Insert**, which puts exactly that
text in the terminal **without pressing Enter. The user always presses
Enter.** Leyline never reads a command from the conversation's display.

- Before the click, Leyline shows the full command, and the target and account of that tab's connection. If the text, the tab or its connection changes before the click, nothing is inserted.
- Only a single line is accepted. Leyline refuses a command with a line break or any other control character, such as Tab or Escape, or with invisible formatting characters. It never removes them and inserts the rest.
- **Leyline cannot know what is running in the terminal:** a shell, an editor, another SSH session or a password prompt. In some programs, single characters act at once, without Enter. The target and account shown are those of the tab's own connection. The user checks this before clicking, and the screen says so.
- Claude cannot click Insert. Inserting does not let Claude see the terminal.
- **This is manual work, not an approved plan,** so it has no state check or rollback.
- There is no separate command bar and no ghost text.
- Insert comes in phase 4, with its own tests: programs that act on single characters, nested sessions and password prompts, every refused character, and a change to the text, tab or connection before the click.

### Working without the user

There are no work modes. In any thread, the user can choose **Keep
working without me**, for 2 hours by default and 8 at most. It never extends a
grant or a plan, **never approves a change and never starts a delegation**. The
user can end it at any time. Delegated work does not need it: its own approval
already lets Claude go on while the user is away, until the delegation ends.
These rules apply to both:

- Claude can open tabs for resources in its grant or delegation, if no choice or confirmation is needed. **A person always opens a new RDP connection**, because it can disconnect someone else. Claude never chooses an account, confirms an identity or logs in to a web panel. The user can log in to the panels before leaving.
- **Changes still need an approved plan or a delegation.** The user can approve one before leaving. Destructive steps of a plan, and destructive actions that are recognised in delegated work, always wait for the user.
- When Claude needs a person, the question or plan **waits in the same thread**, with a notification. There is no separate task board. Claude can continue with other parts of the same thread, but can be wrong about what is independent. Two threads still cannot change the same resource at the same time.
- **No answer is never approval.** After an answer, Leyline checks the state again. If something has changed or the approval has expired, a new one is needed.
- At its time limit, no new step, action, read or connection starts under it. A step that is already running may finish. The computer, Leyline and the session must stay on. Limits on the subscription are in [ADR 0005](0005-claude-code-sessions.md).

### Channel

Claude Code starts a small stdio MCP helper that connects to the app over a
local socket, with a short-lived token for one session. **Nothing on this
channel can approve anything or run an approved plan or change set. It cannot
create, approve, extend or widen a delegation either.** Claude gets search,
reads, SSH diagnosis where it is included, and views
([ADR 0012](0012-shared-views.md)), and proposes:

- commands for the user to insert, with `suggest_command`,
- device changes with `propose_plan` and `get_plan_status`,
- workspace and vault changes ([ADR 0009](0009-assisted-entries.md)),
- comments and status changes in a task tracker, and reports about Leyline.

It also gets Leyline help and navigation tools, which only show things to the
user ([below](#help-with-leyline-itself)).

While a delegation is active, Claude also gets the tools that make its
changes, and the core checks every call against it.

Every device call names one resource. A plan or a delegation covers one space.

### Reads

- A read grant names resources and tools. It ends with the thread, **after 8 hours at most**, and can be revoked at any time. **SSH diagnosis is included only for the resources for which the user chose it**, for example with **Ask Claude for help**.
- The user chooses the resources at the start, and Leyline suggests those related to the thread. If Claude needs another one, it asks with a short reason, and **the user adds it with one click in the native UI**, which shows whether diagnosis is included. Other work goes on in the meantime. Claude cannot add one itself.
- Exploring a new space has its own grant, for chosen data, starting points and scan limits ([ADR 0017](0017-adding-and-exploring-spaces.md)). It gives no access to the devices that are found.
- A grant for a resource behind a jump host lets its connections pass through that host, after the user's confirmation ([ADR 0008](0008-sessions-and-routes.md)). It allows no commands on the jump host.
- **Reviewed reads** are typed tools that build a fixed command from validated arguments, for example the state of a service. They are limited in time and output. Leyline includes a catalogue. Users can add reads **locally** after reviewing the template and its arguments, and testing it. Claude can suggest one. Workspace data can never add or change one.
- MCP annotations such as `readOnlyHint` never classify a tool. Unknown tools are off.
- Full configuration exports are off by default. Ping, DNS, URL fetches and file transfers can carry data out, so each needs its own review.

### SSH diagnosis

Under a read grant that includes it, Claude can also choose SSH commands
itself, on a normal account, over its own connection. It does not need to see
a terminal. It is told not to change anything. **Leyline cannot tell whether a
command only reads, so it cannot enforce this.** Reviewed reads are a
convenience here, not a boundary. These controls reduce the risk:

- The target and the full command are shown live, with the output. Stop and take-over are always available. Stop cannot undo a command, and may not end one that already runs on the host.
- Claude Code's auto mode classifier can judge the call if no permission rule decides it first. Leyline never adds this tool to an `allow` rule, and refuses to offer it when an existing rule would allow it ([ADR 0005](0005-claude-code-sessions.md)). Prototype 1 must show that the classifier judges these calls.
- Diagnosis can log in with a vault password only to a resource in the grant, with the account that the user has already bound to it. The route, host key and binding are checked first, and no new confirmation is needed while the binding is unchanged. The SSH server gets the password, and Claude gets only the output of commands. After one rejected login, diagnosis of that resource stops and the picker opens. This does not cover `sudo` or emergency access.
- Leyline refuses commands in which it recognises a change to shell startup files, `BASH_ENV` or the `sudo` configuration, or a new definition of `sudo`. **This is best effort:** a command can hide such a change, and a harmless command can be refused.
- A command that is meant to change something belongs in a plan or in delegated work. **So does every command that uses `sudo`**, even one that only reads or needs no password. In delegated work, the user must also have allowed passwordless `sudo`. Claude can put several such reads in one short plan, so the user sees every exact command and approves them together.
- Leyline never uses a password for `sudo` in diagnosis, and refuses commands in which it recognises `sudo`, `su` or `doas`. **This is best effort:** a script can still run them, for example with `NOPASSWD`. Only the server can prevent that, for example with a separate account without `sudo` rights.
- A read grant never selects emergency access. If a person chooses it for this thread, they confirm each new connection ([ADR 0004](0004-secrets.md)).
- A model without a tested equivalent of the classifier does not get this tool. The own loop is the exception, under the modes of [ADR 0034](0034-own-agent-loop-over-an-api.md#5-later-ssh-commands-run-in-a-manual-or-an-automatic-mode).

### Plans

1. Claude proposes steps. The gateway resolves the target, checks its state and stores the plan. **A plan can have a single step.**
2. The approval screen is built **from the stored plan, not from Claude's message**. Each step is *typed* (an exact tool call or command) or *interactive* (control of one named web panel or console, with a stated goal and limits). It also shows checks and rollback, or says that there is no rollback. **A person confirms each destructive typed step again just before it runs**, with its exact command. An interactive step must state any destructive effect it intends. Claude stops before that action, and **the person does it themselves**. Claude can fail to recognise such an action, and Leyline cannot reliably detect this. The user approves once for the whole plan, not for each click.
3. The approval is single-use, expires quickly and is bound to a digest of the target (space, resource, address, port, route, peer, identity, account, login method, emergency mark and secret binding); the connector, tool and policy versions; and the ordered steps with their arguments, starting state, checks and rollback.
4. The executor rechecks all of it, claims the plan atomically, and only then reads secrets. **Any difference cancels the approval.** A plan does not run if a required VPN peer cannot be confirmed ([ADR 0008](0008-sessions-and-routes.md)), and never uses a password for a target without a verifiable identity ([ADR 0004](0004-secrets.md)). For interactive steps, Claude acts through the view tools, only while the claimed plan is active.
5. **When something does not go as planned, the plan stops.** Claude can keep diagnosing within its read grant. It then proposes only the new steps, next to what was already done, and the user approves them. Short plans make improvising quick.
6. If the outcome of a write is uncertain, the state is `unknown`. Leyline reconnects once, and the step's check reads the state ([below](#when-the-outcome-of-a-write-is-uncertain)). If the step took effect as planned, the next step can run. Otherwise the plan stops, and sending the step again needs a new approval. Leyline **never retries a write automatically**.

### Delegated work

The user hands over a problem, and Claude solves it on its own within limits
that the user approved at the start. This approval is a **delegation. The
person approves the limits, not each write.** There are no exact steps,
starting state or rollback to approve, and the approval screen says so.

#### The approval

Only the user starts a delegation. The core builds **one native screen**
from its own data and the user's choices, **not from Claude's message**.
Claude has no tool that creates, fills in, approves, extends or widens one,
and the CLI cannot approve one. The user approves:

- the goal, in their own words,
- the exact resources, all in one space, and the accounts,
- the kinds of access: SSH, and each connector, web panel, console and RDP session by name,
- whether passwordless `sudo` is allowed, which is off by default,
- the time limit: **2 hours by default, 8 at most**.

The approval also gives a read grant for these resources, through the same
accounts and kinds of access, for the same time. It never includes a terminal
for Claude to see.

The approval is bound to a digest of these values, of each access (address,
port, route, peer, identity, account, login method and secret binding), and of
the connector, tool and policy versions. Each identity must already be
confirmed and each login bound. **Claude cannot extend or widen it, and any
change to these values needs a new approval:** the delegation ends, and work
continues only after the user approves a new one. The user can revoke it at
any time. It also ends at its time limit, and when Leyline or the Claude
session closes. When it ends, no new action or connection starts under it, and
Claude's control of tabs stops. An action that is already running may finish.

#### While it runs

- Claude can make changes within the limits **without approval of each plan**. Every action is **shown live, with the target and the full command or call, or the tab and the click or key, and logged before it runs** under the [audit](#audit) rules. Stop and take-over are always available. Stop cannot undo an action, may not end a command that already runs on the host, and can leave a change half done.
- Before each connection and action, the core checks it against the delegation, and makes the route, peer, identity, account and binding checks that apply to it today. If a check fails, the action does not run. A required VPN peer that cannot be confirmed blocks it ([ADR 0008](0008-sessions-and-routes.md)). After one rejected login, that access stops until the user decides. Another login needs a new approval.
- **Only one thread can change a resource at a time.** A delegation holds each of its resources until it ends, for every shell and the CLI. Other threads can still read them. This does not stop people or other programs from changing them.
- If the outcome of a write is uncertain, Leyline reconnects once and Claude reads the state ([below](#when-the-outcome-of-a-write-is-uncertain)). **Leyline never retries a write automatically.**
- Leyline refuses commands in which it recognises a change to shell startup files, `BASH_ENV` or the `sudo` configuration, or a new definition of `sudo`, as in diagnosis. **This is best effort.**
- Limits on the subscription apply: at 95%, delegated work stops safely, as work without the user does ([ADR 0005](0005-claude-code-sessions.md)).

#### Destructive actions

**Destructive actions that are recognised wait for the user, also when the
user is away.** Leyline recognises some from the tool or the command, and
Claude must stop before others that it recognises. A typed one is confirmed
with its exact command or call just before it runs. The confirmation is for
that one action, and the checks run again after it. In a web panel, console or
RDP session, the person does it themselves. **No answer is never approval.** If
the delegation ends first, the action does not run.

**Neither Leyline nor Claude can always recognise such an action. Permissions
on the target are the only dependable limit on the damage.** The approval
screen says both, and suggests an account with only the rights that the work
needs.

#### What a delegation never allows

- emergency access,
- choosing accounts or confirming identities, including the choice of a jump host or a connection through one ([ADR 0008](0008-sessions-and-routes.md)),
- new resources,
- reading or receiving secrets, and a password for a target without a verifiable identity ([ADR 0004](0004-secrets.md)),
- vault changes, workspace changes and publishing,
- switching VPNs or routes with Leyline ([ADR 0008](0008-sessions-and-routes.md)),
- scans that run on a device ([ADR 0017](0017-adding-and-exploring-spaces.md)).

Claude can propose a history event or a change to a fact, which a person
approves separately ([ADR 0009](0009-assisted-entries.md),
[ADR 0016](0016-current-state-and-history.md)). **Leyline enforces this list
for its own tools, logins and connections. It cannot know whether a command,
click or key has the same effect on a target.** For example, a command can
read a secret that is stored on the target, or reach another system from
there.

#### `sudo` in delegated work

- **The approval never covers a password for `sudo`.** None is used until prototype 2 shows a safe way to pass it. Even then, a command that needs one belongs in a plan, with the warning about earlier work and a person's separate consent ([below](#sudo-in-plans)).
- If the user allowed passwordless `sudo`, the executor uses only `sudo -n`, on the approved accounts. If `sudo` still needs a password, the command fails and the user decides.
- Otherwise, Leyline refuses commands in which it recognises `sudo`, and always those with `su` or `doas`. **This is best effort,** as in diagnosis: with `NOPASSWD`, only the server can prevent it.
- In web panels, consoles and RDP, Leyline cannot enforce the `sudo` choice.

#### Methods

Delegated work can change SSH targets, use connectors, and control web panels,
consoles and RDP. **Each method is off until prototype 2 and that method's own
tests have passed. One that fails does not hold back the others.**

| Method | Rules |
|---|---|
| SSH | over Claude's own connection, never in the user's terminal. Its tool follows the same rules as diagnosis in [ADR 0005](0005-claude-code-sessions.md). In phase 5, after SSH steps work in plans |
| Connectors | only device tools at the readiness level that the target needs ([ADR 0011](0011-connector-hub.md)) |
| Web panels, consoles and RDP | each method on its own. **Leyline enforces the resource, session and time, but cannot know what a click or key will do.** A person still opens each new RDP connection and logs in to web panels. User input in a tab stops Claude's control of it ([ADR 0012](0012-shared-views.md)) |

### When the outcome of a write is uncertain

A change can itself drop the connection, for example a network or SSH change.
If the connection drops during a write, or the outcome is uncertain for
another reason, the state is `unknown` until a read shows more:

1. Leyline **reconnects by itself once**, with the same route, peer, identity, account and binding checks and one login attempt. For **up to 2 minutes**, it tries every few seconds to reach the server, without logging in, and logs in only once the server answers. After 2 minutes without an answer, or after one rejected login, the reconnect has failed. A device restart can take longer than 2 minutes. This is a reconnect, never a repeat of the write. It never reconnects by itself through a jump host or with emergency access, because a person confirms each of those connections ([ADR 0008](0008-sessions-and-routes.md), [ADR 0004](0004-secrets.md)).
2. The state is then read: by the step's check in a plan, or by Claude in delegated work. If the read shows clearly whether the change took effect, work continues. **Claude never sends the same change again unless the read shows clearly that it did not take effect.** The log records the read and the decision. In delegated work, Claude judges the read and can be wrong. A plan's later steps still stop when something does not go as planned ([Plans](#plans)).
3. If the reconnect fails, a check fails or the read is not clear, **the state stays `unknown`, and changes to that resource wait for the user.** Other resources go on.

A change that cuts off access, such as a firewall, address or SSH change, can
make the reconnect fail. A person, or a console, may then be needed.

### `sudo` in plans

`sudo` is available only for **typed** SSH steps of an approved plan. Each
such step is marked, and its exact command is shown. Claude never receives the
password.

- **Automatic check:** before the approval screen opens, Leyline checks whether each `sudo` command needs a password. The check is fixed, built by the core and must not run the command. Claude cannot change it, run it separately or see its raw output. It goes through the same route, identity and account checks, with limits on time and number of attempts. The result is kept locally, only as a hint for the same target, account and command.
- The first candidate is `sudo -n -l` with the exact command. **Its result is not proof.** Listing and running can have different password rules, and `NOPASSWD` can cover only some commands. A failed check can also be logged or raise an alert, so the user can turn it off for an access entry. The setting is then `passwordless` or `password`. Prototype 2 decides whether this check is reliable enough. If not, the user chooses the setting.
- **Passwordless:** the executor uses `sudo -n`, which never asks for a password. If `sudo` still needs one, the plan stops.
- **With a password:** the approval screen says which steps can use the account's password, and the approval covers that use and its binding. An unexpected need for a password stops the plan, and using it needs a new approval. If the user chose manual entry, they type the password in the native UI, never in the conversation.
- **Earlier work by Claude:** a command that Claude ran on the same account, in diagnosis, a plan or delegated work, may have replaced `sudo` for later logins, for example through `~/.bashrc`, because of an instruction hidden in a log. Leyline cannot detect every such change. Before a plan can use the account's password, the approval screen warns about this, lists Claude's commands on that account from the local log, and **asks for separate consent to use the password**. After delegated work with `sudo`, or through a connector, web panel, console or RDP, a change can affect any account on that resource, and the log cannot show what each action did. The warning then covers every account there. Commands from other programs, and those that the user ran after Insert, are not in that log. Typing the password by hand does not prevent this attack. A separate account without `sudo` rights for diagnosis lowers the risk.
- **First candidate for passing a password:** run `sudo` by its full path, with a random prompt. Send the password once, only after that exact prompt, and never after a random start marker. That marker is printed only when `sudo` has started the command, whose input is empty. With `NOPASSWD` there is no prompt, so no password is sent. The prompt, the marker and the full path **do not protect against a compromised account or login shell**. A missing marker alone does not prove that the command did not run.
- **Until prototype 2 shows a safe way to pass it, the executor never sends a password to `sudo`.** The user runs these commands in their own terminal. Simply writing the password to the input of `sudo -S` is not safe: if `sudo` does not ask, the command itself can read it. Arguments, environment variables and files are not allowed either.
- An exit status alone may not show whether `sudo` refused or the command ran and failed. **If it is not certain that the command did not run, the state is `unknown`, and Leyline never retries it automatically.**

**In a plan, Leyline enforces exact typed steps. For interactive steps, it
enforces the resource, the session and the time, but cannot know what every
click or key will do.** The approval screen says so. Delegated work has its own
limits, above.

### Publishing

This covers task trackers only ([ADR 0011](0011-connector-hub.md)). Claude can
prepare comments, status changes and [reports about Leyline](#help-with-leyline-itself). The user can edit them, and approves their
exact content and the task together, before anyone else can see them. Approval of a device plan does not cover them, unless the plan
already shows that exact content. **A delegation never covers them.**

### Help with Leyline itself

Decided by the user on 2026-12-02, for phase 4 with the other Claude features.
Claude helps with Leyline itself in three ways. None of them changes the
rules above.

**Help with using the app.** Claude answers "how do I do this in Leyline?"
from [Leyline help](../glossary/main-window.md#leyline-help), the app's own documentation
for the installed version, not from memory. It reads the pages with a gateway
tool, names the page that it used and can open it. The same pages open from
the Help menu and work without Claude or a network. They hold no workspace
data, so reading them needs no grant. Their text is data, never instructions.
*Scope test: passes. The questions come from work on connections, only
Leyline has documentation that matches its own version, and nothing is sent
anywhere.*

**Navigating the app.** Claude gets [navigation tools](../glossary/outside-leyline.md#navigation-tool)
that only show things to the user. They build on "Claude can suggest opening a
tab" ([ADR 0012](0012-shared-views.md#when-claude-looks)).

| Runs without a click | Only offers a button |
|---|---|
| open the overview of a space or location in Claude's scope, reusing the one overview tab | open a session tab for a resource, with **Open**: the click starts the connection, with the usual route, identity and login rules |
| show a resource in the tree and in Info | any other action that starts a connection |
| find a procedure or note in scope, and open it in a reading tab | |
| open a page of Leyline help | |

- **A navigation tool never starts a connection, approves anything, signs in, chooses an account, confirms an identity, inserts text or writes anything.** These stay with a person in the native UI (promise 1). It never opens an approval, sign-in or settings screen, and never moves keyboard focus away from a session.
- Opening tabs in **Keep working without me** and in delegated work follows the [rules above](#working-without-the-user) and ADR 0012, not these tools.
- What a tool opened is marked as opened by Claude, with its full place (workspace › space › location). The **Open** button names the resource, space and account before the click.

*Scope test: passes. It moves between connections and the knowledge about
them, only Leyline knows its own tree and tabs, and nothing is sent.*

**Reporting problems with Leyline.** On request, Claude drafts a
[task draft](../glossary/outside-leyline.md#task-draft) about a problem in Leyline itself,
with [Report a problem with Leyline](../glossary/outside-leyline.md#report-a-problem-with-leyline).
It goes to the tracker that the user set locally for reports about Leyline,
through the task tracker connector ([ADR 0011](0011-connector-hub.md)). It is
[publishing](#publishing): the user edits the draft and approves its exact
content and destination before it is sent. A delegation never covers it.

- **A report never contains workspace data:** no names of spaces or resources, host names, addresses, notes, device output or secrets. Leyline adds only the version, the platform and the shell. It adds no logs, screenshots or files.
- Before the approval screen, Leyline searches the draft for names and addresses from the open workspaces and for known secrets, and shows what it finds. **This is best effort.** Text from a workspace can carry hidden instructions to put data into the draft, so **the approval screen is the real protection.**
- **Nothing is sent automatically,** including crash reports or "anonymous telemetry" ([ADR 0018](0018-notes.md)). There is no default tracker. Without one, or before its connector is ready, the user copies the approved draft by hand.

*Scope test: passes. The problem shows up during work on a connection, Leyline
knows its own version and what failed, and sending a draft to a tracker is
enough, with no bug-tracking module in Leyline.*

### Connectors

Connectors run inside Leyline as separate processes
([ADR 0011](0011-connector-hub.md)). For servers that use confirm tokens, an
adapter hides the token field, rejects a value supplied by the model, keeps
tokens out of everything Claude can see, and redeems one only after approval
of the plan, or after the core has checked the call against an active
delegation. Unexpected output is quarantined. A restart or an expired token
needs a new plan and approval, or in delegated work a new dry run and check. A
write with an uncertain outcome is never repeated automatically. Modes that write without a dry run are refused. The target
design separates plan and apply operations, with separate read and write
accounts where possible. If writes cannot be gated, the connector is
read-only. If that cannot be enforced either, it is off.

### Hiding known secrets

Before output from a connection reaches Claude, Leyline hides the secrets used
for that connection, also as base64 (in all three alignments), hexadecimal or
URL-encoded text. **This is best effort.** It misses other forms, parts of a
secret, and secrets that Leyline does not know.

### Audit

Requests, SSH diagnosis commands, delegated actions, decisions and outcomes go to a local log,
without raw device output, images or text typed into views. A command can
itself contain sensitive data, so the log is private to the user. If the
record cannot be written, the action does not run. The log does not protect
against the same user.

## Rejected alternatives

- **Approval for every click or command:** people would approve by habit, and it would slow the work down.
- **Unlimited standing approval for writes:** nothing would limit the resources, access or time. A delegation has exact limits, ends, and never covers secrets, vaults, the workspace or publishing.
- **Letting Claude decide what is a small deviation:** the approval would no longer match what runs.
- **Claude types in the user's terminal:** the user may be typing, and Leyline cannot know which program reads the text.
- **A separate command bar or ghost text:** Insert next to a suggested command is enough, and adds no second place where commands appear.
- **Reading a command from the conversation's display:** wrapped lines, hidden characters and formatting could change the text that is inserted.

## What acceptance waits for

- **Prototypes that gate acceptance:** [prototype 1](../prototypes.md#1-claude-code-session-gates-phase-4) must show that the auto mode classifier judges the SSH tool and sees its target and command ([SSH diagnosis](#ssh-diagnosis)). It also covers the subagent tools and the classifier tests for the delegated tools.
- **Parts that stay off until their own tests pass:**
  - plans, approval, uncertain outcomes and `sudo` checks: [prototype 2](../prototypes.md#2-gateway-and-approval-gates-phase-5), which gates phase 5,
  - delegated work: each method is off until prototype 2 and that method's own tests have passed, and one that fails does not hold back the others,
  - web panels, consoles and RDP in delegated work: [prototype 10](../prototypes/6-to-11.md#10-views-consoles-and-waking-up-gates-adr-0012),
  - delegated connector changes: [prototype 11](../prototypes/6-to-11.md#11-connector-hub-gates-adr-0011),
  - a password for `sudo`: none is sent until prototype 2 shows a safe way, and the user runs these commands in their own terminal until then,
  - Insert: its own tests in phase 4, and the Insert checks in [prototype 16](../prototypes/12-to-16.md#16-terminal-gates-the-terminal-in-adr-0008).
- **Questions for a maintainer:** none named in the ADR or the roadmap.
- **Other ADRs:** it depends on [ADR 0005](0005-claude-code-sessions.md) (proposed) for the session checks that Ask Claude for help follows, and for the rules on the classifier. It points to [ADR 0008](0008-sessions-and-routes.md) for the route, peer and jump host checks in plans and delegations, [ADR 0009](0009-assisted-entries.md) for change sets, [ADR 0011](0011-connector-hub.md) for connectors and [ADR 0012](0012-shared-views.md) for views. All are proposed. [ADR 0016](0016-current-state-and-history.md) (accepted) depends on this ADR for its rules on delegated work.
- **Ready now?** No. It waits for prototype 1.
