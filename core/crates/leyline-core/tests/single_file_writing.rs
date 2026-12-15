//! Notes, spaces and resources in a `.leyline` file (ADR 0015, issue 57):
//! the checks of a folder write, the new archive, conflicts with the file on
//! disk, a copy, drafts and the volume.

mod zipkit;

use std::path::{Path, PathBuf};

use leyline_core::model::{Object, Protocol};
use leyline_core::{
    AccessForm, Base, Code, ConflictKind, DiffPlace, DraftError, Drafts, Exchange, FileChange,
    Limits, NotANote, NotEditable, NotWritable, NoteChange, ObjectChange, ObjectForm, ResourceForm,
    SaveError, SaveStore, SecretCheck, SingleFile, SpaceForm, Version, VolumeKind, WriteError,
};
use zipkit::{Item, Zip};

const NOTE: &str = "spaces/lab/notes/plan.md";
const RESOURCE: &str = "spaces/lab/resources/r1.yml";
const RESOURCE_TEXT: &str = "schema: leyline/v0\nkind: resource\nid: eeeeeeee-0000-4000-8000-000000000010\n# Kept by hand.\nname: r1\ntype: device\naddress: 192.0.2.1  # first\n";

struct Setup {
    // Kept so that the folders stay until the end of the test.
    _dir: tempfile::TempDir,
    path: PathBuf,
    store: SaveStore,
    store_path: PathBuf,
}

fn items(extra: &[(&str, &[u8])]) -> Vec<Item> {
    let mut items = vec![
        Item::file(
            "leyline.yml",
            b"schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0000-4000-8000-000000000001\nname: W\n",
        ),
        Item::file(
            "spaces/lab/space.yml",
            b"schema: leyline/v0\nkind: space\nid: eeeeeeee-0000-4000-8000-000000000002\nname: Lab\n",
        ),
        Item::file(RESOURCE, RESOURCE_TEXT.as_bytes()),
        Item::file(NOTE, b"# Plan\r\n\r\nOld.\r\n"),
    ];
    items.extend(extra.iter().map(|(name, data)| Item::file(name, data)));
    items
}

fn setup(extra: &[(&str, &[u8])]) -> Setup {
    let dir = tempfile::tempdir().expect("temp dir");
    std::fs::create_dir(dir.path().join("files")).expect("mkdir");
    let path = dir.path().join("files/work.leyline");
    std::fs::write(&path, Zip::new(items(extra)).build()).expect("write");
    let store_path = dir.path().join("store");
    let store = SaveStore::open(&store_path, 3).expect("store");
    Setup {
        _dir: dir,
        path,
        store,
        store_path,
    }
}

fn limits() -> Limits {
    Limits::default()
}

fn open(setup: &Setup) -> SingleFile {
    let file = SingleFile::open(&setup.path, &limits()).expect("opens");
    setup
        .store
        .keep_base(file.path(), file.source().bytes())
        .expect("base");
    file
}

fn version_of(file: &SingleFile, path: &str) -> Version {
    file.workspace(&limits())
        .documents()
        .iter()
        .find(|d| d.path == path)
        .expect("document")
        .version
}

fn note(path: &str, text: &str, base: Base) -> NoteChange<'static> {
    NoteChange {
        path: Box::leak(path.to_owned().into_boxed_str()),
        text: Box::leak(text.to_owned().into_boxed_str()),
        base,
        secrets: SecretCheck::Look,
    }
}

fn save(file: &mut SingleFile, change: &FileChange, setup: &Setup) {
    file.save(&change.edits(), &setup.store, &limits())
        .expect("saved");
}

fn text_in(path: &Path, entry: &str) -> Option<String> {
    let file = SingleFile::open(path, &limits()).expect("opens");
    file.workspace(&limits())
        .documents()
        .iter()
        .find(|d| d.path == entry)
        .map(|_| {
            String::from_utf8(
                leyline_core::Source::read(file.source(), entry, u64::MAX).expect("read"),
            )
            .expect("utf-8")
        })
}

#[test]
fn a_changed_note_is_saved_into_the_file_with_its_line_breaks() {
    let setup = setup(&[]);
    let mut file = open(&setup);
    let base = version_of(&file, NOTE);
    let change = file
        .note_change(&note(NOTE, "# Plan\n\nNew.\n", Base::Read(base)), &limits())
        .expect("checked");
    save(&mut file, &change, &setup);
    assert_eq!(
        text_in(&setup.path, NOTE).as_deref(),
        Some("# Plan\r\n\r\nNew.\r\n")
    );
    // The next change names the version that the change gave.
    assert_eq!(Some(version_of(&file, NOTE)), change.version);
}

