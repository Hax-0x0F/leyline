# Prototype 5: `bw` isolation

Tests whether Leyline's way of running `bw` is isolated from another `bw`
session ([ADR 0004](../../docs/adr/0004-secrets.md#vaultwarden)). It starts a
disposable Vaultwarden server, registers synthetic accounts, and runs `bw`
the way Leyline's helper would. There is no app code here.

```sh
python3 -I run.py --context NAME            # compare with results.txt
python3 -I run.py --context NAME --update   # replace results.txt
```

`NAME` is a Docker context that must point to a local unix socket. The script
needs `bw`, `node`, `docker` and `openssl` in `PATH`. **Exit code 0 means
"matches [results.txt](results.txt)", not "everything passed".**

**It never uses the person's own `bw` data.** Each `bw` here gets its own
`BITWARDENCLI_APPDATA_DIR`, `HOME` and `TMPDIR` in a new folder made by
`mktemp`, and an environment built from nothing, so a `BW_SESSION` in the
caller's shell never reaches it. Both sessions in the test are synthetic: one
stands in for the person's own session, and the other is Leyline's helper.

## How Leyline's helper runs `bw`

These rules come from the results below:

- **A separate `BITWARDENCLI_APPDATA_DIR` and `HOME`**, and an environment that contains only `PATH`, `HOME`, `TMPDIR`, `BITWARDENCLI_APPDATA_DIR`, `LANG`, `BW_SESSION`, and `NODE_EXTRA_CA_CERTS` if it is needed.
- **The master password goes through a pipe**: `--passwordfile /dev/fd/N`. It is never an argument, an environment variable or a file on disk. Do not use `--passwordenv`.
- **The session key goes in `BW_SESSION`, never in `--session`.** Other local users can read a process's arguments: `ps` shows them for other users' processes on macOS 27.2.1. A process of the same user can read the environment (P3), and same-user malware is out of scope ([threat model](../../docs/threat-model.md)).
- **Always pass `--nointeraction`.** Without it, `bw get` with a key that is no longer valid waits for a master password on the terminal, and the helper hangs. Close stdin as well.
- **Look items up by id, and check that the returned id is the one asked for.** In this version, a UUID that matches no item id returns nothing, even when an item has that UUID as its name (B10). The check costs nothing if a later version starts falling back to names.
- **Lock with `bw lock`.** It removes the protected key from Leyline's own `data.json`. A copy of that folder made while it was unlocked, together with the session key, still opens the vault (B11), so the key must live only in the helper's memory.
- Do not use `bw serve` for Leyline. Any local process can reach its HTTP port. Here it only stands in for another person's long-running session.

## Results

2026-12-02, macOS 27.2.1 (26B131) on arm64. `bw` 2026.11.1 (Homebrew), Node.js 26.14.0,
Vaultwarden 1.37.5 (image `vaultwarden/server@sha256:2c45fafac6673687cfd50408c537e966d89fa6c53f21dc6de6a4ff5c2a175630`,
linux/arm64) in OrbStack. Linux is **not tested**. [results.txt](results.txt)
has 25 PASS, 3 NOTE and 3 NOT TESTED.

| Tests | Question | Result |
|---|---|---|
| S1 | The test server listens only on 127.0.0.1 | PASS |
| B0 | The other session is unlocked and reads its item before Leyline starts | PASS |
| B1, B2 | Leyline logs in through a pipe and reads by id, with the key in `BW_SESSION` | PASS |
| B3, B5, B8 | Leyline's login, read, lock, wrong unlock and unlock leave the other session's folder byte for byte unchanged, and it still reads | PASS |
| B4, B7 | After `bw lock`, the old key reads nothing; a new unlock gives a new key | PASS |
| B6 | A wrong master password fails once, prints no key, and stays locked | PASS |
| B9, B10 | An unknown UUID returns nothing, also when an item has that UUID as its name | PASS |
| B11 | A copy of Leyline's folder made while unlocked, with that key, after Leyline locks | NOTE: it still reads the item |
| B12, B13 | Leyline logs out; the other session still syncs and reads | PASS |
| B14 | Leyline logged in as another account cannot read the first account's item | PASS |
| B15 | The other session's running `bw serve` answers every request during B1 to B14 | PASS |
| C1 | **Control:** two sessions that share one folder | PASS: another unlock, or a lock, ends the first session |
| P0 | **Control:** the watcher sees a marker in a process's arguments and in its environment | PASS |
| P1 | No master password, session key or value in any process's arguments | PASS |
| P2 | No master password or value in this user's processes' arguments or environment | PASS |
| P3 | Session keys in a `bw` process's environment | NOTE: readable by the same user |
| F1 | No master password, session key or value, plain or base64, in any file in the test folder | PASS |
| F2 | `bw` writes nothing to `HOME` or `TMPDIR` | PASS |
| F3 | Files in each `BITWARDENCLI_APPDATA_DIR` | NOTE: only `data.json` |
| L1 | `bw`'s stderr has no master password, session key or value | PASS |
| L2 | Only `get`, `create`, `login --raw` and `unlock --raw` print a secret on stdout | PASS |
| L3 | The server log has no master password, session key or value | PASS |
| L4 | The system log and crash reports | NOT TESTED |
| L5 | Whether another local user can read a `bw` process's environment | NOT TESTED: needs a second account |
| L6 | Network connections of `bw` to other hosts | NOT TESTED |

**`BITWARDENCLI_APPDATA_DIR` is enough to isolate the sessions** in this
version. Conclusion for ADR 0004: the first candidate passes on macOS.

### How it was checked

- **The other session** is logged in to the same account as Leyline, in its own folder. It also runs `bw serve` on 127.0.0.1, and a thread asks it for the item every 0.1 s during all of Leyline's steps.
- **Unchanged** means a SHA-256 of every file in the other session's folder, taken before and after each of Leyline's steps, without running the other session in between.
- **Process listings:** a thread samples `ps -axww` about every 20 ms (about 220 samples in a run) and reads the arguments and environment of this user's processes with `sysctl` `KERN_PROCARGS2`. P0 shows that the method works. Short processes can be missed, so P1 and P2 are good evidence but not proof. On macOS 27.2.1, `KERN_PROCARGS2` did not show the environment of platform binaries such as `/bin/sleep`, but it did show the environment of `node`, which runs `bw`.
- **Markers:** the master passwords, every session key, and an item's password, user name, notes and hidden field are random synthetic values. They are searched for in each place above, never printed.

### What the lab needs

- **TLS:** `bw` 2026.11.1 refuses a server over plain HTTP ("Insecure URL not allowed"). The script makes a throwaway CA and a certificate for 127.0.0.1, valid for two days, in the temporary folder. It gives the CA to `bw` with `NODE_EXTRA_CA_CERTS` and to Vaultwarden with `ROCKET_TLS`. Other ways to trust a CA were not checked. How Leyline trusts a self-signed server is an open question in ADR 0004.
- **Registration:** `bw` cannot create an account. [register.mjs](register.mjs) does what the web vault does: PBKDF2-SHA256 with 600,000 iterations, HKDF, a random user key and an RSA key pair. It uses Vaultwarden 1.37's two-step registration, where, without mail, the first step returns the verification token. The password goes in on stdin.
- **Volatile storage:** the container has no volume (`I_REALLY_WANT_VOLATILE_STORAGE=true`) and is removed at the end, by name and label. The image is kept.

## Not tested

- Linux, other `bw` versions, and the standalone `bw` binary instead of the Node.js package.
- Organisations and collections: shared items were not needed to test isolation.
- The system log, crash reports, swap and core dumps (L4), another local user (L5), and network connections (L6).
- An API key login (`--apikey`), single sign-on, two-step login and a server that requires new-device verification.
- What `bw` keeps in memory, and whether it clears it.

## Files

| File | Content |
|---|---|
| `run.py` | The lab, the tests and the comparison with `results.txt` |
| `register.mjs` | Registers a synthetic account on the test server |
| `results.txt` | The expected results |

Licences: Vaultwarden is AGPL-3.0-only and runs as a separate server. `bw` is
GPL-3.0-only (Homebrew metadata for 2026.11.1) and runs as a program. No code
is copied from either.
