# Glossary

One word for each idea, in the docs and in the interface. Use these terms, and
add a new one on the page for its area (see Pages below) before you use it
in docs or interface text ([AGENTS.md](../AGENTS.md#project)). [glossary.yml](glossary.yml) holds the
same terms in a form that scripts read, with the words that interface text must
not use. `scripts/check_glossary.py` checks the interface strings against it.

Each entry gives the EN term, the PL interface term and its status:

- **decided:** the user chose it.
- **in use:** the mock-up or the docs already use it consistently. It stays until someone decides otherwise.
- **undecided:** nothing is chosen yet, or the docs use several words for one idea. The candidates and reasons are given, and a maintainer chooses.
- **not shown:** a term of the docs and the core that the interface does not name.

## Pages

Each term has one entry, on the page for its area:

- [Data](glossary/data.md): workspace, space, location, network, route, resource, colour, access entry, logins, vaults, encrypted files and connectors.
- [Main window](glossary/main-window.md): sidebar, tab group, right panel, preview tab, command palette, reading layout and Leyline help.
- [Working on connections](glossary/working-on-connections.md): sessions, tabs, the session status line, reachability, host keys, notes and their links, procedures, conflicts, drafts, and git commit, pull and push.
- [Claude](glossary/claude.md): thread, scope, grant, plans, approval and delegated work.
- [Outside Leyline](glossary/outside-leyline.md): task trackers, publishing, and the terms the interface does not name.

## Leyline is not a task manager

**Leyline knows what happened in connections. A task tracker knows why the
work was done and who is responsible** ([scope test](../AGENTS.md#scope-test)).
A conversation with Claude or another model is a [thread](glossary/claude.md#thread), never a task, ticket, job or
"work". The only tasks are those in a [task tracker](glossary/outside-leyline.md#task-tracker).

## Words the interface does not use

Interface text never uses these words, in EN or PL, in any inflected form.
[glossary.yml](glossary.yml) lists the exact patterns, the narrow exceptions
and the term to use instead.

| Word | Use instead | Allowed |
|---|---|---|
| task, *zadanie* | thread, *wątek* | together with the tracker: "task tracker", "a task from your tracker", *zadanie w trackerze* |
| ticket, *zgłoszenie*, *ticket* | thread, *wątek* | a Kerberos ticket (PL *bilet*), or together with the tracker |
| job, *zlecenie* | thread, *wątek* | none |
| work as the name of a thread: "Work", "new work", "this work", "work item", "work with Claude"; PL *praca* in any form | thread, *wątek* | the verb: "Keep working without me", *Pracuj beze mnie*, *Pracuje*; PL *podsumowanie pracy*, *czas pracy*, *praca ręczna* |

An exception for one string goes in `exceptions` in
[glossary.yml](glossary.yml), with its file, key and reason.
