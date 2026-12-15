//! Making a new workspace (`create_workspace`, issue #70), in folders
//! built when the test runs.

use std::collections::BTreeMap;
use std::fs;
use std::path::Path;

use leyline_core::{
    ConflictKind, CreatedWorkspace, FolderSource, Limits, NewWorkspaceFolder, NotAnObject, Version,
    Workspace, WriteError, create_workspace,
};

const THEIRS: &str =
    "schema: leyline/v0\nkind: workspace\nid: dddddddd-0000-4000-8000-000000000001\nname: Theirs\n";

fn create(
    root: &Path,
    place: NewWorkspaceFolder<'_>,
    name: &str,
) -> Result<CreatedWorkspace, WriteError> {
    let folder = FolderSource::open(root).expect("open");
    create_workspace(&folder, place, name, &Limits::default())
}

/// Every file below `root` with its bytes, and every folder as `None`.
fn tree(root: &Path) -> BTreeMap<String, Option<Vec<u8>>> {
    let mut found = BTreeMap::new();
    let mut stack = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        for entry in fs::read_dir(&dir).expect("list") {
            let entry = entry.expect("entry");
            let rel = entry
                .path()
                .strip_prefix(root)
                .expect("inside")
                .to_string_lossy()
                .into_owned();
            if entry.file_type().expect("type").is_dir() {
                found.insert(rel, None);
                stack.push(entry.path());
            } else {
                found.insert(rel, Some(fs::read(entry.path()).expect("read")));
            }
        }
    }
    found
}

fn is_uuid_v4(text: &str) -> bool {
    let shape = text.len() == 36
        && text.char_indices().all(|(i, c)| {
            if [8, 13, 18, 23].contains(&i) {
                c == '-'
            } else {
                c.is_ascii_digit() || ('a'..='f').contains(&c)
            }
        });
    shape && text.as_bytes()[14] == b'4' && b"89ab".contains(&text.as_bytes()[19])
}

/// Reads the folder as a workspace and gives its id and name, after
/// checking that it has no errors.
fn read_back(root: &Path) -> (String, String) {
    let folder = FolderSource::open(root).expect("open");
    let workspace = Workspace::read(&folder, &Limits::default());
    let report = workspace.check();
    assert_eq!(report.errors(), 0, "{:?}", report.problems);
    let (id, name) = workspace.identity().expect("identity");
    (id.as_str().to_owned(), name.to_owned())
}

#[test]
fn a_new_workspace_in_an_empty_folder_gets_a_new_id_and_its_name() {
    let dir = tempfile::tempdir().expect("temp dir");
    let created = create(dir.path(), NewWorkspaceFolder::Here, "Home lab").expect("created");
    assert!(is_uuid_v4(created.id.as_str()), "{}", created.id.as_str());
    let text = fs::read_to_string(dir.path().join("leyline.yml")).expect("read");
    assert_eq!(
        text,
        format!(
            "schema: leyline/v0\nkind: workspace\nid: {}\nname: Home lab\n",
            created.id.as_str()
        )
    );
    assert_eq!(created.version, Version::of(text.as_bytes()));
    assert_eq!(
        read_back(dir.path()),
        (created.id.as_str().to_owned(), "Home lab".to_owned())
    );
    let names: Vec<String> = tree(dir.path()).into_keys().collect();
    assert_eq!(
        names,
        ["leyline.yml"],
        "only the workspace file, no temporary file"
    );
}

#[test]
fn each_new_workspace_gets_another_id() {
    let one = tempfile::tempdir().expect("temp dir");
    let two = tempfile::tempdir().expect("temp dir");
    let a = create(one.path(), NewWorkspaceFolder::Here, "Same").expect("created");
    let b = create(two.path(), NewWorkspaceFolder::Here, "Same").expect("created");
    assert_ne!(a.id, b.id);
}

#[test]
fn an_existing_workspace_file_is_never_overwritten() {
    let dir = tempfile::tempdir().expect("temp dir");
    fs::write(dir.path().join("leyline.yml"), THEIRS).expect("write");
    let before = tree(dir.path());
    let error = create(dir.path(), NewWorkspaceFolder::Here, "Mine").expect_err("refused");
    assert!(
        matches!(&error, WriteError::Conflict(c) if c.kind == ConflictKind::Exists
            && c.current == Some(Version::of(THEIRS.as_bytes()))),
        "{error:?}"
    );
    assert_eq!(tree(dir.path()), before);
}

