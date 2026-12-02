//! Writing in a git working tree while git is in the middle of something:
//! a merge, rebase, cherry-pick or revert in progress refuses every write,
//! and so do conflict markers in a note. Reading is not affected.

use std::fs;
use std::path::Path;

use leyline_core::{
    Base, FolderSource, GitOperation, Limits, NoteChange, SecretCheck, Version, Workspace,
    WriteError,
};
use tempfile::TempDir;

const WORKSPACE: &str =
    "schema: leyline/v0\nkind: workspace\nid: ffffffff-0000-4000-8000-000000000021\nname: Git\n";
const SPACE: &str =
    "schema: leyline/v0\nkind: space\nid: ffffffff-0000-4000-8000-000000000022\nname: Lab\n";
const NOTE: &str = "spaces/lab/notes/backups.md";
const TEXT: &str = "# Backups\n\nNightly at 02:00.\n";
const MARKERS: &str = "# Backups\n<<<<<<< HEAD\nNightly.\n=======\nHourly.\n>>>>>>> other\n";

fn put(root: &Path, path: &str, bytes: &[u8]) {
    let full = root.join(path);
    fs::create_dir_all(full.parent().expect("parent")).expect("mkdir");
    fs::write(full, bytes).expect("write");
}

fn workspace_in(root: &Path) {
    put(root, "leyline.yml", WORKSPACE.as_bytes());
    put(root, "spaces/lab/space.yml", SPACE.as_bytes());
    put(root, NOTE, TEXT.as_bytes());
}

fn git_workspace() -> TempDir {
    let dir = tempfile::tempdir().expect("temp dir");
    workspace_in(dir.path());
    put(dir.path(), ".git/HEAD", b"ref: refs/heads/main\n");
    dir
}

fn open(root: &Path) -> (FolderSource, Workspace) {
    let folder = FolderSource::open(root).expect("open");
    let workspace = Workspace::read(&folder, &Limits::default());
    (folder, workspace)
}

fn change(text: &str, base: Base) -> NoteChange<'_> {
    NoteChange {
        path: NOTE,
        text,
        base,
        secrets: SecretCheck::Look,
    }
}

/// Saves, creates and deletes, each on a fresh read.
fn every_write(root: &Path) -> [Result<(), WriteError>; 3] {
    let limits = Limits::default();
    let (folder, workspace) = open(root);
    let version = workspace.document(NOTE).map(|d| d.version);
    let save = version.map_or(Ok(()), |v| {
        workspace
            .save_note(
                &folder,
                &change("# Backups\n\nNew.\n", Base::Read(v)),
                &limits,
            )
            .map(|_| ())
    });
    let create = workspace
        .save_note(
            &folder,
            &NoteChange {
                path: "spaces/lab/notes/new.md",
                text: "# New\n",
                base: Base::New,
                secrets: SecretCheck::Look,
            },
            &limits,
        )
        .map(|_| ());
    let (folder, workspace) = open(root);
    let delete = workspace.document(NOTE).map_or(Ok(()), |d| {
        workspace
            .delete_note(&folder, NOTE, d.version, &limits)
            .map(|_| ())
    });
    [save, create, delete]
}

#[test]
fn each_operation_in_progress_refuses_every_write() {
    for (name, folder, operation) in [
        ("MERGE_HEAD", false, GitOperation::Merge),
        ("rebase-merge", true, GitOperation::Rebase),
        ("rebase-apply", true, GitOperation::Rebase),
        ("CHERRY_PICK_HEAD", false, GitOperation::CherryPick),
        ("REVERT_HEAD", false, GitOperation::Revert),
    ] {
        let dir = git_workspace();
        if folder {
            fs::create_dir_all(dir.path().join(".git").join(name)).expect("mkdir");
        } else {
            put(dir.path(), &format!(".git/{name}"), b"0123456789abcdef\n");
        }
        for result in every_write(dir.path()) {
            assert!(
                matches!(result, Err(WriteError::GitOperation(op)) if op == operation),
                "{name}: {result:?}"
            );
        }
        // Nothing changed, and reading works as usual.
        assert_eq!(
            fs::read_to_string(dir.path().join(NOTE)).expect("note"),
            TEXT
        );
        assert!(!dir.path().join("spaces/lab/notes/new.md").exists());
        let (_folder, workspace) = open(dir.path());
        assert!(workspace.document(NOTE).is_some());
        assert_eq!(workspace.search("Nightly", 10).matches.len(), 1);
    }
}

#[test]
fn writing_works_again_after_the_operation() {
    let dir = git_workspace();
    put(dir.path(), ".git/MERGE_HEAD", b"0123\n");
    let (folder, workspace) = open(dir.path());
    let version = workspace.document(NOTE).expect("note").version;
    assert!(matches!(
        workspace.save_note(
            &folder,
            &change("x\n", Base::Read(version)),
            &Limits::default()
        ),
        Err(WriteError::GitOperation(GitOperation::Merge))
    ));
    // The state is read for each write, not when the workspace was read.
    fs::remove_file(dir.path().join(".git/MERGE_HEAD")).expect("rm");
    workspace
        .save_note(
            &folder,
            &change("x\n", Base::Read(version)),
            &Limits::default(),
        )
        .expect("saved after the merge");
}

