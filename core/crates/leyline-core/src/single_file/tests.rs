//! Saving `.leyline` files with steps stopped and files changed between them
//! (prototype 12, item 2). The integration tests in `tests/single_file.rs`
//! cover the public rules and the comparison.

use std::cell::{Cell, RefCell};
use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};

use rustix::io::Errno;
use tempfile::TempDir;

use super::{FileEdit, Flow, SaveError, SaveStore, SingleFile, Step, zip};
use crate::limits::Limits;
use crate::source::Source;
use crate::write::{Base, ConflictKind, Unsafe, Version};

thread_local! {
    /// Makes renames with flags fail as on a file system without them.
    pub(super) static NO_FLAGS: Cell<bool> = const { Cell::new(false) };
    /// Makes hard links fail as on a file system without them.
    pub(super) static NO_LINKS: Cell<bool> = const { Cell::new(false) };
    /// Makes the next write of a copy made in place fail with this error.
    pub(super) static FAIL_COPY: Cell<Option<Errno>> = const { Cell::new(None) };
    /// Makes the next write of a temporary file fail with this error.
    pub(super) static FAIL_WRITE: Cell<Option<Errno>> = const { Cell::new(None) };
    /// Makes the next open of a leftover by cleaning up fail with this error.
    pub(super) static FAIL_OPEN: Cell<Option<Errno>> = const { Cell::new(None) };
    /// When set, collects a copy of every file that a save or a clean-up
    /// locks, as a process started at that moment holds one.
    pub(super) static COPIES: RefCell<Option<Vec<fs::File>>> = const { RefCell::new(None) };
}

/// Runs `f` while every file it locks gets a copy, as a process that another
/// thread starts holds one, and returns the copies, still open.
fn with_copies<T>(f: impl FnOnce() -> T) -> (T, Vec<fs::File>) {
    /// Turns the copies off again, also when `f` panics.
    struct Reset;
    impl Drop for Reset {
        fn drop(&mut self) {
            COPIES.set(None);
        }
    }
    COPIES.set(Some(Vec::new()));
    let reset = Reset;
    let out = f();
    let copies = COPIES.take().unwrap_or_default();
    drop(reset);
    (out, copies)
}

const A: &str = "spaces/lab/notes/a.md";
const B: &str = "spaces/lab/notes/b.md";

fn archive(a: &str, b: &str) -> Vec<u8> {
    let files: BTreeMap<String, Vec<u8>> = [
        (
            "leyline.yml",
            "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0000-4000-8000-000000000001\nname: Saving\n",
        ),
        (
            "spaces/lab/space.yml",
            "schema: leyline/v0\nkind: space\nid: eeeeeeee-0000-4000-8000-000000000002\nname: Lab\n",
        ),
        (A, a),
        (B, b),
    ]
    .into_iter()
    .map(|(p, t)| (p.to_owned(), t.as_bytes().to_vec()))
    .collect();
    zip::write(&files).expect("writes")
}

struct Setup {
    _dir: TempDir,
    _store_dir: TempDir,
    path: PathBuf,
    store: SaveStore,
    limits: Limits,
}

fn setup() -> Setup {
    let dir = tempfile::tempdir().expect("temp dir");
    let store_dir = tempfile::tempdir().expect("temp dir");
    let path = dir.path().join("work.leyline");
    fs::write(&path, archive("# A\n\nold\n", "# B\n\nold\n")).expect("write");
    let store = SaveStore::open(&store_dir.path().join("store"), 3).expect("store");
    Setup {
        _dir: dir,
        _store_dir: store_dir,
        path,
        store,
        limits: Limits::default(),
    }
}

impl Setup {
    fn open(&self) -> SingleFile {
        SingleFile::open(&self.path, &self.limits).expect("opens")
    }

    fn names(&self) -> Vec<String> {
        let mut names: Vec<String> = fs::read_dir(self.path.parent().expect("parent"))
            .expect("list")
            .map(|e| e.expect("entry").file_name().into_string().expect("utf-8"))
            .collect();
        names.sort();
        names
    }

    fn note(&self, path: &str) -> String {
        let file = self.open();
        String::from_utf8(file.source().read(path, u64::MAX).expect("reads")).expect("utf-8")
    }
}

fn edit<'a>(file: &SingleFile, path: &'a str, text: &'a str) -> FileEdit<'a> {
    let old = file.source().read(path, u64::MAX).expect("reads");
    FileEdit::Put {
        path,
        bytes: text.as_bytes(),
        base: Base::Read(Version::of(&old)),
    }
}

fn conflict(error: SaveError) -> super::FileConflict {
    match error {
        SaveError::Conflict(conflict) => *conflict,
        other => panic!("not a conflict: {other:?}"),
    }
}

