# Manual KDBX tests

For the owner and the coordinator, together. **Run everything outside herdr**,
in a normal terminal, with throwaway databases only. For each test, record the
date, the KeePassXC version, the settings and PASS, FAIL or NOT TESTED. Any
change that is lost without a warning is a FAIL.

## Keep it away from the real profile

A separate config is **not enough**. KeePassXC 2.8.0 has one single-instance
lock per user, not per config. By default, a second KeePassXC contacts the
first one. The real one, if started during the tests, can also contact the
test one.

**Best:** use a separate macOS or Linux user account. The options below move
the config and state files, but not everything that the system remembers, such
as recent files. Otherwise:

1. Lock and quit the real KeePassXC, and turn off its start at login. Start it again only after the cleanup.
2. Check that the process list shows no KeePassXC.

## Setup

In `prototypes/05-kdbx`:

```sh
umask 077
LAB=$(mktemp -d)
export KEEPASSXC_CLI="$(command -v keepassxc-cli)"
export CARGO_TARGET_DIR="$LAB/target"
cargo build --release --locked
P="$LAB/target/release/kdbx-proto"
"$P" manual setup "$LAB"     # makes main.kdbx and leyline.kdbx
printf '[General]\nSingleInstance=false\nOpenPreviousDatabasesOnStartup=false\nRememberLastDatabases=false\nUpdateCheckMessageShown=true\n[GUI]\nCheckForUpdates=false\n[Browser]\nEnabled=false\n[SSHAgent]\nEnabled=false\n[FdoSecrets]\nEnabled=false\n' > "$LAB/config.ini"
printf '[Security]\nQuickUnlock=false\n' > "$LAB/local.ini"
# macOS. On Linux, use KPXC=keepassxc
KPXC=/Applications/KeePassXC.app/Contents/MacOS/KeePassXC
"$KPXC" --config "$LAB/config.ini" --localconfig "$LAB/local.ini" "$LAB/main.kdbx" &
```

The password is `throwaway-master`. Do not use `open`, because it ignores
these options. Before you unlock, check that the settings show the test values
and that no other database is listed. **If one is listed, quit and stop.**

- `"$P" manual list "$LAB/main.kdbx"` shows the UUIDs and titles.
- `"$P" manual add "$LAB/main.kdbx" "Title"` adds an entry to `Site/Switches`, and prints the result, the UUID and the directory with `backup` and `candidate`.
- With `pause` at the end, it stops between the check and the replacement.

`Ok(Committed)` means that it was saved. `Ok(Conflict)` and `Ok(Undone(None))`
mean that another change was found, and that our entry is **not** in the file.
`Ok(Undone(Some(…)))` means that the named file holds one more version. Never
delete that file before you compare it. If `add` stops with "unexpected
changes", it changed nothing in the live file: record the list.

**After each test**, run `manual list` and check the entries in KeePassXC.

## Tests

| # | Do this | Pass |
|---|---|---|
| 1. Open | Unlock `main.kdbx` and change nothing. Run `add`. Then edit another entry and save. | The entry appears. After the save, both changes are in the file. |
| 2. Locked | Lock the database. Run `add`. Unlock. | The entry is there, with no error. |
| 3. Unsaved changes | Turn off automatic saving after every change. Rename an entry and do not save. Run `add`. At the prompt, choose to merge, then save. | Both changes are in the file, with no duplicate. |
| 4. Other choices | Repeat test 3 for each other choice: ignore, then save and choose to overwrite; discard; cancel. | Nothing disappears unless the text of the choice says so. If our entry is gone, its UUID is missing in `list`, and `candidate` still has it. |
| 5. Open editor | Keep an entry open in the editor. Run `add`. Then finish and save the edit. | Both changes are in the file, or KeePassXC warns first. |
| 6. Automatic saving | Turn it on again. Run `add`, and edit an entry at about the same time. Repeat 10 times. | Every change is in the file, or a conflict was shown. |
| 7. Reload prompt | Turn off automatic reloading. Run `add` and answer No. Edit, then save. | KeePassXC warns before it overwrites our entry. |
| 8. The gap | Run `add` with `pause`. Save an edit in KeePassXC, then press Enter. | `Undone(None)`. The edit is in the file and in KeePassXC, and no `.leyline-tmp` file is left. |
| 9. Save methods | Repeat tests 1 and 8 with temporary file saves, and with direct writes. | The same as in tests 1 and 8. |
| 10. Backup | Turn on KeePassXC's own backup before saving. Repeat test 1. | Both backups open, and neither replaces the other. |

