//! Writing notes: every rule of `Workspace::save_note` and
//! `Workspace::delete_note`, on folders built when the test runs. Races
//! between the check and the change are in `src/write/tests.rs`, where hooks
//! can change the disk between the steps of a write.

use std::fs;
use std::io;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::sync::{Arc, Barrier};

use leyline_core::{
    Base, ConflictKind, Entry, FolderSource, GitRepository, Limits, NotANote, NotWritable,
    NoteChange, ReadError, ReadOnly, SecretCheck, SecretKind, Source, Unsafe, Version, Workspace,
    WriteError,
};
use tempfile::TempDir;

const WORKSPACE: &str = "schema: leyline/v0\nkind: workspace\nid: ffffffff-0000-4000-8000-000000000001\nname: Writing\n";
const SPACE: &str =
    "schema: leyline/v0\nkind: space\nid: ffffffff-0000-4000-8000-000000000002\nname: Lab\n";
const NOTE: &str = "spaces/lab/notes/backups.md";
const TEXT: &str = "# Backups\n\nNightly at 02:00.\n";

fn put(root: &Path, path: &str, bytes: &[u8]) {
    let full = root.join(path);
    fs::create_dir_all(full.parent().expect("parent")).expect("mkdir");
    fs::write(full, bytes).expect("write");
}

/// A workspace with the space `lab` and one note.
fn workspace_dir() -> TempDir {
    let dir = tempfile::tempdir().expect("temp dir");
    put(dir.path(), "leyline.yml", WORKSPACE.as_bytes());
    put(dir.path(), "spaces/lab/space.yml", SPACE.as_bytes());
    put(dir.path(), NOTE, TEXT.as_bytes());
    dir
}

fn open(root: &Path) -> (FolderSource, Workspace) {
    let folder = FolderSource::open(root).expect("open");
    let workspace = Workspace::read(&folder, &Limits::default());
    (folder, workspace)
}

fn edit<'a>(path: &'a str, text: &'a str, base: Version) -> NoteChange<'a> {
    NoteChange {
        path,
        text,
        base: Base::Read(base),
        secrets: SecretCheck::Look,
    }
}

fn new<'a>(path: &'a str, text: &'a str) -> NoteChange<'a> {
    NoteChange {
        path,
        text,
        base: Base::New,
        secrets: SecretCheck::Look,
    }
}

fn version_of(workspace: &Workspace, path: &str) -> Version {
    workspace.document(path).expect("document").version
}

fn save(root: &Path, change: &NoteChange<'_>) -> Result<Version, WriteError> {
    let (folder, workspace) = open(root);
    workspace
        .save_note(&folder, change, &Limits::default())
        .map(|saved| saved.version)
}

/// Temporary files left anywhere in the workspace.
fn leftovers(root: &Path) -> Vec<String> {
    let mut found = Vec::new();
    let mut stack = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        for entry in fs::read_dir(&dir).expect("list") {
            let entry = entry.expect("entry");
            let name = entry.file_name().to_string_lossy().into_owned();
            if name.starts_with(".leyline-") {
                found.push(entry.path().display().to_string());
            }
            if entry.file_type().expect("type").is_dir() {
                stack.push(entry.path());
            }
        }
    }
    found
}

fn no_leftovers(root: &Path) {
    assert_eq!(leftovers(root), Vec::<String>::new());
}

fn conflict_kind(result: &Result<Version, WriteError>) -> Option<ConflictKind> {
    match result {
        Err(WriteError::Conflict(conflict)) => Some(conflict.kind),
        _ => None,
    }
}

#[test]
fn an_edit_replaces_the_note_and_the_workspace_shows_it() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let base = version_of(&workspace, NOTE);
    assert_eq!(base, Version::of(TEXT.as_bytes()));
    assert_eq!(workspace.writable(&folder), Ok(()));
    let text = "# Backups\n\nNightly at 03:00, to the tape library.\n";
    let saved = workspace
        .save_note(&folder, &edit(NOTE, text, base), &Limits::default())
        .expect("save");
    assert_eq!(saved.version, Version::of(text.as_bytes()));
    assert_eq!(
        fs::read_to_string(dir.path().join(NOTE)).expect("read"),
        text
    );
    // The workspace that comes back was read again.
    assert_eq!(version_of(&saved.workspace, NOTE), saved.version);
    assert_eq!(saved.workspace.search("tape", 10).matches.len(), 1);
    assert_eq!(workspace.search("tape", 10).matches.len(), 0);
    assert!(saved.workspace.check().passed());
    no_leftovers(dir.path());
    // The next edit names the new version; the old one is now stale.
    let again = saved
        .workspace
        .save_note(&folder, &edit(NOTE, "third", base), &Limits::default());
    assert!(
        matches!(again, Err(WriteError::Conflict(c)) if c.kind == ConflictKind::Changed && c.current == Some(saved.version))
    );
    saved
        .workspace
        .save_note(
            &folder,
            &edit(NOTE, "third", saved.version),
            &Limits::default(),
        )
        .expect("save with the new version");
}

