//! Making a new workspace through the adapter. The core's own tests cover
//! every rule; these check that the adapter passes the result and the
//! refusals on, and that the new folder opens as a workspace.

use std::fs;

use leyline_ffi::objects::{ObjectWriteError, create_workspace};
use leyline_ffi::types::ConflictKind;
use leyline_ffi::{default_limits, open_workspace};

#[test]
fn a_new_workspace_in_a_new_folder_opens_with_its_id_and_name() {
    let dir = tempfile::tempdir().unwrap();
    let parent = dir.path().to_string_lossy().into_owned();
    let created = create_workspace(
        parent,
        Some("Home lab".to_owned()),
        "Home lab".to_owned(),
        default_limits(),
    )
    .unwrap();
    assert_eq!(created.path, dir.path().join("Home lab").to_string_lossy());
    let workspace = open_workspace(created.path.clone(), default_limits()).unwrap();
    let info = workspace.info();
    assert_eq!(info.id.as_deref(), Some(created.id.as_str()));
    assert_eq!(info.name.as_deref(), Some("Home lab"));
    assert_eq!(workspace.report().summary.problems.errors, 0);
    assert!(
        workspace.note_writing().refusal.is_none(),
        "it can be edited"
    );
}

#[test]
fn an_existing_workspace_file_is_a_conflict_and_stays() {
    let dir = tempfile::tempdir().unwrap();
    let text = "schema: leyline/v0\nkind: workspace\nid: dddddddd-0000-4000-8000-000000000001\nname: Theirs\n";
    fs::write(dir.path().join("leyline.yml"), text).unwrap();
    let error = create_workspace(
        dir.path().to_string_lossy().into_owned(),
        None,
        "Mine".to_owned(),
        default_limits(),
    )
    .unwrap_err();
    assert!(
        matches!(
            error,
            ObjectWriteError::Conflict {
                kind: ConflictKind::Exists,
                ..
            }
        ),
        "{error:?}"
    );
    assert_eq!(
        fs::read_to_string(dir.path().join("leyline.yml")).unwrap(),
        text
    );
}

#[test]
fn a_folder_that_cannot_be_opened_is_another_error() {
    let dir = tempfile::tempdir().unwrap();
    let missing = dir.path().join("missing").to_string_lossy().into_owned();
    let error = create_workspace(missing, None, "Mine".to_owned(), default_limits()).unwrap_err();
    assert!(matches!(error, ObjectWriteError::Other { .. }), "{error:?}");
}