#[test]
fn a_repository_above_the_workspace_counts() {
    let dir = tempfile::tempdir().expect("temp dir");
    put(dir.path(), ".git/HEAD", b"ref: refs/heads/main\n");
    fs::create_dir_all(dir.path().join(".git/rebase-merge")).expect("mkdir");
    let root = dir.path().join("infra/workspace");
    workspace_in(&root);
    for result in every_write(&root) {
        assert!(
            matches!(result, Err(WriteError::GitOperation(GitOperation::Rebase))),
            "{result:?}"
        );
    }
}

#[test]
fn a_linked_worktree_reads_the_git_directory_it_names() {
    let dir = tempfile::tempdir().expect("temp dir");
    let gitdir = dir.path().join("repo.git/worktrees/notes");
    fs::create_dir_all(&gitdir).expect("mkdir");
    let root = dir.path().join("checkout");
    workspace_in(&root);
    // A relative path, as `git worktree add` can write it.
    put(&root, ".git", b"gitdir: ../repo.git/worktrees/notes\n");
    let (folder, workspace) = open(&root);
    let version = workspace.document(NOTE).expect("note").version;
    workspace
        .save_note(
            &folder,
            &change("# Backups\n\nOne.\n", Base::Read(version)),
            &Limits::default(),
        )
        .expect("no operation yet");
    fs::write(gitdir.join("CHERRY_PICK_HEAD"), "0123\n").expect("write");
    for result in every_write(&root) {
        assert!(
            matches!(
                result,
                Err(WriteError::GitOperation(GitOperation::CherryPick))
            ),
            "{result:?}"
        );
    }
    // An absolute path too.
    fs::remove_file(gitdir.join("CHERRY_PICK_HEAD")).expect("rm");
    fs::write(gitdir.join("REVERT_HEAD"), "0123\n").expect("write");
    put(
        &root,
        ".git",
        format!("gitdir: {}\n", gitdir.display()).as_bytes(),
    );
    assert!(matches!(
        every_write(&root)[1],
        Err(WriteError::GitOperation(GitOperation::Revert))
    ));
}

#[test]
fn a_broken_git_file_does_not_block_writing() {
    for content in [
        &b"gitdir: ../missing\n"[..],
        b"not a git file\n",
        b"gitdir:\n",
        b"\xff\xfe",
        &[b'x'; 10_000][..],
    ] {
        let dir = tempfile::tempdir().expect("temp dir");
        workspace_in(dir.path());
        put(dir.path(), ".git", content);
        let (folder, workspace) = open(dir.path());
        assert!(workspace.is_git_working_tree());
        let version = workspace.document(NOTE).expect("note").version;
        workspace
            .save_note(
                &folder,
                &change("ok\n", Base::Read(version)),
                &Limits::default(),
            )
            .expect("written");
    }
}

#[test]
fn a_link_named_git_or_merge_head_is_not_an_operation() {
    let dir = tempfile::tempdir().expect("temp dir");
    workspace_in(dir.path());
    let elsewhere = tempfile::tempdir().expect("temp dir");
    put(elsewhere.path(), "MERGE_HEAD", b"0123\n");
    std::os::unix::fs::symlink(elsewhere.path(), dir.path().join(".git")).expect("link");
    let (folder, workspace) = open(dir.path());
    let version = workspace.document(NOTE).expect("note").version;
    workspace
        .save_note(
            &folder,
            &change("ok\n", Base::Read(version)),
            &Limits::default(),
        )
        .expect("a link named .git is not a repository");
}

#[test]
fn conflict_markers_are_refused_in_a_git_working_tree() {
    let dir = git_workspace();
    let (folder, workspace) = open(dir.path());
    let version = workspace.document(NOTE).expect("note").version;
    // In the new text.
    let error = workspace
        .save_note(
            &folder,
            &change(MARKERS, Base::Read(version)),
            &Limits::default(),
        )
        .unwrap_err();
    assert!(
        matches!(
            error,
            WriteError::ConflictMarkers {
                line: 2,
                on_disk: false
            }
        ),
        "{error:?}"
    );
    // On disk: the note cannot be saved over, or deleted.
    put(dir.path(), NOTE, MARKERS.as_bytes());
    let (folder, workspace) = open(dir.path());
    let version = workspace.document(NOTE).expect("note").version;
    assert_eq!(version, Version::of(MARKERS.as_bytes()));
    let error = workspace
        .save_note(
            &folder,
            &change("# Backups\n\nResolved.\n", Base::Read(version)),
            &Limits::default(),
        )
        .unwrap_err();
    assert!(
        matches!(
            error,
            WriteError::ConflictMarkers {
                line: 2,
                on_disk: true
            }
        ),
        "{error:?}"
    );
    let error = workspace
        .delete_note(&folder, NOTE, version, &Limits::default())
        .unwrap_err();
    assert!(
        matches!(error, WriteError::ConflictMarkers { on_disk: true, .. }),
        "{error:?}"
    );
    assert_eq!(
        fs::read_to_string(dir.path().join(NOTE)).expect("note"),
        MARKERS
    );
    // Reading shows the note as it is.
    assert!(workspace.document(NOTE).is_some());
}

#[test]
fn conflict_markers_are_only_text_outside_git() {
    let dir = tempfile::tempdir().expect("temp dir");
    workspace_in(dir.path());
    let (folder, workspace) = open(dir.path());
    let version = workspace.document(NOTE).expect("note").version;
    workspace
        .save_note(
            &folder,
            &change(MARKERS, Base::Read(version)),
            &Limits::default(),
        )
        .expect("a folder workspace has no git conflicts");
}
