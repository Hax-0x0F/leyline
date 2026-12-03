# Glossary: outside Leyline and terms the interface does not name

Part of [Glossary](../glossary.md).

## Outside Leyline

### Task tracker

- **PL:** Tracker zadań (decided)
- **Is:** an external service, such as ClickUp, Gitea or GitLab, that knows why work is done and who is responsible. Leyline connects to one only through an optional connector.
- **Is not:** part of Leyline. Leyline has no task list, board or queue of its own.
- **ADR:** [0011](../adr/0011-connector-hub.md), [0019](../adr/0019-work-summaries.md)

### Task (in a task tracker)

- **PL:** Zadanie w trackerze (decided). *Zadanie* appears only together with the tracker.
- **Is:** an item in a task tracker. A thread can start from one, and Leyline keeps only a link to it. Comments and status changes are published only after approval.
- **Is not:** a thread. Interface text says "task" only together with the tracker, and the check enforces this.
- **ADR:** [0011](../adr/0011-connector-hub.md), [0006](../adr/0006-gateway-and-plans.md#publishing)

### Task draft

- **PL:** Szkic dla trackera (decided)
- **Is:** text that Leyline or Claude prepares for a tracker, for example for a problem. A person edits and approves it before it is sent.
- **Is not:** a task in Leyline. It exists only until it is sent or copied.
- **ADR:** [0016](../adr/0016-current-state-and-history.md#problems-and-tasks)

### Report a problem with Leyline

- **PL:** Zgłoś problem z Leyline (decided)
- **Is:** the command that prepares a task draft about a problem in Leyline itself, for the tracker that the user set locally. Claude can draft it, and a person can write it alone. It never contains workspace data.
- **Is not:** a crash report or telemetry. Nothing is sent without a person's approval.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#help-with-leyline-itself), [0011](../adr/0011-connector-hub.md)

### Publishing

- **PL:** Publikowanie (decided)
- **Is:** sending comments, status changes or reports about Leyline to a task tracker, after a person approves their exact content.
- **Is not:** something a delegation or a device plan covers by itself.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#publishing)

### Work summary

- **PL:** Podsumowanie pracy (decided). The check allows this phrase.
- **Is:** an optional, local summary of which resources were used and for how long, to copy into a tracker.
- **Is not:** a timesheet, a report about people, or a thread.
- **ADR:** [0019](../adr/0019-work-summaries.md)

## Terms the interface does not name

### Gateway

- **PL:** not shown
- **Is:** Leyline's MCP server for its Claude Code sessions. It gives Claude reads, views and ways to propose, never to approve.
- **Is not:** a network gateway.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#channel), [0011](../adr/0011-connector-hub.md)

### Navigation tool

- **PL:** not shown
- **Is:** a gateway tool that only shows things to the user: an overview, a resource, a procedure, a note or a page of Leyline help. Opening a session is only offered with **Open**.
- **Is not:** a way to start a connection, approve, sign in, choose an account, insert text or write.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#help-with-leyline-itself), [0012](../adr/0012-shared-views.md#when-claude-looks)

### Executor

- **PL:** not shown
- **Is:** the part of the core that runs approved typed steps after rechecking them.
- **Is not:** Claude.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#plans)

### File version

- **PL:** not shown
- **Is:** the SHA-256 of a file's bytes as Leyline read them. A save names the version it was based on, so that a file that changed since then is a conflict.
- **Is not:** a git commit, or a version of the schema.
- **ADR:** [0003](../adr/0003-workspace-data.md), [core](../../core/docs/writing-notes.md#writing-notes)