#[test]
fn a_stale_version_is_a_conflict_and_nothing_is_overwritten() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let base = version_of(&workspace, NOTE);
    put(dir.path(), NOTE, b"# Backups\n\nChanged by someone else.\n");
    let result = workspace
        .save_note(&folder, &edit(NOTE, "mine", base), &Limits::default())
        .map(|s| s.version);
    match result {
        Err(WriteError::Conflict(conflict)) => {
            assert_eq!(conflict.kind, ConflictKind::Changed);
            assert_eq!(
                conflict.current,
                Some(Version::of(b"# Backups\n\nChanged by someone else.\n"))
            );
            assert_eq!(conflict.kept, None);
        }
        other => panic!("expected a conflict, got {other:?}"),
    }
    assert_eq!(
        fs::read_to_string(dir.path().join(NOTE)).expect("read"),
        "# Backups\n\nChanged by someone else.\n"
    );
    no_leftovers(dir.path());
}

#[test]
fn a_removed_note_or_folder_is_a_conflict() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let base = version_of(&workspace, NOTE);
    fs::remove_file(dir.path().join(NOTE)).expect("remove");
    let result = workspace
        .save_note(&folder, &edit(NOTE, "mine", base), &Limits::default())
        .map(|s| s.version);
    assert_eq!(conflict_kind(&result), Some(ConflictKind::Removed));
    assert!(!dir.path().join(NOTE).exists());

    fs::remove_dir_all(dir.path().join("spaces/lab/notes")).expect("remove");
    let result = workspace
        .save_note(&folder, &edit(NOTE, "mine", base), &Limits::default())
        .map(|s| s.version);
    assert_eq!(conflict_kind(&result), Some(ConflictKind::Removed));
    assert!(!dir.path().join("spaces/lab/notes").exists());
}

#[test]
fn a_new_note_never_replaces_a_file() {
    let dir = workspace_dir();
    let result = save(dir.path(), &new(NOTE, "mine"));
    match result {
        Err(WriteError::Conflict(conflict)) => {
            assert_eq!(conflict.kind, ConflictKind::Exists);
            assert_eq!(conflict.current, Some(Version::of(TEXT.as_bytes())));
        }
        other => panic!("expected a conflict, got {other:?}"),
    }
    assert_eq!(
        fs::read_to_string(dir.path().join(NOTE)).expect("read"),
        TEXT
    );
}

#[test]
fn a_new_note_makes_its_folders() {
    let dir = workspace_dir();
    fs::remove_dir_all(dir.path().join("spaces/lab/notes")).expect("remove");
    let path = "spaces/lab/notes/site a/racks/rack 1.md";
    let version = save(dir.path(), &new(path, "# Rack 1\n")).expect("save");
    assert_eq!(version, Version::of(b"# Rack 1\n"));
    let (_, workspace) = open(dir.path());
    assert_eq!(
        workspace.document(path).expect("document").title(),
        "Rack 1"
    );
    assert!(workspace.notes("lab").any(|d| d.path == path));
}

#[test]
fn a_failed_new_note_removes_the_folders_it_made() {
    let dir = workspace_dir();
    let path = "spaces/lab/notes/new folder/key.md";
    let result = save(dir.path(), &new(path, "password: c0rrect-h0rse"));
    assert!(matches!(result, Err(WriteError::SuspectedSecrets(_))));
    // The secret check comes first, so no folder was made.
    assert!(!dir.path().join("spaces/lab/notes/new folder").exists());

    let big = "x".repeat(2 * 1024 * 1024);
    let result = save(dir.path(), &new(path, &big));
    assert!(matches!(result, Err(WriteError::TooLarge { .. })));
    assert!(!dir.path().join("spaces/lab/notes/new folder").exists());
    no_leftovers(dir.path());
}

#[test]
fn unicode_names_and_text() {
    let dir = workspace_dir();
    for (path, text) in [
        (
            "spaces/lab/notes/Zażółć gęślą jaźń.md",
            "# Zażółć gęślą jaźń\n\nŁódź, ul. Przykładowa 1\n",
        ),
        ("spaces/lab/notes/ネットワーク.md", "# ネットワーク\n\n🛜\n"),
    ] {
        let version = save(dir.path(), &new(path, text)).expect("save");
        let (folder, workspace) = open(dir.path());
        assert_eq!(version_of(&workspace, path), version);
        let edited = format!("{text}more\n");
        workspace
            .save_note(&folder, &edit(path, &edited, version), &Limits::default())
            .expect("edit");
        assert_eq!(
            fs::read_to_string(dir.path().join(path)).expect("read"),
            edited
        );
    }
    let (_, workspace) = open(dir.path());
    assert_eq!(workspace.search("łódź", 10).matches.len(), 1);
}

