# leyline-vault-helper

Leyline's vault helper: one process for each vault, started by
[`leyline-helpers`](../leyline-helpers/README.md), speaking
[`leyline-vault-protocol`](../leyline-vault-protocol/README.md) on its
standard input and output ([ADR 0004](../../../docs/adr/0004-secrets.md)). It
links [`leyline-vault`](../leyline-vault/README.md) and never the workspace
code.

- **KDBX:** the first request, `kdbx-open`, carries the database path and key file path, and the password in a value frame. The helper opens the database, answers one more request (`state`, `read` or `search`), and exits (decided on 2026-12-02, O12).
- **Vaultwarden:** the first request, `bw-start`, names the `bw` program, the helper's folder for this vault and an optional CA file. The helper then answers until its input ends, keeping the session key while unlocked; `bw-lock` forgets it, and so does the end of the input.
- **Values** received are sealed under the helper's own permits before they reach a database or `bw`; values sent leave only through a delivery into a value frame.
- **Hardening:** `RLIMIT_CORE` 0 on every platform; on Linux the process is not dumpable, so other processes of the user cannot attach to it. On macOS a signed release must use the hardened runtime without the `get-task-allow` entitlement for the same effect. Same-user malware is out of scope. A timeout for unlocking and an `RLIMIT_AS` limit are not set yet.

Tests (`tests/helper.rs`), through the real binary: a KDBX helper reads one
value and ends; states and searches (a query equal to a password matches
nothing); a wrong password gives a fixed code; the hardening; a Vaultwarden
helper with the fake `bw`, whose lock drops the session key.

**Not built yet:** `HelperVault`, the adapter in `leyline-core` that turns a
helper into a `Vault`. For KDBX it depends on two questions that ADR 0004
leaves open: where the KDBX key is kept between reads, and whether the core
may keep entry metadata while a vault is unlocked.
