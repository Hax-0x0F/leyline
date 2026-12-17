//! Locations and deletion through the adapter (issues #92 and #93), on a
//! copy of the macOS shell's example workspace and on a `.leyline` file
//! made when a test runs. The core's own tests cover every rule; these
//! check that the adapter passes plans, steps and errors on.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use leyline_core::{Base, FileEdit, Limits, SingleFile};
use leyline_ffi::deleting::{ClearedFieldKind, DeletionTarget, RemovedReason};
use leyline_ffi::objects::{NotEditableReason, ObjectWriteError, ProtocolDefault, SpaceForm};
use leyline_ffi::single_file::open_file;
use leyline_ffi::types::{AccessProtocol, FoundKind, Severity};
use leyline_ffi::{OpenWorkspace, default_limits, open_workspace};
use tempfile::TempDir;

const RACK: &str = "spaces/lab/locations/rack.yml";
const RACK_ID: &str = "eeeeeeee-0000-4000-8000-000000000011";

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

/// A copy of the example workspace, and a Trash folder next to it.
fn example_copy() -> (TempDir, PathBuf, PathBuf, Arc<OpenWorkspace>) {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("workspace");
    let trash = dir.path().join("Trash");
    copy(&example_path(), &root);
    fs::create_dir(&trash).unwrap();
    let workspace = open_workspace(root.to_str().unwrap().to_owned(), default_limits()).unwrap();
    (dir, root, trash, workspace)
}

fn errors(workspace: &OpenWorkspace) -> usize {
    workspace
        .report()
        .problems
        .iter()
        .filter(|p| p.severity == Severity::Error)
        .count()
}

#[test]
fn a_location_is_added_edited_and_suggested_through_the_adapter() {
    let (_dir, root, _, workspace) = example_copy();
    let path = workspace
        .suggest_location_path("lab".to_owned(), "Attic".to_owned())
        .expect("path");
    assert_eq!(path, "spaces/lab/locations/Attic.yml");
    let form = SpaceForm {
        name: "Attic".to_owned(),
        description: None,
        colour: None,
        tags: Vec::new(),
        defaults: vec![ProtocolDefault {
            protocol: AccessProtocol::Ssh,
            login: None,
            port: Some(2200),
            route: None,
        }],
    };
    let saved = workspace
        .save_location(path.clone(), form.clone(), None, false)
        .expect("saved");
    assert_eq!(saved.id.len(), 36);
    let edit = saved.workspace.edit_location(path.clone()).expect("form");
    assert_eq!(edit.form, form);
    let mut renamed = edit.form;
    renamed.name = "Loft".to_owned();
    let again = saved
        .workspace
        .save_location(path.clone(), renamed, Some(edit.version), false)
        .expect("renamed");
    assert_eq!(again.id, saved.id);
    assert!(
        fs::read_to_string(root.join(&path))
            .unwrap()
            .contains("name: Loft\n")
    );
    // A location's form is not a resource's.
    assert!(matches!(
        workspace.edit_location("spaces/lab/resources/nas01.yml".to_owned()),
        Err(ObjectWriteError::NotEditable {
            reason: NotEditableReason::NotChecked,
            ..
        })
    ));
}