#[test]
fn a_name_that_differs_only_in_case_or_form_is_refused() {
    let dir = workspace_dir();
    for path in [
        "spaces/lab/notes/BACKUPS.md",
        // `ë` as `e` and a combining diaeresis, next to the composed form.
        "spaces/lab/notes/Zoe\u{308}.md",
    ] {
        if path.contains('\u{308}') {
            put(dir.path(), "spaces/lab/notes/Zo\u{eb}.md", b"x");
        }
        let result = save(dir.path(), &new(path, "mine"));
        if let Err(WriteError::Conflict(conflict)) = &result
            && conflict.kind == ConflictKind::SimilarName
        {
            assert!(!conflict.other_is_folder, "{path}");
        }
        // A file system that ignores case or form finds the other file;
        // one that does not finds the other name.
        assert!(
            matches!(
                conflict_kind(&result),
                Some(ConflictKind::Exists | ConflictKind::SimilarName)
            ),
            "{path}: {result:?}"
        );
    }
    assert_eq!(
        fs::read_to_string(dir.path().join(NOTE)).expect("read"),
        TEXT
    );
}

#[test]
fn line_breaks_and_byte_order_marks_are_kept() {
    let dir = workspace_dir();
    let crlf = "spaces/lab/notes/crlf.md";
    put(dir.path(), crlf, b"# CRLF\r\n\r\nfirst\r\n");
    let (folder, workspace) = open(dir.path());
    // The shell edits text with LF where the person typed a new line.
    let version = version_of(&workspace, crlf);
    workspace
        .save_note(
            &folder,
            &edit(crlf, "# CRLF\r\n\r\nfirst\nsecond\n", version),
            &Limits::default(),
        )
        .expect("save");
    assert_eq!(
        fs::read(dir.path().join(crlf)).expect("read"),
        b"# CRLF\r\n\r\nfirst\r\nsecond\r\n"
    );

    let mixed = "spaces/lab/notes/mixed.md";
    put(dir.path(), mixed, b"a\r\nb\n");
    let bom = "spaces/lab/notes/bom.md";
    put(dir.path(), bom, b"\xef\xbb\xbf# BOM\n");
    let (folder, workspace) = open(dir.path());
    // The document's text has no byte order mark, as reading gives it.
    assert!(matches!(
        &workspace.document(bom).expect("bom").content,
        leyline_core::Content::Note(text) if text == "# BOM\n"
    ));
    for (path, text, expected) in [
        (mixed, "a\r\nb\nc\n", &b"a\r\nb\nc\n"[..]),
        (bom, "# BOM\nmore\n", &b"\xef\xbb\xbf# BOM\nmore\n"[..]),
        (
            NOTE,
            "lf\r\nstays as given\n",
            &b"lf\r\nstays as given\n"[..],
        ),
    ] {
        let version = version_of(&workspace, path);
        let saved = workspace
            .save_note(&folder, &edit(path, text, version), &Limits::default())
            .expect("save");
        let bytes = fs::read(dir.path().join(path)).expect("read");
        assert_eq!(bytes, expected, "{path}");
        assert_eq!(saved.version, Version::of(&bytes));
    }
}

#[test]
fn permissions_are_kept() {
    let dir = workspace_dir();
    let full = dir.path().join(NOTE);
    fs::set_permissions(&full, fs::Permissions::from_mode(0o640)).expect("chmod");
    let (folder, workspace) = open(dir.path());
    let base = version_of(&workspace, NOTE);
    workspace
        .save_note(&folder, &edit(NOTE, "mine", base), &Limits::default())
        .expect("save");
    let mode = fs::metadata(&full).expect("stat").permissions().mode() & 0o7777;
    assert_eq!(mode, 0o640);

    let path = "spaces/lab/notes/new.md";
    save(dir.path(), &new(path, "new")).expect("save");
    let mode = fs::metadata(dir.path().join(path))
        .expect("stat")
        .permissions()
        .mode()
        & 0o7777;
    // 0666 less the umask: never executable, and readable by the user who saved it.
    assert_eq!(mode & 0o111, 0);
    assert_eq!(mode & 0o600, 0o600);
}