/// Replaces the file with another version in one step, as a sync tool does.
fn replace_with(path: &Path, bytes: &[u8]) {
    let side = path.with_extension("sync");
    fs::write(&side, bytes).expect("write");
    fs::rename(&side, path).expect("rename");
}

#[test]
fn a_save_replaces_the_file_and_keeps_a_backup_and_the_base() {
    let s = setup();
    let before = fs::read(&s.path).expect("read");
    let mut file = s.open();
    let saved = file
        .save(&[edit(&file, A, "# A\n\nnew\n")], &s.store, &s.limits)
        .expect("saves");
    assert_eq!(s.note(A), "# A\n\nnew\n");
    assert_eq!(
        saved.version,
        Version::of(&fs::read(&s.path).expect("read"))
    );
    assert_eq!(saved.backup.version, Version::of(&before));
    assert_eq!(fs::read(&saved.backup.path).expect("backup"), before);
    let base = s
        .store
        .base(file.path(), u64::MAX)
        .expect("base")
        .expect("kept");
    assert_eq!(Version::of(&base), saved.version);
    assert_eq!(file.version(), saved.version);
    assert_eq!(s.names(), ["work.leyline"]);
    // A second save from the same value works from the new version.
    file.save(&[edit(&file, B, "# B\n\nnew\n")], &s.store, &s.limits)
        .expect("saves again");
    assert_eq!(s.note(A), "# A\n\nnew\n");
    assert_eq!(s.note(B), "# B\n\nnew\n");
}

#[test]
fn the_backups_follow_the_limit() {
    let s = setup();
    let mut file = s.open();
    for n in 0..6 {
        let text = format!("# A\n\n{n}\n");
        file.save(&[edit(&file, A, &text)], &s.store, &s.limits)
            .expect("saves");
    }
    let backups = s.store.backups(file.path()).expect("list");
    assert_eq!(backups.len(), 3);
    // The newest first, and each one the version before a save.
    let newest = s.store.read_backup(&backups[0], u64::MAX).expect("read");
    let source =
        crate::ArchiveSource::from_bytes(newest.expect("same version"), &s.limits).expect("opens");
    assert_eq!(source.read(A, 100).expect("read"), b"# A\n\n4\n");
}

#[test]
fn edits_on_another_version_are_refused() {
    let s = setup();
    let mut file = s.open();
    let other = Base::Read(Version::of(b"something else"));
    let cases = [
        (
            FileEdit::Put {
                path: A,
                bytes: b"x",
                base: other,
            },
            ConflictKind::Changed,
        ),
        (
            FileEdit::Put {
                path: A,
                bytes: b"x",
                base: Base::New,
            },
            ConflictKind::Exists,
        ),
        (
            FileEdit::Put {
                path: "spaces/lab/notes/c.md",
                bytes: b"x",
                base: other,
            },
            ConflictKind::Removed,
        ),
        (
            FileEdit::Remove {
                path: A,
                base: Version::of(b"x"),
            },
            ConflictKind::Changed,
        ),
    ];
    for (change, expected) in cases {
        match file.save(&[change], &s.store, &s.limits) {
            Err(SaveError::Edit { kind, .. }) => assert_eq!(kind, expected),
            other => panic!("{other:?}"),
        }
    }
    assert_eq!(s.names(), ["work.leyline"]);
}

#[test]
fn an_archive_that_would_not_open_is_never_written() {
    let s = setup();
    let mut file = s.open();
    let before = fs::read(&s.path).expect("read");
    for path in [
        "../outside.md",
        "spaces/lab/notes/A.md",
        "/abs.md",
        "x\\y.md",
    ] {
        let change = FileEdit::Put {
            path,
            bytes: b"# X\n",
            base: Base::New,
        };
        assert!(
            matches!(
                file.save(&[change], &s.store, &s.limits),
                Err(SaveError::Invalid(_))
            ),
            "{path}"
        );
    }
    // An unknown file, or a newer schema, would make it read-only.
    let unknown = FileEdit::Put {
        path: "README.txt",
        bytes: b"x",
        base: Base::New,
    };
    assert!(matches!(
        file.save(&[unknown], &s.store, &s.limits),
        Err(SaveError::WouldBeReadOnly(_))
    ));
    let newer = FileEdit::Put {
        path: "spaces/lab/space.yml",
        bytes: b"schema: leyline/v9\nkind: space\nid: eeeeeeee-0000-4000-8000-000000000002\nname: Lab\n",
        base: Base::Read(Version::of(&file.source().read("spaces/lab/space.yml", 999).expect("read"))),
    };
    assert!(matches!(
        file.save(&[newer], &s.store, &s.limits),
        Err(SaveError::WouldBeReadOnly(_))
    ));
    assert_eq!(fs::read(&s.path).expect("read"), before);
    assert_eq!(s.names(), ["work.leyline"]);
}