#[test]
fn a_new_note_is_added_and_a_note_can_be_removed() {
    let setup = setup(&[]);
    let mut file = open(&setup);
    let added = file
        .note_change(
            &note("spaces/lab/notes/ops/backups.md", "# Backups\n", Base::New),
            &limits(),
        )
        .expect("checked");
    save(&mut file, &added, &setup);
    assert_eq!(
        text_in(&setup.path, "spaces/lab/notes/ops/backups.md").as_deref(),
        Some("# Backups\n")
    );
    let base = version_of(&file, NOTE);
    let removal = file.note_removal(NOTE, base, &limits()).expect("checked");
    save(&mut file, &removal, &setup);
    assert_eq!(text_in(&setup.path, NOTE), None);
    // The version before the removal is kept as a backup.
    assert_eq!(setup.store.backups(file.path()).expect("backups").len(), 2);
}

#[test]
fn a_note_change_is_checked_as_in_a_folder() {
    let setup = setup(&[]);
    let file = open(&setup);
    let base = version_of(&file, NOTE);
    let refused =
        |change: NoteChange<'_>| file.note_change(&change, &limits()).expect_err("refused");

    let secret = refused(note(NOTE, "password = hunter2abc\n", Base::Read(base)));
    assert!(matches!(secret, WriteError::SuspectedSecrets(found) if found.len() == 1));
    let mut accepted = note(NOTE, "password = hunter2abc\n", Base::Read(base));
    accepted.secrets = SecretCheck::Accepted;
    assert!(file.note_change(&accepted, &limits()).is_ok());

    assert!(matches!(
        refused(note("spaces/lab/space.md", "x", Base::New)),
        WriteError::NotANote(NotANote::OutsideNotes)
    ));
    assert!(matches!(
        refused(note("spaces/other/notes/a.md", "x", Base::New)),
        WriteError::NotANote(NotANote::NoSuchSpace)
    ));
    assert!(matches!(
        refused(note("spaces/lab/notes/CON.md", "x", Base::New)),
        WriteError::NotANote(NotANote::BadName)
    ));
    assert!(matches!(
        refused(note(NOTE, "x", Base::Read(Version::of(b"other")))),
        WriteError::Conflict(c) if c.kind == ConflictKind::Changed && c.current == Some(base)
    ));
    assert!(matches!(
        refused(note(NOTE, "x", Base::New)),
        WriteError::Conflict(c) if c.kind == ConflictKind::Exists
    ));
    assert!(matches!(
        refused(note("spaces/lab/notes/gone.md", "x", Base::Read(base))),
        WriteError::Conflict(c) if c.kind == ConflictKind::Removed
    ));
    assert!(matches!(
        refused(note("spaces/lab/notes/PLAN.md", "x", Base::New)),
        WriteError::Conflict(c) if c.kind == ConflictKind::SimilarName
            && c.other_name.as_deref() == Some("plan.md") && !c.other_is_folder
    ));
    assert!(matches!(
        refused(note("spaces/lab/Notes/x.md", "x", Base::New)),
        WriteError::NotANote(_)
    ));
    let mut small = limits();
    // Larger than every file in the archive, smaller than the new text.
    small.max_file_size = 200;
    assert!(matches!(
        file.note_change(&note(NOTE, &"x".repeat(201), Base::Read(base)), &small),
        Err(WriteError::TooLarge { limit: 200 })
    ));
}

#[test]
fn conflict_markers_are_ordinary_text_in_a_file() {
    let setup = setup(&[]);
    let file = open(&setup);
    let base = version_of(&file, NOTE);
    let text = "<<<<<<< ours\na\n=======\nb\n>>>>>>> theirs\n";
    assert!(
        file.note_change(&note(NOTE, text, Base::Read(base)), &limits())
            .is_ok()
    );
}

#[test]
fn a_file_that_opens_read_only_refuses_every_change() {
    let setup = setup(&[("README.txt", b"not read")]);
    let file = open(&setup);
    let refused = file
        .note_change(&note("spaces/lab/notes/a.md", "x", Base::New), &limits())
        .expect_err("refused");
    assert!(matches!(
        refused,
        WriteError::NotWritable(NotWritable::ReadOnly(_))
    ));
    assert!(file.can_write(&limits()).is_err());
}