#[test]
fn links_and_special_files_are_refused() {
    let outside = tempfile::tempdir().expect("temp dir");
    let target = outside.path().join("outside.md");
    fs::write(&target, TEXT).expect("write");

    // The note itself is a link.
    let dir = workspace_dir();
    fs::remove_file(dir.path().join(NOTE)).expect("remove");
    std::os::unix::fs::symlink(&target, dir.path().join(NOTE)).expect("link");
    let base = Version::of(TEXT.as_bytes());
    let result = save(dir.path(), &edit(NOTE, "mine", base));
    assert!(
        matches!(result, Err(WriteError::Unsafe(Unsafe::Link))),
        "{result:?}"
    );
    let result = save(dir.path(), &new(NOTE, "mine"));
    assert!(
        matches!(result, Err(WriteError::Unsafe(Unsafe::Link))),
        "{result:?}"
    );
    assert_eq!(fs::read_to_string(&target).expect("read"), TEXT);

    // A folder on the path is a link: to the notes folder, or a subfolder.
    for (link, path) in [
        ("spaces/lab/notes", "spaces/lab/notes/x.md"),
        ("spaces/lab/notes/sub", "spaces/lab/notes/sub/x.md"),
    ] {
        let dir = workspace_dir();
        let full = dir.path().join(link);
        if full.exists() {
            fs::remove_dir_all(&full).expect("remove");
        }
        std::os::unix::fs::symlink(outside.path(), &full).expect("link");
        let result = save(dir.path(), &new(path, "mine"));
        assert!(
            matches!(result, Err(WriteError::Unsafe(Unsafe::Link))),
            "{link}: {result:?}"
        );
        assert!(!outside.path().join("x.md").exists());
    }

    // A hard link.
    let dir = workspace_dir();
    fs::hard_link(dir.path().join(NOTE), outside.path().join("hard.md")).expect("hard link");
    let result = save(dir.path(), &edit(NOTE, "mine", base));
    assert!(
        matches!(result, Err(WriteError::Unsafe(Unsafe::HardLink))),
        "{result:?}"
    );
    assert_eq!(
        fs::read_to_string(outside.path().join("hard.md")).expect("read"),
        TEXT
    );

    // A socket where the note should be, and a file where a folder should be.
    let dir = workspace_dir();
    let socket = "spaces/lab/notes/socket.md";
    let _listener =
        std::os::unix::net::UnixListener::bind(dir.path().join(socket)).expect("socket");
    let result = save(dir.path(), &edit(socket, "mine", base));
    assert!(
        matches!(result, Err(WriteError::Unsafe(Unsafe::SpecialFile))),
        "{result:?}"
    );
    put(dir.path(), "spaces/lab/notes/file", b"x");
    let result = save(dir.path(), &new("spaces/lab/notes/file/x.md", "mine"));
    assert!(
        matches!(result, Err(WriteError::Unsafe(Unsafe::NotAFolder))),
        "{result:?}"
    );
    no_leftovers(dir.path());
}

/// A rename needs only the folder's permission, so a note made read-only
/// or locked would be replaced silently: both are refused, and so is a
/// delete.
#[test]
fn read_only_and_locked_notes_are_refused() {
    let dir = workspace_dir();
    let full = dir.path().join(NOTE);
    fs::set_permissions(&full, fs::Permissions::from_mode(0o444)).expect("chmod");
    let (folder, workspace) = open(dir.path());
    let base = version_of(&workspace, NOTE);
    let result = workspace
        .save_note(&folder, &edit(NOTE, "mine", base), &Limits::default())
        .map(|s| s.version);
    assert!(
        matches!(result, Err(WriteError::Unsafe(Unsafe::ReadOnlyFile))),
        "{result:?}"
    );
    let result = workspace.delete_note(&folder, NOTE, base, &Limits::default());
    assert!(matches!(
        result,
        Err(WriteError::Unsafe(Unsafe::ReadOnlyFile))
    ));
    assert_eq!(fs::read_to_string(&full).expect("read"), TEXT);
    fs::set_permissions(&full, fs::Permissions::from_mode(0o644)).expect("chmod");
    no_leftovers(dir.path());

    #[cfg(target_os = "macos")]
    {
        let flags = |flag: &str| {
            let status = std::process::Command::new("/usr/bin/chflags")
                .arg(flag)
                .arg(&full)
                .status()
                .expect("chflags");
            assert!(status.success());
        };
        flags("uchg");
        let result = workspace
            .save_note(&folder, &edit(NOTE, "mine", base), &Limits::default())
            .map(|s| s.version);
        flags("nouchg");
        assert!(
            matches!(result, Err(WriteError::Unsafe(Unsafe::Locked))),
            "{result:?}"
        );
        assert_eq!(fs::read_to_string(&full).expect("read"), TEXT);
    }
}