#[test]
fn a_file_that_opens_read_only_is_never_saved() {
    let s = setup();
    let mut files = BTreeMap::new();
    files.insert(
        "leyline.yml".to_owned(),
        b"schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0000-4000-8000-000000000001\nname: S\n"
            .to_vec(),
    );
    files.insert("notes.txt".to_owned(), b"kept as it is".to_vec());
    fs::write(&s.path, zip::write(&files).expect("writes")).expect("write");
    let mut file = s.open();
    let change = FileEdit::Put {
        path: "spaces/x/notes/n.md",
        bytes: b"x",
        base: Base::New,
    };
    assert!(matches!(
        file.save(&[change], &s.store, &s.limits),
        Err(SaveError::ReadOnly(_))
    ));
}

#[test]
fn a_file_changed_or_removed_since_it_was_opened_is_a_conflict() {
    let s = setup();
    let mut file = s.open();
    let theirs = archive("# A\n\nold\n", "# B\n\ntheirs\n");
    replace_with(&s.path, &theirs);
    let error = file
        .save(&[edit(&file, A, "# A\n\nmine\n")], &s.store, &s.limits)
        .expect_err("conflict");
    let c = conflict(error);
    assert_eq!(c.kind, ConflictKind::Changed);
    assert_eq!(c.other.as_deref(), Some(theirs.as_slice()));
    assert!(!c.written && c.kept.is_none() && !c.restored_older);
    // Separate changes: nothing needs a choice, but nothing was combined.
    let comparison = c.comparison.expect("compared");
    assert!(!comparison.needs_choice());
    assert_eq!(comparison.differences.len(), 2);
    assert_eq!(fs::read(&s.path).expect("read"), theirs);
    assert_eq!(s.names(), ["work.leyline"]);

    fs::remove_file(&s.path).expect("remove");
    let c = conflict(
        file.save(&[edit(&file, A, "# A\n\nmine\n")], &s.store, &s.limits)
            .expect_err("conflict"),
    );
    assert_eq!(c.kind, ConflictKind::Removed);
    assert_eq!(s.names(), Vec::<String>::new());
}

/// Stops a save at a step, as a crash would, and checks what is left.
#[test]
fn a_save_stopped_at_any_step_loses_nothing_and_is_recovered() {
    let steps = [
        Step::Written,
        Step::Locked,
        Step::Checked,
        Step::BackedUp,
        Step::Exchanged,
    ];
    for stop in steps {
        let s = setup();
        let old = fs::read(&s.path).expect("read");
        let mut file = s.open();
        let change = edit(&file, A, "# A\n\nnew\n");
        let error = file
            .save_with(&[change], &s.store, &s.limits, &mut |step| {
                if step == stop {
                    Flow::Crash
                } else {
                    Flow::Continue
                }
            })
            .expect_err("stopped");
        assert!(matches!(error, SaveError::Io(_)), "{stop:?}");
        drop(file);
        // The file is the old version or the new one, and opens.
        let now = fs::read(&s.path).expect("read");
        let replaced = stop == Step::Exchanged;
        assert_eq!(now == old, !replaced, "{stop:?}");
        assert_eq!(s.names().len(), 2, "{stop:?}: one temporary file is left");
        // Opening again and cleaning up: a leftover that is the old version
        // (now a backup) is removed; the new version that never got in place
        // is kept for a person.
        let file = s.open();
        let left = file.clean_leftovers(&s.store, &s.limits).expect("clean");
        assert_eq!(left.len(), 1, "{stop:?}");
        assert_eq!(left[0].removed, replaced, "{stop:?}");
        if !replaced {
            let kept = fs::read(&left[0].path).expect("kept");
            let source = crate::ArchiveSource::from_bytes(kept, &s.limits).expect("opens");
            assert_eq!(source.read(A, 100).expect("read"), b"# A\n\nnew\n");
        }
        assert_eq!(s.names().len(), if replaced { 1 } else { 2 }, "{stop:?}");
        // The lock went with the stopped save: the next save works.
        let mut file = s.open();
        file.save(&[edit(&file, B, "# B\n\nnext\n")], &s.store, &s.limits)
            .expect("saves after the stop");
    }
}

