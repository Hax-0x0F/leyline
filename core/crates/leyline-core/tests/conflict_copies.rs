//! Conflict copies of sync tools: reported at their note, never listed as
//! notes, and never merged or deleted.

mod zipkit;

use std::fs;
use std::path::Path;

use leyline_core::{Code, FolderSource, Limits, ReadOnly, Severity, Workspace};

const WORKSPACE: &str =
    "schema: leyline/v0\nkind: workspace\nid: ffffffff-0000-4000-8000-000000000041\nname: Copies\n";
const SPACE: &str =
    "schema: leyline/v0\nkind: space\nid: ffffffff-0000-4000-8000-000000000042\nname: Lab\n";
const NOTE: &str = "spaces/lab/notes/backups.md";
const SYNCTHING: &str = "spaces/lab/notes/backups.sync-conflict-20261202-101530-ABCDEF7.md";
const DROPBOX: &str = "spaces/lab/notes/backups (Alex's conflicted copy 2026-12-02).md";
const UNKNOWN: &str = "spaces/lab/notes/conflicted copy of something.md";
const FRONT: &str = "spaces/lab/notes/README.sync-conflict-20261202-101530-ABCDEF7.md";
const ORPHAN: &str = "spaces/lab/notes/deep/gone.sync-conflict-20261202-101530-ABCDEF7.md";

fn put(root: &Path, path: &str, bytes: &[u8]) {
    let full = root.join(path);
    fs::create_dir_all(full.parent().expect("parent")).expect("mkdir");
    fs::write(full, bytes).expect("write");
}

fn workspace() -> (tempfile::TempDir, Workspace) {
    let dir = tempfile::tempdir().expect("temp dir");
    let root = dir.path();
    put(root, "leyline.yml", WORKSPACE.as_bytes());
    put(root, "spaces/lab/space.yml", SPACE.as_bytes());
    put(root, NOTE, b"# Backups\n\nNightly.\n");
    put(root, "spaces/lab/notes/README.md", b"# Lab\n");
    for copy in [SYNCTHING, DROPBOX, UNKNOWN, FRONT, ORPHAN] {
        put(root, copy, b"# Backups\n\nHourly, from another computer.\n");
    }
    let folder = FolderSource::open(root).expect("open");
    let workspace = Workspace::read(&folder, &Limits::default());
    (dir, workspace)
}

#[test]
fn copies_are_not_notes() {
    let (_dir, workspace) = workspace();
    let notes: Vec<&str> = workspace.notes("lab").map(|d| d.path.as_str()).collect();
    assert_eq!(notes, vec!["spaces/lab/notes/README.md", NOTE]);
    for copy in [SYNCTHING, DROPBOX, UNKNOWN, FRONT, ORPHAN] {
        assert!(workspace.document(copy).is_none(), "{copy}");
    }
    // Search does not find text that only a copy has.
    assert_eq!(workspace.search("Hourly", 10).matches.len(), 0);
}

#[test]
fn each_copy_is_reported_as_a_copy_of_its_note() {
    let (_dir, workspace) = workspace();
    let report = workspace.check();
    let copies: Vec<_> = report
        .problems
        .iter()
        .filter(|d| d.code == Code::ConflictCopy)
        .collect();
    assert_eq!(copies.len(), 5);
    for copy in &copies {
        assert_eq!(copy.severity(), Severity::Warning);
    }
    let of = |path: &str| {
        copies
            .iter()
            .find(|d| d.file.as_deref() == Some(path))
            .map(|d| {
                d.related
                    .iter()
                    .map(|r| r.file.as_str())
                    .collect::<Vec<_>>()
            })
            .expect(path)
    };
    assert_eq!(of(SYNCTHING), vec![NOTE]);
    assert_eq!(of(DROPBOX), vec![NOTE]);
    assert_eq!(of(FRONT), vec!["spaces/lab/notes/README.md"]);
    assert_eq!(of(ORPHAN), vec!["spaces/lab/notes/deep/gone.md"]);
    assert_eq!(of(UNKNOWN), Vec::<&str>::new());
    let message = &copies
        .iter()
        .find(|d| d.file.as_deref() == Some(SYNCTHING))
        .expect("syncthing")
        .message;
    assert!(message.contains(NOTE), "{message}");
    // A warning only: the check passes, and the workspace can be written.
    assert!(report.passed());
    assert!(!report.read_only());
    assert!(workspace.can_write().is_ok());
}

