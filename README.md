# Leyline

<img src="docs/images/icon-512.png" width="128" alt="Leyline app icon: a white node joined by three lines to three smaller nodes">

A native connection manager for macOS, GNOME and KDE that keeps connections next to
the knowledge of how to work on them, and opens Claude Code with that context.
A workspace is a git repository, a folder or a single `.leyline` file, and
lives outside this repository. There is no server.

**Status:** early releases of the macOS app: SSH, web panels, Telnet, SFTP,
VNC and RDP, notes, editing in the app, and logins from vaults. The GNOME and
KDE shells come before 1.0. The current focus is in
[docs/roadmap.md](docs/roadmap.md).

- Contributor and agent rules: [AGENTS.md](AGENTS.md)
- Roadmap and open decisions: [docs/roadmap.md](docs/roadmap.md)
- Decisions: [docs/adr/](docs/adr/)
- Feature matrix: [docs/features.md](docs/features.md)
- Glossary, with the EN and PL terms: [docs/glossary.md](docs/glossary.md)
- Data model and schema v0: [docs/data-model.md](docs/data-model.md)
- Threat model: [docs/threat-model.md](docs/threat-model.md)
- Prototypes and their pass criteria: [docs/prototypes.md](docs/prototypes.md)
- Test environments: [docs/testing.md](docs/testing.md)

## After cloning

- **Rules:** [AGENTS.md](AGENTS.md) for people and agents, then [docs/roadmap.md](docs/roadmap.md).
- **Ready at once:** two Claude Code project skills in `.claude/skills/`. `leyline-ui-macos` is for the macOS shell's UI, and `leyline-herdr` is for coordinating task work ([docs/agent-kit.md](docs/agent-kit.md)). If Claude Code asks whether you trust this folder, that decision is always yours.
- **GNOME and KDE UI:** always follow the official [GNOME HIG](https://developer.gnome.org/hig) and [KDE HIG](https://develop.kde.org/hig).
- **Apple HIG copy:** a local copy of third-party Apple HIG references for the macOS skill. `uv run scripts/fetch_apple_hig.py` asks before downloading. Claude Code runs it with `--yes`, which downloads the pinned copy from GitHub without asking, when `leyline-ui-macos` needs it or a herdr coordinator creates a worktree. Delete the folder to remove it ([docs/agent-kit.md](docs/agent-kit.md#optional-apple-hig-copy)).
- **Checks:** need uv, Node.js 22 or later, Rust (rustup) and Git. cargo-deny and gitleaks are optional locally and required in CI.

## Checks

Requires [uv](https://docs.astral.sh/uv/), [Node.js](https://nodejs.org/) 22
or later, [rustup](https://rustup.rs/) and Git. rustup reads
`core/rust-toolchain.toml` and installs the pinned Rust release by itself. The
script runs pinned versions of every linter, the licence check of Rust
dependencies if [cargo-deny](https://github.com/EmbarkStudios/cargo-deny) is
installed, and the secret scan if
[gitleaks](https://github.com/gitleaks/gitleaks) is installed. CI runs the
same script, with tools that `scripts/ci-install.sh` installs.

```sh
scripts/check.sh                   # full check, what CI runs
scripts/check.sh --fast            # quick steps only (linters, repo checks, secrets), no Rust or macOS shell
scripts/check.sh --changed main    # full check, but skips Rust and the macOS shell when core/ or platform/macos/ did not change since main
```

`--fast` is for before each commit. `--changed` says which steps it skipped
and why. CI ignores both flags and runs everything on every pushed branch.

## Distribution

macOS builds are attached to this repository's releases. They are not
notarized yet; each release's notes say how to check the download and remove
the quarantine ([why](platform/macos/docs/signing.md#builds-for-other-people)).

## Licence

GPL-3.0-or-later, see [LICENSE](LICENSE). The details are in
[ADR 0014](docs/adr/0014-licence.md).

Not affiliated with Royal Apps. "Royal TSX" is named only for comparison.