/// A process that another thread starts holds a copy of every open file for
/// a moment, close-on-exec or not. A lock that the save gave up must not
/// stay with that copy: the next save would see the file as locked, and
/// cleaning up would skip the leftover as one that a save still writes.
/// docs/findings/single-file.md#a-started-program-keeps-a-closed-files-lock-for-a-moment
#[test]
fn a_lock_given_up_is_free_while_a_started_process_holds_a_copy() {
    // A save stopped after the backup: the original and the temporary file
    // were both locked.
    let s = setup();
    let mut file = s.open();
    let change = edit(&file, A, "# A\n\nnew\n");
    let (result, copies) = with_copies(|| {
        file.save_with(&[change], &s.store, &s.limits, &mut |step| {
            if step == Step::BackedUp {
                Flow::Crash
            } else {
                Flow::Continue
            }
        })
    });
    assert!(matches!(result, Err(SaveError::Io(_))));
    assert_eq!(copies.len(), 2, "the temporary file and the original");
    drop(file);
    let file = s.open();
    let left = file.clean_leftovers(&s.store, &s.limits).expect("clean");
    assert_eq!(left.len(), 1, "the leftover is listed");
    assert!(!left[0].removed);
    let mut file = s.open();
    file.save(&[edit(&file, B, "# B\n\nnext\n")], &s.store, &s.limits)
        .expect("the original is not locked");
    drop(copies);

    // A save that finished: the new file at the path was the temporary file.
    let (saved, copies) =
        with_copies(|| file.save(&[edit(&file, A, "# A\n\nthird\n")], &s.store, &s.limits));
    saved.expect("saves");
    assert_eq!(copies.len(), 2);
    file.save(&[edit(&file, B, "# B\n\nfourth\n")], &s.store, &s.limits)
        .expect("the new file is not locked");
    assert_eq!(s.note(A), "# A\n\nthird\n");
    assert_eq!(s.note(B), "# B\n\nfourth\n");

    // Cleaning up gives up its lock too: a leftover it keeps is free.
    let ((), copies) = with_copies(|| {
        let left = file.clean_leftovers(&s.store, &s.limits).expect("clean");
        assert_eq!(left.len(), 1);
    });
    assert_eq!(copies.len(), 1);
    let left = file.clean_leftovers(&s.store, &s.limits).expect("clean");
    assert_eq!(left.len(), 1, "still listed");
    drop(copies);
}

/// Only a lock that a running save holds, or a file that is gone, makes
/// cleaning up skip a leftover. Any other error when opening or locking it,
/// such as too many open files, keeps it and lists it without a version.
#[test]
fn a_leftover_that_cannot_be_opened_is_kept_and_listed() {
    // After the exchange the leftover is the old version, a backup by then:
    // cleaning up would remove it if it could read it.
    let s = setup();
    let mut file = s.open();
    let change = edit(&file, A, "# A\n\nnew\n");
    let error = file
        .save_with(&[change], &s.store, &s.limits, &mut |step| {
            if step == Step::Exchanged {
                Flow::Crash
            } else {
                Flow::Continue
            }
        })
        .expect_err("stopped");
    assert!(matches!(error, SaveError::Io(_)));
    drop(file);
    let file = s.open();
    for errno in [Errno::MFILE, Errno::ACCESS, Errno::IO] {
        FAIL_OPEN.set(Some(errno));
        let left = file.clean_leftovers(&s.store, &s.limits).expect("clean");
        assert_eq!(left.len(), 1, "{errno:?}: listed");
        assert_eq!(left[0].version, None, "{errno:?}");
        assert!(!left[0].removed, "{errno:?}");
        assert_eq!(s.names().len(), 2, "{errno:?}: kept");
    }
    // Opened again, it is the backup and goes.
    let left = file.clean_leftovers(&s.store, &s.limits).expect("clean");
    assert_eq!(left.len(), 1);
    assert!(left[0].removed);
    assert_eq!(s.names(), ["work.leyline"]);
}

#[test]
fn a_program_that_ignores_the_lock_and_writes_in_place_is_not_overwritten() {
    let s = setup();
    let mut file = s.open();
    let theirs = archive("# A\n\ntheirs\n", "# B\n\nold\n");
    let path = s.path.clone();
    let error = file
        .save_with(
            &[edit(&file, B, "# B\n\nmine\n")],
            &s.store,
            &s.limits,
            &mut |step| {
                if step == Step::Checked {
                    // Writes through the same inode, after the check.
                    fs::write(&path, &theirs).expect("write in place");
                }
                Flow::Continue
            },
        )
        .expect_err("conflict");
    let c = conflict(error);
    assert!(!c.written);
    assert_eq!(fs::read(&s.path).expect("read"), theirs);
    assert_eq!(s.names(), ["work.leyline"]);
    let comparison = c.comparison.expect("compared");
    assert!(!comparison.needs_choice(), "{comparison:?}");
}

#[test]
fn a_file_replaced_between_the_check_and_the_exchange_is_not_overwritten() {
    let s = setup();
    let mut file = s.open();
    let theirs = archive("# A\n\ntheirs\n", "# B\n\nold\n");
    let path = s.path.clone();
    let error = file
        .save_with(
            &[edit(&file, A, "# A\n\nmine\n")],
            &s.store,
            &s.limits,
            &mut |step| {
                if step == Step::BackedUp {
                    replace_with(&path, &theirs);
                }
                Flow::Continue
            },
        )
        .expect_err("conflict");
    let c = conflict(error);
    assert!(!c.written && c.kept.is_none());
    assert_eq!(fs::read(&s.path).expect("read"), theirs);
    assert_eq!(s.names(), ["work.leyline"]);
    // The same section of the same note: a choice.
    assert!(c.comparison.expect("compared").needs_choice());
}