/// A new note's folders that differ from one on disk only in case or
/// Unicode form are refused, so the path that a save returns is the path
/// on disk.
#[test]
fn new_folders_with_similar_names_are_refused() {
    let dir = workspace_dir();
    put(dir.path(), "spaces/lab/notes/sub/x.md", b"x");
    let result = save(dir.path(), &new("spaces/lab/notes/SUB/new.md", "mine"));
    match result {
        Err(WriteError::Conflict(conflict)) => {
            assert_eq!(conflict.kind, ConflictKind::SimilarName);
            assert_eq!(conflict.other_name.as_deref(), Some("sub"));
            assert!(conflict.other_is_folder);
        }
        other => panic!("expected a conflict, got {other:?}"),
    }
    let names: Vec<String> = fs::read_dir(dir.path().join("spaces/lab/notes"))
        .expect("list")
        .map(|e| e.expect("entry").file_name().to_string_lossy().into_owned())
        .collect();
    assert!(!names.iter().any(|n| n == "SUB"), "{names:?}");
    assert!(!dir.path().join("spaces/lab/notes/sub/new.md").exists());

    let (folder, workspace) = open(dir.path());
    let path = "spaces/lab/notes/sub/new.md";
    let saved = workspace
        .save_note(&folder, &new(path, "mine"), &Limits::default())
        .expect("save");
    assert_eq!(saved.path, path);
    assert!(saved.workspace.document(&saved.path).is_some());
}

/// A text over the size limit is refused before the look for secrets, which
/// would take long on a very large text.
#[test]
fn the_size_is_checked_before_secrets() {
    let dir = workspace_dir();
    let limits = Limits {
        max_file_size: 64,
        ..Limits::default()
    };
    let folder = FolderSource::open(dir.path()).expect("open");
    let workspace = Workspace::read(&folder, &limits);
    let text = format!("password={}\n{}", "abcdefgh", "x".repeat(100));
    let result = workspace.save_note(&folder, &new("spaces/lab/notes/big.md", &text), &limits);
    assert!(
        matches!(result, Err(WriteError::TooLarge { limit: 64 })),
        "{result:?}"
    );
}

#[test]
fn only_notes_can_be_written() {
    let dir = workspace_dir();
    put(dir.path(), "spaces/lab/resources/r.yml", b"x");
    let cases: &[(&str, NotANote)] = &[
        ("", NotANote::BadPath),
        ("/etc/x.md", NotANote::BadPath),
        ("spaces/lab/notes/../../../x.md", NotANote::BadPath),
        ("spaces/lab/notes/./x.md", NotANote::BadPath),
        ("spaces/lab/notes//x.md", NotANote::BadPath),
        ("spaces/lab/notes/x\0.md", NotANote::BadPath),
        ("leyline.yml", NotANote::OutsideNotes),
        ("x.md", NotANote::OutsideNotes),
        ("spaces/lab/space.yml", NotANote::OutsideNotes),
        ("spaces/lab/resources/r.yml", NotANote::OutsideNotes),
        ("spaces/lab/procedures/p.md", NotANote::OutsideNotes),
        ("procedures/p.md", NotANote::OutsideNotes),
        ("spaces/lab/notes/x.txt", NotANote::OutsideNotes),
        ("spaces/lab/notes/.md", NotANote::OutsideNotes),
        ("spaces/lab/notes", NotANote::OutsideNotes),
        ("spaces/lab/x.md", NotANote::OutsideNotes),
        ("spaces/nowhere/notes/x.md", NotANote::NoSuchSpace),
        ("spaces/lab/notes/.hidden.md", NotANote::BadName),
        ("spaces/lab/notes/a:b.md", NotANote::BadName),
        ("spaces/lab/notes/new\nline.md", NotANote::BadName),
        ("spaces/lab/notes/x\u{202e}dm.md", NotANote::BadName),
        ("spaces/lab/notes/ lead.md", NotANote::BadName),
        ("spaces/lab/notes/.git/x.md", NotANote::BadName),
        ("spaces/lab/notes/CON.md", NotANote::BadName),
        ("spaces/lab/notes/lpt1.txt.md", NotANote::BadName),
        ("spaces/lab/notes/a. .md", NotANote::BadName),
        ("spaces/lab/notes/aux/x.md", NotANote::BadName),
        ("spaces/lab/notes/folder./x.md", NotANote::BadName),
    ];
    for (path, expected) in cases {
        let result = save(dir.path(), &new(path, "text"));
        assert!(
            matches!(&result, Err(WriteError::NotANote(reason)) if reason == expected),
            "{path:?}: {result:?}"
        );
    }
    // Deeper than the limit on note folders.
    let deep = format!("spaces/lab/notes/{}x.md", "d/".repeat(16));
    let result = save(dir.path(), &new(&deep, "text"));
    assert!(matches!(
        result,
        Err(WriteError::NotANote(NotANote::OutsideNotes))
    ));
    // Longer than the path limit.
    let long = format!("spaces/lab/notes/{}.md", "x".repeat(1100));
    let result = save(dir.path(), &new(&long, "text"));
    assert!(matches!(
        result,
        Err(WriteError::NotANote(NotANote::BadPath))
    ));
    assert_eq!(
        fs::read_to_string(dir.path().join("leyline.yml")).expect("read"),
        WORKSPACE
    );
}

