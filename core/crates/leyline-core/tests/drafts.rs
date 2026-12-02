//! Drafts: unsaved text kept on this computer only, outside the workspace,
//! per workspace and note, and never written to the workspace.

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

use leyline_core::{
    DraftError, Drafts, FolderSource, Limits, MAX_DRAFT_TEXT, Version, Workspace, WorkspaceDrafts,
};
use tempfile::TempDir;

const WORKSPACE: &str =
    "schema: leyline/v0\nkind: workspace\nid: ffffffff-0000-4000-8000-000000000031\nname: Drafts\n";
const SPACE: &str =
    "schema: leyline/v0\nkind: space\nid: ffffffff-0000-4000-8000-000000000032\nname: Lab\n";
const NOTE: &str = "spaces/lab/notes/backups.md";
const TEXT: &str = "# Backups\n\nNightly at 02:00.\n";
const ID: Option<&str> = Some("ffffffff-0000-4000-8000-000000000031");

fn put(root: &Path, path: &str, bytes: &[u8]) {
    let full = root.join(path);
    fs::create_dir_all(full.parent().expect("parent")).expect("mkdir");
    fs::write(full, bytes).expect("write");
}

/// A workspace and a drafts folder next to it.
fn setup() -> (TempDir, PathBuf, PathBuf) {
    let dir = tempfile::tempdir().expect("temp dir");
    let root = dir.path().join("workspace");
    put(&root, "leyline.yml", WORKSPACE.as_bytes());
    put(&root, "spaces/lab/space.yml", SPACE.as_bytes());
    put(&root, NOTE, TEXT.as_bytes());
    let drafts = dir.path().join("Library/Leyline/Drafts");
    (dir, root, drafts)
}

fn drafts_for(drafts: &Path, root: &Path) -> WorkspaceDrafts {
    let folder = FolderSource::open(root).expect("open");
    Drafts::open(drafts)
        .expect("drafts")
        .for_workspace(&folder, root, ID)
        .expect("for the workspace")
}

/// Every file under `root`, relative to it.
fn files(root: &Path) -> Vec<String> {
    let mut found = Vec::new();
    let mut stack = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        for entry in fs::read_dir(&dir).expect("list") {
            let entry = entry.expect("entry");
            if entry.file_type().expect("type").is_dir() {
                stack.push(entry.path());
            } else {
                found.push(
                    entry
                        .path()
                        .strip_prefix(root)
                        .expect("inside")
                        .display()
                        .to_string(),
                );
            }
        }
    }
    found.sort();
    found
}

#[test]
fn a_draft_is_kept_loaded_and_removed() {
    let (_dir, root, drafts_dir) = setup();
    let before = files(&root);
    let drafts = drafts_for(&drafts_dir, &root);
    let base = Version::of(TEXT.as_bytes());
    drafts
        .save(NOTE, Some(base), "# Backups\n\nUnsaved.\n")
        .expect("kept");
    drafts
        .save(NOTE, Some(base), "# Backups\n\nUnsaved, later.\n")
        .expect("kept again");
    let draft = drafts.load(NOTE).expect("loaded");
    assert_eq!(draft.note, NOTE);
    assert_eq!(draft.base, Some(base));
    assert_eq!(draft.text, "# Backups\n\nUnsaved, later.\n");
    assert!(draft.saved > 0);
    assert_eq!(drafts.list(), vec![draft]);
    // The workspace never sees a draft.
    assert_eq!(files(&root), before);
    assert_eq!(fs::read_to_string(root.join(NOTE)).expect("note"), TEXT);
    // A workspace read again has the note as it was.
    let folder = FolderSource::open(&root).expect("open");
    let workspace = Workspace::read(&folder, &Limits::default());
    assert_eq!(workspace.check().problems, vec![]);

    drafts.remove(NOTE).expect("removed");
    assert_eq!(drafts.load(NOTE), None);
    assert_eq!(drafts.list(), vec![]);
    // The workspace's folder of drafts goes too, when it is empty.
    assert!(!drafts_dir.join(drafts.key()).exists());
    drafts.remove(NOTE).expect("removing nothing is fine");
}

#[test]
fn drafts_are_private() {
    let (_dir, root, drafts_dir) = setup();
    let drafts = drafts_for(&drafts_dir, &root);
    drafts.save(NOTE, None, "text").expect("kept");
    let mode = |p: &Path| fs::metadata(p).expect("meta").permissions().mode() & 0o777;
    assert_eq!(mode(&drafts_dir), 0o700);
    let folder = drafts_dir.join(drafts.key());
    assert_eq!(mode(&folder), 0o700);
    let file = fs::read_dir(&folder)
        .expect("list")
        .next()
        .expect("one file")
        .expect("entry")
        .path();
    assert_eq!(mode(&file), 0o600);
    // No temporary file is left.
    assert_eq!(fs::read_dir(&folder).expect("list").count(), 1);
}

#[test]
fn a_drafts_folder_inside_the_workspace_is_refused() {
    let (_dir, root, _drafts) = setup();
    let folder = FolderSource::open(&root).expect("open");
    for inside in [
        root.clone(),
        root.join("spaces/lab/notes/.drafts"),
        root.join(".leyline-drafts"),
    ] {
        let error = Drafts::open(&inside)
            .expect("open")
            .for_workspace(&folder, &root, ID)
            .unwrap_err();
        assert!(
            matches!(error, DraftError::InsideWorkspace),
            "{inside:?}: {error:?}"
        );
    }
    // Also when the workspace is reached through a link.
    let link = root.parent().expect("parent").join("link");
    std::os::unix::fs::symlink(&root, &link).expect("link");
    let error = Drafts::open(&link.join("drafts"))
        .expect("open")
        .for_workspace(&folder, &root, ID)
        .unwrap_err();
    assert!(matches!(error, DraftError::InsideWorkspace), "{error:?}");
}