#[test]
fn the_note_knows_its_copies() {
    let (_dir, workspace) = workspace();
    assert_eq!(workspace.conflict_copies(NOTE), vec![DROPBOX, SYNCTHING]);
    assert_eq!(
        workspace.conflict_copies("spaces/lab/notes/README.md"),
        vec![FRONT]
    );
    assert_eq!(
        workspace.conflict_copies("spaces/lab/space.yml"),
        Vec::<&str>::new()
    );
}

#[test]
fn nothing_is_merged_or_deleted() {
    let dir = tempfile::tempdir().expect("temp dir");
    let root = dir.path();
    put(root, "leyline.yml", WORKSPACE.as_bytes());
    put(root, "spaces/lab/space.yml", SPACE.as_bytes());
    put(root, NOTE, b"# Backups\n");
    put(root, SYNCTHING, b"# Theirs\n");
    let folder = FolderSource::open(root).expect("open");
    let workspace = Workspace::read(&folder, &Limits::default());
    let version = workspace.document(NOTE).expect("note").version;
    let saved = workspace
        .save_note(
            &folder,
            &leyline_core::NoteChange {
                path: NOTE,
                text: "# Backups\n\nMine.\n",
                base: leyline_core::Base::Read(version),
                secrets: leyline_core::SecretCheck::Look,
            },
            &Limits::default(),
        )
        .expect("saved");
    assert_eq!(
        fs::read_to_string(root.join(SYNCTHING)).expect("copy"),
        "# Theirs\n"
    );
    assert_eq!(saved.workspace.conflict_copies(NOTE), vec![SYNCTHING]);
    // A copy cannot be written as a note.
    let error = workspace
        .save_note(
            &folder,
            &leyline_core::NoteChange {
                path: "spaces/lab/notes/x.sync-conflict-20261202-101530-ABCDEF7.md",
                text: "x",
                base: leyline_core::Base::New,
                secrets: leyline_core::SecretCheck::Look,
            },
            &Limits::default(),
        )
        .unwrap_err();
    assert!(
        matches!(error, leyline_core::WriteError::NotANote(_)),
        "{error:?}"
    );
}

#[test]
fn objects_and_other_folders_are_not_copies() {
    let dir = tempfile::tempdir().expect("temp dir");
    let root = dir.path();
    put(root, "leyline.yml", WORKSPACE.as_bytes());
    put(root, "spaces/lab/space.yml", SPACE.as_bytes());
    // Only notes are recognised: a procedure with such a name is read as a
    // procedure, as before.
    put(
        root,
        "spaces/lab/procedures/x (Alex's conflicted copy 2026-12-02).md",
        b"x",
    );
    let folder = FolderSource::open(root).expect("open");
    let workspace = Workspace::read(&folder, &Limits::default());
    assert!(
        !workspace
            .check()
            .problems
            .iter()
            .any(|d| d.code == Code::ConflictCopy)
    );
}

#[test]
fn a_copy_in_a_leyline_file_makes_it_read_only() {
    // Saving rewrites the whole archive, so a file that is not read would be
    // lost.
    let (dir, _workspace) = workspace();
    let bytes = zipkit::Zip::new(zipkit::from_folder(dir.path(), false)).build();
    let archive = Workspace::read_archive(bytes, &Limits::default());
    let report = archive.check();
    assert!(report.problems.iter().any(|d| d.code == Code::ConflictCopy));
    assert_eq!(report.read_only_reasons(), vec![ReadOnly::NotRead]);
}
