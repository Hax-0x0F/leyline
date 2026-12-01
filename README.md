# Leyline

A native connection manager for macOS, GNOME and KDE that keeps connections next to
the knowledge of how to work on them, and opens Claude Code with that context.
Workspaces are plain files, optionally in git. There is no server.

**Status:** phase 0, design. There is no application code yet.
[ADRs](docs/adr/) 0001-0003 are accepted; the others are proposals.

- Contributor and agent rules: [AGENTS.md](AGENTS.md)
- Roadmap and open decisions: [docs/roadmap.md](docs/roadmap.md)
- Decisions: [docs/adr/](docs/adr/)
- Feature matrix: [docs/features.md](docs/features.md)
- Data model and schema v0: [docs/data-model.md](docs/data-model.md)
- Threat model: [docs/threat-model.md](docs/threat-model.md)
- Prototypes and their pass criteria: [docs/prototypes.md](docs/prototypes.md)

## Checks

Requires [uv](https://docs.astral.sh/uv/) and [Node.js](https://nodejs.org/) 22
or later. The script runs pinned versions of every linter. CI runs the same
script.

```sh
scripts/check.sh
```

## Distribution

There are no releases yet. The licence is an open decision in the
[roadmap](docs/roadmap.md). Until it is made, do not copy code from other
projects.

Not affiliated with Royal Apps. "Royal TSX" is named only for comparison.
