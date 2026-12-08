//! A `.leyline` file through the adapter (issue 57): opening, the workspace
//! and its writing state, changes checked as in a folder, saving in place
//! and as a copy, a conflict with its comparison, leftovers, the volume,
//! drafts, and refused files.

use std::path::{Path, PathBuf};
use std::sync::Arc;

use leyline_core::{Base, FileEdit, Limits, SingleFile};
use leyline_ffi::single_file::{
    DifferenceOutcome, DifferencePlace, FileOpenError, FileSaveError, OpenFile, VolumeKind,
    WriteBlock, open_file,
};
use leyline_ffi::types::{NoteWriteError, ReadOnlyReason, UnsafeKind, WriteRefusal};
use leyline_ffi::{default_limits, open_drafts};
use tempfile::TempDir;

const NOTE: &str = "spaces/lab/notes/plan.md";
const RESOURCE: &str = "spaces/lab/resources/r1.yml";

/// The end record of an empty ZIP archive.
const EMPTY_ZIP: &[u8] = b"PK\x05\x06\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0";

/// Writes a `.leyline` file with `files` through the core: an empty
/// archive, then a copy with every file added.
fn write_file(path: &Path, files: &[(&str, &str)]) {
    let empty = path.with_extension("empty");
    std::fs::write(&empty, EMPTY_ZIP).expect("write");
    let source = SingleFile::open(&empty, &Limits::default()).expect("empty archive");
    let edits: Vec<FileEdit<'_>> = files
        .iter()
        .map(|(path, text)| FileEdit::Put {
            path,
            bytes: text.as_bytes(),
            base: Base::New,
        })
        .collect();
    source
        .save_copy(&edits, path, &Limits::default())
        .expect("archive");
    std::fs::remove_file(&empty).expect("remove");
}

fn workspace_files() -> Vec<(&'static str, &'static str)> {
    vec![
        (
            "leyline.yml",
            "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0000-4000-8000-000000000001\nname: W\n",
        ),
        (
            "spaces/lab/space.yml",
            "schema: leyline/v0\nkind: space\nid: eeeeeeee-0000-4000-8000-000000000002\nname: Lab\n",
        ),
        (
            RESOURCE,
            "schema: leyline/v0\nkind: resource\nid: eeeeeeee-0000-4000-8000-000000000010\nname: r1\ntype: device\naddress: 192.0.2.1\n",
        ),
        (NOTE, "# Plan\n\nOld.\n"),
    ]
}

struct Setup {
    dir: TempDir,
    path: PathBuf,
}

impl Setup {
    fn new(extra: &[(&str, &str)]) -> Setup {
        let dir = tempfile::tempdir().expect("temp dir");
        std::fs::create_dir(dir.path().join("files")).expect("mkdir");
        let path = dir.path().join("files/work.leyline");
        let mut files = workspace_files();
        files.extend_from_slice(extra);
        write_file(&path, &files);
        Setup { dir, path }
    }

    fn open(&self) -> Arc<OpenFile> {
        open_file(
            self.path.display().to_string(),
            self.dir.path().join("store").display().to_string(),
            3,
            default_limits(),
        )
        .expect("opens")
    }
}

fn note_version(file: &Arc<OpenFile>) -> String {
    Arc::clone(file)
        .workspace()
        .document(NOTE.to_owned())
        .expect("note")
        .version
}

#[test]
fn a_note_is_checked_and_saved_into_the_file() {
    let setup = Setup::new(&[]);
    let file = setup.open();
    let workspace = Arc::clone(&file).workspace();
    assert_eq!(workspace.note_writing().refusal, None);
    assert!(workspace.file().is_some());
    // A call that writes through a folder points at the file instead.
    assert!(matches!(
        workspace.save_note(NOTE.to_owned(), "x".to_owned(), None, false),
        Err(NoteWriteError::NotWritable {
            refusal: WriteRefusal::Archive
        })
    ));

    let change = file
        .note_change(
            NOTE.to_owned(),
            "# Plan\n\nNew.\n".to_owned(),
            Some(note_version(&file)),
            false,
        )
        .expect("checked");
    let saved = Arc::clone(&file).save(Arc::clone(&change)).expect("saved");
    let document = saved.workspace.document(NOTE.to_owned()).expect("note");
    assert_eq!(document.markdown, "# Plan\n\nNew.\n");
    assert_eq!(Some(document.version), saved.version);
    assert_eq!(saved.file_version, file.version());
    // The same change again names a version that the file no longer holds.
    assert!(matches!(
        Arc::clone(&file).save(change),
        Err(FileSaveError::Edit { .. })
    ));

    let removal = file
        .note_removal(NOTE.to_owned(), note_version(&file))
        .expect("checked");
    assert!(removal.removes());
    let saved = Arc::clone(&file).save(removal).expect("removed");
    assert!(saved.workspace.document(NOTE.to_owned()).is_none());
}

