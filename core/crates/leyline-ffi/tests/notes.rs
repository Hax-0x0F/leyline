//! Writing notes through the adapter, on copies of the macOS shell's example
//! workspace made when a test runs. The core's own tests cover every rule;
//! these check that the adapter passes them on and returns a workspace read
//! again.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use leyline_ffi::types::{
    ConflictKind, DocumentKind, DraftFailure, GitOperationKind, NotANoteReason, NoteWriteError,
    ReadOnlyReason, SecretKind, UnsafeKind, WriteRefusal,
};
use leyline_ffi::{OpenWorkspace, default_limits, open_drafts, open_workspace};
use tempfile::TempDir;

const NOTE: &str = "spaces/lab/notes/backups.md";

fn example_path() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../../platform/macos/fixtures/example-workspace")
}

fn copy(from: &Path, to: &Path) {
    fs::create_dir_all(to).unwrap();
    for entry in fs::read_dir(from).unwrap() {
        let entry = entry.unwrap();
        let target = to.join(entry.file_name());
        if entry.file_type().unwrap().is_dir() {
            copy(&entry.path(), &target);
        } else {
            fs::copy(entry.path(), target).unwrap();
        }
    }
}

/// A copy of the example workspace, opened.
fn example_copy() -> (TempDir, Arc<OpenWorkspace>) {
    let dir = tempfile::tempdir().unwrap();
    copy(&example_path(), dir.path());
    let workspace = open(dir.path());
    (dir, workspace)
}

fn open(path: &Path) -> Arc<OpenWorkspace> {
    open_workspace(path.to_str().unwrap().to_owned(), default_limits()).unwrap()
}

#[test]
fn notes_and_procedures_that_pass_their_checks_are_editable() {
    let (dir, workspace) = example_copy();
    let writing = workspace.note_writing();
    assert_eq!(writing.refusal, None);
    assert!(!writing.git_working_tree);
    let note = workspace.document(NOTE.to_owned()).unwrap();
    assert!(note.editable);
    assert!(note.version.starts_with("sha256:") && note.version.len() == 71);
    let front = workspace
        .document("spaces/lab/notes/README.md".to_owned())
        .unwrap();
    assert_eq!(front.reference.kind, DocumentKind::FrontPage);
    assert!(front.editable);
    let tree = workspace.tree();
    let procedure = tree.shared_procedures.first().unwrap();
    let procedure = workspace.document(procedure.path.clone()).unwrap();
    assert_eq!(procedure.reference.kind, DocumentKind::Procedure);
    // Issue #98: its front matter is edited in a form, its text as a note's.
    assert!(procedure.editable);
    // One that does not pass its checks is shown for reading only.
    let broken = "spaces/lab/procedures/broken.md";
    fs::write(
        dir.path().join(broken),
        "---\nschema: leyline/v0\nkind: procedure\nid: eeeeeeee-0000-4000-8000-0000000000ff\ntitle: Broken\n---\n\nNo effect or owner.\n",
    )
    .unwrap();
    let reread = open(dir.path());
    assert!(!reread.document(broken.to_owned()).unwrap().editable);
}

#[test]
fn a_save_returns_the_workspace_read_again() {
    let (dir, workspace) = example_copy();
    let note = workspace.document(NOTE.to_owned()).unwrap();
    let text = format!("{}\nChecked the tape library.\n", note.markdown);
    let saved = workspace
        .save_note(
            NOTE.to_owned(),
            text.clone(),
            Some(note.version.clone()),
            false,
        )
        .unwrap();
    assert_eq!(saved.path, NOTE);
    assert_eq!(fs::read_to_string(dir.path().join(NOTE)).unwrap(), text);
    let again = saved.workspace.document(NOTE.to_owned()).unwrap();
    assert_eq!(again.markdown, text);
    assert_eq!(again.version, saved.version);
    assert!(again.editable);
    assert_eq!(saved.workspace.search("tape".to_owned(), 10).hits.len(), 1);
    // The old workspace does not change.
    assert_eq!(
        workspace.document(NOTE.to_owned()).unwrap().markdown,
        note.markdown
    );
    // The old version is now a conflict, with the version on disk.
    let error = workspace
        .save_note(NOTE.to_owned(), "x".to_owned(), Some(note.version), false)
        .unwrap_err();
    assert_eq!(
        error,
        NoteWriteError::Conflict {
            kind: ConflictKind::Changed,
            current_version: Some(saved.version),
            other_name: None,
            other_is_folder: false,
            kept_file: None,
            written: false,
        }
    );
}