#[test]
fn a_crash_before_the_exchange_back_keeps_the_other_version() {
    let s = setup();
    let mut file = s.open();
    let theirs = archive("# A\n\ntheirs\n", "# B\n\nold\n");
    let path = s.path.clone();
    let _ = file.save_with(
        &[edit(&file, A, "# A\n\nmine\n")],
        &s.store,
        &s.limits,
        &mut |step| match step {
            Step::BackedUp => {
                replace_with(&path, &theirs);
                Flow::Continue
            }
            Step::ExchangeBack => Flow::Crash,
            _ => Flow::Continue,
        },
    );
    drop(file);
    // The new version is in place, and the other is the temporary file,
    // which is neither the file now nor a backup: it is kept.
    let file = s.open();
    let left = file.clean_leftovers(&s.store, &s.limits).expect("clean");
    assert_eq!(left.len(), 1);
    assert!(!left[0].removed);
    assert_eq!(fs::read(&left[0].path).expect("kept"), theirs);
}

#[test]
fn an_exchange_back_that_fails_keeps_both_and_says_so() {
    let s = setup();
    let mut file = s.open();
    let theirs = archive("# A\n\ntheirs\n", "# B\n\nold\n");
    let path = s.path.clone();
    let error = file
        .save_with(
            &[edit(&file, A, "# A\n\nmine\n")],
            &s.store,
            &s.limits,
            &mut |step| {
                match step {
                    Step::BackedUp => replace_with(&path, &theirs),
                    Step::ExchangeBack => NO_FLAGS.with(|f| f.set(true)),
                    _ => {}
                }
                Flow::Continue
            },
        )
        .expect_err("conflict");
    NO_FLAGS.with(|f| f.set(false));
    let c = conflict(error);
    assert!(c.written);
    assert_eq!(
        c.current,
        Some(Version::of(&fs::read(&s.path).expect("read")))
    );
    assert_eq!(fs::read(c.kept.expect("kept")).expect("kept"), theirs);
}

#[test]
fn an_older_version_restored_by_a_sync_tool_is_a_conflict_that_says_so() {
    let s = setup();
    let old = fs::read(&s.path).expect("read");
    let mut file = s.open();
    file.save(&[edit(&file, A, "# A\n\nnew\n")], &s.store, &s.limits)
        .expect("saves");
    // A sync tool puts the older version back.
    replace_with(&s.path, &old);
    let c = conflict(
        file.save(&[edit(&file, B, "# B\n\nnew\n")], &s.store, &s.limits)
            .expect_err("conflict"),
    );
    assert!(c.restored_older);
    // Without that mark, the older version's text looks like a change made
    // elsewhere that could be taken without a choice.
    let comparison = c.comparison.expect("compared");
    assert!(!comparison.needs_choice());
    assert_eq!(fs::read(&s.path).expect("read"), old);
}

#[test]
fn an_older_version_is_still_known_after_the_file_is_opened_again() {
    let s = setup();
    let old = fs::read(&s.path).expect("read");
    let mut file = s.open();
    file.save(&[edit(&file, A, "# A\n\nnew\n")], &s.store, &s.limits)
        .expect("saves");
    assert_eq!(file.earlier(), [Version::of(&old)]);
    // Opened again, as after a conflict, with what the first opening knew.
    let mut again = s.open();
    again.remember(&[file.earlier(), &[file.version()]].concat());
    assert_eq!(again.earlier(), [Version::of(&old)]);
    replace_with(&s.path, &old);
    let c = conflict(
        again
            .save(&[edit(&again, B, "# B\n\nnew\n")], &s.store, &s.limits)
            .expect_err("conflict"),
    );
    assert!(c.restored_older);
}

#[test]
fn a_version_kept_in_the_store_by_another_copy_is_not_older() {
    let s = setup();
    let mut first = s.open();
    let mut second = s.open();
    second
        .save(&[edit(&second, A, "# A\n\nsecond\n")], &s.store, &s.limits)
        .expect("saves");
    // The store now holds the second copy's version as the base.
    let base = s.store.base(first.path(), u64::MAX).expect("reads");
    assert_eq!(base, Some(fs::read(&s.path).expect("read")));
    let c = conflict(
        first
            .save(&[edit(&first, B, "# B\n\nfirst\n")], &s.store, &s.limits)
            .expect_err("conflict"),
    );
    assert!(!c.restored_older);
}

