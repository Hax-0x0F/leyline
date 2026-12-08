# Fuzzing `.leyline` files

Coverage-guided fuzzing of `ArchiveSource::from_bytes`
([ADR 0015](../../../../docs/adr/0015-single-file-workspace.md), prototype 12)
with [cargo-fuzz](https://rust-fuzz.github.io/book/cargo-fuzz.html) and
libFuzzer.

## Why it is not in CI

cargo-fuzz needs a nightly Rust, for `-Zsanitizer=address` and the coverage
instrumentation. CI pins one stable release (`core/rust-toolchain.toml`), and
`scripts/check.sh` fails on any other `rustc`, on the Linux and macOS jobs
alike. So CI runs the bounded property tests in
[tests/archive_properties.rs](../tests/archive_properties.rs) instead, which
need no new dependency and no nightly. This crate has its own workspace, so the
core workspace, clippy and `cargo-deny` never build it.

## How to run it

```sh
rustup toolchain install nightly --profile minimal
cargo install cargo-fuzz --locked
./seeds.sh
PATH="$(dirname "$(rustup which --toolchain nightly rustc)"):$PATH" \
  cargo fuzz run archive_from_bytes -- -max_total_time=600 -rss_limit_mb=2048 -max_len=262144
```

The `PATH` line matters where another `rustc` comes first in `PATH`, such as
one from Homebrew. `seeds.sh` zips every test fixture with Info-ZIP's `zip`,
stored and deflated, into `corpus/`. The corpus and any crash in `artifacts/`
are not committed: a crash becomes a test in
[tests/archive.rs](../tests/archive.rs), built by `tests/zipkit/`.

The target uses small limits so the fuzzer reaches each of them. It fails if
checking does input or output, if a refusal has a code other than an
`archive-*` one, or if an accepted archive gives a file or a total over the
limits.
