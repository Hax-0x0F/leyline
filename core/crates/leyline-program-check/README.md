# leyline-program-check

The check that other users of this computer cannot change a program that
Leyline starts: the `bw` program of a Vaultwarden vault
([ADR 0004](../../../docs/adr/0004-secrets.md), decided on 2026-12-02). One
crate holds the rule, so both sides apply the same one: the vault helper
(`leyline-vault`) before it starts `bw`, and the app (`leyline-ffi`,
`check_bw_program`) before its settings suggest a path. It is apart from
`leyline-vault` because the app must not link the crate that reads vault
values. It holds no secret and never runs the program it checks.

`check_program(path)` gives `Ok(())`, `ProgramProblem::Unsafe`, or
`ProgramProblem::Io(kind)` when a file or folder cannot be read.

- The file and every folder on its path, as given and as linked, must be owned by this user or root and not writable by group or others (a root-owned sticky folder such as `/tmp` is allowed). Below a folder others cannot enter, such as a home folder of mode 0700, nothing is reachable. On macOS an access control list that lets anyone write (`write`, `append`, `add_file`, `delete_child` and the like) is refused too, read from `/bin/ls -lde` because `stat` does not show it. A folder of mode 0700 with an ACL that lets anyone in no longer hides what is below. On Linux the group bits show a POSIX ACL's mask, so the mode check covers it. If `bw` is a script, its interpreter passes the same checks: the program on its `#!` line, and for `/usr/bin/env node`, the `node` that `env` finds in `bw`'s `PATH`. The JavaScript files `bw` loads are not checked.
- Leyline keeps no hash, so updates need no action.

Tests (`tests/check.rs`, moved from leyline-vault): modes of the file and
its folder, a link to a file in a writable folder, a file that cannot be
run, a relative path, interpreters by full path and through `env`, and on
macOS ACLs on the file, on its folder and on a 0700 folder. `src/lib.rs`
reads ACL lines and refuses unknown ones.
