# 0019: Work summaries

- Status: accepted
- Date: 2026-12-02
- Accepted: 2026-12-02

## Context

People often have to write down afterwards what they did and how long it took.
Leyline knows which connections were used. A task tracker knows why the work
was done and who is responsible. **Leyline should prepare an accurate summary,
not manage tasks.**

## Decision

### From work to a summary

Work summaries are optional and off by default. Each user turns them on
locally. Workspace data cannot turn them on.

1. People work as usual. **A task can be linked at the start, during the work or at the end**, with a pasted link or from the simple list of their own tasks ([ADR 0011](0011-connector-hub.md)). Without a tracker, they can still use a summary.
2. Leyline records **locally** which resource was used and when. This record never contains screen content, typed text, commands or output.
3. At the end, it proposes one summary, for example "Router: VPN diagnosis, 35 min", and a draft comment. The description comes from the person or an approved plan. Without either, it names only the resource and kind of session. Claude can suggest a description on request, from data in its scope. Leyline never guesses why the work was done.
4. The person edits it, then copies or discards it. **Nothing is sent automatically.**

### Time

| Kind | How it is counted |
|---|---|
| **A person's work** | active time in sessions, without breaks; time in parallel tabs is counted once |
| **Claude's work** | its running time, kept apart, and tokens if Claude Code reports them. **It never becomes a person's hours automatically** |
| **Work together** | both results side by side, never added together |

- An open session is not proof of work, and Leyline cannot see a phone call or someone thinking. **The time is only a suggestion. A person decides what goes into any record.** How to account for Claude's work is for each user or team to decide.
- Activity is measured only inside Leyline, from the times of actions and never their content. It does not watch other applications. The length of a break can be changed. If a value is missing, Leyline says so and does not estimate it.
- The data stays on this computer, is never added to the workspace, and has a limited lifetime that the user can change. They can see, pause and delete it at any time. Other people cannot see it. **There are no comparisons, rankings or reports about people.**

### Later: sending to a tracker

The first version only has **Copy**. Sending a summary or time entry may follow
if summaries prove useful, and needs a change to this ADR. First, the
connector's support, terms and permissions must be checked. It must also be
clear how it keeps the time of a person and of Claude apart. If it cannot,
Claude's time is not sent as time.

Before anything is sent, the person would see and approve the exact task, text,
date, time and kind of work. If it is unclear whether sending worked, Leyline
checks and never sends it again automatically
([ADR 0006](0006-gateway-and-plans.md)).

### Out of scope

Boards, sprints, assigning tasks, schedules, invoices, performance reports and
full timesheets. The scope test in [AGENTS.md](../../AGENTS.md#scope-test)
applies to every addition. This feature must not delay the first manual
version.

## Consequences

People get a starting point for their records, but must still check it. Time
spent outside Leyline has to be added by hand.

## Rejected alternatives

- **Counting every open session as work:** sessions often stay open without any work.
- **Adding the time of people and Claude together:** it would show hours that nobody worked.
- **Sending summaries automatically, or collecting them for a team:** this would turn a personal aid into a way to monitor people.
- **Building a task or time management module:** trackers already do this.

## What acceptance waits for

Accepted on 2026-12-02. What it decides is the local version: the summary that
Leyline prepares from its own data, which the person copies. What stays open or
off:

- **Prototypes that gate acceptance:** none.
- **Parts that stay off until their own tests pass:** sending a summary or time entry to a tracker. The first version only has **Copy**. Sending needs a change to this ADR, after the connector's support, terms and permissions are checked and it is clear how the connector keeps the time of a person and of Claude apart.
- **Still open:** whether the local version is useful enough to add sending to a tracker. The roadmap lists this as open. It is asked after the local version has been used, and it must not delay phase 3. Accepting this ADR does not answer it. On 2026-12-04 the maintainer confirmed: the decision follows several weeks of using the local version.
- **Other ADRs:** it mentions [ADR 0011](0011-connector-hub.md) (proposed) for linking a task and for the simple list of the user's own tasks. Without a tracker, summaries still work.