fn resource_form(file: &SingleFile) -> (ResourceForm, Version) {
    let workspace = file.workspace(&limits());
    let document = workspace
        .documents()
        .iter()
        .find(|d| d.path == RESOURCE)
        .expect("resource");
    let Some(Object::Resource(resource)) = document.object() else {
        panic!("a resource");
    };
    (ResourceForm::of(resource), document.version)
}

#[test]
fn a_resource_is_changed_by_a_minimal_edit() {
    let setup = setup(&[]);
    let mut file = open(&setup);
    let (mut form, base) = resource_form(&file);
    form.address = Some("192.0.2.2".to_owned());
    form.access.push(AccessForm::new(Protocol::Ssh));
    let change = file
        .object_change(
            &ObjectChange {
                path: RESOURCE,
                form: ObjectForm::Resource(&form),
                base: Base::Read(base),
                secrets: SecretCheck::Look,
            },
            &limits(),
        )
        .expect("checked");
    assert_eq!(change.access, ["ssh"]);
    assert_eq!(
        change.id.as_ref().map(leyline_core::model::Id::as_str),
        Some("eeeeeeee-0000-4000-8000-000000000010")
    );
    save(&mut file, &change, &setup);
    assert_eq!(
        text_in(&setup.path, RESOURCE).as_deref(),
        Some(
            "schema: leyline/v0\nkind: resource\nid: eeeeeeee-0000-4000-8000-000000000010\n# Kept by hand.\nname: r1\ntype: device\naddress: 192.0.2.2  # first\naccess:\n  - id: ssh\n    protocol: ssh\n"
        )
    );
}

/// A drop in the sidebar sets `parent` in a `.leyline` file as in a
/// folder: one line, and a loop is refused before anything is saved.
#[test]
fn a_parent_is_set_in_the_file_and_a_loop_is_refused() {
    let host = "schema: leyline/v0\nkind: resource\nid: eeeeeeee-0000-4000-8000-000000000020\nname: host\ntype: device\nparent: eeeeeeee-0000-4000-8000-000000000010\n";
    let setup = setup(&[("spaces/lab/resources/host.yml", host.as_bytes())]);
    let mut file = open(&setup);
    let (mut form, base) = resource_form(&file);
    form.parent = Some(leyline_core::model::Id(
        "eeeeeeee-0000-4000-8000-000000000020".to_owned(),
    ));
    let change = ObjectChange {
        path: RESOURCE,
        form: ObjectForm::Resource(&form),
        base: Base::Read(base),
        secrets: SecretCheck::Look,
    };
    let result = file.object_change(&change, &limits());
    assert!(
        matches!(&result, Err(WriteError::Invalid(e)) if e.iter().any(|e| e.code == Code::ParentCycle)),
        "{result:?}"
    );
    assert_eq!(
        text_in(&setup.path, RESOURCE).as_deref(),
        Some(RESOURCE_TEXT)
    );

    // The host leaves the router, and the router goes under the host.
    let workspace = file.workspace(&limits());
    let document = workspace
        .documents()
        .iter()
        .find(|d| d.path == "spaces/lab/resources/host.yml")
        .expect("host");
    let Some(Object::Resource(read)) = document.object() else {
        panic!("a resource");
    };
    let mut free = ResourceForm::of(read);
    free.parent = None;
    let change = file
        .object_change(
            &ObjectChange {
                path: "spaces/lab/resources/host.yml",
                form: ObjectForm::Resource(&free),
                base: Base::Read(document.version),
                secrets: SecretCheck::Look,
            },
            &limits(),
        )
        .expect("checked");
    save(&mut file, &change, &setup);
    let mut file = open(&setup);
    let (mut form, base) = resource_form(&file);
    form.parent = Some(leyline_core::model::Id(
        "eeeeeeee-0000-4000-8000-000000000020".to_owned(),
    ));
    let change = file
        .object_change(
            &ObjectChange {
                path: RESOURCE,
                form: ObjectForm::Resource(&form),
                base: Base::Read(base),
                secrets: SecretCheck::Look,
            },
            &limits(),
        )
        .expect("checked");
    save(&mut file, &change, &setup);
    assert_eq!(
        text_in(&setup.path, RESOURCE).as_deref(),
        Some(format!("{RESOURCE_TEXT}parent: eeeeeeee-0000-4000-8000-000000000020\n").as_str())
    );
    assert_eq!(
        text_in(&setup.path, "spaces/lab/resources/host.yml").as_deref(),
        Some(
            host.replace("parent: eeeeeeee-0000-4000-8000-000000000010\n", "")
                .as_str()
        )
    );
}