#[test]
fn two_copies_of_leyline_never_overwrite_each_other() {
    let s = setup();
    let mut first = s.open();
    let mut second = s.open();
    // One after the other: the second finds the first's version.
    first
        .save(&[edit(&first, A, "# A\n\nfirst\n")], &s.store, &s.limits)
        .expect("saves");
    let c = conflict(
        second
            .save(&[edit(&second, B, "# B\n\nsecond\n")], &s.store, &s.limits)
            .expect_err("conflict"),
    );
    assert!(!c.comparison.expect("compared").needs_choice());
    assert_eq!(s.note(A), "# A\n\nfirst\n");
    assert_eq!(s.note(B), "# B\n\nold\n");

    // At the same time: while one holds the lock, the other is refused.
    let mut third = s.open();
    let mut fourth = s.open();
    let change_b = edit(&fourth, B, "# B\n\nfourth\n");
    let mut slot = Some(&mut fourth);
    let other_result = std::thread::scope(|scope| {
        let mut result = None;
        let change = edit(&third, A, "# A\n\nthird\n");
        let (store, limits) = (&s.store, &s.limits);
        third
            .save_with(&[change], store, limits, &mut |step| {
                if step == Step::Locked
                    && let Some(fourth) = slot.take()
                {
                    result = Some(
                        scope
                            .spawn(move || fourth.save(&[change_b], store, limits))
                            .join()
                            .expect("joins"),
                    );
                }
                Flow::Continue
            })
            .expect("the first saves");
        result.expect("ran")
    });
    assert!(
        matches!(other_result, Err(SaveError::Locked)),
        "{other_result:?}"
    );
    assert_eq!(s.note(A), "# A\n\nthird\n");
    assert_eq!(s.names(), ["work.leyline"]);
}

#[test]
fn a_full_disk_leaves_the_file_as_it_was() {
    let s = setup();
    let before = fs::read(&s.path).expect("read");
    let mut file = s.open();
    FAIL_WRITE.with(|f| f.set(Some(Errno::NOSPC)));
    let error = file
        .save(&[edit(&file, A, "# A\n\nnew\n")], &s.store, &s.limits)
        .expect_err("full");
    assert!(matches!(error, SaveError::NoSpace), "{error:?}");
    assert_eq!(fs::read(&s.path).expect("read"), before);
    assert_eq!(s.names(), ["work.leyline"]);
    // Once there is space again, it saves.
    file.save(&[edit(&file, A, "# A\n\nnew\n")], &s.store, &s.limits)
        .expect("saves");
}

#[test]
fn a_read_only_file_a_link_and_a_hard_link_are_never_replaced() {
    use std::os::unix::fs::PermissionsExt;
    let s = setup();
    let before = fs::read(&s.path).expect("read");
    let mut file = s.open();
    fs::set_permissions(&s.path, fs::Permissions::from_mode(0o444)).expect("chmod");
    let error = file
        .save(&[edit(&file, A, "# A\n\nnew\n")], &s.store, &s.limits)
        .expect_err("read-only");
    assert!(
        matches!(error, SaveError::Unsafe(Unsafe::ReadOnlyFile)),
        "{error:?}"
    );
    fs::set_permissions(&s.path, fs::Permissions::from_mode(0o644)).expect("chmod");
    assert_eq!(fs::read(&s.path).expect("read"), before);
    assert_eq!(s.names(), ["work.leyline"]);

    // A read-only folder: no temporary file can be made.
    let folder = s.path.parent().expect("parent");
    fs::set_permissions(folder, fs::Permissions::from_mode(0o555)).expect("chmod");
    let error = file
        .save(&[edit(&file, A, "# A\n\nnew\n")], &s.store, &s.limits)
        .expect_err("read-only folder");
    fs::set_permissions(folder, fs::Permissions::from_mode(0o755)).expect("chmod");
    assert!(matches!(error, SaveError::ReadOnlyFolder), "{error:?}");

    let hard = folder.join("hard.leyline");
    fs::hard_link(&s.path, &hard).expect("link");
    let error = file
        .save(&[edit(&file, A, "# A\n\nnew\n")], &s.store, &s.limits)
        .expect_err("hard link");
    assert!(
        matches!(error, SaveError::Unsafe(Unsafe::HardLink)),
        "{error:?}"
    );
    fs::remove_file(&hard).expect("unlink");

    let link = folder.join("link.leyline");
    std::os::unix::fs::symlink("work.leyline", &link).expect("symlink");
    let mut through = SingleFile::open(&link, &s.limits).expect("opens through the link");
    let error = through
        .save(&[edit(&through, A, "# A\n\nnew\n")], &s.store, &s.limits)
        .expect_err("link");
    assert!(
        matches!(error, SaveError::Unsafe(Unsafe::Link)),
        "{error:?}"
    );
    assert_eq!(fs::read(&s.path).expect("read"), before);
}

