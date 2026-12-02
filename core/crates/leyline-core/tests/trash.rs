//! Moving a note to the Trash: `Workspace::check_for_trash`, a rename that
//! stands in for the shell's move, and `Workspace::after_trash`. Every
//! change between the check and the move is either put back or left in the
//! Trash with an error; nothing is deleted silently.

use std::fs;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

use leyline_core::{
    ConflictKind, FolderSource, GitOperation, Limits, TrashCheck, Unsafe, Version, Workspace,
    WriteError,
};
use tempfile::TempDir;

const WORKSPACE: &str =
    "schema: leyline/v0\nkind: workspace\nid: ffffffff-0000-4000-8000-000000000011\nname: Trash\n";
const SPACE: &str =
    "schema: leyline/v0\nkind: space\nid: ffffffff-0000-4000-8000-000000000012\nname: Lab\n";
const NOTE: &str = "spaces/lab/notes/backups.md";
const TEXT: &str = "# Backups\n\nNightly at 02:00.\n";

fn put(root: &Path, path: &str, bytes: &[u8]) {
    let full = root.join(path);
    fs::create_dir_all(full.parent().expect("parent")).expect("mkdir");
    fs::write(full, bytes).expect("write");
}

/// A folder with a workspace and a Trash folder next to it, on the same
/// file system, as the system Trash of a volume is.
fn setup() -> (TempDir, PathBuf, PathBuf) {
    let dir = tempfile::tempdir().expect("temp dir");
    let root = dir.path().join("workspace");
    let trash = dir.path().join("Trash");
    fs::create_dir_all(&trash).expect("trash");
    put(&root, "leyline.yml", WORKSPACE.as_bytes());
    put(&root, "spaces/lab/space.yml", SPACE.as_bytes());
    put(&root, NOTE, TEXT.as_bytes());
    (dir, root, trash)
}

fn open(root: &Path) -> (FolderSource, Workspace) {
    let folder = FolderSource::open(root).expect("open");
    let workspace = Workspace::read(&folder, &Limits::default());
    (folder, workspace)
}

/// What the shell does: moves the file to the Trash with a rename.
fn shell_moves(check: &TrashCheck, trash: &Path) -> PathBuf {
    let target = trash.join(check.location.file_name().expect("name"));
    fs::rename(&check.location, &target).expect("move to the Trash");
    target
}

fn check(root: &Path) -> (FolderSource, Workspace, TrashCheck) {
    let (folder, workspace) = open(root);
    let version = workspace.document(NOTE).expect("note").version;
    let check = workspace
        .check_for_trash(&folder, NOTE, version, &Limits::default())
        .expect("check");
    (folder, workspace, check)
}

#[test]
fn a_note_goes_to_the_trash() {
    let (_dir, root, trash) = setup();
    let (folder, workspace, check) = check(&root);
    assert_eq!(check.path, NOTE);
    assert_eq!(
        fs::canonicalize(&check.location).expect("real"),
        fs::canonicalize(root.join(NOTE)).expect("real")
    );
    let trashed = shell_moves(&check, &trash);
    // The Trash itself is never read: macOS may not let Leyline read it.
    let mut permissions = fs::metadata(&trash).expect("meta").permissions();
    std::os::unix::fs::PermissionsExt::set_mode(&mut permissions, 0o300);
    fs::set_permissions(&trash, permissions.clone()).expect("chmod");
    let after = workspace
        .after_trash(&folder, check, &Limits::default())
        .expect("trashed");
    std::os::unix::fs::PermissionsExt::set_mode(&mut permissions, 0o700);
    fs::set_permissions(&trash, permissions).expect("chmod");
    assert!(after.document(NOTE).is_none());
    assert!(!root.join(NOTE).exists());
    // The note is in the Trash, as it was: nothing was deleted for good.
    assert_eq!(fs::read_to_string(&trashed).expect("in the Trash"), TEXT);
}