#[test]
fn a_new_resource_and_a_new_space_are_added() {
    let setup = setup(&[]);
    let mut file = open(&setup);
    let (mut form, _) = resource_form(&file);
    form.name = "r2".to_owned();
    form.access.clear();
    let path = "spaces/lab/resources/r2.yml";
    let change = file
        .object_change(
            &ObjectChange {
                path,
                form: ObjectForm::Resource(&form),
                base: Base::New,
                secrets: SecretCheck::Look,
            },
            &limits(),
        )
        .expect("checked");
    let id = change.id.clone().expect("id");
    assert_ne!(id.as_str(), "eeeeeeee-0000-4000-8000-000000000010");
    save(&mut file, &change, &setup);
    assert!(
        text_in(&setup.path, path)
            .expect("written")
            .contains(&format!("id: {}\nname: r2\n", id.as_str()))
    );

    let space = SpaceForm {
        name: "Office".to_owned(),
        ..SpaceForm::default()
    };
    let new_space = |path: &'static str| ObjectChange {
        path,
        form: ObjectForm::Space(Box::leak(Box::new(space.clone()))),
        base: Base::New,
        secrets: SecretCheck::Look,
    };
    let change = file
        .object_change(&new_space("spaces/office/space.yml"), &limits())
        .expect("checked");
    save(&mut file, &change, &setup);
    assert!(text_in(&setup.path, "spaces/office/space.yml").is_some());
    // A folder that holds files already is not a new space.
    let taken = file
        .object_change(&new_space("spaces/lab/space.yml"), &limits())
        .expect_err("refused");
    assert!(matches!(
        taken,
        WriteError::Conflict(c) if c.kind == ConflictKind::Exists
            && c.other_name.as_deref() == Some("lab") && c.other_is_folder
    ));
    let similar = file
        .object_change(&new_space("spaces/Office/space.yml"), &limits())
        .expect_err("refused");
    assert!(matches!(
        similar,
        WriteError::Conflict(c) if c.kind == ConflictKind::SimilarName
            && c.other_name.as_deref() == Some("office") && c.other_is_folder
    ));
}

#[test]
fn an_object_change_is_checked_as_in_a_folder() {
    let generated = "schema: leyline/v0\nkind: resource\nid: eeeeeeee-0000-4000-8000-000000000011\nname: g\ntype: device\nsource: inventory\n";
    let setup = setup(&[("spaces/lab/resources/g.yml", generated.as_bytes())]);
    let file = open(&setup);
    let (mut form, base) = resource_form(&file);
    form.parent = Some(leyline_core::model::Id(
        "eeeeeeee-0000-4000-8000-0000000000ff".to_owned(),
    ));
    let invalid = file
        .object_change(
            &ObjectChange {
                path: RESOURCE,
                form: ObjectForm::Resource(&form),
                base: Base::Read(base),
                secrets: SecretCheck::Look,
            },
            &limits(),
        )
        .expect_err("refused");
    assert!(
        matches!(invalid, WriteError::Invalid(errors) if errors.iter().any(|e| e.code == Code::MissingReference))
    );

    let (mut form, base) = resource_form(&file);
    form.category = Some("token: ghp_abcdefghijklmnopqrstuvwxyz0123456789".to_owned());
    let secret = file
        .object_change(
            &ObjectChange {
                path: RESOURCE,
                form: ObjectForm::Resource(&form),
                base: Base::Read(base),
                secrets: SecretCheck::Look,
            },
            &limits(),
        )
        .expect_err("refused");
    assert!(
        matches!(secret, WriteError::SuspectedSecretFields(found) if found[0].field == "/category")
    );

    let workspace = file.workspace(&limits());
    let document = workspace
        .documents()
        .iter()
        .find(|d| d.path == "spaces/lab/resources/g.yml")
        .expect("generated");
    let (form, _) = resource_form(&file);
    let refused = file
        .object_change(
            &ObjectChange {
                path: "spaces/lab/resources/g.yml",
                form: ObjectForm::Resource(&form),
                base: Base::Read(document.version),
                secrets: SecretCheck::Look,
            },
            &limits(),
        )
        .expect_err("refused");
    assert!(matches!(
        refused,
        WriteError::NotEditable(NotEditable::Generated)
    ));
}

