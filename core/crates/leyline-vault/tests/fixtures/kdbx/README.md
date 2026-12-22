# KDBX fixtures

Small synthetic databases for `leyline-vault`'s tests (decided on
2026-12-02, O11). **Every password in them is plainly fake.** The password
of every file is `leyline-fixture-not-a-secret`.

| File | Format | Made with | Content |
|---|---|---|---|
| `v4-argon2id.kdbx` | KDBX 4.1, Argon2id (1 MiB, 2 iterations, 1 lane) | keepass-rs 0.18.5 | the entries below |
| `v4-keyfile.kdbx` | the same, with `fixture.keyx` as key file | keepass-rs 0.18.5 | the entries below |
| `fixture.keyx` | 64 hex digits | by hand | a key file |
| `v3-aes.kdbx` | KDBX 3.1, AES-KDF (6 666 666 rounds) | `keepassxc-cli` 2.8.0 | one entry `router`, user `ops`, password `fake-password-router-v3`; its UUID is random, so tests find it by search |

Entries of the KDBX 4.1 files (UUID `aaaaaaaa-0007-4000-8000-0000000000NN`):

| NN | Title | Where | Fields |
|---|---|---|---|
| 01 | `router` | root | user `ops`, protected `Password` and `enable`, plain `site`, `Notes`, `otp`, URL, tag `lab` |
| 02 | `old switch` | `Recycle Bin` (group `…10`) | user `admin`, `Password` |
| 03 | `nested` | a group inside the bin | user `backup`, `Password` |
| 04 | `viewer without password` | root | user `viewer`, no `Password` |

Every value starts with `fake-`.

## Making them again

KDBX 4.1, from `core/`:

```sh
cargo test -p leyline-vault --test kdbx_fixtures -- --ignored
```

KDBX 3.1, with `keepassxc-cli` 2.8.0, in an empty home and configuration so
the user's own KeePassXC settings are never read or changed:

```sh
tmp=$(mktemp -d)
kx() { env -i PATH=/usr/bin:/bin:/opt/homebrew/bin HOME="$tmp" \
  KPXC_CONFIG="$tmp/c.ini" KPXC_CONFIG_LOCAL="$tmp/l.ini" keepassxc-cli "$@"; }
p=leyline-fixture-not-a-secret
printf '%s\n%s\n' "$p" "$p" | kx db-create -q -p -t 100 v3-aes.kdbx
printf '%s\n%s\n' "$p" fake-password-router-v3 | \
  kx add -q -u ops --url https://router.example.com/ -p v3-aes.kdbx router
```

The files change each time (random salts and UUIDs), but the tests do not depend
on their bytes.
