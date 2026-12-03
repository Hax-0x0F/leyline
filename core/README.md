# Leyline core

The Rust core of Leyline ([ADR 0001](../docs/adr/0001-rust-core-native-ui.md)).
This first slice reads a workspace folder or a `.leyline` file, checks it against
[schema v0](../schema/v0/leyline.schema.json) and the rules in the
[data model](../docs/data-model.md), searches it, and resolves the values that
access entries inherit. **The only thing it writes in a workspace is a note
in a workspace folder** ([Writing notes](docs/writing-notes.md#writing-notes)); outside workspaces
it writes only the drafts of notes, in a folder that the shell chooses
([Drafts](docs/writing-notes.md#drafts)).

## Layout

```text
core/
  Cargo.toml            the Cargo workspace
  rust-toolchain.toml   the exact Rust release
  deny.toml             licence, ban and source rules for cargo-deny
  DEPENDENCIES.md       every dependency, its version and licence
  crates/
    leyline-core/       library: no UI code, starts no programs
      tests/            integration tests
      tests/fixtures/   synthetic workspaces
    leyline-cli/        the `leyline` command
    leyline-sealed/     secret values in memory, and their delivery to one target
    leyline-vault/      reading vault values, for the vault helper (KDBX and bw)
    leyline-vault-protocol/  frames and messages between the app and its vault helpers
    leyline-vault-helper/    the vault helper program, one process for each vault
    leyline-helpers/    starting vault helpers and the channel to them, and
                        handing one password to OpenSSH's askpass helper
    leyline-askpass/    OpenSSH's askpass helper program
```

The crates use edition 2024, the current Rust edition. `rust-toolchain.toml`
pins one exact release (1.100.1) with rustfmt and clippy, so formatting and
lints give the same result on every computer and in CI. rustup selects it in
`core/` by itself; `scripts/check.sh` fails if another `rustc` is used.
`rust-version` is the same release, because no other one is tested.

## Run and test

`cargo test` in `core/` runs the tests, and `scripts/check.sh` runs every check. What each test file covers is in [tests](docs/tests.md).

## Topics

| Page | Covers |
|---|---|
| [Library](docs/library.md) | reading a workspace, inherited values, queries, search, untrusted input, `.leyline` files and checks |
| [Writing notes](docs/writing-notes.md) | where a write may go, secrets, saving, the Trash, git, drafts and conflict copies |
| [Bindings](docs/bindings.md) | what a binding holds and when it stops being valid |
| [Local state](docs/local-state.md) | vault mappings and personal login slots kept on this computer |
| [Logins](docs/logins.md) | choosing a login, vault helpers, handing a password to OpenSSH, emergency memory, secrets in memory |
| [The `leyline` command](docs/command-line.md) | commands, exit codes and JSON output |
| [Problem codes](docs/problem-codes.md) | every code the core reports |
| [Tests](docs/tests.md) | what each test file checks |