#[test]
fn a_file_changed_on_disk_is_never_overwritten_and_the_conflict_compares() {
    let setup = setup(&[]);
    let mut file = open(&setup);
    let mut elsewhere = SingleFile::open(&setup.path, &limits()).expect("opens");
    let base = version_of(&file, NOTE);
    let theirs = elsewhere
        .note_change(
            &note(NOTE, "# Plan\n\nTheirs.\n", Base::Read(base)),
            &limits(),
        )
        .expect("checked");
    elsewhere
        .save(&theirs.edits(), &setup.store, &limits())
        .expect("saved elsewhere");
    let on_disk = std::fs::read(&setup.path).expect("read");

    let mine = file
        .note_change(
            &note(NOTE, "# Plan\n\nMine.\n", Base::Read(base)),
            &limits(),
        )
        .expect("checked");
    let Err(SaveError::Conflict(conflict)) = file.save(&mine.edits(), &setup.store, &limits())
    else {
        panic!("a conflict");
    };
    assert_eq!(std::fs::read(&setup.path).expect("read"), on_disk);
    assert!(!conflict.written);
    let comparison = conflict.comparison.expect("compared");
    assert!(comparison.needs_choice());
    assert!(comparison.conflicts().any(|d| matches!(
        &d.place,
        DiffPlace::Section { path, heading } if path == NOTE && heading == "# Plan"
    )));
}

#[test]
fn a_copy_is_saved_where_the_file_is_not_replaced() {
    let setup = setup(&[]);
    let file = open(&setup);
    let before = std::fs::read(&setup.path).expect("read");
    let base = version_of(&file, NOTE);
    let change = file
        .note_change(
            &note(NOTE, "# Plan\n\nCopy.\n", Base::Read(base)),
            &limits(),
        )
        .expect("checked");
    let copy = setup.path.with_file_name("work copy.leyline");
    file.save_copy(&change.edits(), &copy, &limits())
        .expect("copied");
    assert_eq!(std::fs::read(&setup.path).expect("read"), before);
    assert_eq!(
        text_in(&copy, NOTE).as_deref(),
        Some("# Plan\r\n\r\nCopy.\r\n")
    );
    assert!(matches!(
        file.save_copy(&change.edits(), &copy, &limits()),
        Err(SaveError::Edit {
            kind: ConflictKind::Exists,
            ..
        })
    ));
}

#[test]
fn drafts_of_a_file_are_kept_outside_its_folder() {
    let setup = setup(&[]);
    let file = open(&setup);
    let inside = Drafts::open(&setup.path.with_file_name("drafts")).expect("drafts");
    assert!(matches!(
        inside.for_file(&file, None),
        Err(DraftError::InsideWorkspace)
    ));
    let outside = Drafts::open(&setup.store_path.with_file_name("drafts")).expect("drafts");
    let drafts = outside
        .for_file(&file, Some("eeeeeeee-0000-4000-8000-000000000001"))
        .expect("drafts");
    drafts.save(NOTE, None, "draft").expect("saved");
    assert_eq!(drafts.load(NOTE).expect("loaded").text, "draft");
}

#[test]
fn a_local_volume_is_reported() {
    let setup = setup(&[]);
    let file = open(&setup);
    let volume = file.volume();
    assert_eq!(volume.kind, VolumeKind::Local, "{volume:?}");
    assert_ne!(volume.file_system, "");
    if volume.file_system == "apfs" {
        assert_eq!(volume.exchange, Exchange::Yes);
    }
}

#[test]
fn a_folder_with_a_syncthing_marker_is_a_synced_volume() {
    let setup = setup(&[]);
    std::fs::create_dir(setup.path.parent().expect("folder").join(".stfolder")).expect("marker");
    let file = open(&setup);
    assert_eq!(file.volume().kind, VolumeKind::Synced);
}

#[test]
fn a_rename_of_the_workspace_in_a_file_changes_only_its_name() {
    let setup = setup(&[]);
    let file = open(&setup);
    let base = version_of(&file, "leyline.yml");
    let change = file
        .workspace_rename_change("Renamed", base, &limits())
        .expect("change");
    assert_eq!(change.path, "leyline.yml");
    let text = String::from_utf8(change.bytes.clone().expect("bytes")).expect("text");
    assert_eq!(
        text,
        "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0000-4000-8000-000000000001\nname: Renamed\n"
    );
    let stale = file.workspace_rename_change("Again", Version::of(b"other"), &limits());
    assert!(
        matches!(&stale, Err(WriteError::Conflict(c)) if c.kind == ConflictKind::Changed),
        "{stale:?}"
    );
}
