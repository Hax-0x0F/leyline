//! Proofs of concept from the independent review of issue 57 (`.leyline`
//! files). Each test fails on the reviewed code and shows one finding; the
//! expected behaviour is what the assertion says.

mod zipkit;

use std::path::PathBuf;

use leyline_core::{
    ArchiveSource, Base, ChangedBy, ChoiceNeeded, DiffPlace, Limits, NoteChange, SaveError,
    SaveStore, SecretCheck, SingleFile, Version, compare_versions,
};
use zipkit::{Item, Zip};

const NOTE: &str = "spaces/lab/notes/plan.md";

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
        Item::file(NOTE, b"# Plan\n\nOld.\n"),
    ];
    items.extend(extra.iter().map(|(name, data)| Item::file(name, data)));
    items
}

struct Setup {
    _dir: tempfile::TempDir,
    path: PathBuf,
    store: SaveStore,
}

fn setup() -> Setup {
    let dir = tempfile::tempdir().expect("temp dir");
    std::fs::create_dir(dir.path().join("files")).expect("mkdir");
    let path = dir.path().join("files/work.leyline");
    std::fs::write(&path, Zip::new(items(&[])).build()).expect("write");
    let store = SaveStore::open(&dir.path().join("store"), 3).expect("store");
    Setup {
        _dir: dir,
        path,
        store,
    }
}

fn limits() -> Limits {
    Limits::default()
}

/// Opens as the FFI's `open_file` does: the opened version becomes the base.
fn open_at(path: &std::path::Path, store: &SaveStore) -> SingleFile {
    let file = SingleFile::open(path, &limits()).expect("opens");
    store
        .keep_base(file.path(), file.source().bytes())
        .expect("base");
    file
}

fn note_version(file: &SingleFile) -> Version {
    file.workspace(&limits())
        .documents()
        .iter()
        .find(|d| d.path == NOTE)
        .expect("note")
        .version
}

fn note(text: &'static str, base: Version) -> NoteChange<'static> {
    NoteChange {
        path: NOTE,
        text,
        base: Base::Read(base),
        secrets: SecretCheck::Look,
    }
}

/// Finding: two copies of Leyline on one computer share the store, so the
/// base that one copy keeps after its save is the version that the other
/// finds on disk. A newer file is then reported as an older version put back,
/// and the shell offers only Save a Copy and Keep Editing, with words that
/// say a sync tool undid saved work.
#[test]
fn a_newer_file_saved_by_another_copy_of_leyline_is_not_called_restored_older() {
    let setup = setup();
    let mut first = open_at(&setup.path, &setup.store);
    let mut second = open_at(&setup.path, &setup.store);
    let base = note_version(&first);

    let theirs = second
        .note_change(&note("# Plan\n\nSecond copy.\n", base), &limits())
        .expect("checked");
    second
        .save(&theirs.edits(), &setup.store, &limits())
        .expect("the second copy saves");

    let mine = first
        .note_change(&note("# Plan\n\nFirst copy.\n", base), &limits())
        .expect("checked");
    let Err(SaveError::Conflict(conflict)) = first.save(&mine.edits(), &setup.store, &limits())
    else {
        panic!("a conflict");
    };
    assert!(
        !conflict.restored_older,
        "a version saved by another copy of Leyline is newer, not an older one put back"
    );
}

/// Finding: a backup or base in the store opens as an ordinary `.leyline`
/// file and saves in place. The store later prunes it as one of its own
/// backups, so the person's saved change is deleted without a question.
#[test]
fn a_file_inside_the_store_is_never_saved_in_place() {
    let setup = setup();
    let mut file = open_at(&setup.path, &setup.store);
    let change = file
        .note_change(
            &note("# Plan\n\nFirst save.\n", note_version(&file)),
            &limits(),
        )
        .expect("checked");
    file.save(&change.edits(), &setup.store, &limits())
        .expect("saved");
    let backup = setup.store.backups(file.path()).expect("backups")[0]
        .path
        .clone();

    // The person opens the backup to get an old note back, and edits it.
    let mut opened = open_at(&backup, &setup.store);
    let edit = opened
        .note_change(
            &note("# Plan\n\nRecovered and edited.\n", note_version(&opened)),
            &limits(),
        )
        .expect("checked");
    let result = opened.save(&edit.edits(), &setup.store, &limits());
    if result.is_ok() {
        // What happens next: more saves of the original prune the backup
        // that now holds the person's edit.
        for text in [
            "# Plan\n\nA.\n",
            "# Plan\n\nB.\n",
            "# Plan\n\nC.\n",
            "# Plan\n\nD.\n",
        ] {
            let change = file
                .note_change(&note(text, note_version(&file)), &limits())
                .expect("checked");
            file.save(&change.edits(), &setup.store, &limits())
                .expect("saved");
        }
        assert!(
            backup.exists(),
            "the store deleted a file that the person saved their change in"
        );
    }
    assert!(
        matches!(result, Err(SaveError::StoreInside)),
        "a file in the store must not be saved in place: {result:?}"
    );
}

/// Finding: an object added on both sides with the same fields, whose bytes
/// differ (here a YAML comment), is reported as `Both`, the same change on
/// each side. Taking either side then loses the other's comment without a
/// choice. With a base, the same kind of change is never hidden.
#[test]
fn an_object_added_on_both_sides_with_other_bytes_is_not_the_same_change() {
    let id = "eeeeeeee-0000-4000-8000-000000000011";
    let new = |comment: &str| {
        format!(
            "schema: leyline/v0\nkind: resource\nid: {id}\n# {comment}\nname: new\ntype: device\naddress: 192.0.2.5\n"
        )
    };
    let side = |extra: Option<&str>| {
        let mut list = items(&[]);
        if let Some(text) = extra {
            list.push(Item::file("spaces/lab/resources/new.yml", text.as_bytes()));
        }
        ArchiveSource::from_bytes(Zip::new(list).build(), &limits()).expect("opens")
    };
    let comparison = compare_versions(
        Some(&side(None)),
        &side(Some(&new("mine"))),
        &side(Some(&new("theirs"))),
        &limits(),
    );
    let outcome = comparison
        .differences
        .iter()
        .find(|d| matches!(&d.place, DiffPlace::Object { id: i } if i == id))
        .map(|d| d.outcome);
    assert_eq!(
        outcome,
        Some(ChangedBy::Conflict(ChoiceNeeded::Both)),
        "{:?}",
        comparison.differences
    );
}

/// Not a finding: other ZIP readers read what the writer makes. Kept here
/// as evidence; it passes.
#[test]
fn other_zip_readers_read_a_saved_file() {
    let setup = setup();
    let mut file = open_at(&setup.path, &setup.store);
    let change = file
        .note_change(
            &note(
                "# Plan\n\n\u{e9}cole, a name in NFC.\n",
                note_version(&file),
            ),
            &limits(),
        )
        .expect("checked");
    file.save(&change.edits(), &setup.store, &limits())
        .expect("saved");
    let path = setup.path.to_str().expect("utf-8");
    for (tool, args) in [
        ("/usr/bin/unzip", vec!["-tq", path]),
        ("/usr/bin/zipinfo", vec!["-v", path]),
        ("/usr/bin/bsdtar", vec!["-tf", path]),
        ("python3", vec!["-I", "-m", "zipfile", "-t", path]),
    ] {
        let Ok(out) = std::process::Command::new(tool).args(&args).output() else {
            continue;
        };
        assert!(
            out.status.success(),
            "{tool}: {}{}",
            String::from_utf8_lossy(&out.stdout),
            String::from_utf8_lossy(&out.stderr)
        );
    }
}