#[test]
fn a_new_note_in_a_space() {
    let (dir, workspace) = example_copy();
    let path = workspace
        .suggest_note_path("spaces/lab/notes".to_owned(), "Backups".to_owned())
        .unwrap();
    assert_eq!(path, "spaces/lab/notes/Backups 2.md");
    let saved = workspace
        .save_note(path.clone(), "# Backups\n".to_owned(), None, false)
        .unwrap();
    assert!(dir.path().join(&path).is_file());
    let overview = saved
        .workspace
        .overview("lab".to_owned(), None, 10)
        .unwrap();
    assert!(overview.notes.iter().any(|n| n.path == path));
    let error = saved
        .workspace
        .save_note(path, "again".to_owned(), None, false)
        .unwrap_err();
    assert!(matches!(
        error,
        NoteWriteError::Conflict {
            kind: ConflictKind::Exists,
            ..
        }
    ));
    assert_eq!(
        workspace.suggest_note_path("spaces/lab/resources".to_owned(), "x".to_owned()),
        None
    );
}

#[test]
fn refusals_are_passed_on() {
    let (dir, workspace) = example_copy();
    let note = workspace.document(NOTE.to_owned()).unwrap();
    let error = workspace
        .save_note(
            NOTE.to_owned(),
            "token = abcdefgh\n".to_owned(),
            Some(note.version.clone()),
            false,
        )
        .unwrap_err();
    assert!(matches!(
        &error,
        NoteWriteError::SuspectedSecrets { found } if found.len() == 1 && found[0].line == 1 && found[0].kind == SecretKind::Assignment
    ));
    workspace
        .save_note(
            NOTE.to_owned(),
            "token = abcdefgh\n".to_owned(),
            Some(note.version.clone()),
            true,
        )
        .unwrap();
    let error = workspace
        .save_note(
            "spaces/lab/resources/x.md".to_owned(),
            "x".to_owned(),
            None,
            false,
        )
        .unwrap_err();
    assert_eq!(
        error,
        NoteWriteError::NotANote {
            reason: NotANoteReason::OutsideNotes
        }
    );
    let error = workspace
        .save_note(
            NOTE.to_owned(),
            "x".to_owned(),
            Some("md5:abc".to_owned()),
            false,
        )
        .unwrap_err();
    assert_eq!(error, NoteWriteError::BadVersion);
    assert_eq!(
        fs::read_to_string(dir.path().join(NOTE)).unwrap(),
        "token = abcdefgh\n"
    );
}

#[test]
fn a_read_only_workspace_has_no_editable_notes() {
    let (dir, _) = example_copy();
    fs::write(
        dir.path().join("spaces/lab/resources/future.yml"),
        "schema: leyline/v0\nkind: resource\nid: eeeeeeee-0000-4000-8000-0000000000f1\nname: future\ntype: device\nfuture: 1\n",
    )
    .unwrap();
    let workspace = open(dir.path());
    assert_eq!(
        workspace.note_writing().refusal,
        Some(WriteRefusal::ReadOnly {
            reasons: vec![ReadOnlyReason::NewerSchema]
        })
    );
    let note = workspace.document(NOTE.to_owned()).unwrap();
    assert!(!note.editable);
    let error = workspace
        .save_note(NOTE.to_owned(), "x".to_owned(), Some(note.version), false)
        .unwrap_err();
    assert!(matches!(error, NoteWriteError::NotWritable { .. }));

    // A workspace that the adapter did not read from a folder.
    let memory = OpenWorkspace::new(
        "memory".to_owned(),
        leyline_core::Workspace::open(dir.path(), &leyline_core::Limits::default()).unwrap(),
    );
    assert_eq!(
        memory.note_writing().refusal,
        Some(WriteRefusal::NotFromFolder)
    );
    assert!(!memory.document(NOTE.to_owned()).unwrap().editable);
}

/// What the shell does: moves the file to a Trash folder with a rename.
fn shell_moves(location: &str, trash: &Path) -> String {
    fs::create_dir_all(trash).unwrap();
    let target = trash.join(Path::new(location).file_name().unwrap());
    fs::rename(location, &target).unwrap();
    target.display().to_string()
}

