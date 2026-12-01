# 0014: Licence

- Status: accepted
- Date: 2026-12-01

## Decision

Leyline is licensed under the **GNU General Public License, version 3 or
later** (`GPL-3.0-or-later`, [LICENSE](../../LICENSE)).

- Dependencies must be compatible with GPL-3.0. Check the licence and version of each one before adding it, including bundled code, codecs and fonts. `cargo-deny` will check Rust dependencies, and the other platforms need their own checks.
- GPL-compatible terminal components for the KDE shell can be considered ([ADR 0010](0010-qt-shell-for-kde.md)).
- Anyone who receives a build must also be able to get its source code under the licence terms, even if the repository is private.
- Connectors are separate programs with their own licences. WinBox and other proprietary programs are never bundled.
- Third-party notices ship with every build.
