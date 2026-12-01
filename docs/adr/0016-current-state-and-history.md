# 0016: Current state, changes and history

- Status: proposed
- Date: 2026-12-01

## Context

Knowledge goes out of date when people have to remember to update it. Leyline
can compare a resource with its specification while someone works on it. Not
every reading is knowledge, though. **What matters is what changed, and what
that change means.**

## Decision

### What is read, and when

Enabled reviewed reads can cover system and software versions, hardware,
network and access, and selected settings. Full configuration is never stored.
Reads run when a session opens, on request, when Claude starts work under a
read grant, and **while a session is open** (every minute by default, less
often for heavy reads and after failures). A watch can also run them, within
its limits ([ADR 0012](0012-shared-views.md)).

- Reads never delay a session. They need a supported connector, API or command, and pass the same route, identity and secret checks as a connection.
- Leyline shows when each value was read, and marks old ones. CPU, memory and similar readings are **never written to the workspace**. A private local copy of the last reading can be kept for a limited time (30 days by default), and can be deleted at any time.
- Leyline does not scan networks or read resources around the clock. **This is not monitoring**, and it finds problems only while it is reading.

### What a difference means

| Meaning | Example | What Leyline does |
|---|---|---|
| **Ordinary change** to a fact | a new system version | updates the fact and adds a history event, together |
| **Possible replacement or wrong target** | another serial number | stops automatic updates and asks a person |
| **Difference from an intended setting** | a VLAN that should not be there | shows it; a person records a planned change, or starts a fix or a task |
| **Problem** | CPU at 100% for a set time, a full disk, a failed backup | shows a warning and drafts a task |
| **Normal variation** | CPU at 35% | shows it, and nothing else |

A resource keeps `facts` (what it is) apart from `intended` (how it should
be). **A reading never changes `intended`.** Data that another system owns is
changed there: Leyline only drafts the change.

### Automatic updates of facts

This is the only exception to reviewing every workspace change
([ADR 0009](0009-assisted-entries.md)). Claude cannot use or extend it. The
core can update a fact only if:

- the user chose that field **in local settings**, and it is `version` or an entry in `facts`. Network, access and selected settings qualify only when they are recorded as `facts`, never as `intended`. Workspace data cannot enable a field;
- the route and the device identity are confirmed, the serial number matches when one is recorded, and no difference on that resource is waiting for a decision;
- two separate reads agree, and nobody has changed the field since Leyline loaded it;
- the new value is present and valid. **A missing value never deletes anything.**

The fact and its event are saved as one change set that can be recovered after
a crash. If the event cannot be saved, the fact does not change. The user sees
each change and can undo it, which adds another event. Leyline does not commit
or push. In a git workspace it fetches first and looks for the same change. If
it cannot fetch, or the branch cannot be fast-forwarded, it only proposes the
update. In folder and `.leyline` workspaces, other people may see a change at
once, so **automatic updates are off by default**.

### History

Each event is a separate file with a stable id, so events rarely conflict. It
records the resource, date, kind, changed fields, source and any reason. After
an approved plan, Leyline can add the plan's purpose and result. For a change
made elsewhere, **Leyline knows when it noticed the change, not when it
happened, who made it or why**. It can ask, but never guesses. If two people
record the same change, Leyline offers to merge the events.

### Problems and tasks

- Thresholds combine a value with a time, and can be changed locally. A single high reading is not a problem.
- Leyline looks for a matching task, then drafts a new one or a comment with the symptoms, times, readings and a link to the resource. The person can edit it, and it is sent **only after approval** ([ADR 0006](0006-gateway-and-plans.md)). It goes to a task service through a connector, for example ClickUp, Notion, Gitea or GitLab. Leyline has no task list of its own.
- A lookup cannot rule out every duplicate. If it is unclear whether sending worked, Leyline checks and never sends again automatically.
- An event can link to the task. The link never contains a login or token.
- Without a connector, the draft can be copied. An alert from a monitoring system may later start the same process, but cannot start work by itself.

## Consequences

- Knowledge is checked during normal work, but can be old between sessions.
- A resource's history explains its current specification.
- A wrong reading can still pass these checks. Events and undo make it visible and reversible, but do not prevent it.

## Rejected alternatives

- **Separate files for every observation:** they repeat the specification and fill the history with readings that mean nothing.
- **Copying the current state into the specification:** a mistake on a device would become the intended state.
- **Creating tasks automatically:** false alarms and duplicates would be visible to others at once.
- **One fixed computer that reads everything:** this is monitoring, and it needs access to every network and many secrets.