#[test]
fn a_resource_is_edited_through_the_files_workspace() {
    let setup = Setup::new(&[]);
    let file = setup.open();
    let workspace = Arc::clone(&file).workspace();
    let edit = workspace.edit_resource(RESOURCE.to_owned()).expect("form");
    let mut form = edit.form;
    form.address = Some("192.0.2.9".to_owned());
    let change = file
        .resource_change(RESOURCE.to_owned(), form, Some(edit.version), false)
        .expect("checked");
    assert_eq!(
        change.id().as_deref(),
        Some("eeeeeeee-0000-4000-8000-000000000010")
    );
    let saved = Arc::clone(&file).save(change).expect("saved");
    let again = saved
        .workspace
        .edit_resource(RESOURCE.to_owned())
        .expect("form");
    assert_eq!(again.form.address.as_deref(), Some("192.0.2.9"));
}

#[test]
fn a_conflict_comes_back_with_its_comparison_and_a_copy_can_be_saved() {
    let setup = Setup::new(&[]);
    let mine = setup.open();
    let theirs = setup.open();
    let base = note_version(&mine);
    let change = theirs
        .note_change(
            NOTE.to_owned(),
            "# Plan\n\nTheirs.\n".to_owned(),
            Some(base.clone()),
            false,
        )
        .expect("checked");
    Arc::clone(&theirs).save(change).expect("saved");
    let on_disk = std::fs::read(&setup.path).expect("read");

    let change = mine
        .note_change(
            NOTE.to_owned(),
            "# Plan\n\nMine.\n".to_owned(),
            Some(base),
            false,
        )
        .expect("checked");
    let Err(FileSaveError::Conflict { conflict }) = Arc::clone(&mine).save(Arc::clone(&change))
    else {
        panic!("a conflict");
    };
    assert_eq!(std::fs::read(&setup.path).expect("read"), on_disk);
    assert!(!conflict.written);
    let comparison = conflict.comparison.expect("compared");
    assert!(comparison.with_base && comparison.needs_choice);
    assert!(comparison.differences.iter().any(|d| d.place
        == DifferencePlace::Section {
            path: NOTE.to_owned(),
            heading: "# Plan".to_owned(),
        }
        && d.outcome == DifferenceOutcome::ChangedOnBoth));

    let copy = setup.path.with_file_name("work (mine).leyline");
    mine.save_copy(change, copy.display().to_string())
        .expect("copied");
    assert_eq!(std::fs::read(&setup.path).expect("read"), on_disk);
    let copied = open_file(
        copy.display().to_string(),
        setup.dir.path().join("store").display().to_string(),
        3,
        default_limits(),
    )
    .expect("opens");
    assert_eq!(
        copied
            .workspace()
            .document(NOTE.to_owned())
            .expect("note")
            .markdown,
        "# Plan\n\nMine.\n"
    );
}

#[test]
fn leftovers_volume_and_drafts_are_reported() {
    let setup = Setup::new(&[]);
    // A temporary file of a save that stopped, which holds the file's own
    // bytes: cleaning up removes it.
    let leftover = setup
        .path
        .with_file_name(".work.leyline.1-00000000-0.leyline-tmp");
    std::fs::copy(&setup.path, &leftover).expect("copy");
    let file = setup.open();
    let leftovers = file.leftovers();
    assert_eq!(leftovers.len(), 1);
    assert!(leftovers[0].removed);
    assert!(!leftover.exists());

    assert_eq!(file.volume().kind, VolumeKind::Local);
    assert_eq!(file.volume().blocked, None);

    let inside =
        open_drafts(setup.path.with_file_name("drafts").display().to_string()).expect("drafts");
    assert!(Arc::clone(&file).workspace().drafts(inside).is_err());
    let outside =
        open_drafts(setup.dir.path().join("drafts").display().to_string()).expect("drafts");
    let drafts = Arc::clone(&file)
        .workspace()
        .drafts(outside)
        .expect("drafts");
    drafts
        .save(NOTE.to_owned(), None, "draft".to_owned())
        .expect("saved");
    assert_eq!(drafts.list().len(), 1);
}

