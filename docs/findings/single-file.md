# Findings: single-file workspaces

What prototype 12 found about `.leyline` files
([ADR 0015](../adr/0015-single-file-workspace.md)) that the code alone does
not show. The rules are in
[core: saving `.leyline` files](../../core/docs/single-file.md).

## Common file systems on macOS cannot exchange two files

`renamex_np` with `RENAME_SWAP` works on APFS and fails with "not supported"
on HFS+, exFAT and FAT32 (`MS-DOS`). On those volumes every save of a
`.leyline` file ends with `NoExchange`, the file is never replaced, and the
person can only save a copy. USB sticks often use exFAT or FAT32, and older
external drives HFS+.

- Evidence: `crates/leyline-core/tests/manual/save-on-shared-folders.sh` (`init`, then `run` with 50 saves) on 40 MB disk images made with `hdiutil create -fs <type>`: APFS and case-sensitive APFS saved 50 of 50. HFS+, ExFAT and MS-DOS gave `no-exchange` 50 of 50. macOS 27.2.1 (arm64), commit d6a5e48.
- Confidence: confirmed (2026-12-08)

## exFAT has no rename without replace and no hard links

On exFAT, `renamex_np` with `RENAME_EXCL` and `link` both fail with
`ENOTSUP` (os error 45), so a copy saved by putting a temporary file in
place failed with "The copy was not saved" on the volumes that need a
copy. An exclusive create (`O_CREAT | O_EXCL`) works there and refuses a
name that exists with `EEXIST`. `SingleFile::save_copy` now writes the copy
in place with one when both fail. A reader can see that copy half written,
which the rename avoids, so it is the last way tried.

- Evidence: on an 8 MB image made with `hdiutil create -fs ExFAT`, macOS 27.2.1, `os.link` gave `ENOTSUP`, `renamex_np(..., RENAME_EXCL)` gave `ENOTSUP`, and `os.open(..., O_CREAT | O_EXCL)` created the file once and then gave `EEXIST`. `platform/macos/scripts/ui-leyline.sh` step 11 failed to save a copy on such an image before the fix.
- Confidence: confirmed (2026-12-09)

## An older version that a sync tool restores looks like a change made elsewhere

The base for comparing is the version that this computer opened or saved
last. When a sync tool puts an older version back, every difference between
the two is the other side's change, and none needs a choice. Taking them
would undo saved work without a warning. The save therefore marks a conflict
whose file on disk is a version that this open file started from or replaced
as `restored_older`. The shell carries these versions over when it opens the
same path again in the same run. An older version that this run of Leyline
never had, such as one from another computer's history or from before the
app started, is not recognised.

The store's base and backups are not used for this. A second copy of Leyline
on the same computer shares the store, so the base there can be a newer
version that the other copy saved. Before this was changed, such a newer
version was reported as an older one put back.

- Evidence: `a_newer_file_saved_by_another_copy_of_leyline_is_not_called_restored_older` in `core/crates/leyline-core/tests/review_57.rs`, and `a_version_kept_in_the_store_by_another_copy_is_not_older` in `src/single_file/tests.rs`.

- Evidence: `an_older_version_restored_by_a_sync_tool_is_a_conflict_that_says_so` in `core/crates/leyline-core/src/single_file/tests.rs`: after a save, the older bytes put back give a comparison with `needs_choice()` false and `restored_older` true.
- Confidence: confirmed (2026-12-08)

## Cleaning up after a crash can meet another copy's running save

Two processes that saved one file at random times on APFS found each other's
temporary files. Before the fix, cleaning up in one process listed the other
process's file in the middle of its save. It was not removed, because its
version was unknown. A temporary file that holds the old version after an
exchange is a backup by then, so cleaning up could have removed it before the
running save checked it. Each save now holds a `flock` on its temporary file,
and cleaning up skips a file it cannot lock. Over a network share the lock
may not reach another computer.

