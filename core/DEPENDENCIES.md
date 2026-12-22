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
| `rustix` | 1.1.6 | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT | reading a folder with `openat` and `O_NOFOLLOW`; with the `process` feature, ending a git call's process group ([core: Git](docs/git.md#cancelling-and-time-limits)) |
| `unicode-normalization` | 0.1.26 | (MIT OR Apache-2.0) AND Unicode-3.0 | file names that differ only in Unicode form, and search |
| `miniz_oxide` | 0.9.1 | MIT OR Zlib OR Apache-2.0 | inflating deflate entries of `.leyline` files, without default features; see [ZIP](#zip) |
| `crc32fast` | 1.5.6 | MIT OR Apache-2.0 | the CRC-32 of each entry of a `.leyline` file |
| `sha2` | 0.11.3 | MIT OR Apache-2.0 | the version of a file that a note's write names (SHA-256), without default features |
| `zeroize` (`leyline-sealed`) | 1.9.2 | Apache-2.0 OR MIT | clearing the memory of a secret value (`Sealed`), with writes that the compiler may not remove; only the `alloc` feature, which brings no dependency |
| `keepass` (`leyline-vault`) | =0.18.5 | MIT | reading KDBX databases by entry UUID, with no default features; see [KDBX](#kdbx) |
| `uuid` (`leyline-vault`) | 1.29.3 | Apache-2.0 OR MIT | entry UUIDs, only the `std` feature (already in the tree through keepass-rs) |
| `rustix` (`leyline-vault`) | 1.1.6 | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT | opening a database with `O_NONBLOCK`, so a pipe at its path never blocks, and clearing close-on-exec on the pipe that gives `bw` its master password, with the `fs` feature |
| `rustix` (`leyline-program-check`) | 1.1.6 | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT | the user id for the `bw` program check, with the `process` feature |
| `rustix` (`leyline-vault-helper`) | 1.1.6 | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT | `RLIMIT_CORE` 0 and, on Linux, `PR_SET_DUMPABLE` 0, with the `process` feature |
| `rustix` (`leyline-askpass`) | 1.1.6 | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT | `RLIMIT_CORE` 0, with the `process` feature |
| `zeroize` (`leyline-askpass`) | 1.9.2 | Apache-2.0 OR MIT | clearing the buffer that held the password, only `alloc` |
| `serde`, `serde_json` (`leyline-vault-protocol`) | 1.0.229, 1.0.154 | MIT OR Apache-2.0 | the helper protocol's JSON messages |
| `serde`, `serde_json` (`leyline-vault`) | 1.0.229, 1.0.154 | MIT OR Apache-2.0 | parsing `bw`'s JSON, with values borrowed from the output buffer |
| `zeroize` (`leyline-vault`) | 1.9.2 | Apache-2.0 OR MIT | clearing `bw`'s output and the session key, only `alloc` |
| `uniffi` (FFI only) | 0.33.0 | MPL-2.0 | Swift bindings for the macOS shell (`leyline-ffi`); see [UniFFI](#uniffi) |
| `clap` (CLI only) | 4.6.10 | MIT OR Apache-2.0 | command line parsing, without colour or suggestions |
| `static_assertions` (tests only) | 1.1.0 | MIT OR Apache-2.0 | checks, when the tests of `leyline-sealed` compile, that its types have none of the traits that could expose or copy a secret |
| `keepass` (tests only, with `save_kdbx4`) | =0.18.5 | MIT | building the committed KDBX fixtures of `leyline-vault` |
| `rust-argon2` (tests only) | 3.0.0 | MIT/Apache-2.0 | the Argon2 version in the fixtures' KDF settings (already in the tree through keepass-rs) |
| `tempfile` (tests only) | 3.27.0 | MIT OR Apache-2.0 | hostile workspaces built when a test runs |
| `miniz_oxide` (tests only, with default features) | 0.9.1 | MIT OR Zlib OR Apache-2.0 | deflating `.leyline` files that tests build byte by byte |

A JSON Schema library (`jsonschema` 0.64.0, MIT) was considered and not used:
it would add about 55 crates. Schema v0 uses a small set of keywords, which
`leyline-core` evaluates itself from the schema file. Loading fails if the
schema starts to use any other keyword.

## Indirect dependencies

For macOS and Linux, including build-time and test-only crates. Crates marked
"bindgen" are only in the `uniffi-bindgen` program, which the `bindgen`
feature of `leyline-ffi` builds to write the Swift bindings. They are never
linked into the app.

| Crate | Version | Licence |
|---|---|---|
| `adler2` | 2.0.1 | 0BSD OR MIT OR Apache-2.0 |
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
| `block-buffer` | 0.12.1 | MIT OR Apache-2.0 |
| `bytes` | 1.12.2 | MIT |
| `camino` | 1.2.6 | MIT OR Apache-2.0 |
| `cfg-if` | 1.0.5 | MIT OR Apache-2.0 |
| `clap_builder` | 4.6.10 | MIT OR Apache-2.0 |
| `clap_derive` | 4.6.9 | MIT OR Apache-2.0 |
| `clap_lex` | 1.1.2 | MIT OR Apache-2.0 |
| `codespan-reporting` (bindgen) | 0.13.1 | Apache-2.0 |
| `cpufeatures` | 0.3.1 | MIT OR Apache-2.0 |
| `crypto-common` | 0.2.2 | MIT OR Apache-2.0 |
| `digest` | 0.11.3 | MIT OR Apache-2.0 |
| `equivalent` | 1.0.3 | Apache-2.0 OR MIT |
| `errno` | 0.3.15 | MIT OR Apache-2.0 |
| `fastrand` (tests) | 2.5.0 | Apache-2.0 OR MIT |
| `fs-err` | 3.3.2 | MIT OR Apache-2.0 |
| `getrandom` | 0.4.3 | MIT OR Apache-2.0 |
| `glob` (bindgen) | 0.3.4 | MIT OR Apache-2.0 |
| `goblin` (bindgen) | 0.8.2 | MIT |
| `hashbrown` | 0.17.2 | MIT OR Apache-2.0 |
| `heck` | 0.5.0 | MIT OR Apache-2.0 |
| `hybrid-array` | 0.4.15 | MIT OR Apache-2.0 |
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
| `typenum` | 1.20.1 | MIT OR Apache-2.0 |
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

## ZIP

A `.leyline` file is a ZIP archive and untrusted input
([ADR 0015](../docs/adr/0015-single-file-workspace.md)). Checked on
2026-12-02. `leyline-core` reads it with its own strict ZIP parser
(`src/archive.rs`) and uses libraries only for DEFLATE and CRC-32:

- **`miniz_oxide` 0.9.1** (MIT OR Zlib OR Apache-2.0) inflates. It is the pure Rust DEFLATE code that `flate2` uses by default, and it is maintained. With default features off it needs only `adler2` 2.0.1 (0BSD OR MIT OR Apache-2.0), which Leyline uses under MIT. The core calls its low-level `decompress` with an output buffer one byte larger than the recorded size, so it can never write more than that.
- **`crc32fast` 1.5.6** (MIT OR Apache-2.0) computes CRC-32. It needs only `cfg-if`, which is already in the tree. The tests compute CRC-32 with their own code, so the two are checked against each other.

ZIP libraries were considered and not used:

- **`zip` 9.9.0** (MIT), the most used ZIP crate, is a general reader. Without default features it still needs `crc32fast`, `indexmap`, `memchr`, `typed-path`, `zeroize`, `constant_time_eq` and `getrandom`, and DEFLATE adds `flate2`. It accepts what a `.leyline` file must refuse: it finds data prepended to an archive and reads past it (`archive_offset`), and finding overlapping entries is a separate call (`has_overlapping_entries`). The checks of ADR 0015 need the raw headers anyway, so a strict parser would be needed beside it.
- **`rc-zip` 5.4.1** (Apache-2.0 OR MIT) needs `chrono`, `encoding_rs`, `chardetng`, `oem_cp`, `oval`, `ownable`, `tracing` and `winnow`, and guesses the encoding of names that are not UTF-8, where Leyline refuses them.

The parser reads a small subset of ZIP: stored and deflate entries, ZIP64,
and data descriptors. It refuses everything else, so its code stays short
enough to review and test in full. The tests build every archive byte by
byte. Archives written by Info-ZIP, Python's `zipfile` and macOS `ditto`
were checked by hand (prototype 12 in [prototypes](../docs/prototypes.md)).

## KDBX

`leyline-vault` reads KDBX with keepass-rs (MIT), accepted on 2026-12-02 with
isolation: a separate helper process for each database, alive while the vault
is unlocked and ended by locking, one exact version, and these risks written
down (O12, and the helper's lifetime was changed the same day from one read to
the unlocked period, ADR 0004). Checked on 2026-12-02 against
<https://crates.io/crates/keepass/0.18.5> and its issues, as recorded in
[prototype 5](../prototypes/05-kdbx/README.md):

- **Exact pin `=0.18.5`.** The API changes often, and an update needs prototype 5's harness and `leyline-vault`'s tests again.
- **#391: some buffers with secrets are not cleared.** The helper keeps the whole decrypted database for as long as the vault is unlocked: up to the automatic lock time (1 to 240 minutes) after the last vault read, and longer while reads continue. Values, including ones from buffers keepass-rs does not clear, stay in the helper's memory until locking ends the process. Only the helper holds them: the app gets metadata, and each value once, by delivery. Same-user malware can read that memory (threat model). On Linux the helper is not dumpable, and on macOS that protection waits for a signed release with the hardened runtime.
- **#395: a malformed header can crash the parser.** `leyline-vault` reads the outer header itself first (signatures, version, KDF settings) and refuses runaway KDF settings before keepass-rs derives a key. The parser runs only in the helper, and the tests make 2 000 random changes in a child process. keepass-rs keeps the last of a repeated header field, and the header hash is not keyed. So the check reads the whole header and refuses any repeated field or KDF setting (fixed on 2026-12-02 after a review found that a second KDF field passed the check).
- **#373: no saving of KDBX 4.0**, and **#389: history order**: Leyline never saves, and does not read history.
- **Duplicate UUIDs:** keepass-rs 0.18.5 refuses a whole database in which two entries or groups share a UUID (`DuplicateEntryId`), so it never picks one of them. Its error type is not exported, so `leyline-vault` recognises it by its variant's name and reports `DuplicateIds`. KeePassXC 2.8.0 drops one of two such entries on import, so no fixture can be made with the tools at hand. This path is not tested with a file.
- **Features:** no default features. `serialization` (dumps every value), `utilities`, `totp` and `challenge_response` are banned in `deny.toml`. `save_kdbx4` is enabled only by the dev-dependency that builds the fixtures. Without it keepass-rs has no `Database::save`, so a normal build cannot write.
- **Licences:** its tree is MIT or Apache-2.0 (`rust-argon2` 3.0.0, `quick-xml` 0.42.0, `chrono` 0.4.45, `secrecy` 0.10.3, the RustCrypto crates). `flate2` 1.1.11 uses its default `miniz_oxide` backend here, so `zlib-rs` 0.6.9 is in `Cargo.lock` but not built, and the Zlib exception decided for it (O13) is not needed. It would be added, for that crate only, if a feature turned it on.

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