#[test]
fn moving_to_the_trash_and_git() {
    let (dir, workspace) = example_copy();
    let trash = tempfile::tempdir().unwrap();
    fs::create_dir(dir.path().join(".git")).unwrap();
    let workspace_git = open(dir.path());
    assert!(workspace_git.note_writing().git_working_tree);
    assert_eq!(workspace_git.note_writing().git_operation, None);
    let version = workspace.document(NOTE.to_owned()).unwrap().version;

    // A merge in progress: nothing moves, and the writing state says why.
    fs::write(dir.path().join(".git/MERGE_HEAD"), "0123\n").unwrap();
    assert_eq!(
        workspace_git.note_writing().git_operation,
        Some(GitOperationKind::Merge)
    );
    assert!(matches!(
        workspace_git.check_for_trash(NOTE.to_owned(), version.clone()),
        Err(NoteWriteError::GitOperation {
            operation: GitOperationKind::Merge
        })
    ));
    assert!(matches!(
        workspace_git.save_note(
            NOTE.to_owned(),
            "x".to_owned(),
            Some(version.clone()),
            false
        ),
        Err(NoteWriteError::GitOperation { .. })
    ));
    fs::remove_file(dir.path().join(".git/MERGE_HEAD")).unwrap();

    let target = workspace_git
        .check_for_trash(NOTE.to_owned(), version.clone())
        .unwrap();
    assert_eq!(target.path(), NOTE);
    let trashed = shell_moves(&target.location(), trash.path());
    let after = workspace_git.after_trash(Arc::clone(&target)).unwrap();
    // A target is used once.
    assert!(matches!(
        workspace_git.after_trash(target),
        Err(NoteWriteError::Other { .. })
    ));
    assert!(after.document(NOTE.to_owned()).is_none());
    assert!(after.note_writing().git_working_tree);
    assert!(!dir.path().join(NOTE).exists());
    assert!(Path::new(&trashed).exists(), "the note is in the Trash");
    let error = workspace.check_for_trash(NOTE.to_owned(), version).err();
    assert!(matches!(
        error,
        Some(NoteWriteError::Conflict {
            kind: ConflictKind::Removed,
            ..
        })
    ));
}

#[test]
fn a_change_before_the_move_is_put_back() {
    let (dir, workspace) = example_copy();
    let trash = tempfile::tempdir().unwrap();
    let version = workspace.document(NOTE.to_owned()).unwrap().version;
    let target = workspace.check_for_trash(NOTE.to_owned(), version).unwrap();
    fs::write(dir.path().join(NOTE), "# Backups\n\nTheirs.\n").unwrap();
    shell_moves(&target.location(), trash.path());
    let error = workspace.after_trash(target).err();
    assert!(
        matches!(
            error,
            Some(NoteWriteError::Conflict {
                kind: ConflictKind::Changed,
                ..
            })
        ),
        "{error:?}"
    );
    assert_eq!(
        fs::read_to_string(dir.path().join(NOTE)).unwrap(),
        "# Backups\n\nTheirs.\n"
    );
}

#[test]
fn conflict_markers_and_copies() {
    let (dir, _workspace) = example_copy();
    fs::create_dir(dir.path().join(".git")).unwrap();
    fs::write(
        dir.path()
            .join("spaces/lab/notes/backups.sync-conflict-20261202-101530-ABCDEF7.md"),
        "# Theirs\n",
    )
    .unwrap();
    let workspace = open(dir.path());
    let note = workspace.document(NOTE.to_owned()).unwrap();
    assert_eq!(
        note.conflict_copies,
        vec!["spaces/lab/notes/backups.sync-conflict-20261202-101530-ABCDEF7.md".to_owned()]
    );
    assert!(
        workspace
            .document(
                "spaces/lab/notes/backups.sync-conflict-20261202-101530-ABCDEF7.md".to_owned()
            )
            .is_none()
    );
    let error = workspace
        .save_note(
            NOTE.to_owned(),
            "<<<<<<< a\nx\n=======\ny\n>>>>>>> b\n".to_owned(),
            Some(note.version),
            false,
        )
        .unwrap_err();
    assert_eq!(
        error,
        NoteWriteError::ConflictMarkers {
            line: 1,
            on_disk: false
        }
    );
}