#[test]
fn the_location_follows_a_renamed_workspace_folder() {
    let (dir, root, trash) = setup();
    let (folder, workspace) = open(&root);
    let moved = dir.path().join("renamed");
    fs::rename(&root, &moved).expect("rename");
    let version = workspace.document(NOTE).expect("note").version;
    let check = workspace
        .check_for_trash(&folder, NOTE, version, &Limits::default())
        .expect("check");
    assert_eq!(
        fs::canonicalize(&check.location).expect("real"),
        fs::canonicalize(moved.join(NOTE)).expect("real")
    );
    shell_moves(&check, &trash);
    workspace
        .after_trash(&folder, check, &Limits::default())
        .expect("trashed");
}

#[test]
fn a_note_changed_since_it_was_read_is_not_checked() {
    let (_dir, root, _trash) = setup();
    let (folder, workspace) = open(&root);
    let version = workspace.document(NOTE).expect("note").version;
    put(&root, NOTE, b"# Backups\n\nChanged.\n");
    let error = workspace
        .check_for_trash(&folder, NOTE, version, &Limits::default())
        .unwrap_err();
    assert!(
        matches!(&error, WriteError::Conflict(c) if c.kind == ConflictKind::Changed),
        "{error:?}"
    );
    fs::remove_file(root.join(NOTE)).expect("remove");
    let error = workspace
        .check_for_trash(&folder, NOTE, version, &Limits::default())
        .unwrap_err();
    assert!(
        matches!(&error, WriteError::Conflict(c) if c.kind == ConflictKind::Removed),
        "{error:?}"
    );
}

#[test]
fn a_change_in_place_after_the_check_is_put_back() {
    let (_dir, root, trash) = setup();
    let (folder, workspace, check) = check(&root);
    // Another program writes into the same file after the check.
    fs::write(root.join(NOTE), "# Backups\n\nTheir change.\n").expect("write");
    let trashed = shell_moves(&check, &trash);
    let error = workspace
        .after_trash(&folder, check, &Limits::default())
        .unwrap_err();
    let WriteError::Conflict(conflict) = &error else {
        panic!("{error:?}")
    };
    assert_eq!(conflict.kind, ConflictKind::Changed);
    assert_eq!(
        conflict.current,
        Some(Version::of(b"# Backups\n\nTheir change.\n"))
    );
    assert_eq!(
        fs::read_to_string(root.join(NOTE)).expect("put back"),
        "# Backups\n\nTheir change.\n"
    );
    // The moved file is in the Trash too; nothing is deleted for good.
    assert!(trashed.exists());
    no_temporary_files(&root);
}

#[test]
fn a_change_after_the_move_is_put_back_too() {
    let (_dir, root, trash) = setup();
    let (folder, workspace, check) = check(&root);
    let trashed = shell_moves(&check, &trash);
    // A program that kept the file open writes after the move.
    fs::write(&trashed, "# Backups\n\nLate.\n").expect("write");
    let error = workspace
        .after_trash(&folder, check, &Limits::default())
        .unwrap_err();
    assert!(
        matches!(&error, WriteError::Conflict(c) if c.kind == ConflictKind::Changed),
        "{error:?}"
    );
    assert_eq!(
        fs::read_to_string(root.join(NOTE)).expect("put back"),
        "# Backups\n\nLate.\n"
    );
}

#[test]
fn a_replaced_note_is_left_in_the_trash_and_never_moved_in() {
    let (_dir, root, trash) = setup();
    let (folder, workspace, check) = check(&root);
    // A sync tool replaces the note with a rename: another file, with the
    // same text even. The move then takes that file.
    put(&root, "spaces/lab/notes/.incoming", TEXT.as_bytes());
    fs::rename(root.join("spaces/lab/notes/.incoming"), root.join(NOTE)).expect("replace");
    let trashed = shell_moves(&check, &trash);
    let error = workspace
        .after_trash(&folder, check, &Limits::default())
        .unwrap_err();
    assert!(
        matches!(error, WriteError::LeftInTrash { current: None }),
        "{error:?}"
    );
    assert!(trashed.exists(), "it stays in the Trash");
    assert!(!root.join(NOTE).exists(), "nothing is put in the workspace");
}

