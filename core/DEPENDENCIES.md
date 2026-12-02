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
| `uniffi` (FFI only) | 0.33.0 | MPL-2.0 | Swift bindings for the macOS shell (`leyline-ffi`); see [UniFFI](#uniffi) |
| `clap` (CLI only) | 4.6.10 | MIT OR Apache-2.0 | command line parsing, without colour or suggestions |
| `tempfile` (tests only) | 3.27.0 | MIT OR Apache-2.0 | hostile workspaces built when a test runs |

A JSON Schema library (`jsonschema` 0.64.0, MIT) was considered and not used:
it would add about 55 crates. Schema v0 uses a small set of keywords, which
`leyline-core` evaluates itself from the schema file; loading fails if the
schema starts to use any other keyword.

## Indirect dependencies

For macOS and Linux, including build-time and test-only crates. Crates marked
"bindgen" are only in the `uniffi-bindgen` program, which the `bindgen`
feature of `leyline-ffi` builds to write the Swift bindings; they are never
linked into the app.

| Crate | Version | Licence |
|---|---|---|
| `aho-corasick` | 1.1.5 | Unlicense OR MIT |
| `anstyle` | 1.0.14 | MIT OR Apache-2.0 |
| `anyhow` | 1.0.105 | MIT OR Apache-2.0 |
| `arraydeque` | 0.5.1 | MIT/Apache-2.0 |
| `askama` (bindgen) | 0.16.1 | MIT OR Apache-2.0 |
| `askama_derive` (bindgen) | 0.16.1 | MIT OR Apache-2.0 |
| `askama_macros` (bindgen) | 0.16.1 | MIT OR Apache-2.0 |
| `askama_parser` (bindgen) | 0.16.1 | MIT OR Apache-2.0 |
| `async-trait` | 0.1.92 | MIT OR Apache-2.0 |
| `autocfg` | 1.5.1 | Apache-2.0 OR MIT |
| `basic-toml` (bindgen) | 0.1.10 | MIT OR Apache-2.0 |
| `bitflags` | 2.13.2 | MIT OR Apache-2.0 |
| `bytes` | 1.12.2 | MIT |
| `camino` | 1.2.6 | MIT OR Apache-2.0 |
| `cfg-if` | 1.0.5 | MIT OR Apache-2.0 |
| `clap_builder` | 4.6.10 | MIT OR Apache-2.0 |
| `clap_derive` | 4.6.9 | MIT OR Apache-2.0 |
| `clap_lex` | 1.1.2 | MIT OR Apache-2.0 |
| `codespan-reporting` (bindgen) | 0.13.1 | Apache-2.0 |
| `equivalent` | 1.0.3 | Apache-2.0 OR MIT |
| `errno` | 0.3.15 | MIT OR Apache-2.0 |
| `fastrand` (tests) | 2.5.0 | Apache-2.0 OR MIT |
| `fs-err` | 3.3.2 | MIT OR Apache-2.0 |
| `getrandom` | 0.4.3 | MIT OR Apache-2.0 |
| `glob` (bindgen) | 0.3.4 | MIT OR Apache-2.0 |
| `goblin` (bindgen) | 0.8.2 | MIT |
| `hashbrown` | 0.17.2 | MIT OR Apache-2.0 |
| `heck` | 0.5.0 | MIT OR Apache-2.0 |
| `indexmap` | 2.14.2 | Apache-2.0 OR MIT |
| `itoa` | 1.0.19 | MIT OR Apache-2.0 |
| `libc` | 0.2.191 | MIT OR Apache-2.0 |
| `linux-raw-sys` | 0.12.1 | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT |
| `log` (bindgen) | 0.4.35 | MIT OR Apache-2.0 |
| `memchr` | 2.8.3 | Unlicense OR MIT |
| `minimal-lexical` (bindgen) | 0.2.1 | MIT/Apache-2.0 |
| `nom` (bindgen) | 7.1.3 | MIT |
| `once_cell` (tests) | 1.21.4 | MIT OR Apache-2.0 |
| `percent-encoding` (bindgen) | 2.3.2 | MIT OR Apache-2.0 |
| `plain` (bindgen) | 0.2.3 | MIT/Apache-2.0 |
| `proc-macro2` | 1.0.107 | MIT OR Apache-2.0 |
| `quote` | 1.0.47 | MIT OR Apache-2.0 |
| `regex-automata` | 0.4.19 | MIT OR Apache-2.0 |
| `regex-syntax` | 0.8.12 | MIT OR Apache-2.0 |
| `rustc-hash` (bindgen) | 2.1.3 | Apache-2.0 OR MIT |
| `scroll` (bindgen) | 0.12.0 | MIT |
| `scroll_derive` (bindgen) | 0.12.1 | MIT |
| `serde_core` | 1.0.229 | MIT OR Apache-2.0 |
| `serde_derive` | 1.0.229 | MIT OR Apache-2.0 |
| `serde_spanned` | 1.1.3 | MIT OR Apache-2.0 |
| `siphasher` | 1.0.4 | MIT OR Apache-2.0 |
| `smawk` (bindgen) | 0.3.3 | MIT |
| `static_assertions` | 1.1.0 | MIT OR Apache-2.0 |
| `strsim` (bindgen) | 0.11.1 | MIT |
| `syn` | 2.0.119 | MIT OR Apache-2.0 |
| `syn` | 3.0.10 | MIT OR Apache-2.0 |
| `target-lexicon` (bindgen) | 0.13.6 | Apache-2.0 WITH LLVM-exception |
| `termcolor` (bindgen) | 1.4.1 | Unlicense OR MIT |
| `textwrap` (bindgen) | 0.16.4 | MIT |
| `thiserror` | 2.0.21 | MIT OR Apache-2.0 |
| `thiserror-impl` | 2.0.21 | MIT OR Apache-2.0 |
| `tinyvec` | 1.13.3 | Zlib OR Apache-2.0 OR MIT |
| `toml` | 1.2.3+spec-1.1.0 | MIT OR Apache-2.0 |
| `toml_datetime` | 1.1.3+spec-1.1.0 | MIT OR Apache-2.0 |
| `toml_parser` | 1.1.7+spec-1.1.0 | MIT OR Apache-2.0 |
| `toml_writer` | 1.2.0+spec-1.1.0 | MIT OR Apache-2.0 |
| `unicode-ident` | 1.0.27 | (MIT OR Apache-2.0) AND Unicode-3.0 |
| `unicode-width` (bindgen) | 0.2.3 | MIT OR Apache-2.0 |
| `uniffi_bindgen` (bindgen) | 0.33.0 | MPL-2.0 |
| `uniffi_core` | 0.33.0 | MPL-2.0 |
| `uniffi_internal_macros` | 0.33.0 | MPL-2.0 |
| `uniffi_macros` | 0.33.0 | MPL-2.0 |
| `uniffi_meta` | 0.33.0 | MPL-2.0 |
| `uniffi_parse_rs` (bindgen) | 0.33.0 | MPL-2.0 |
| `uniffi_pipeline` | 0.33.0 | MPL-2.0 |
| `uniffi_udl` (bindgen) | 0.33.0 | MPL-2.0 |
| `weedle2` (bindgen) | 5.0.0 | MIT |
| `winnow` | 1.0.5 | MIT |
| `zmij` | 1.0.23 | MIT |

`deny.toml` allows MIT, Apache-2.0, Apache-2.0 WITH LLVM-exception and
Unicode-3.0 for every crate, and MPL-2.0 only for the nine UniFFI crates at
version 0.33.0, as exceptions. It checks every feature. Unicode-3.0 is a permissive
licence for the Unicode data tables in `unicode-ident` and
`unicode-normalization`.

## UniFFI

`leyline-ffi` uses [UniFFI](https://github.com/mozilla/uniffi-rs) 0.33.0, the
current release on crates.io on 2026-12-02, to expose the core to Swift
([ADR 0001](../docs/adr/0001-rust-core-native-ui.md)). Every UniFFI crate is
under MPL-2.0.

- **Compatible with GPL-3.0-or-later.** MPL-2.0 section 3.3 allows a larger
  work that combines MPL code with code under a "Secondary License", which
  includes the GNU GPL version 3 or later, unless the MPL code carries the
  notice "Incompatible With Secondary Licenses" (Exhibit B). None of the nine
  UniFFI 0.33.0 crates carries it: their manifests say `MPL-2.0`, and their
  sources have only the Exhibit A header (checked on 2026-12-02).
- **What MPL-2.0 still asks:** its files stay under MPL-2.0, and anyone who
  receives a build must be able to get their source. The Swift and C files
  that `uniffi-bindgen` writes come from UniFFI's templates, so they are
  treated as MPL-2.0 too. They are written at build time and not kept in the
  repo. Third-party notices for UniFFI go with packaging, as below.

## Tools

| Tool | Version | Licence | Pinned in |
|---|---|---|---|
| Rust (rustc, cargo, rustfmt, clippy) | 1.100.1 | MIT OR Apache-2.0 | [rust-toolchain.toml](rust-toolchain.toml) |
| rustup | 1.29.3 | MIT OR Apache-2.0 | the CI wrapper, with its SHA-256 |
| cargo-deny | 0.22.2 | MIT OR Apache-2.0 | the CI wrapper, with its SHA-256 |
| `uniffi-bindgen` | 0.33.0 | MPL-2.0 | `Cargo.lock`, built from `leyline-ffi` with the `bindgen` feature |

Third-party notices for builds come with packaging, which this slice does
not include.