#[test]
fn drafts_stay_outside_the_workspace() {
    let (dir, workspace) = example_copy();
    let local = tempfile::tempdir().unwrap();
    let folder = open_drafts(local.path().join("Drafts").display().to_string()).unwrap();
    let drafts = workspace.drafts(Arc::clone(&folder)).unwrap();
    let version = workspace.document(NOTE.to_owned()).unwrap().version;
    drafts
        .save(NOTE.to_owned(), Some(version.clone()), "unsaved".to_owned())
        .unwrap();
    let draft = drafts.load(NOTE.to_owned()).unwrap();
    assert_eq!(draft.base_version, Some(version));
    assert_eq!(draft.text, "unsaved");
    // The same workspace opened again, as after a crash, finds it.
    let again = open(dir.path()).drafts(Arc::clone(&folder)).unwrap();
    assert_eq!(again.list(), vec![draft]);
    // Never in the workspace.
    assert!(
        !fs::read_to_string(dir.path().join(NOTE))
            .unwrap()
            .contains("unsaved")
    );
    again.remove(NOTE.to_owned()).unwrap();
    assert_eq!(drafts.load(NOTE.to_owned()), None);
    assert!(matches!(
        drafts.save(NOTE.to_owned(), Some("sha256:x".to_owned()), "x".to_owned()),
        Err(DraftFailure::BadVersion)
    ));

    // A drafts folder inside the workspace is refused.
    let inside = open_drafts(dir.path().join("spaces/.drafts").display().to_string()).unwrap();
    assert!(matches!(
        workspace.drafts(inside),
        Err(DraftFailure::InsideWorkspace)
    ));
}

#[test]
fn a_renamed_folder_is_still_written() {
    let (dir, workspace) = example_copy();
    let moved = dir.path().with_extension("moved");
    fs::rename(dir.path(), &moved).unwrap();
    let note = workspace.document(NOTE.to_owned()).unwrap();
    let saved = workspace.save_note(
        NOTE.to_owned(),
        "moved\n".to_owned(),
        Some(note.version),
        false,
    );
    let result = fs::read_to_string(moved.join(NOTE));
    fs::rename(&moved, dir.path()).unwrap();
    saved.unwrap();
    assert_eq!(result.unwrap(), "moved\n");
}

#[test]
fn a_read_only_note_is_refused_with_its_own_reason() {
    use std::os::unix::fs::PermissionsExt;
    let (dir, workspace) = example_copy();
    let full = dir.path().join(NOTE);
    fs::set_permissions(&full, fs::Permissions::from_mode(0o444)).unwrap();
    let note = workspace.document(NOTE.to_owned()).unwrap();
    let error = workspace
        .save_note(NOTE.to_owned(), "x".to_owned(), Some(note.version), false)
        .unwrap_err();
    fs::set_permissions(&full, fs::Permissions::from_mode(0o644)).unwrap();
    assert_eq!(
        error,
        NoteWriteError::Unsafe {
            kind: UnsafeKind::ReadOnlyFile
        }
    );
    let error = workspace
        .save_note(
            "spaces/lab/notes/hash.md".to_owned(),
            format!("root:{}6{}salt{}{}\n", "$", "$", "$", "EXAMPLE".repeat(4)),
            None,
            false,
        )
        .unwrap_err();
    assert!(matches!(
        &error,
        NoteWriteError::SuspectedSecrets { found } if found[0].kind == SecretKind::PasswordHash
    ));
}

#[test]
fn a_repository_above_the_workspace_is_named_as_such() {
    let outer = tempfile::tempdir().unwrap();
    fs::create_dir(outer.path().join(".git")).unwrap();
    let inside = outer.path().join("shared/workspace");
    copy(&example_path(), &inside);
    let writing = open(&inside).note_writing();
    assert!(writing.git_working_tree);
    assert!(writing.git_repository_above);
    let (dir, _) = example_copy();
    fs::create_dir(dir.path().join(".git")).unwrap();
    let writing = open(dir.path()).note_writing();
    assert!(writing.git_working_tree);
    assert!(!writing.git_repository_above);
}

#[test]
fn a_similar_folder_name_is_named_as_a_folder() {
    let (_dir, workspace) = example_copy();
    let error = workspace
        .save_note(
            "spaces/lab/notes/WIFI/new.md".to_owned(),
            "x".to_owned(),
            None,
            false,
        )
        .unwrap_err();
    assert!(
        matches!(
            error,
            NoteWriteError::Conflict {
                kind: ConflictKind::SimilarName,
                other_is_folder: true,
                ..
            }
        ),
        "{error:?}"
    );
}