#[test]
fn without_an_exchange_nothing_is_replaced_and_a_copy_can_be_saved() {
    let s = setup();
    let before = fs::read(&s.path).expect("read");
    let mut file = s.open();
    NO_FLAGS.with(|f| f.set(true));
    let error = file
        .save(&[edit(&file, A, "# A\n\nnew\n")], &s.store, &s.limits)
        .expect_err("no exchange");
    assert!(matches!(error, SaveError::NoExchange), "{error:?}");
    assert_eq!(fs::read(&s.path).expect("read"), before);
    assert_eq!(s.names(), ["work.leyline"]);
    // A copy, with a link that refuses to replace instead of a rename.
    let copy = s.path.with_file_name("work copy.leyline");
    let version = file
        .save_copy(&[edit(&file, A, "# A\n\nnew\n")], &copy, &s.limits)
        .expect("copy");
    NO_FLAGS.with(|f| f.set(false));
    assert_eq!(Version::of(&fs::read(&copy).expect("copy")), version);
    assert_eq!(fs::read(&s.path).expect("read"), before);
    // A copy never replaces a file.
    let error = file
        .save_copy(&[edit(&file, A, "# A\n\nagain\n")], &copy, &s.limits)
        .expect_err("exists");
    assert!(
        matches!(
            error,
            SaveError::Edit {
                kind: ConflictKind::Exists,
                ..
            }
        ),
        "{error:?}"
    );
    assert_eq!(Version::of(&fs::read(&copy).expect("copy")), version);
    assert_eq!(s.names(), ["work copy.leyline", "work.leyline"]);
}

#[test]
fn a_copy_is_saved_without_renames_or_hard_links_as_on_exfat() {
    let s = setup();
    let before = fs::read(&s.path).expect("read");
    let file = s.open();
    let copy = s.path.with_file_name("work copy.leyline");
    NO_FLAGS.with(|f| f.set(true));
    NO_LINKS.with(|f| f.set(true));

    // A write that fails leaves neither a part of the copy nor the
    // temporary file.
    FAIL_COPY.with(|f| f.set(Some(Errno::NOSPC)));
    let error = file
        .save_copy(&[edit(&file, A, "# A\n\nnew\n")], &copy, &s.limits)
        .expect_err("full");
    assert!(matches!(error, SaveError::NoSpace), "{error:?}");
    assert_eq!(s.names(), ["work.leyline"]);

    // The copy has the bytes, and the temporary file is gone.
    let version = file
        .save_copy(&[edit(&file, A, "# A\n\nnew\n")], &copy, &s.limits)
        .expect("copy");
    assert_eq!(Version::of(&fs::read(&copy).expect("copy")), version);
    assert_eq!(s.names(), ["work copy.leyline", "work.leyline"]);
    assert_eq!(fs::read(&s.path).expect("read"), before);

    // A copy never replaces a file.
    let error = file
        .save_copy(&[edit(&file, A, "# A\n\nagain\n")], &copy, &s.limits)
        .expect_err("exists");
    assert!(
        matches!(
            error,
            SaveError::Edit {
                kind: ConflictKind::Exists,
                ..
            }
        ),
        "{error:?}"
    );
    assert_eq!(Version::of(&fs::read(&copy).expect("copy")), version);
    assert_eq!(s.names(), ["work copy.leyline", "work.leyline"]);
    NO_FLAGS.with(|f| f.set(false));
    NO_LINKS.with(|f| f.set(false));
}

#[test]
fn a_store_inside_the_files_folder_is_refused() {
    let s = setup();
    let folder = s.path.parent().expect("parent");
    let store = SaveStore::open(&folder.join("store"), 3).expect("store");
    let mut file = s.open();
    let error = file
        .save(&[edit(&file, A, "# A\n\nnew\n")], &store, &s.limits)
        .expect_err("inside");
    assert!(matches!(error, SaveError::StoreInside), "{error:?}");
}

#[test]
fn a_backup_that_was_opened_is_read_only_in_place_and_never_pruned_once_changed() {
    let s = setup();
    let mut file = s.open();
    file.save(&[edit(&file, A, "# A\n\nfirst\n")], &s.store, &s.limits)
        .expect("saves");
    let backup = s.store.backups(file.path()).expect("backups")[0]
        .path
        .clone();
    let mut opened = SingleFile::open(&backup, &s.limits).expect("opens");
    assert!(opened.in_store(&s.store));
    assert!(!file.in_store(&s.store));
    let error = opened
        .save(&[edit(&opened, A, "# A\n\nedited\n")], &s.store, &s.limits)
        .expect_err("in the store");
    assert!(matches!(error, SaveError::StoreInside), "{error:?}");
    // Another program changes the backup anyway: pruning keeps it.
    fs::write(&backup, b"changed by hand").expect("write");
    for text in ["# A\n\n1\n", "# A\n\n2\n", "# A\n\n3\n", "# A\n\n4\n"] {
        file.save(&[edit(&file, A, text)], &s.store, &s.limits)
            .expect("saves");
    }
    assert!(backup.exists());
    assert_eq!(s.store.backups(file.path()).expect("backups").len(), 4);
}