#[test]
fn a_read_only_file_and_an_encrypted_one_are_refused() {
    // The core never writes a file that would open read-only, so a valid
    // one gets an entry renamed to a name outside the layout, of the same
    // length, in its local and central headers.
    let setup = Setup::new(&[("spaces/lab/notes/zz-later.md", "x")]);
    let bytes = std::fs::read(&setup.path).expect("read");
    let (from, to): (&[u8], &[u8]) = (
        b"spaces/lab/notes/zz-later.md",
        b"other-tool/settings-file.txt",
    );
    assert_eq!(from.len(), to.len());
    let mut patched = Vec::with_capacity(bytes.len());
    let mut rest = bytes.as_slice();
    while let Some(at) = rest.windows(from.len()).position(|w| w == from) {
        patched.extend_from_slice(&rest[..at]);
        patched.extend_from_slice(to);
        rest = &rest[at + from.len()..];
    }
    patched.extend_from_slice(rest);
    std::fs::write(&setup.path, patched).expect("write");
    let file = setup.open();
    assert_eq!(
        Arc::clone(&file).workspace().note_writing().refusal,
        Some(WriteRefusal::ReadOnly {
            reasons: vec![ReadOnlyReason::NotRead]
        })
    );
    assert!(matches!(
        file.note_change(
            "spaces/lab/notes/a.md".to_owned(),
            "x".to_owned(),
            None,
            false
        ),
        Err(NoteWriteError::NotWritable { .. })
    ));

    let age = setup.dir.path().join("secret.leyline");
    std::fs::write(&age, b"age-encryption.org/v1\n-> X25519 abc\n").expect("write");
    let Err(FileOpenError::Refused { problems }) = open_file(
        age.display().to_string(),
        setup.dir.path().join("store").display().to_string(),
        3,
        default_limits(),
    ) else {
        panic!("refused");
    };
    assert_eq!(problems[0].code, "archive-age-encrypted");
}

#[test]
fn a_backup_opened_from_the_store_is_read_only_and_only_copied() {
    let setup = Setup::new(&[]);
    let file = setup.open();
    let change = file
        .note_change(
            NOTE.to_owned(),
            "# Plan\n\nNew.\n".to_owned(),
            Some(note_version(&file)),
            false,
        )
        .expect("checked");
    Arc::clone(&file).save(change).expect("saved");
    let store = setup.dir.path().join("store");
    let backup = walk(&store)
        .into_iter()
        .find(|p| {
            p.file_name()
                .is_some_and(|n| n.to_string_lossy().starts_with("backup-"))
        })
        .expect("a backup");
    let opened = open_file(
        backup.display().to_string(),
        store.display().to_string(),
        3,
        default_limits(),
    )
    .expect("opens");
    assert!(opened.in_store());
    assert_eq!(
        Arc::clone(&opened).workspace().note_writing().refusal,
        Some(WriteRefusal::ReadOnly {
            reasons: vec![ReadOnlyReason::InStore]
        })
    );
    assert!(matches!(
        opened.note_change(NOTE.to_owned(), "x".to_owned(), None, false),
        Err(NoteWriteError::NotWritable { .. })
    ));
    // A copy in the store is refused; one elsewhere is the backup as it is.
    let in_store = backup.with_file_name("copy.leyline");
    assert!(matches!(
        opened.save_whole_copy(in_store.display().to_string()),
        Err(FileSaveError::StoreInside)
    ));
    let copy = setup.dir.path().join("files/recovered.leyline");
    let version = opened
        .save_whole_copy(copy.display().to_string())
        .expect("copied");
    assert_eq!(version, opened.version());
    assert_eq!(
        std::fs::read(&copy).expect("copy"),
        std::fs::read(&backup).expect("backup")
    );
}

fn walk(dir: &Path) -> Vec<PathBuf> {
    let mut out = Vec::new();
    for entry in std::fs::read_dir(dir).expect("list").flatten() {
        let path = entry.path();
        if path.is_dir() {
            out.extend(walk(&path));
        } else {
            out.push(path);
        }
    }
    out
}

#[test]
fn a_read_only_file_says_so_when_it_opens_and_a_copy_can_be_saved() {
    use std::os::unix::fs::PermissionsExt;
    let setup = Setup::new(&[]);
    std::fs::set_permissions(&setup.path, std::fs::Permissions::from_mode(0o444)).expect("chmod");
    let file = setup.open();
    assert_eq!(
        file.volume().blocked,
        Some(WriteBlock::Unsafe {
            kind: UnsafeKind::ReadOnlyFile
        })
    );
    let change = file
        .note_change(
            NOTE.to_owned(),
            "# Plan\n\nNew.\n".to_owned(),
            Some(note_version(&file)),
            false,
        )
        .expect("checked");
    assert!(matches!(
        Arc::clone(&file).save(Arc::clone(&change)),
        Err(FileSaveError::Unsafe {
            kind: UnsafeKind::ReadOnlyFile
        })
    ));
    let copy = setup.dir.path().join("files/copy.leyline");
    file.save_copy(change, copy.display().to_string())
        .expect("copied");
    std::fs::set_permissions(&setup.path, std::fs::Permissions::from_mode(0o644)).expect("chmod");
}