#[test]
fn a_location_is_deleted_in_a_folder_and_undone() {
    let (_dir, root, trash, workspace) = example_copy();
    let before_errors = errors(&workspace);
    let router = fs::read_to_string(root.join("spaces/lab/resources/router01.yml")).unwrap();
    let deletion = workspace
        .plan_deletion(DeletionTarget::Object {
            path: RACK.to_owned(),
        })
        .expect("plan");
    let summary = deletion.summary();
    assert_eq!(summary.kind, FoundKind::Location);
    assert_eq!(summary.name, "Rack");
    assert!(!summary.gone_for_good);
    assert_eq!(summary.removed.len(), 1);
    assert_eq!(summary.removed[0].reason, RemovedReason::Target);
    assert_eq!(summary.cleared.len(), 4);
    assert!(
        summary
            .cleared
            .iter()
            .all(|c| c.field == ClearedFieldKind::Location && c.target_id == RACK_ID)
    );
    let places = workspace
        .start_deletion(Arc::clone(&deletion))
        .expect("started");
    assert_eq!(places.len(), 1);
    let landed = trash.join("rack.yml");
    fs::rename(&places[0], &landed).unwrap();
    let after = workspace
        .finish_deletion(Arc::clone(&deletion))
        .expect("finished");
    assert_eq!(errors(&after), before_errors);
    assert!(
        !fs::read_to_string(root.join("spaces/lab/resources/router01.yml"))
            .unwrap()
            .contains(RACK_ID)
    );
    // Undo: the shell moves the file back, the core the references.
    fs::rename(&landed, &places[0]).unwrap();
    let restored = after
        .restore_references(Arc::clone(&deletion))
        .expect("restored");
    assert_eq!(
        fs::read_to_string(root.join("spaces/lab/resources/router01.yml")).unwrap(),
        router
    );
    assert_eq!(errors(&restored), before_errors);
}

#[test]
fn a_finish_without_a_start_and_a_move_that_did_not_happen_are_errors() {
    let (_dir, _root, _, workspace) = example_copy();
    let deletion = workspace
        .plan_deletion(DeletionTarget::Space {
            folder: "office".to_owned(),
        })
        .expect("plan");
    assert!(matches!(
        workspace.finish_deletion(Arc::clone(&deletion)),
        Err(ObjectWriteError::Other { .. })
    ));
    workspace
        .start_deletion(Arc::clone(&deletion))
        .expect("started");
    assert!(matches!(
        workspace.finish_deletion(Arc::clone(&deletion)),
        Err(ObjectWriteError::Other { .. })
    ));
    workspace.restore_references(deletion).expect("put back");
}

#[test]
fn a_failed_move_records_nothing_to_commit_and_undo_names_only_leylines_files() {
    let (_dir, root, trash, _) = example_copy();
    // A file Leyline does not read, in the space's folder.
    fs::write(root.join("spaces/lab/scratch.txt"), "not Leyline's\n").unwrap();
    let workspace = open_workspace(root.to_str().unwrap().to_owned(), default_limits()).unwrap();
    let target = || DeletionTarget::Space {
        folder: "lab".to_owned(),
    };

    // The move to the Trash fails before anything moved: the shell puts
    // the references back, and nothing is left to commit (ADR 0029).
    let deletion = workspace.plan_deletion(target()).expect("plan");
    workspace
        .start_deletion(Arc::clone(&deletion))
        .expect("started");
    let after = workspace
        .restore_references(Arc::clone(&deletion))
        .expect("put back");
    assert_eq!(after.take_saved_change(), None);

    // A deletion that worked names the folder; its Undo names the files
    // Leyline read and the references it put back, never the folder or
    // the file it does not read.
    let deletion = after.plan_deletion(target()).expect("plan");
    let places = after
        .start_deletion(Arc::clone(&deletion))
        .expect("started");
    let mut landed = Vec::new();
    for (n, place) in places.iter().enumerate() {
        let to = trash.join(n.to_string());
        fs::rename(place, &to).unwrap();
        landed.push((PathBuf::from(place), to));
    }
    let deleted = after
        .finish_deletion(Arc::clone(&deletion))
        .expect("finished");
    let change = deleted.take_saved_change().expect("a deletion to commit");
    assert!(
        change.paths.contains(&"spaces/lab".to_owned()),
        "{change:?}"
    );
    for (from, to) in landed.iter().rev() {
        fs::rename(to, from).unwrap();
    }
    let restored = deleted
        .restore_references(Arc::clone(&deletion))
        .expect("restored");
    let change = restored.take_saved_change().expect("an Undo to commit");
    assert!(change.paths.contains(&"spaces/lab/space.yml".to_owned()));
    assert!(
        change
            .paths
            .iter()
            .all(|p| p != "spaces/lab" && !p.ends_with("scratch.txt")),
        "{change:?}"
    );
}