#[test]
fn read_only_workspaces_refuse_every_write() {
    // A newer schema anywhere makes the workspace read-only.
    let dir = workspace_dir();
    put(
        dir.path(),
        "spaces/lab/resources/r.yml",
        b"schema: leyline/v0\nkind: resource\nid: ffffffff-0000-4000-8000-000000000003\nname: r\ntype: device\nfuture: 1\n",
    );
    let (folder, workspace) = open(dir.path());
    let base = version_of(&workspace, NOTE);
    let result = workspace.save_note(&folder, &edit(NOTE, "mine", base), &Limits::default());
    assert!(matches!(
        result,
        Err(WriteError::NotWritable(NotWritable::ReadOnly(reasons))) if reasons == [ReadOnly::NewerSchema]
    ));
    assert!(matches!(
        workspace.delete_note(&folder, NOTE, base, &Limits::default()),
        Err(WriteError::NotWritable(NotWritable::ReadOnly(_)))
    ));

    // A `.leyline` file, even one that was refused.
    let archive = Workspace::read_archive(b"not a zip".to_vec(), &Limits::default());
    assert_eq!(archive.can_write(), Err(NotWritable::Archive));
    let result = archive.save_note(
        &folder,
        &new("spaces/lab/notes/n.md", "x"),
        &Limits::default(),
    );
    assert!(matches!(
        result,
        Err(WriteError::NotWritable(NotWritable::Archive))
    ));

    // Another folder than the one that was read.
    let other = workspace_dir();
    let (other_folder, _) = open(other.path());
    let (_, clean) = open(workspace_dir().path());
    assert_eq!(clean.writable(&other_folder), Err(NotWritable::OtherFolder));

    // A source in memory.
    let memory = Workspace::read(&Memory, &Limits::default());
    assert_eq!(memory.can_write(), Err(NotWritable::NotFromFolder));
    assert_eq!(
        fs::read_to_string(dir.path().join(NOTE)).expect("read"),
        TEXT
    );
}

/// A workspace in memory, with only `leyline.yml`.
struct Memory;

impl Source for Memory {
    fn list(&self, folder: &str) -> io::Result<Vec<Entry>> {
        Ok(if folder.is_empty() {
            vec![Entry {
                name: "leyline.yml".to_owned(),
                kind: leyline_core::EntryKind::File,
            }]
        } else {
            Vec::new()
        })
    }

    fn read(&self, _path: &str, _limit: u64) -> Result<Vec<u8>, ReadError> {
        Ok(WORKSPACE.as_bytes().to_vec())
    }
}

#[test]
fn suspected_secrets_wait_for_a_choice() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let base = version_of(&workspace, NOTE);
    let text = "# Backups\n\nadmin password: Tr0ub4dor&3\n";
    let result = workspace.save_note(&folder, &edit(NOTE, text, base), &Limits::default());
    match result {
        Err(WriteError::SuspectedSecrets(found)) => {
            assert_eq!(found.len(), 1);
            assert_eq!(found[0].line, 3);
            assert_eq!(found[0].kind, SecretKind::Assignment);
        }
        other => panic!("expected suspected secrets, got {other:?}"),
    }
    assert_eq!(
        fs::read_to_string(dir.path().join(NOTE)).expect("read"),
        TEXT
    );
    let change = NoteChange {
        secrets: SecretCheck::Accepted,
        ..edit(NOTE, text, base)
    };
    workspace
        .save_note(&folder, &change, &Limits::default())
        .expect("saved after the choice");
    assert_eq!(
        fs::read_to_string(dir.path().join(NOTE)).expect("read"),
        text
    );
}

#[test]
fn sizes_and_text() {
    let dir = workspace_dir();
    let limits = Limits {
        max_file_size: 64,
        ..Limits::default()
    };
    let folder = FolderSource::open(dir.path()).expect("open");
    let workspace = Workspace::read(&folder, &limits);
    let base = version_of(&workspace, NOTE);
    let result = workspace.save_note(&folder, &edit(NOTE, &"x".repeat(65), base), &limits);
    assert!(matches!(result, Err(WriteError::TooLarge { limit: 64 })));
    workspace
        .save_note(&folder, &edit(NOTE, &"x".repeat(64), base), &limits)
        .expect("at the limit");

    // A file that grew over the limit on disk is a change.
    put(dir.path(), NOTE, "y".repeat(100).as_bytes());
    let result = workspace
        .save_note(&folder, &edit(NOTE, "z", Version::of(&[b'x'; 64])), &limits)
        .map(|s| s.version);
    assert!(
        matches!(result, Err(WriteError::Conflict(c)) if c.kind == ConflictKind::Changed && c.current.is_none())
    );

    // A file that is not UTF-8 is not replaced, even with its own version.
    let binary = "spaces/lab/notes/binary.md";
    put(dir.path(), binary, b"\xff\xfe\x00");
    let result = save(
        dir.path(),
        &edit(binary, "text", Version::of(b"\xff\xfe\x00")),
    );
    assert!(matches!(result, Err(WriteError::NotText)), "{result:?}");
    assert_eq!(
        fs::read(dir.path().join(binary)).expect("read"),
        b"\xff\xfe\x00"
    );
}