#[test]
fn workspaces_and_notes_are_kept_apart() {
    let (dir, root, drafts_dir) = setup();
    let other_root = dir.path().join("other");
    fs::create_dir_all(&other_root).expect("mkdir");
    let a = drafts_for(&drafts_dir, &root);
    let b = drafts_for(&drafts_dir, &other_root);
    assert_ne!(a.key(), b.key());
    // The same folder with another id, as a copy that was replaced, is
    // another workspace.
    let folder = FolderSource::open(&root).expect("open");
    let c = Drafts::open(&drafts_dir)
        .expect("drafts")
        .for_workspace(&folder, &root, Some("ffffffff-0000-4000-8000-0000000000ff"))
        .expect("for");
    assert_ne!(a.key(), c.key());
    a.save(NOTE, None, "a").expect("a");
    a.save("spaces/lab/notes/other.md", None, "a2").expect("a2");
    b.save(NOTE, None, "b").expect("b");
    assert_eq!(a.load(NOTE).expect("a").text, "a");
    assert_eq!(b.load(NOTE).expect("b").text, "b");
    assert_eq!(c.load(NOTE), None);
    assert_eq!(a.list().len(), 2);
    a.remove(NOTE).expect("remove");
    assert_eq!(b.load(NOTE).expect("b").text, "b");
    assert_eq!(a.list().len(), 1);
}

#[test]
fn hostile_draft_files_are_skipped() {
    let (_dir, root, drafts_dir) = setup();
    let drafts = drafts_for(&drafts_dir, &root);
    drafts.save(NOTE, None, "real").expect("kept");
    let folder = drafts_dir.join(drafts.key());
    let real = fs::read_dir(&folder)
        .expect("list")
        .next()
        .expect("file")
        .expect("entry")
        .path();
    let name = real.file_name().expect("name").to_owned();
    // A draft that names another note than its file name says.
    let stored = fs::read_to_string(&real).expect("read");
    fs::write(
        folder.join("0000.json"),
        stored.replace(NOTE, "spaces/lab/notes/x.md"),
    )
    .expect("write");
    // Damaged JSON, another format, a bad version, a link and a hard link.
    fs::write(folder.join("1111.json"), "{not json").expect("write");
    fs::write(
        folder.join("2222.json"),
        stored.replace("leyline.draft/1", "leyline.draft/9"),
    )
    .expect("write");
    let secret = tempfile::NamedTempFile::new().expect("temp");
    std::os::unix::fs::symlink(secret.path(), folder.join("3333.json")).expect("link");
    fs::hard_link(&real, folder.join("4444.json")).expect("hard link");
    let list = drafts.list();
    assert!(
        list.is_empty(),
        "a hard link makes the real one unread too: {list:?}"
    );
    fs::remove_file(folder.join("4444.json")).expect("rm");
    assert_eq!(drafts.list().len(), 1);
    assert_eq!(drafts.load(NOTE).expect("real").text, "real");

    // The real draft replaced with a link to another file is not followed.
    fs::remove_file(&real).expect("rm");
    std::os::unix::fs::symlink(folder.join("0000.json"), folder.join(&name)).expect("link");
    assert_eq!(drafts.load(NOTE), None);
    // Saving over a link replaces the link, never writes through it.
    drafts.save(NOTE, None, "again").expect("kept");
    assert_eq!(drafts.load(NOTE).expect("again").text, "again");
    assert!(
        fs::read_to_string(folder.join("0000.json"))
            .expect("other")
            .contains("spaces/lab/notes/x.md")
    );
}

#[test]
fn a_linked_workspace_folder_of_drafts_is_not_followed() {
    let (_dir, root, drafts_dir) = setup();
    let drafts = drafts_for(&drafts_dir, &root);
    // Something put a link where the workspace's drafts folder goes.
    let elsewhere = tempfile::tempdir().expect("temp");
    std::os::unix::fs::symlink(elsewhere.path(), drafts_dir.join(drafts.key())).expect("link");
    assert!(drafts.save(NOTE, None, "text").is_err());
    assert_eq!(fs::read_dir(elsewhere.path()).expect("list").count(), 0);
    assert_eq!(drafts.load(NOTE), None);
    assert_eq!(drafts.list(), vec![]);
}

#[test]
fn sizes_and_paths() {
    let (_dir, root, drafts_dir) = setup();
    let drafts = drafts_for(&drafts_dir, &root);
    let large = "x".repeat(MAX_DRAFT_TEXT + 1);
    assert!(matches!(
        drafts.save(NOTE, None, &large),
        Err(DraftError::TooLarge)
    ));
    // The largest text, with characters that JSON escapes, is kept.
    let escaped = "\u{1}".repeat(MAX_DRAFT_TEXT);
    drafts.save(NOTE, None, &escaped).expect("kept");
    assert_eq!(drafts.load(NOTE).expect("loaded").text, escaped);
    for bad in ["", "a\0b"] {
        assert!(matches!(
            drafts.save(bad, None, "x"),
            Err(DraftError::BadNote)
        ));
    }
    assert!(matches!(
        drafts.save(&"a".repeat(5000), None, "x"),
        Err(DraftError::BadNote)
    ));
    // Unicode text and paths are kept exactly.
    let path = "spaces/lab/notes/Zażółć gęślą jaźń.md";
    drafts.save(path, None, "żółw\r\n\u{feff}").expect("kept");
    assert_eq!(drafts.load(path).expect("loaded").text, "żółw\r\n\u{feff}");
}