- Evidence: `save-on-shared-folders.sh run` twice at once on one folder: before the fix, a `leftover … removed=false` line for the other process's file. After it, none, and 39 `saved` lines gave 39 lines in the note (no save lost). `cleaning_up_never_touches_a_save_that_is_running` covers it.
- Confidence: confirmed (2026-12-08)

## A started program keeps a closed file's lock for a moment

A `flock` lock is held by the open file, which a process that Leyline
starts, such as `git` from `git_ops` or a test's child process, shares until
the new program starts. That holds even for a descriptor marked
close-on-exec. So when Leyline closed a locked file in that moment, the lock
stayed. Cleaning up then skipped the leftover as one that a running save
holds, and a save started right after another could get `Locked`. Both leave
the files as they are, so nothing was lost. Each lock is now given up with
`LOCK_UN` before its file is closed, which frees it for every process that
shares the open file. Cleaning up now skips a leftover only for that lock or
a file that is gone. Any other error, such as too many open files, keeps it
and lists it without a version, instead of hiding it in the same way.

It showed up as one failure of
`a_save_stopped_at_any_step_loses_nothing_and_is_recovered` at `BackedUp`
in a full check on 2026-12-15: the leftover was on disk, but
`clean_leftovers` listed none. The tests of one test binary run as threads of
one process, and the `git_ops` tests start `git` at any time. The app has the
same fault, since `d6a5e48` (2026-12-08): the core runs in the app's process,
which starts `git`.

- Evidence: macOS 27.2, APFS, Rust 1.100.1. Saves stopped at `BackedUp`, each followed by `clean_leftovers`, while 4 threads ran `/usr/bin/true` in a loop. Before the fix, 89 of 300, 87 of 200 and 35 of 300 leftovers were missed in three runs. In the run that logged it, each of the 87 was `flock` failing with `EWOULDBLOCK`. Without the threads, 0 of 300. After the fix, 0 of 300 with them. `a_lock_given_up_is_free_while_a_started_process_holds_a_copy` keeps a copy of each locked file, as a started process does: without the fix it fails with the leftover missing, and with that check removed with `Locked` on the next save. `a_leftover_that_cannot_be_opened_is_kept_and_listed` fails without the change for other errors. Only macOS on APFS was measured. On Linux, `flock(2)` documents the same for local file systems. On NFS and CIFS it is emulated with POSIX record locks, which belong to the process, so this finding does not describe them. Network shares on macOS were not measured.
- Confidence: confirmed (2026-12-15)

## Comparing by field and section misses changes that only the bytes show

A YAML comment, a change of formatting, or blank lines at the end of a note
change the bytes of a file but no field or section. A comparison that looks
only at fields would report no difference, and a person taking the other
version whole would lose the change. Blank lines also move between sections:
a section added after another takes the blank line before it, which looked
like a change of the section above. The comparison now ignores spaces at the
end of a section, and reports a change that only the bytes show for the whole
object or note.

- Evidence: `markdown_is_compared_by_section` and `a_change_that_no_field_or_section_shows_is_never_hidden` in `core/crates/leyline-core/tests/single_file.rs` failed before the fix.
- Confidence: confirmed (2026-12-08)

## iCloud Drive's folder is found by an undocumented path

`SingleFile::volume` reports a file under `~/Library/Mobile Documents` as
synced, because iCloud Drive keeps its files there
(`~/Library/Mobile Documents/com~apple~CloudDocs`). No Apple page that states
this path was found, so it may change. Dropbox's `~/Library/CloudStorage`
and Syncthing's `.stfolder` marker are in their vendors' documentation. The
result is only a hint for the shell and blocks nothing.

- Evidence: the folder `~/Library/Mobile Documents/com~apple~CloudDocs` exists on macOS 27.2.1 with iCloud Drive on (2026-12-08). The vendor check of the same day found an Apple page for none of it. The Dropbox and Syncthing pages are cited in `core/docs/single-file.md#volumes`.
- Confidence: unknown (2026-12-08), low, because Apple may move the folder without notice.