#[test]
fn deleting_checks_the_version() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let base = version_of(&workspace, NOTE);
    put(dir.path(), NOTE, b"changed");
    let result = workspace.delete_note(&folder, NOTE, base, &Limits::default());
    assert!(
        matches!(result, Err(WriteError::Conflict(c)) if c.kind == ConflictKind::Changed && c.current == Some(Version::of(b"changed")))
    );
    assert_eq!(fs::read(dir.path().join(NOTE)).expect("read"), b"changed");

    let (folder, workspace) = open(dir.path());
    let after = workspace
        .delete_note(
            &folder,
            NOTE,
            version_of(&workspace, NOTE),
            &Limits::default(),
        )
        .expect("delete");
    assert!(!dir.path().join(NOTE).exists());
    assert!(after.document(NOTE).is_none());
    // The folder stays, even when empty.
    assert!(dir.path().join("spaces/lab/notes").is_dir());
    no_leftovers(dir.path());
    let result = workspace.delete_note(&folder, NOTE, base, &Limits::default());
    assert!(matches!(result, Err(WriteError::Conflict(c)) if c.kind == ConflictKind::Removed));
    // Only notes can be deleted.
    let result = workspace.delete_note(&folder, "leyline.yml", base, &Limits::default());
    assert!(matches!(
        result,
        Err(WriteError::NotANote(NotANote::OutsideNotes))
    ));
}

#[test]
fn a_git_working_tree_is_written_like_a_folder() {
    let dir = workspace_dir();
    put(dir.path(), ".git/HEAD", b"ref: refs/heads/main\n");
    let (folder, workspace) = open(dir.path());
    assert!(workspace.is_git_working_tree());
    let saved = workspace
        .save_note(
            &folder,
            &edit(NOTE, "mine", version_of(&workspace, NOTE)),
            &Limits::default(),
        )
        .expect("save");
    assert!(saved.workspace.is_git_working_tree());
    // Nothing in the repository was touched.
    let names: Vec<String> = fs::read_dir(dir.path().join(".git"))
        .expect("list")
        .map(|e| e.expect("entry").file_name().to_string_lossy().into_owned())
        .collect();
    assert_eq!(names, ["HEAD"]);

    // A `.git` file, as in a linked worktree, counts too. A link does not.
    let file = workspace_with_git(|root| put(root, ".git", b"gitdir: ../elsewhere\n"));
    assert!(file);
    let link = workspace_with_git(|root| {
        std::os::unix::fs::symlink("/tmp", root.join(".git")).expect("link");
    });
    assert!(!link);
    assert!(!workspace_with_git(|_| {}));

    // A workspace in a folder below the working tree's top level.
    let repo = tempfile::tempdir().expect("temp dir");
    put(repo.path(), ".git/HEAD", b"ref: refs/heads/main\n");
    let inside = repo.path().join("infra/workspace");
    put(&inside, "leyline.yml", WORKSPACE.as_bytes());
    assert!(open(&inside).1.is_git_working_tree());
    assert_eq!(open(&inside).1.git_repository(), Some(GitRepository::Above));
    let top = workspace_dir();
    put(top.path(), ".git/HEAD", b"ref: refs/heads/main\n");
    assert_eq!(
        open(top.path()).1.git_repository(),
        Some(GitRepository::AtTop)
    );
}

fn workspace_with_git(make: impl Fn(&Path)) -> bool {
    let dir = workspace_dir();
    make(dir.path());
    open(dir.path()).1.is_git_working_tree()
}