### 11. Sync tool

Use a separate, throwaway account or instance, and two empty folders that hold
only lab databases. Never use a real synced folder. Copy `main.kdbx` there.

1. Let it sync. Run `add` on one side. **Pass:** the entry reaches the other side.
2. Disconnect. Run `add` on one side, and save an edit on the other. Reconnect. **Pass:** each change is in the live file or in a visible conflict file.
3. Run `add` with `pause`. Let a newer version arrive from the other side, then press Enter. **Pass:** `Undone(None)`, and the newer version is live on both sides.
4. Note whether the tool syncs `.leyline-tmp`, and whether an old version replaces our entry later. **Pass:** neither happens. If an old version wins, `list` must show the UUID as missing.

### 12. AutoOpen (method 2)

`main.kdbx` already has an `AutoOpen` entry for `leyline.kdbx`.

1. Quit the test KeePassXC. Note `shasum -a 256 "$LAB/main.kdbx"`, then open and unlock only the main database. **Pass:** the second one opens without another password.
2. Run `manual add "$LAB/leyline.kdbx" "Second"`. **Pass:** the entry appears in its tab. If you saved nothing in the main database, its hash is the same.
3. Lock both and unlock the main one. **Pass:** both open, with the entry.
4. Move `leyline.kdbx` away and unlock the main database. **Pass:** the main one opens, with a clear error about the other one. Move it back.
5. Edit an entry in `leyline.kdbx` and repeat test 8 on it. **Pass:** as in test 8. Note whether KeePassXC warns that people should not edit this file.

### 13. Challenge-response, only if it will be used

Use a spare hardware key. **Never reprogram a slot that is in use: this
destroys its secret.** The helper cannot open such a database, so this only
tests KeePassXC and its CLI. Put the slot number in `SLOT`.

1. In the test KeePassXC, create `cr.kdbx` in `$LAB` with a password and the spare slot, and `small.kdbx` with only a password. Add one entry to `small.kdbx`.
2. Work on a copy, and keep the original:

   ```sh
   cp "$LAB/cr.kdbx" "$LAB/cr-copy.kdbx"
   env HOME="$LAB/cli/home" KPXC_CONFIG="$LAB/config.ini" KPXC_CONFIG_LOCAL="$LAB/local.ini" \
     "$KEEPASSXC_CLI" merge -y "$SLOT" "$LAB/cr-copy.kdbx" "$LAB/small.kdbx"
   ```

3. Count the touches and open the copy. **Pass:** the new entry is there, the old entries are unchanged, and the number of touches is acceptable.
4. Repeat step 2 on a new copy, without the key. **Pass:** a clear error, and the copy is unchanged.

KeePassXC saved `small.kdbx`, so step 2 can delete custom data (test A6 in the
README). This test is only about the key. Reading with keepass-rs needs its own
test, with its `challenge_response` feature.

## Cleanup

1. Quit the test KeePassXC. Remove the lab folders and account from the sync tool.
2. Record the results. Check that `echo "$LAB"` prints the temporary directory, then run `rm -rf "$LAB"`.
3. Unset `KEEPASSXC_CLI` and `CARGO_TARGET_DIR`, then start the real KeePassXC again and restore its start at login.
