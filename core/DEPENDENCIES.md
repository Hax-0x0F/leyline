# Rust dependencies

Every dependency must be compatible with GPL-3.0-or-later
([ADR 0014](../docs/adr/0014-licence.md)). `scripts/check.sh` runs
`cargo-deny check licenses bans sources` with [deny.toml](deny.toml), which
allows only the licences listed there, crates.io as the only source, and no
wildcard versions. `Cargo.lock` pins every version.

Checked on 2026-12-02 against crates.io and the crates' own manifests. The
licence column is the SPDX expression from each crate's manifest. Where a
crate offers a choice (`OR`), Leyline uses it under MIT or Apache-2.0, which
are both compatible with GPL-3.0-or-later.

## Direct dependencies

| Crate | Version | Licence | Used for |
|---|---|---|---|
| `serde` | 1.0.229 | MIT OR Apache-2.0 | typed objects from validated data |
| `serde_json` | 1.0.154 | MIT OR Apache-2.0 | values for schema validation, JSON output |
| `saphyr-parser` | 0.4.1 | MIT OR Apache-2.0 | YAML events with positions; the core builds values itself so it can refuse aliases, tags and duplicate keys |
| `regex` | 1.13.2 | MIT OR Apache-2.0 | `pattern` in schema v0 |
| `rustix` | 1.1.6 | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT | reading a folder with `openat` and `O_NOFOLLOW` |
| `unicode-normalization` | 0.1.26 | (MIT OR Apache-2.0) AND Unicode-3.0 | file names that differ only in Unicode form, and search |
| `clap` (CLI only) | 4.6.10 | MIT OR Apache-2.0 | command line parsing, without colour or suggestions |
| `tempfile` (tests only) | 3.27.0 | MIT OR Apache-2.0 | hostile workspaces built when a test runs |

A JSON Schema library (`jsonschema` 0.64.0, MIT) was considered and not used:
it would add about 55 crates. Schema v0 uses a small set of keywords, which
`leyline-core` evaluates itself from the schema file; loading fails if the
schema starts to use any other keyword.

## Indirect dependencies

For macOS and Linux, including build-time and test-only crates:

| Crate | Version | Licence |
|---|---|---|
| `aho-corasick` | 1.1.5 | Unlicense OR MIT |
| `anstyle` | 1.0.14 | MIT OR Apache-2.0 |
| `arraydeque` | 0.5.1 | MIT/Apache-2.0 |
| `bitflags` | 2.13.2 | MIT OR Apache-2.0 |
| `clap_builder` | 4.6.10 | MIT OR Apache-2.0 |
| `clap_derive` | 4.6.9 | MIT OR Apache-2.0 |
| `clap_lex` | 1.1.2 | MIT OR Apache-2.0 |
| `errno` | 0.3.15 | MIT OR Apache-2.0 |
| `fastrand` (tests) | 2.5.0 | Apache-2.0 OR MIT |
| `heck` | 0.5.0 | MIT OR Apache-2.0 |
| `itoa` | 1.0.19 | MIT OR Apache-2.0 |
| `libc` | 0.2.191 | MIT OR Apache-2.0 |
| `linux-raw-sys` | 0.12.1 | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT |
| `memchr` | 2.8.3 | Unlicense OR MIT |
| `once_cell` (tests) | 1.21.4 | MIT OR Apache-2.0 |
| `proc-macro2` | 1.0.107 | MIT OR Apache-2.0 |
| `quote` | 1.0.47 | MIT OR Apache-2.0 |
| `regex-automata` | 0.4.19 | MIT OR Apache-2.0 |
| `regex-syntax` | 0.8.12 | MIT OR Apache-2.0 |
| `serde_core` | 1.0.229 | MIT OR Apache-2.0 |
| `serde_derive` | 1.0.229 | MIT OR Apache-2.0 |
| `syn` | 3.0.10 | MIT OR Apache-2.0 |
| `thiserror` | 2.0.21 | MIT OR Apache-2.0 |
| `thiserror-impl` | 2.0.21 | MIT OR Apache-2.0 |
| `tinyvec` | 1.13.3 | Zlib OR Apache-2.0 OR MIT |
| `unicode-ident` | 1.0.27 | (MIT OR Apache-2.0) AND Unicode-3.0 |
| `zmij` | 1.0.23 | MIT |

`deny.toml` allows MIT, Apache-2.0, Apache-2.0 WITH LLVM-exception and
Unicode-3.0. Unicode-3.0 is a permissive licence for the Unicode data tables
in `unicode-ident` and `unicode-normalization`.

## Tools

| Tool | Version | Licence | Pinned in |
|---|---|---|---|
| Rust (rustc, cargo, rustfmt, clippy) | 1.100.1 | MIT OR Apache-2.0 | [rust-toolchain.toml](rust-toolchain.toml) |
| rustup | 1.29.3 | MIT OR Apache-2.0 | the CI wrapper, with its SHA-256 |
| cargo-deny | 0.22.2 | MIT OR Apache-2.0 | the CI wrapper, with its SHA-256 |

Third-party notices for builds come with packaging, which this slice does
not include.
