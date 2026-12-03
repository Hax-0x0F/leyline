# Roadmap

**Start every session here.** This file gives the direction. What comes next and whether it is done lives in the tracker (GitHub issues, one milestone per phase). Decisions are in [adr/](adr/).

## Direction

Leyline is a native connection manager for macOS and Linux. Manual work comes first, and each shell is useful without Claude. Claude's help is added in stages, each behind the tests of the two promises in [AGENTS.md](../AGENTS.md#two-promises). Prototypes that affect the core run before the code that depends on them.

## Current focus

Decided on 2026-12-02: a macOS app that is useful for manual work and connects to devices, in this order:

1. SSH with a login from a vault.
2. Web panels ([prototype 4](prototypes.md#4-web-panels), WebKit on macOS first).
3. RDP.

A prototype goes only as far as the decision it gates needs. The GNOME shell and the Linux engines follow the first useful macOS app. Tests of the two promises, such as prototype 1 and the review of secrets, keep their full depth.

## Non-goals

Anything that fails the [scope test](../AGENTS.md#scope-test): boards, sprints, assigning tasks, schedules, invoices, performance reports, full timesheets, a wiki, mail and chat.

## Where the rest is

- [Phases](phases.md): the definition of phases 0 to 6, their order and a dated status snapshot.
- [Open decisions and ideas](open-decisions.md): what waits for a maintainer, and what is not planned.
- [Prototypes](prototypes.md), [features](features.md), [threat model](threat-model.md).
