# Leyline

A native connection manager for macOS, GNOME and KDE that keeps connections next to
the knowledge of how to work on them, and opens Claude Code with that context.
A workspace is a git repository, a folder or a single `.leyline` file, and
lives outside this repository. There is no server.

**Status:** phase 0, design. There is no application code yet.
[ADRs](docs/adr/) 0001-0003, 0013 and 0014 are accepted; the others are proposals.

- Contributor and agent rules: [AGENTS.md](AGENTS.md)
- Roadmap and open decisions: [docs/roadmap.md](docs/roadmap.md)
- Decisions: [docs/adr/](docs/adr/)
- Feature matrix: [docs/features.md](docs/features.md)
- Data model and schema v0: [docs/data-model.md](docs/data-model.md)
- Threat model: [docs/threat-model.md](docs/threat-model.md)
- Prototypes and their pass criteria: [docs/prototypes.md](docs/prototypes.md)
- Test environments: [docs/testing.md](docs/testing.md)

## After cloning

- **Rules:** [AGENTS.md](AGENTS.md) for people and agents, then [docs/roadmap.md](docs/roadmap.md).
- **Ready at once:** two Claude Code project skills in `.claude/skills/`. `leyline-ui-macos` is for the macOS shell's UI, and `leyline-herdr` is for coordinating task work ([docs/agent-kit.md](docs/agent-kit.md)). If Claude Code asks whether you trust this folder, that decision is always yours.
- **GNOME and KDE UI:** always follow the official [GNOME HIG](https://developer.gnome.org/hig) and [KDE HIG](https://develop.kde.org/hig).
- **Optional:** a local copy of Apple HIG references for the macOS skill. Run `uv run scripts/fetch_apple_hig.py` yourself. It asks before downloading ([docs/agent-kit.md](docs/agent-kit.md#optional-apple-hig-copy)).
- **Checks:** need uv, Node.js 22 or later, and Git. gitleaks is optional locally and required in CI.

## Checks

Requires [uv](https://docs.astral.sh/uv/), [Node.js](https://nodejs.org/) 22
or later, and Git. The script runs pinned versions of every linter, and the
secret scan if [gitleaks](https://github.com/gitleaks/gitleaks) is installed.
CI runs the same script.

```sh
scripts/check.sh
```

## Distribution

There are no releases yet.

## Licence

GPL-3.0-or-later, see [LICENSE](LICENSE). The details are in
[ADR 0014](docs/adr/0014-licence.md).

Not affiliated with Royal Apps. "Royal TSX" is named only for comparison.