#[test]
fn a_changed_note_with_a_new_file_at_its_path_stays_in_the_trash() {
    let (_dir, root, trash) = setup();
    let (folder, workspace, check) = check(&root);
    fs::write(root.join(NOTE), "changed in place\n").expect("write");
    let trashed = shell_moves(&check, &trash);
    // Meanwhile a new note took the path.
    put(&root, NOTE, b"# A new note\n");
    let error = workspace
        .after_trash(&folder, check, &Limits::default())
        .unwrap_err();
    assert!(
        matches!(error, WriteError::LeftInTrash { current: Some(v) } if v == Version::of(b"changed in place\n")),
        "{error:?}"
    );
    assert_eq!(
        fs::read_to_string(&trashed).expect("trash"),
        "changed in place\n"
    );
    assert_eq!(
        fs::read_to_string(root.join(NOTE)).expect("note"),
        "# A new note\n"
    );
    no_temporary_files(&root);
}

/// A sync tool resolves a conflict between the check and the move: it
/// renames the checked note to a conflict copy and puts the other device's
/// newer version at the note's path. The move takes the newer version; the
/// checked file is still in the workspace, so the note was not deleted.
#[test]
fn a_note_renamed_by_a_sync_tool_is_not_reported_as_trashed() {
    let (_dir, root, trash) = setup();
    let (folder, workspace, check) = check(&root);
    let copy = "spaces/lab/notes/backups.sync-conflict-20261202-101500-ABCDEFG.md";
    fs::rename(root.join(NOTE), root.join(copy)).expect("conflict copy");
    put(&root, NOTE, b"# Backups\n\nTheir newer text.\n");
    let trashed = shell_moves(&check, &trash);
    let error = workspace
        .after_trash(&folder, check, &Limits::default())
        .unwrap_err();
    assert!(
        matches!(&error, WriteError::NotTrashed { now: Some(now) } if now == copy),
        "{error:?}"
    );
    assert_eq!(
        fs::read_to_string(&trashed).expect("trash"),
        "# Backups\n\nTheir newer text.\n"
    );
    assert_eq!(fs::read_to_string(root.join(copy)).expect("copy"), TEXT);
    assert!(!root.join(NOTE).exists(), "nothing is put in the workspace");
}

/// An editor that saves by renaming the old file to a backup and writing a
/// new one, between the check and the move.
#[test]
fn a_note_renamed_to_a_backup_is_not_reported_as_trashed() {
    let (_dir, root, trash) = setup();
    let (folder, workspace, check) = check(&root);
    fs::rename(root.join(NOTE), root.join(format!("{NOTE}~"))).expect("backup");
    put(&root, NOTE, b"# Backups\n\nSaved by an editor.\n");
    shell_moves(&check, &trash);
    let error = workspace
        .after_trash(&folder, check, &Limits::default())
        .unwrap_err();
    assert!(
        matches!(&error, WriteError::NotTrashed { now: Some(now) } if *now == format!("{NOTE}~")),
        "{error:?}"
    );
}

/// The same, with the checked note moved to another folder of the workspace
/// and nothing put at its path: the move found nothing to take.
#[test]
fn a_note_moved_within_the_workspace_is_not_reported_as_trashed() {
    let (_dir, root, _trash) = setup();
    let (folder, workspace, check) = check(&root);
    put(&root, "spaces/lab/archive/.keep", b"");
    fs::rename(root.join(NOTE), root.join("spaces/lab/archive/backups.md")).expect("move");
    // The shell's move fails: nothing is at the path.
    assert!(fs::rename(&check.location, root.join("elsewhere")).is_err());
    let error = workspace
        .after_trash(&folder, check, &Limits::default())
        .unwrap_err();
    assert!(
        matches!(&error, WriteError::NotTrashed { now: Some(now) } if now == "spaces/lab/archive/backups.md"),
        "{error:?}"
    );
}