#[test]
fn a_workspace_file_differing_only_in_case_is_refused() {
    let dir = tempfile::tempdir().expect("temp dir");
    // On a file system that ignores case, this is the same file; on one
    // that does not, a second name that copies would merge.
    fs::write(dir.path().join("Leyline.yml"), THEIRS).expect("write");
    let before = tree(dir.path());
    let error = create(dir.path(), NewWorkspaceFolder::Here, "Mine").expect_err("refused");
    assert!(
        matches!(&error, WriteError::Conflict(c)
            if matches!(c.kind, ConflictKind::Exists | ConflictKind::SimilarName)),
        "{error:?}"
    );
    assert_eq!(tree(dir.path()), before);
}

#[test]
fn a_folder_with_other_files_gets_only_the_workspace_file() {
    let dir = tempfile::tempdir().expect("temp dir");
    fs::write(dir.path().join("README.md"), "# Notes\n").expect("write");
    fs::create_dir_all(dir.path().join("scripts")).expect("mkdir");
    fs::write(dir.path().join("scripts/run.sh"), "#!/bin/sh\n").expect("write");
    let mut expected = tree(dir.path());
    let created = create(dir.path(), NewWorkspaceFolder::Here, "Docs").expect("created");
    let text = fs::read(dir.path().join("leyline.yml")).expect("read");
    assert_eq!(created.version, Version::of(&text));
    expected.insert("leyline.yml".to_owned(), Some(text));
    assert_eq!(tree(dir.path()), expected);
}

#[test]
fn a_new_folder_is_made_for_the_workspace() {
    let dir = tempfile::tempdir().expect("temp dir");
    let created = create(dir.path(), NewWorkspaceFolder::New("Lab"), "Lab").expect("created");
    let (id, name) = read_back(&dir.path().join("Lab"));
    assert_eq!((id.as_str(), name.as_str()), (created.id.as_str(), "Lab"));
    let names: Vec<String> = tree(dir.path()).into_keys().collect();
    assert_eq!(names, ["Lab", "Lab/leyline.yml"]);
}

#[test]
fn a_new_folder_that_is_there_already_is_refused() {
    let dir = tempfile::tempdir().expect("temp dir");
    fs::create_dir(dir.path().join("Lab")).expect("mkdir");
    fs::write(dir.path().join("Lab/README.md"), "x\n").expect("write");
    let before = tree(dir.path());
    let error = create(dir.path(), NewWorkspaceFolder::New("Lab"), "Lab").expect_err("refused");
    assert!(
        matches!(&error, WriteError::Conflict(c) if c.kind == ConflictKind::Exists),
        "{error:?}"
    );
    assert_eq!(tree(dir.path()), before);
}

#[test]
fn a_new_folder_name_that_new_names_may_not_have_is_refused() {
    let dir = tempfile::tempdir().expect("temp dir");
    for bad in [".hidden", "a:b", "CON", "ends. "] {
        let error = create(dir.path(), NewWorkspaceFolder::New(bad), "Lab").expect_err(bad);
        assert!(
            matches!(error, WriteError::NotAnObject(NotAnObject::BadName)),
            "{bad}: {error:?}"
        );
    }
    for bad in ["..", "a/b", ""] {
        let error = create(dir.path(), NewWorkspaceFolder::New(bad), "Lab").expect_err(bad);
        assert!(
            matches!(
                error,
                WriteError::NotAnObject(NotAnObject::BadPath | NotAnObject::BadName)
            ),
            "{bad:?}: {error:?}"
        );
    }
    assert!(tree(dir.path()).is_empty());
}

#[test]
fn an_empty_name_is_refused_and_writes_nothing() {
    let dir = tempfile::tempdir().expect("temp dir");
    let error = create(dir.path(), NewWorkspaceFolder::New("Lab"), "").expect_err("refused");
    assert!(matches!(error, WriteError::Invalid(_)), "{error:?}");
    assert!(tree(dir.path()).is_empty(), "no folder is made");
}

