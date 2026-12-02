# 0016: Current state, changes and history

- Status: accepted
- Date: 2026-12-01
- Note: proposed changes to facts from readings stay off until prototype 13 passes. Its rules for delegated work depend on [ADR 0006](0006-gateway-and-plans.md) (proposed).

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
read grant, and **while a session is open** (every 5 minutes by default, less
often for heavy reads and after failures). To check how long a possible problem
lasts, Leyline can read only that value every minute for a short time. A watch can also run them, within
its limits ([ADR 0012](0012-shared-views.md)).

- Reads never delay a session. They need a supported connector, API or command, and pass the same route, identity and secret checks as a connection.
- Reads use only the account that is bound to the device, and never emergency access. They keep a connection open where possible instead of logging in each time. **After one rejected login, they stop** until a person chooses what to do. The interval can be changed for each resource.
- Leyline shows when each value was read, and marks old ones. CPU, memory and similar readings are **never written to the workspace**. A private local copy of the last reading can be kept for a limited time (30 days by default), and can be deleted at any time.
- Leyline does not scan networks or read resources around the clock. **This is not monitoring**, and it finds problems only while it is reading.

### Status strip

Under an open SSH session, or a RouterOS session in a Leyline tab, a strip
shows load or CPU, available memory, disk usage, uptime, and the time of the
last reading. It is manual work and needs no Claude.

- **How:** one reviewed, fixed read command, or a connector for RouterOS, over **Leyline's own connection** with the bound account. It never uses the user's shell, history or terminal. It reads every 5 minutes while the session is open, as above, and uses the short, faster check when a threshold is near.
- **On failure:** an old value is greyed out, with its time. After one rejected login, the strip stops and says why. A device without a reviewed read or connector shows "no statistics for this device type". Leyline never guesses a value.
- **Warnings** use text, not only colour, with the thresholds and task drafts below. Nothing is written to the workspace. The private local copy follows the rules above.
- **Cost:** the server sees a second login, and the strip shows it. The strip can be turned off for each resource.

### What a difference means

| Meaning | Example | What Leyline does |
|---|---|---|
| **Ordinary change** to a fact | a new system version | proposes the new value and a history event, together |
| **Possible replacement or wrong target** | another serial number | stops proposing changes and asks a person |
| **Difference from an intended setting** | a VLAN that should not be there | shows it; a person records a planned change, or starts a fix or a task |
| **Problem** | CPU at 100% for a set time, a full disk, a failed backup | shows a warning and drafts a task |
| **Normal variation** | CPU at 35% | shows it, and nothing else |

A resource keeps `facts` (what it is) apart from `intended` (how it should
be). **A reading never changes `intended`.** Data that another system owns is
changed there: Leyline only drafts the change.

### Proposed changes to facts

**Leyline never updates a fact by itself, in any kind of workspace.** This is
not an exception to reviewing workspace changes
([ADR 0009](0009-assisted-entries.md)). The core proposes a change only if:

- it is to `version` or an entry in `facts`, and that field already has a value. Network, access and selected settings qualify only when they are recorded as `facts`, never as `intended`;
- the route and the device identity are confirmed, the serial number matches when one is recorded, and no difference on that resource is waiting for a decision;
- two separate reads agree, and nobody has changed the field since Leyline loaded it;
- the new value is present and valid. **A missing value never deletes anything.**

The user sees the old and new values, the time and source of the reads, and the
history event. They can approve several changes together, or reject any of
them. Leyline checks everything again after approval. It saves the fact and its
event as one change set that can be recovered after a crash, or saves neither.
The user can undo the change, which adds another event. Leyline does not commit
or push. In a git workspace, it fetches first, looks for the same change, and
shows if it cannot fetch or the branch cannot be fast-forwarded. A rejected
change is not proposed again until the value changes. Proposals wait locally
and never block other work.

### History

Each event is a separate file with a stable id, so events rarely conflict. It
records the resource, date, kind, changed fields, source and any reason. The
approval screen of a plan also shows a draft event with its purpose, which the
user can edit or turn off. After the plan, **Leyline, not Claude,** adds the
result (`done`, `stopped` or `unknown`) and the steps that ran, and saves the
event without another question. It asks first if it would add anything else.
Delegated work has no event approved in advance ([ADR 0006](0006-gateway-and-plans.md)).
Claude can propose one, or a change to a fact, and a person approves it
separately, like any change set. Leyline never saves it by itself.
Events never contain secrets or raw command output. For a change
made elsewhere, **Leyline knows when it noticed the change, not when it
happened, who made it or why**. It can ask, but never guesses. If two people
record the same change, Leyline offers to merge the events.

### Problems and tasks

- Thresholds can be changed or turned off locally. They combine a value with a time where that makes sense, so a single high CPU reading is not a problem. **Starting values:** CPU at 95% or more for 10 minutes, a disk at least 90% full, and a failed last backup, if Leyline can check it. Memory has no default threshold, because high use is often normal.
- Leyline looks for a matching task, then drafts a new one or a comment with the symptoms, times, readings and a link to the resource. The person can edit it, and it is sent **only after approval** ([ADR 0006](0006-gateway-and-plans.md)). It goes to a task service through a connector, for example ClickUp, Notion, Gitea or GitLab. Leyline has no task list of its own.
- A lookup cannot rule out every duplicate. If it is unclear whether sending worked, Leyline checks and never sends again automatically.
- An event can link to the task. The link never contains a login or token.
- Without a connector, the draft can be copied. An alert from a monitoring system may later start the same process, but cannot start work by itself.

## Consequences

- Knowledge is checked during normal work, but can be old between sessions.
- A resource's history explains its current specification.
- A wrong reading can still pass these checks. Events and undo make it visible and reversible, but do not prevent it.

## Rejected alternatives

- **Updating facts automatically:** a wrong reading would change shared knowledge, and this would be the only workspace change without a person's approval.
- **Separate files for every observation:** they repeat the specification and fill the history with readings that mean nothing.
- **Copying the current state into the specification:** a mistake on a device would become the intended state.
- **Creating tasks automatically:** false alarms and duplicates would be visible to others at once.
- **One fixed computer that reads everything:** this is monitoring, and it needs access to every network and many secrets.
- **Status strip: reading every second:** it adds load and log entries on the device for little gain.
- **Status strip: a script in the user's shell:** it would type into the user's session, depend on their shell and history, and could mix with their work.
- **Status strip: listing other users' network connections:** it shows other people's activity, which the strip does not need.
- **Status strip: failing without showing it:** an old or missing value would look current.