#[test]
fn suggested_paths() {
    let dir = workspace_dir();
    put(dir.path(), "spaces/lab/notes/VPN- site A-B.md", b"x");
    let (_, workspace) = open(dir.path());
    let limits = Limits::default();
    let suggest = |folder: &str, title: &str| workspace.suggest_note_path(folder, title, &limits);
    assert_eq!(
        suggest("spaces/lab/notes", "Racks").as_deref(),
        Some("spaces/lab/notes/Racks.md")
    );
    assert_eq!(
        suggest("spaces/lab/notes", "backups").as_deref(),
        Some("spaces/lab/notes/backups 2.md")
    );
    assert_eq!(
        suggest("spaces/lab/notes", "VPN: site A/B").as_deref(),
        Some("spaces/lab/notes/VPN- site A-B 2.md")
    );
    assert_eq!(
        suggest("spaces/lab/notes/sub", ".").as_deref(),
        Some("spaces/lab/notes/sub/Note.md")
    );
    // A title that reads as a sync tool's conflict copy still makes a note.
    assert_eq!(
        suggest("spaces/lab/notes", "Dropbox Conflicted Copy procedure").as_deref(),
        Some("spaces/lab/notes/Dropbox Conflicted-Copy procedure.md")
    );
    assert_eq!(
        suggest("spaces/lab/notes", "What to do with a conflicted copy").as_deref(),
        Some("spaces/lab/notes/What to do with a conflicted-copy.md")
    );
    assert_eq!(
        suggest(
            "spaces/lab/notes",
            "x.sync-conflict-20261202-101530-ABCDEF7"
        )
        .as_deref(),
        Some("spaces/lab/notes/x-sync-conflict-20261202-101530-ABCDEF7.md")
    );
    assert_eq!(suggest("spaces/lab/resources", "x"), None);
    assert_eq!(suggest("spaces/nowhere/notes", "x"), None);
    let long = suggest("spaces/lab/notes", &"ł".repeat(300)).expect("long title");
    let name = long.rsplit('/').next().expect("name");
    assert!(name.len() <= 255, "{name}");
    assert_eq!(&name[name.len() - 3..], ".md");
}

#[test]
fn two_writers_with_one_version_never_both_win() {
    for round in 0..40 {
        let dir = workspace_dir();
        let (folder, workspace) = open(dir.path());
        let base = version_of(&workspace, NOTE);
        let folder = Arc::new(folder);
        let workspace = Arc::new(workspace);
        let barrier = Arc::new(Barrier::new(2));
        let handles: Vec<_> = ["first writer\n", "second writer\n"]
            .into_iter()
            .map(|text| {
                let folder = Arc::clone(&folder);
                let workspace = Arc::clone(&workspace);
                let barrier = Arc::clone(&barrier);
                std::thread::spawn(move || {
                    barrier.wait();
                    workspace
                        .save_note(&folder, &edit(NOTE, text, base), &Limits::default())
                        .map(|s| s.version)
                        .map_err(|e| e.to_string())
                })
            })
            .collect();
        let results: Vec<_> = handles
            .into_iter()
            .map(|h| h.join().expect("thread"))
            .collect();
        let won: Vec<_> = results.iter().filter_map(|r| r.as_ref().ok()).collect();
        assert_eq!(won.len(), 1, "round {round}: {results:?}");
        let on_disk = fs::read(dir.path().join(NOTE)).expect("read");
        assert_eq!(Version::of(&on_disk), *won[0], "round {round}");
        no_leftovers(dir.path());
    }
}

/// A failed write, here because the process may not write more than a few
/// bytes (`ulimit -f`), as when the disk is full: the note stays as it was
/// and no temporary file is left. The test runs itself in a child process
/// with that limit.
#[test]
fn a_failed_write_leaves_the_note_as_it_was() {
    let exe = std::env::current_exe().expect("test binary");
    let output = std::process::Command::new("/bin/sh")
        .arg("-c")
        .arg("ulimit -f 1 && trap '' XFSZ && exec \"$0\" \"$@\"")
        .arg(exe)
        .args([
            "--exact",
            "write_failure_in_a_child",
            "--include-ignored",
            "--test-threads=1",
        ])
        .env("LEYLINE_WRITE_FAILURE_CHILD", "1")
        .output()
        .expect("child");
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert!(
        output.status.success() && stdout.contains("1 passed"),
        "{stdout}\n{}",
        String::from_utf8_lossy(&output.stderr)
    );
}

#[test]
#[ignore = "runs only inside a_failed_write_leaves_the_note_as_it_was"]
fn write_failure_in_a_child() {
    if std::env::var_os("LEYLINE_WRITE_FAILURE_CHILD").is_none() {
        return;
    }
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let base = version_of(&workspace, NOTE);
    let text = "x".repeat(64 * 1024);
    let result = workspace.save_note(&folder, &edit(NOTE, &text, base), &Limits::default());
    assert!(
        matches!(result, Err(WriteError::Io(_) | WriteError::NoSpace)),
        "{result:?}"
    );
    assert_eq!(
        fs::read_to_string(dir.path().join(NOTE)).expect("read"),
        TEXT
    );
    no_leftovers(dir.path());
    let result = workspace.save_note(
        &folder,
        &new("spaces/lab/notes/new/n.md", &text),
        &Limits::default(),
    );
    assert!(result.is_err());
    assert!(!dir.path().join("spaces/lab/notes/new").exists());
    no_leftovers(dir.path());
}
