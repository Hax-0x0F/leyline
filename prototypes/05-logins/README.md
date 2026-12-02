# Prototype 5: choosing a login, binding and emergency access

Tests the rules in [ADR 0004](../../docs/adr/0004-secrets.md) for
[accounts and logins](../../docs/adr/0004-secrets.md#accounts-and-logins),
[choosing a login](../../docs/adr/0004-secrets.md#choosing-a-login-auto-picker-manual),
[binding](../../docs/adr/0004-secrets.md#binding) and
[emergency access](../../docs/adr/0004-secrets.md#emergency-access), without
a shell. There is no app code here.

```sh
python3 -I run.py                                # the model only
python3 -I run.py --ssh --context NAME           # also against an SSH server
python3 -I run.py --ssh --context NAME --update  # replace results.txt
```

**Exit code 0 means "matches [results.txt](results.txt)", not "everything
passed".** Without `--ssh`, the R rows are left out of the comparison.
`--ssh` needs a Docker context that points to a local unix socket, and builds
[sshd/](sshd/) as `leyline-p5-sshd:local`.

## What this kit is, and what it is not

[logins.py](logins.py) is a **model** of the rules: a small engine over
synthetic workspace data, synthetic local state for two people (alice and
bob), fake vaults that count every secret they give out, and a set of keys
that stands in for the agent. The M, K and E rows test this model, so **they
show that the rules are consistent and can be implemented, not that Leyline
implements them.** The core must get the same tests when it gets secrets.

The R rows are real. The same engine drives the OpenSSH client against a
disposable server, and the server's log counts every authentication attempt.

The data is in [fixtures/](fixtures/): [workspace.json](fixtures/workspace.json)
follows schema v0's login and access fields, and
[people.json](fixtures/people.json) holds each person's slots, defaults, agent
keys and vault items. Passwords and keys are made at run time and never
stored. Fingerprints such as `SHA256:alice-key` are names, which the R rows
replace with the fingerprints of keys made for the run.

## Results

2026-12-02, macOS 27.2.1 (26B131) on arm64, Python 3.15.2. The server is OpenSSH
10.3_p1-r2 on Alpine 3.24.4 (`alpine@sha256:1829893486be257df5049ab3b7fc95afbd0fc09d89803cbc580bda1ba5386b29`,
linux/arm64, packages `openssh-server`, `openssh-server-common` and
`openssh-keygen`) in OrbStack. The client is the system's OpenSSH_10.5p1 with
LibreSSL 3.3.6. [results.txt](results.txt) has 53 PASS, 2 NOTE and
2 NOT TESTED. Two runs gave the same results.

### Accounts and logins, for two people

| Tests | Question | Result |
|---|---|---|
| M1, M2 | Personal account, key: the first use asks before anything is read or sent, then one attempt with alice's one key | PASS |
| M3 | Shared data names `key`, bob's slot has none | PASS: nothing sent, the picker opens |
| M4, M5 | Shared account and shared password, inherited from the location, for alice and bob | PASS: one password attempt as `ops`, read only after the binding |
| M6, M7 | Shared account `deploy` with a personal key | PASS: each person's own key only |
| M8 | The access entry's login replaces the location's | PASS: as a whole; the location's password is not added for `sudo` |
| M9 | A shared login with a key and a password | PASS: the key; the password is kept for `sudo` and not read |
| M10 | The space's personal login, with the preferred method changed for one resource | PASS |
| M11, M12 | No suggestion: the person's local default for the space, after one click; without one, the picker | PASS |
| M13 | A person's own choice replaces an inherited shared login | PASS: no `ops` and no shared password |
| M14 | **Decided:** a shared login with only a user name | PASS: the picker, with the user name filled in |
| M15 | A shared login without a user name | PASS: the vault item's own user name |
| M16 | **Decided:** the item's user name differs from the shared login's | PASS: stop, never combine |
| M17 | The remembered choice's vault is locked | PASS: offer to unlock; the suggestion is not used instead |
| M18, M19 | A missing item; an item in the recycle bin | PASS: nothing sent; the deleted one is reported |
| M20 | The chosen key is not in the agent | PASS: the picker; the slot's password is not tried |
| M21 | Kerberos named in shared data | PASS: off until its tests pass, nothing else is tried |
| M22, M23 | A rejected key; a rejected password | PASS: one attempt, then auto sends nothing more |
| M24, M25 | The picker, this time only or remembered | PASS: remembered only for that access entry |
| M26 | A remembered choice whose binding changes | PASS: asks again |
| M27, M28 | Manual entry | PASS: the typed password is for its connection only, never saved; disconnecting or locking clears it |
| M29 | The idle timeout, and clearing memory | NOT TESTED: needs the core |
| W1 | A web entry inherits the location's SSH login | PASS: it does not |

### Binding

| Tests | Question | Result |
|---|---|---|
| K1 | Each of 13 bound fields changed alone: workspace, mode, location, resource, access, protocol, address, port, route, peer, identity, account, secret reference | PASS: each asks again, before anything is read or sent |
| K2, K3 | A changed method; a local slot mapped to another key | PASS: asks again |
| K4 | The password for `sudo` | PASS: the purpose is part of its own binding |
| K5 | Shared data that carries a binding or an approval | PASS: refused |
| K6 | **Control:** the same changes with that one field left out of the binding | PASS: each goes through without a question, so K1 tests every field |

### Emergency access

| Tests | Question | Result |
|---|---|---|
| E1, E2 | Auto, reconnecting, background reads, connectors, delegations and read grants | PASS: never used |
| E3, E6 | A plan, with and without the emergency account on its screen | PASS: only with it |
| E4, E5 | The picker | PASS: a screen with the target, the account and the mark; nothing remembered for auto |
| E7, E8, E9 | The mark removed in shared data | PASS: the limits stay until the person confirms; then auto waits until the login is chosen again |
| E10, E11 | The same login moved to another entry; the entry's id changed | PASS: the limits stay, by account |
| E12 | A typed password for the same account through another entry | NOTE: not recognised, a known limit |

### Against a real SSH server

| Tests | Question | Result |
|---|---|---|
| R0 | Versions | NOTE |
| R1 | alice's key login, with three keys in the agent | PASS: the server sees exactly one key, hers |
| R2 | bob as `deploy`, with alice's key in the same agent | PASS: only his key is offered |
| R3 | bob as `ops` with the shared password | PASS: one password attempt, no key |
| R4 | A rejected key, in a login that also has a password | PASS: one failed key, no password, no other key or account, then nothing more |
| R5 | A rejected password, with keys in the agent | PASS: one failed password, asked once, no key |
| R6 | The client never uses the user's `~/.ssh` | PASS: `ssh -v` names only the test's files |
| R7 | **Control:** the same kind of rejected login without Leyline's options | PASS: every key in the agent and the password several times, each in the server's log |
| R8 | Linux, other OpenSSH builds, KeePassXC's agent and hardware keys | NOT TESTED |

R7 shows why the options matter: OpenSSH's defaults would lock an account
quickly. The options that gave one attempt are:

- always: `-F /dev/null`, its own `UserKnownHostsFile`, `GlobalKnownHostsFile=/dev/null`, `StrictHostKeyChecking=yes`, `ControlMaster=no`, `ControlPath=none`, no forwarding, `GSSAPIAuthentication=no`, `HostbasedAuthentication=no`, `KbdInteractiveAuthentication=no` and `NumberOfPasswordPrompts=1`;
- for a key: `PreferredAuthentications=publickey`, `PasswordAuthentication=no`, `BatchMode=yes`, `IdentitiesOnly=yes`, the agent's socket in `IdentityAgent`, and the chosen key's **public** key in `IdentityFile`;
- for a password: `PreferredAuthentications=password`, `PubkeyAuthentication=no`, `IdentityAgent=none` and `IdentityFile=none`. The password reaches `ssh` through `SSH_ASKPASS` with `SSH_ASKPASS_REQUIRE=force`. The askpass helper fetches it once over a private unix socket, so it is never an argument or an environment variable of `ssh`.

The server allows 30 attempts (`MaxAuthTries`), so only the client limits
them. Attempts are counted from the server's `LogLevel VERBOSE` lines
(`Accepted` or `Failed`, the method, the user and the key's fingerprint).

## Rules found while modelling

These came up while turning the rules into code. The model chose the safer
reading. **The maintainer decided the first three on 2026-12-02, and they are
now in ADR 0004.** The fourth is how the model reads the ADR's existing text:

1. **A shared login with only a user name** (M14): auto could add the person's own key or password, but that combines two logins. Leyline opens the picker with the user name filled in.
2. **A vault item whose user name differs from the shared login's** (M16): Leyline stops, because the secret may belong to another account.
3. **"The first that exists"** (M17): if the remembered choice cannot be used, for example because its vault is locked, auto stops and does not go on to the suggestion.
4. **Recognising an emergency account by "resource, user name and secret reference or key"** (E10): the model uses exactly these three, so the same account on another resource is not recognised.

## Not tested

- The `sudo` shortcut: it needs a terminal in a shell, which does not exist yet. ADR 0004 keeps it off until it passes.
- Kerberos and SSH certificates: they stay off (M21), as ADR 0004 says.
- The picker's native search, the order of matches, and every screen: the model only returns what each screen must show.
- The idle timeout and clearing memory (M29).
- Linux and other OpenSSH builds, keys in KeePassXC's agent and hardware keys (R8).
- Web, RDP and WinBox logins: prototype 4 covers web logins.

## Files

| File | Content |
|---|---|
| `logins.py` | The model: workspace data, local state, fake vaults, the engine |
| `run.py` | The tests, the SSH lab and the comparison with `results.txt` |
| `fixtures/` | Synthetic workspace data and two people's local state |
| `sshd/` | The disposable SSH server: Dockerfile and `sshd_config` |
| `results.txt` | The expected results |