#[test]
fn the_store_removes_its_own_temporary_files_that_a_crash_left() {
    let s = setup();
    let mut file = s.open();
    file.save(&[edit(&file, A, "# A\n\nfirst\n")], &s.store, &s.limits)
        .expect("saves");
    let folder = s.store.backups(file.path()).expect("backups")[0]
        .path
        .parent()
        .expect("folder")
        .to_path_buf();
    let stale = folder.join(".99999-7.tmp");
    let fresh = folder.join(".99999-8.tmp");
    let other = folder.join("notes.tmp");
    for path in [&stale, &fresh, &other] {
        fs::write(path, b"x").expect("write");
    }
    let old = std::time::SystemTime::now() - std::time::Duration::from_hours(2);
    fs::File::options()
        .write(true)
        .open(&stale)
        .and_then(|f| f.set_modified(old))
        .expect("age");
    file.save(&[edit(&file, A, "# A\n\nsecond\n")], &s.store, &s.limits)
        .expect("saves");
    assert!(!stale.exists());
    assert!(fresh.exists() && other.exists());
}

#[test]
fn a_neighbours_temporary_files_are_not_this_files_leftovers() {
    assert!(super::is_temp_of(
        ".work.leyline.42-0badf00d-3.leyline-tmp",
        ".work.leyline."
    ));
    assert!(!super::is_temp_of(
        ".work.leyline.old.leyline.42-0badf00d-3.leyline-tmp",
        ".work.leyline."
    ));
    assert!(!super::is_temp_of(
        ".work.leyline.notes.leyline-tmp",
        ".work.leyline."
    ));
    let s = setup();
    let folder = s.path.parent().expect("parent");
    let neighbour = folder.join(".work.leyline.old.leyline.42-0badf00d-3.leyline-tmp");
    fs::write(&neighbour, fs::read(&s.path).expect("read")).expect("write");
    let file = s.open();
    assert_eq!(
        file.clean_leftovers(&s.store, &s.limits).expect("clean"),
        []
    );
    assert!(neighbour.exists());
}

#[test]
fn a_file_that_cannot_be_written_is_known_when_it_opens() {
    use std::os::unix::fs::PermissionsExt;
    let s = setup();
    let file = s.open();
    assert!(file.check_writable().is_ok());
    fs::set_permissions(&s.path, fs::Permissions::from_mode(0o444)).expect("chmod");
    assert!(matches!(
        s.open().check_writable(),
        Err(SaveError::Unsafe(Unsafe::ReadOnlyFile))
    ));
    fs::set_permissions(&s.path, fs::Permissions::from_mode(0o644)).expect("chmod");
    // A folder that does not let Leyline make a file in it.
    let folder = s.path.parent().expect("parent").to_path_buf();
    fs::set_permissions(&folder, fs::Permissions::from_mode(0o555)).expect("chmod");
    let mut file = s.open();
    let checked = file.check_writable();
    let saved = file.save(&[edit(&file, A, "# A\n\nnew\n")], &s.store, &s.limits);
    fs::set_permissions(&folder, fs::Permissions::from_mode(0o755)).expect("chmod");
    assert!(
        matches!(checked, Err(SaveError::ReadOnlyFolder)),
        "{checked:?}"
    );
    assert!(matches!(saved, Err(SaveError::ReadOnlyFolder)), "{saved:?}");
}

#[test]
fn a_file_that_would_grow_over_the_limit_is_refused_by_its_size() {
    let s = setup();
    let size = fs::metadata(&s.path).expect("size").len();
    let limits = Limits {
        max_archive_size: size + 8,
        ..Limits::default()
    };
    let mut file = SingleFile::open(&s.path, &limits).expect("opens");
    let error = file
        .save(
            &[edit(&file, A, "# A\n\nmuch longer than before\n")],
            &s.store,
            &limits,
        )
        .expect_err("too large");
    assert!(
        matches!(error, SaveError::TooLarge { size: big, limit } if big > limit && limit == size + 8),
        "{error:?}"
    );
}

#[test]
fn cleaning_up_never_touches_a_save_that_is_running() {
    let s = setup();
    let mut file = s.open();
    let other = s.open();
    for stop in [Step::Written, Step::Exchanged] {
        let text = format!("# A\n\n{stop:?}\n");
        let change = edit(&file, A, &text);
        file.save_with(&[change], &s.store, &s.limits, &mut |step| {
            if step == stop {
                // The temporary file holds the new version, then the old
                // one, which is a backup by then: both are left alone.
                let left = other.clean_leftovers(&s.store, &s.limits).expect("clean");
                assert_eq!(left, [], "{stop:?}");
                assert_eq!(s.names().len(), 2, "{stop:?}");
            }
            Flow::Continue
        })
        .expect("saves");
    }
    assert_eq!(s.names(), ["work.leyline"]);
}