#[test]
fn a_note_that_was_not_moved_is_not_reported_as_deleted() {
    let (_dir, root, _trash) = setup();
    let (folder, workspace, check) = check(&root);
    let error = workspace
        .after_trash(&folder, check, &Limits::default())
        .unwrap_err();
    assert!(matches!(error, WriteError::Io(_)), "{error:?}");
    assert_eq!(fs::read_to_string(root.join(NOTE)).expect("note"), TEXT);
}

/// No `.leyline-*.tmp` file is left in the notes folder.
fn no_temporary_files(root: &Path) {
    let left: Vec<_> = fs::read_dir(root.join("spaces/lab/notes"))
        .expect("list")
        .filter_map(Result::ok)
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| n.starts_with(".leyline-"))
        .collect();
    assert_eq!(left, Vec::<String>::new());
}

#[test]
fn protected_notes_and_links_are_refused_before_the_move() {
    let (_dir, root, _trash) = setup();
    let (folder, workspace) = open(&root);
    let version = workspace.document(NOTE).expect("note").version;
    let mut permissions = fs::metadata(root.join(NOTE)).expect("meta").permissions();
    std::os::unix::fs::PermissionsExt::set_mode(&mut permissions, 0o444);
    fs::set_permissions(root.join(NOTE), permissions).expect("chmod");
    let error = workspace
        .check_for_trash(&folder, NOTE, version, &Limits::default())
        .unwrap_err();
    assert!(
        matches!(error, WriteError::Unsafe(Unsafe::ReadOnlyFile)),
        "{error:?}"
    );

    let (_dir, root, _trash) = setup();
    let (folder, workspace) = open(&root);
    let version = workspace.document(NOTE).expect("note").version;
    fs::remove_file(root.join(NOTE)).expect("remove");
    std::os::unix::fs::symlink("/etc/hosts", root.join(NOTE)).expect("link");
    let error = workspace
        .check_for_trash(&folder, NOTE, version, &Limits::default())
        .unwrap_err();
    assert!(
        matches!(error, WriteError::Unsafe(Unsafe::Link)),
        "{error:?}"
    );
}

#[test]
fn only_notes_go_to_the_trash() {
    let (_dir, root, _trash) = setup();
    let (folder, workspace) = open(&root);
    let space = workspace.document("spaces/lab/space.yml").expect("space");
    let error = workspace
        .check_for_trash(
            &folder,
            "spaces/lab/space.yml",
            space.version,
            &Limits::default(),
        )
        .unwrap_err();
    assert!(matches!(error, WriteError::NotANote(_)), "{error:?}");
}

#[test]
fn a_git_operation_blocks_the_trash() {
    let (_dir, root, _trash) = setup();
    put(&root, ".git/HEAD", b"ref: refs/heads/main\n");
    put(&root, ".git/MERGE_HEAD", b"0123\n");
    let (folder, workspace) = open(&root);
    let version = workspace.document(NOTE).expect("note").version;
    let error = workspace
        .check_for_trash(&folder, NOTE, version, &Limits::default())
        .unwrap_err();
    assert!(
        matches!(error, WriteError::GitOperation(GitOperation::Merge)),
        "{error:?}"
    );
    assert!(root.join(NOTE).exists());
}

#[test]
fn the_check_names_the_file_it_saw() {
    let (_dir, root, _trash) = setup();
    let (_folder, _workspace, check) = check(&root);
    let meta = fs::metadata(root.join(NOTE)).expect("meta");
    assert_eq!(
        fs::metadata(&check.location).expect("meta").ino(),
        meta.ino()
    );
}
