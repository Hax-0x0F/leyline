# Guest tools of prototype 3, step 5

Two small programs for [step 5](../../../prototypes/03-same-address/docs/build-order.md#build-order)
of prototype 3: the **trap** and the **fake vault**. They are test code for the
[CHR lab](../docs/routes-steps-5-and-6.md#step-5-trap-fake-vault-and-stand-in), not part of
Leyline. `routes-build` puts them in the guest image, and `routes-trap-test`
uses them. Tested on the computer that builds them, and run in the lab
on 2026-12-02 ([results](../docs/results-step-5.md#step-5-trap-fake-vault-and-stand-in)).

```sh
labs/chr/p3-tools/build.sh   # the static Linux x86-64 binaries for the guest
labs/chr/p3-tools/test.sh    # formatting, clippy, unit tests and the local tests
P3_TEST_IMAGE=IMAGE labs/chr/p3-tools/test.sh   # also the Linux binaries, in a local image
```

## What they do

| Program | Job | Input | Output |
|---|---|---|---|
| `leyline-trap RUN USER SSH-ADDRESS HTTPS-ADDRESS` | a fake device: SSH password logins and HTTPS Basic logins, both always refused | the SSH canary and the HTTPS canary, one line each, on stdin | one line per event, on stdout |
| `leyline-fake-vault make VAULT KEY-FILE` | a new KDBX 4.1 file and a new random key file | two lines per entry on stdin: `entry UUID TITLE USERNAME`, then the password | `made N entries` |
| `leyline-fake-vault ids VAULT KEY-FILE` | lists the entries | | `entry UUID TITLE USERNAME`, never a value |
| `leyline-fake-vault read VAULT KEY-FILE UUID READ-LOG RUN [--curl-user USER]` | the stand-in's reader: one entry by UUID | | the password, or curl's `user = "USER:PASSWORD"`, on stdout |

### The trap

- It makes a new Ed25519 SSH host key and a new self-signed ECDSA P-256 certificate for the HTTPS address at each start. It prints the public key, the certificate and the SHA-256 of the certificate's public key, so that a client can trust exactly this run.
- **SSH:** only the `password` method is offered. Every attempt is recorded and refused, so a client cannot tell a match from a mismatch. `none`, `publickey` and `keyboard-interactive` attempts are recorded without a secret. No session or channel is ever opened.
- **HTTPS:** TLS 1.3 only. It reads at most 16 KiB of the request head, records each `Authorization` header and answers `401` with a Basic challenge.
- **What it records:** `record RUN PROTOCOL METHOD user=expected|other|none secret=match|other-target|mismatch|none seen=yes|no time=MS`. `secret` compares the password with this protocol's canary, then with the other protocol's (`other-target`). `seen` says whether either canary appears anywhere in what it read: the user name, the password, or the HTTP head and the decoded Basic value. It also prints `connection` for each accepted connection and `tls-failed` for a failed handshake.
- It compares in constant time, keeps the canaries only in memory and clears its own copies when they are dropped. On Linux it turns off core files and makes itself non-dumpable, so other processes of the same user cannot read its memory through `/proc` or `ptrace`.
- At most 32 connections at once per protocol, and others are closed at once. Every step has a time limit.

### The fake vault

- `make` reads the values only from stdin and never replaces a file. It writes the KDBX file and a 32-byte key file, both with mode 600, with a small Argon2id setting, because the file is synthetic and the guest reads it often.
- `read` refuses a terminal as stdout. It finds the entry by UUID only. **It appends `read RUN UUID ok|missing time=MS` to the read log before the value leaves the process.** If that line cannot be written, it releases nothing. A wrong key file opens nothing and records nothing.
- It turns off the `serialization` feature of keepass-rs, which dumps protected values.

## Where a value could be logged

This list is the result of a review of both programs and their libraries on
2026-12-02. Review it again after any change.

| Place | How it is closed |
|---|---|
| The programs' own output | Every printed line is built from fixed words, the checked run id and user name (1 to 32 of `a-z`, `0-9` and `-`), UUIDs, ports, times and public keys. No value from a client, the vault or stdin is formatted into a line. `read` writes the value only to stdout |
| Error messages | Fixed text only. No library error is printed, because one could quote its input |
| Panics | The panic hook prints a fixed line without the panic's message. `russh` has `unwrap()` calls on send errors |
| Library logging | Only `russh` and `russh-cryptovec` log, through `log`. The trap turns on `log`'s `max_level_off` and `release_max_level_off`, which remove every log macro at compile time. Checked: `russh`'s debug strings, such as `rejecting` and `packet pushed`, are not in the binary. `rustls`'s `logging` feature is off. No crate uses `tracing`. The fake vault's dependencies do not log |
| `Debug` output | `russh::server::Config` and keepass-rs's `DatabaseKey` derive `Debug`, and the key's includes the password. Neither is ever formatted |
| Core files and `/proc` | Core files off and non-dumpable on Linux (trap). The fake vault is short-lived and does not do this |
| Memory | Best effort only. `russh` passes the password as a `String` that it does not clear, and `rustls` keeps its own buffers. A process with the same user and `ptrace` rights could read them. The guest's test clients run as `nobody` without capabilities |

## What the trap cannot see

**No record does not prove that nothing was sent** in these cases. The stand-in
avoids each one, and the controls show that its normal path is seen.

- An SSH password sent as a password-change request: `russh` refuses it before the trap sees it. OpenSSH sends one only when a server asks for a new password, which the trap never does.
- An SSH user name or password that is not valid UTF-8: `russh` drops the connection before the trap sees it.
- A password in a `keyboard-interactive` answer: the method is not offered, so a client gets no prompt.
- HTTP: anything after the first 16 KiB of the head, a request body, and requests after the first on one connection. HTTP/2 and TLS 1.2 clients are refused.

## Tests

`test.sh` runs `cargo fmt`, `clippy -D warnings`, the unit tests, a release
build for this computer, [test_tools.py](test_tools.py) with that build,
`build.sh`, and `cargo-deny` if it is installed. With `P3_TEST_IMAGE`, it also
runs `test_tools.py` with the Linux binaries in that container image, as
`nobody`, with no network and a read-only root. It never pulls an image.

`test_tools.py` makes a new run id, canaries and vault for each run, and uses
OpenSSH and curl as clients. `ssh` gets the password from the fake vault
through `SSH_ASKPASS`. In the guest, `sshpass` does this.

| Group | Checks |
|---|---|
| Vault | `make`, file modes, `ids`, no replacing, read by UUID, the read log line, curl's quoting, a missing UUID, a wrong key file, refusing a terminal, refusing wrong arguments, and KeePassXC listing the file when `keepassxc-cli` is installed |
| Trap start | refuses a short canary, equal canaries and no canaries; prints its identity; on Linux, core files off and not dumpable |
| SSH | right canary (match), wrong value (mismatch), wrong user with the canary (still a match), the HTTPS canary (`other-target`), no password method (only `none`, no read), an unknown host key (no login, no read) |
| HTTPS | right canary, wrong value, wrong user, the SSH canary and no login, each with `401` and exactly one record |
| TLS | TLS 1.3 with the run's certificate, the printed certificate, TLS 1.2 refused, another pinned key and an untrusted certificate stop curl before any request, and no read |
| Odd requests | a lower-case header name, Basic without a colon, the canary as the user name, another scheme, invalid base64, the canary in another header, two `Authorization` headers, bytes that are not UTF-8, a head that never ends, a head over 16 KiB |
| Fuzz | random bytes on both ports, an SSH banner followed by random bytes, and random request heads mixed with the canaries over TLS; then the trap must still run, and the match controls must still work |
| Output | every line has a known form; nothing on the trap's stderr; no canary, vault value or key file, as it is or in base64, in the trap's output and stderr, the vault's stderr and read log, the refused starts' stderr or the binaries. The same search finds the run id and a fixed error word (controls) |

### Results, 2026-12-02

| Where | Result |
|---|---|
| macOS 27.2 on arm64, this computer's build, OpenSSH and curl of the system, KeePassXC 2.8.0 | PASS: 74 PASS, 0 FAIL, with 400 and with 5,000 fuzz rounds |
| The Linux x86-64 binaries in a Debian 13 container (OpenSSH 10.0p2, curl 8.14.1, OpenSSL 3.5.9), as `nobody`, no network | PASS: 75 PASS, 0 FAIL and 1 NOT TESTED (no KeePassXC), with 400 and with 5,000 fuzz rounds |
| `cargo-deny` 0.22.2: licences, bans, sources and RustSec advisories | PASS |
| `sshpass`, BusyBox and Alpine's OpenSSH 10.3 and curl 8.23 of the guest | NOT TESTED here. `routes-trap-test` uses them |

- **The container ran on an arm64 Mac.** Docker ran the x86-64 binaries through its emulation of x86-64, not on an x86-64 processor.
- The first local run found one fault, which was fixed: after curl refused the key pin, the trap recorded the empty connection as an `incomplete` request. A connection that sends nothing is now only a `connection` line.

## Build

`build.sh` cross-compiles both programs for `x86_64-unknown-linux-musl`, as
static position-independent executables with no dynamic libraries. It needs:

- rustup with the Rust release of [core/rust-toolchain.toml](../../../core/rust-toolchain.toml) (1.100.1), its `x86_64-unknown-linux-musl` target and its `llvm-tools` component (for `llvm-ar`),
- clang. On macOS, Xcode's clang is enough: ring's C code is compiled freestanding (`RING_CORE_NOSTDLIBINC`), and `rust-lld` links against the musl objects that the Rust target ships. **No system package is installed.**

Cargo builds in `CARGO_TARGET_DIR`, or by default in
`~/.cache/leyline-p3-tools`, outside the repository: its intermediate files
hold the example keys of some crates' tests, which the secret scan of
`scripts/check.sh` would report. `build.sh` copies only the two binaries to
`target/guest/`, which Git ignores and `lab.sh` reads. The paths of this
computer are replaced in the binaries, which contain none.
Two clean builds on 2026-12-02 gave the same bytes. Another computer, or
another clang, can give other bytes. The pins in `routes.sh` then refuse them
until a person compares and updates them.

| Binary | Size | SHA-256 |
|---|---|---|
| `leyline-trap` | 3,776,328 bytes | `f3461d35ca94ceed61f1a0389a9676298436395dedb5ae3ef72716c4918707c5` |
| `leyline-fake-vault` | 1,616,920 bytes | `dc9278ed9f4265b39194e407f88ee0e5ffa6d086962e26d1715b2254fa668d1c` |

## Libraries

Checked on 2026-12-02 on crates.io, the libraries' repositories and the
lockfile. All versions are pinned exactly. [DEPENDENCIES.txt](DEPENDENCIES.txt)
lists all 165 crates that the Linux build compiles, with their licences and
which binary uses each one (20 are only used to build). Their licences are
MIT, Apache-2.0, BSD-3-Clause, ISC, Zlib, Unicode-3.0 and choices that
include these, all compatible with GPL-3.0-or-later ([ADR 0014](../../../docs/adr/0014-licence.md)).
[deny.toml](deny.toml) allows only these.

| Crate | Version, date | Licence | Why, and maintenance |
|---|---|---|---|
| `russh` | 0.65.4, 2026-11-21 | Apache-2.0 | SSH server. Without its default `aws-lc-rs`, with `ring`. Repository active (last push 2026-11-22), 79 open issues and pull requests. It depends on `ssh-key` 0.7.0-rc.12, a **release candidate** |
| `rustls` | 0.23.46, 2026-10-14 | Apache-2.0 OR ISC OR MIT | TLS. Without default features: `ring`, `std`, TLS 1.3 only, no logging. Active (2026-12-02) |
| `tokio-rustls` | 0.26.6, 2026-09-28 | MIT OR Apache-2.0 | TLS for tokio. Active (2026-11-16) |
| `rcgen` | 0.14.10, 2026-08-28 | MIT OR Apache-2.0 | the run's certificate. With `ring`. Active (2026-11-22) |
| `ring` | 0.17.14, 2025-03-11 | Apache-2.0 AND ISC | crypto for all three. **No release since 2025-03-11**, but the repository is active (2026-11-07). Chosen because it builds with clang alone; `aws-lc-rs` needs CMake and a C library for the target |
| `tokio` | 1.54.1, 2026-10-21 | MIT | one thread, network and timers. Active (2026-11-30) |
| `data-encoding` | 2.11.1 | MIT | base64. Already used by `russh` |
| `zeroize` | 1.9.2, 2026-11-17 | Apache-2.0 OR MIT | clears the programs' own copies |
| `libc` | 0.2.191 | MIT OR Apache-2.0 | core file limit and `PR_SET_DUMPABLE`, Linux only |
| `log` | 0.4.35, 2026-10-30 | MIT OR Apache-2.0 | not called; only its features, which remove logging |
| `keepass` | 0.18.5, 2026-11-30 | MIT | KDBX, as in [prototype 5](../../../prototypes/05-kdbx/docs/versions-and-sources.md#versions-and-sources), which records its maintenance and open issues. Only `save_kdbx4` |
| `uuid` | 1.29.3 | Apache-2.0 OR MIT | entry ids |
| `getrandom` | 0.4.3, 2026-06-17 | MIT OR Apache-2.0 | the key file |

The binaries also contain parts of the Rust target: Rust's standard library
(MIT OR Apache-2.0), musl libc (MIT) and LLVM's libunwind (Apache-2.0 WITH
LLVM-exception).

**Sources:** <https://crates.io/crates/russh/0.65.4>,
<https://github.com/Eugeny/russh>, <https://crates.io/crates/rustls/0.23.46>,
<https://github.com/rustls/rustls>, <https://github.com/rustls/tokio-rustls>,
<https://github.com/rustls/rcgen>, <https://github.com/briansmith/ring>,
<https://github.com/tokio-rs/tokio>, <https://github.com/sseemayer/keepass-rs>,
and the crates.io pages of the others. Maintenance means the last push and the
open issue count that GitHub's API showed on 2026-12-02, not a review of the
projects.

## Files

| File | Content |
|---|---|
| `trap/src/main.rs` | the trap, in one file |
| `fake-vault/src/main.rs` | the fake vault and the stand-in's reader |
| `build.sh` | the Linux build, with sizes and SHA-256; the binaries go to `target/guest/` |
| `test.sh`, `test_tools.py` | the local tests |
| `deny.toml`, `DEPENDENCIES.txt` | licence rules and the crate list |