#[test]
fn a_name_that_yaml_would_read_otherwise_is_kept_as_text() {
    for name in [
        "yes",
        "2026-12-10",
        "123",
        "a: b # c",
        "'quoted'",
        "Zespół sieci",
    ] {
        let dir = tempfile::tempdir().expect("temp dir");
        create(dir.path(), NewWorkspaceFolder::Here, name).expect(name);
        assert_eq!(read_back(dir.path()).1, name);
    }
}

#[test]
fn a_rename_changes_only_the_name_and_keeps_the_rest_of_the_file() {
    let dir = tempfile::tempdir().expect("temp dir");
    let text = "schema: leyline/v0\nkind: workspace\n# Kept by hand.\nid: dddddddd-0000-4000-8000-000000000002\nname: Old  # the first name\n";
    fs::write(dir.path().join("leyline.yml"), text).expect("write");
    fs::write(dir.path().join("README.txt"), "Other.\n").expect("write");
    let folder = FolderSource::open(dir.path()).expect("open");
    let workspace = Workspace::read(&folder, &Limits::default());
    let base = workspace.document("leyline.yml").expect("file").version;
    let version = workspace
        .rename_workspace(&folder, "New name", base, &Limits::default())
        .expect("renamed");
    let now = fs::read_to_string(dir.path().join("leyline.yml")).expect("read");
    assert_eq!(
        now,
        text.replace(
            "name: Old  # the first name",
            "name: New name  # the first name"
        )
    );
    assert_eq!(version, Version::of(now.as_bytes()));
    let again = Workspace::read(&folder, &Limits::default());
    let file = again.document("leyline.yml").and_then(|d| d.object_file());
    assert_eq!(file.and_then(|f| f.name()), Some("New name"));
    assert!(dir.path().join("README.txt").is_file());

    // The old version is a conflict, and an empty name is refused; the
    // file stays as it is.
    let stale = again.rename_workspace(&folder, "Other", base, &Limits::default());
    assert!(
        matches!(&stale, Err(WriteError::Conflict(c)) if c.kind == ConflictKind::Changed),
        "{stale:?}"
    );
    let empty = again.rename_workspace(&folder, "", version, &Limits::default());
    assert!(matches!(empty, Err(WriteError::Invalid(_))), "{empty:?}");
    assert_eq!(
        fs::read_to_string(dir.path().join("leyline.yml")).expect("read"),
        now
    );
}

#[test]
fn a_new_leyline_file_holds_only_its_workspace_file_and_is_never_overwritten() {
    let dir = tempfile::tempdir().expect("temp dir");
    let folder = FolderSource::open(dir.path()).expect("open");
    let created =
        leyline_core::create_file_workspace(&folder, "Lab.leyline", "Lab", &Limits::default())
            .expect("created");
    let file = leyline_core::SingleFile::open(&dir.path().join("Lab.leyline"), &Limits::default())
        .expect("opens");
    assert_eq!(file.source().file_paths(), ["leyline.yml"]);
    let workspace = file.workspace(&Limits::default());
    let read = workspace.document("leyline.yml").expect("file");
    assert_eq!(read.version, created.version);
    assert_eq!(read.object_file().and_then(|f| f.name()), Some("Lab"));
    assert!(file.can_write(&Limits::default()).is_ok());

    let before = fs::read(dir.path().join("Lab.leyline")).expect("read");
    let again =
        leyline_core::create_file_workspace(&folder, "Lab.leyline", "Other", &Limits::default());
    assert!(
        matches!(&again, Err(WriteError::Conflict(c)) if c.kind == ConflictKind::Exists),
        "{again:?}"
    );
    assert_eq!(
        fs::read(dir.path().join("Lab.leyline")).expect("read"),
        before
    );
    for bad in ["Lab", ".leyline", "a/b.leyline", "../x.leyline"] {
        assert!(
            matches!(
                leyline_core::create_file_workspace(&folder, bad, "X", &Limits::default()),
                Err(WriteError::NotAnObject(NotAnObject::BadName))
            ),
            "{bad}"
        );
    }
}