/// The end record of an empty ZIP archive.
const EMPTY_ZIP: &[u8] = b"PK\x05\x06\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0";

fn write_file(path: &Path, files: &[(&str, &str)]) {
    let empty = path.with_extension("empty");
    fs::write(&empty, EMPTY_ZIP).unwrap();
    let source = SingleFile::open(&empty, &Limits::default()).unwrap();
    let edits: Vec<FileEdit<'_>> = files
        .iter()
        .map(|(path, text)| FileEdit::Put {
            path,
            bytes: text.as_bytes(),
            base: Base::New,
        })
        .collect();
    source.save_copy(&edits, path, &Limits::default()).unwrap();
    fs::remove_file(&empty).unwrap();
}

#[test]
fn a_space_is_deleted_from_a_file_for_good_and_undo_brings_it_back() {
    let dir = tempfile::tempdir().unwrap();
    fs::create_dir(dir.path().join("files")).unwrap();
    let path = dir.path().join("files/work.leyline");
    let files = [
        (
            "leyline.yml",
            "schema: leyline/v0\nkind: workspace\nid: cccccccc-0000-4000-8000-000000000001\nname: W\n",
        ),
        (
            "spaces/lab/space.yml",
            "schema: leyline/v0\nkind: space\nid: cccccccc-0000-4000-8000-000000000002\nname: Lab\n",
        ),
        (
            "spaces/lab/resources/r1.yml",
            "schema: leyline/v0\nkind: resource\nid: cccccccc-0000-4000-8000-000000000010\nname: r1\ntype: device\n",
        ),
        ("spaces/lab/notes/plan.md", "# Plan\n"),
        (
            "spaces/office/space.yml",
            "schema: leyline/v0\nkind: space\nid: cccccccc-0000-4000-8000-000000000003\nname: Office\n",
        ),
        (
            "spaces/office/resources/app.yml",
            "schema: leyline/v0\nkind: resource\nid: cccccccc-0000-4000-8000-000000000020\nname: app\ntype: service\nlinks:\n  - relation: runs-on\n    space: cccccccc-0000-4000-8000-000000000002\n    resource: cccccccc-0000-4000-8000-000000000010\n",
        ),
    ];
    write_file(&path, &files);
    let file = open_file(
        path.display().to_string(),
        dir.path().join("store").display().to_string(),
        3,
        default_limits(),
    )
    .unwrap();
    let workspace = Arc::clone(&file).workspace();
    let deletion = workspace
        .plan_deletion(DeletionTarget::Space {
            folder: "lab".to_owned(),
        })
        .expect("plan");
    let summary = deletion.summary();
    assert!(summary.gone_for_good);
    assert_eq!(summary.removed.len(), 3);
    assert_eq!(
        summary.changed_files,
        vec!["spaces/office/resources/app.yml".to_owned()]
    );
    // A file is changed in one save, never through a folder's steps.
    assert!(workspace.start_deletion(Arc::clone(&deletion)).is_err());
    let change = file.deletion_change(Arc::clone(&deletion)).expect("change");
    let saved = Arc::clone(&file).save(change).expect("saved");
    assert!(
        !saved
            .workspace
            .has_document("spaces/lab/notes/plan.md".to_owned())
    );
    assert_eq!(errors(&saved.workspace), 0);
    let undo = file.restore_change(deletion).expect("undo");
    let back = Arc::clone(&file).save(undo).expect("saved");
    let links = back
        .workspace
        .edit_resource("spaces/office/resources/app.yml".to_owned())
        .expect("form")
        .form
        .links;
    assert_eq!(links.len(), 1);
}
