# Glossary: Claude

Part of [Glossary](../glossary.md).

## Claude

### Thread

- **PL:** Wątek (decided). For example: "New thread" / "Nowy wątek", "Add to thread" / "Dodaj do wątku", "1 thread" / "1 wątek".
- **Is:** a conversation with Claude or another model about one matter, with its goal, scope and grants. It can start from a resource, a request or a task in a tracker. Several can run at once, and only one at a time can change a given resource.
- **Is not:** a task, ticket, job or "work" (PL: *zadanie*, *zgłoszenie*, *zlecenie*, *praca*). It has no assignee, due date or board. Do not confuse it with a [task in a task tracker](outside-leyline.md#task-in-a-task-tracker) that it may start from, or with a [session](working-on-connections.md#session).
- **Avoid (pl):** zgłoszenie, zgłoszenia, zgłoszeniu, zgłoszeniem, zgłoszeń, zgłoszeniom, zgłoszeniami, zgłoszeniach, zlecenie, zlecenia, zleceniu, zleceniem, zleceń, zleceniom, zleceniami, zleceniach
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#threads), [0034](../adr/0034-own-agent-loop-over-an-api.md#6-names-do-not-name-one-model)

### Scope

- **PL:** Zakres (in use)
- **Is:** the resource, space or workspace that a Claude Code session is for, and what Claude can see in it.
- **Is not:** a grant. A scope says where Claude works, and grants say what it may do there.
- **ADR:** [0005](../adr/0005-claude-code-sessions.md#start)

### Grant

- **PL:** Zgoda na dostęp (decided). *Zgoda* alone is not used for an approval.
- **Is:** what the user gives Claude in a thread: a **read grant** names resources and tools, and can include SSH diagnosis. It ends with the thread, after 8 hours at most.
- **Is not:** approval of a change, a delegation, or permissions on the target.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#reads)

### Ask AI for help

- **PL:** Poproś AI o pomoc (decided)
- **Is:** the button in every open session that starts a thread for that resource, with its tabs, saved data, notes, reads and SSH diagnosis. It offers the terminal only after a question.
- **Is not:** approval of a change, and the click alone never shares a terminal.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#asking-for-help-and-taking-over), [0034](../adr/0034-own-agent-loop-over-an-api.md#6-names-do-not-name-one-model)

### Stages of SSH help

- **PL:** Etapy pomocy przy SSH (decided)
- **Is:** how much Claude helps with SSH in a thread, chosen by the user: 1. view on request, 2. diagnosis, 3. approved plan, 4. delegated work. The user can start at any stage, go back or stop.
- **Is not:** work modes or a queue. Claude never moves to a higher stage by itself.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#how-much-claude-helps-with-ssh)

### View on request

- **PL:** Podgląd na żądanie (decided)
- **Is:** stage 1. After the user confirms that nothing confidential is visible, Claude sees the one terminal that the user chose.
- **Is not:** control of the terminal. Claude never types in it.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#how-much-claude-helps-with-ssh), [0012](../adr/0012-shared-views.md#when-claude-looks)

### SSH diagnosis

- **PL:** Diagnoza SSH (in use)
- **Is:** stage 2. Under a read grant, Claude runs commands that it chooses over its own SSH connection.
- **Is not:** read-only by design. Leyline cannot tell whether a command only reads.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#ssh-diagnosis)

### Plan

- **PL:** Plan (in use)
- **Is:** stage 3. Steps that Claude proposes and the gateway stores. A person approves the plan on a native screen, and the executor runs exactly those steps.
- **Is not:** a task list, a procedure, or a delegation.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#plans)

### Approval

- **PL:** Zatwierdzenie (decided), one word everywhere. *Zgoda* is kept for *Zgoda na dostęp*.
- **Is:** a person's decision in the native UI, on a screen built by the core from stored data: a plan, a delegation, a change set or content to publish.
- **Is not:** an answer in the conversation, a confirm token, or no answer.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md)

### Take over and fix

- **PL:** Przejmij i napraw (decided), and its button **Approve and take over** is *Zatwierdź i przejmij*
- **Is:** what Claude proposes to change something: one screen with the plan and its draft history event.
- **Is not:** an approval by itself. The user approves it.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#asking-for-help-and-taking-over)

### Delegation and delegated work

- **PL:** Delegowanie (decided), for both. Never *delegacja*, which in Polish means a business trip, and never *praca delegowana*.
- **Is:** stage 4. The user approves limits once (resources, accounts, kinds of access, time), and Claude solves a problem on its own within them.
- **Is not:** approval of each write, and never covers vault or workspace changes, publishing, secrets or emergency access.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#delegated-work)

### Keep working without me

- **PL:** Pracuj beze mnie (decided)
- **Is:** a choice in any thread that lets Claude go on while the user is away, for 2 hours by default and 8 at most, within existing grants and approvals.
- **Is not:** a mode, an approval or a delegation. It never extends a grant.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#working-without-the-user)

### Suggested command

- **PL:** Proponowane polecenie (decided)
- **Is:** a command that Claude proposes with `suggest_command`, shown in the native UI with **Insert**.
- **Is not:** a command read from the conversation's display, or a step of a plan.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#inserting-a-suggested-command)

### Change set

- **PL:** Zestaw zmian (decided)
- **Is:** Claude's proposed changes to one space and its vault, shown on one review screen and saved only after a person's approval.
- **Is not:** a commit, a plan for a device, or something a delegation covers.
- **ADR:** [0009](../adr/0009-assisted-entries.md#change-sets)

### Watch

- **PL:** Obserwacja (decided)
- **Is:** a time- and count-limited wait on a tab in scope that can resume Claude's thread when something changes.
- **Is not:** monitoring, and never an extension of a grant.
- **ADR:** [0012](../adr/0012-shared-views.md#watching-and-waking-up)
