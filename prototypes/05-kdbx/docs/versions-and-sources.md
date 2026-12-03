# Prototypes 5 and 8: KDBX versions and sources

Part of [Prototypes 5 and 8: KDBX](../README.md).

## Versions and sources

Checked on 2026-12-01.

| Part | Version | Licence |
|---|---|---|
| keepass-rs | 0.18.5, 2026-11-30 | MIT |
| KeePassXC, with `keepassxc-cli` | 2.8.0, 2026-10-21, commit `1c2f23e` | GPL-2.0 or GPL-3.0; run as a program, no code copied |
| Rust | 1.100.1 | |

**All 108 crates in the lockfile, with their licences, are in
[DEPENDENCIES.txt](../DEPENDENCIES.txt).** Some of them are only for other
platforms. Most are MIT or Apache-2.0. `sha1_smol` is BSD-3-Clause, `zlib-rs`
is Zlib, and one crate also needs Unicode-3.0. This harness turns on the
`serialization` feature of keepass-rs, which dumps protected values. **Never
turn it on in the app.**

**keepass-rs maintenance:** the repository is active and not archived. It has
17 open issues and pull requests, and two people made most of the commits.
There were seven releases on 2026-11-30, with fixes for attachments and for
reading fields. The API changes often, so pin the exact version, and run this
harness again before each update. Open issues that matter here: #391 (some
buffers with secrets are not cleared), #395 (a malformed header can crash the
parser), #373 (no KDBX 4.0 saving) and #389 (history order).

- <https://crates.io/crates/keepass/0.18.5> and <https://github.com/sseemayer/keepass-rs>, with its issues
- <https://crates.io/crates/challenge_response>
- <https://github.com/keepassxreboot/keepassxc/releases/tag/2.8.0>
- AutoOpen and save methods: <https://github.com/keepassxreboot/keepassxc/blob/2.8.0/docs/topics/DatabaseOperations.adoc>
- Config paths: <https://github.com/keepassxreboot/keepassxc/blob/2.8.0/docs/topics/AdminOptions.adoc> and [UserInterface.adoc](https://github.com/keepassxreboot/keepassxc/blob/2.8.0/docs/topics/UserInterface.adoc)
- Source files at tag 2.8.0: `src/core/Merger.cpp`, `CustomData.cpp`, `Config.cpp`, `Database.cpp`, `Group.cpp`; `src/crypto/Random.cpp`; `src/format/KdbxXmlReader.cpp`, `KdbxXmlWriter.cpp`, `KeePass2Writer.cpp`; `src/cli/keepassxc-cli.cpp`, `Add.cpp`, `Merge.cpp`; `src/gui/Application.cpp`, `DatabaseWidget.cpp`
