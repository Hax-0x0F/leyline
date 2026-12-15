//! Procedures through the adapter (issue #98), on a copy of the macOS
//! shell's example workspace. The core's own tests cover every rule; these
//! check that the adapter passes forms, text, moves and refusals on.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use leyline_ffi::deleting::{ClearedFieldKind, DeletionTarget};
use leyline_ffi::objects::ObjectWriteError;
use leyline_ffi::procedures::{ProcedureForm, new_procedure_text};
use leyline_ffi::types::{ConflictKind, Effect};
use leyline_ffi::{OpenWorkspace, default_limits, open_workspace};
use tempfile::TempDir;

const UPDATE: &str = "spaces/lab/procedures/update-routeros.md";
const ROUTER: &str = "eeeeeeee-0000-4000-8000-000000000020";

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

fn example_copy() -> (TempDir, Arc<OpenWorkspace>) {
    let dir = tempfile::tempdir().unwrap();
    copy(&example_path(), dir.path());
    let workspace =
        open_workspace(dir.path().to_str().unwrap().to_owned(), default_limits()).unwrap();
    (dir, workspace)
}

#[test]
fn a_new_procedure_for_a_resource_is_saved_with_its_sections_and_can_be_edited() {
    let (dir, workspace) = example_copy();
    let path = workspace
        .suggest_procedure_path(Some("lab".to_owned()), "Reboot router01".to_owned())
        .unwrap();
    assert_eq!(path, "spaces/lab/procedures/Reboot router01.md");
    let form = ProcedureForm {
        title: "Reboot router01".to_owned(),
        effect: Effect::Change,
        owner: "Lab".to_owned(),
        platforms: Vec::new(),
        resources: vec![ROUTER.to_owned()],
    };
    let saved = workspace
        .save_procedure(path.clone(), Some(form.clone()), None, None, false)
        .unwrap();
    let text = fs::read_to_string(dir.path().join(&path)).unwrap();
    assert!(text.ends_with(&format!(
        "---\n{}",
        new_procedure_text("Reboot router01".to_owned())
    )));
    let document = saved.workspace.document(path.clone()).unwrap();
    assert!(document.editable);
    assert!(document.problems.is_empty(), "{:?}", document.problems);
    let edit = saved.workspace.edit_procedure(path.clone()).unwrap();
    assert_eq!(edit.form, form);
    assert_eq!(edit.version, saved.version);
    // The text, then a conflict with the old version.
    let again = saved
        .workspace
        .save_procedure(
            path.clone(),
            None,
            Some("\n## Steps\n\nReboot.\n".to_owned()),
            Some(saved.version.clone()),
            false,
        )
        .unwrap();
    let error = again
        .workspace
        .save_procedure(
            path,
            None,
            Some("\nx\n".to_owned()),
            Some(saved.version),
            false,
        )
        .unwrap_err();
    assert!(
        matches!(
            error,
            ObjectWriteError::Conflict {
                kind: ConflictKind::Changed,
                ..
            }
        ),
        "{error:?}"
    );
}

#[test]
fn a_secret_in_the_text_comes_back_with_its_line() {
    let (_dir, workspace) = example_copy();
    let version = workspace.document(UPDATE.to_owned()).unwrap().version;
    let error = workspace
        .save_procedure(
            UPDATE.to_owned(),
            None,
            Some("\n## Steps\n\npassword=hunter22\n".to_owned()),
            Some(version),
            false,
        )
        .unwrap_err();
    let ObjectWriteError::SuspectedSecretsInText { found } = error else {
        panic!("{error:?}");
    };
    assert_eq!(found[0].line, 4);
}

#[test]
fn a_procedure_moves_and_a_shared_one_is_deleted_with_what_extends_it() {
    let (dir, workspace) = example_copy();
    let version = workspace.document(UPDATE.to_owned()).unwrap().version;
    let to = "spaces/lab/procedures/Update RouterOS.md".to_owned();
    let moved = workspace
        .move_procedure(UPDATE.to_owned(), to.clone(), version)
        .unwrap();
    assert!(moved.document(to).is_some());
    assert!(!dir.path().join(UPDATE).exists());
    let shared = "procedures/check-vpn-tunnel.md".to_owned();
    let deletion = moved
        .plan_deletion(DeletionTarget::Object {
            path: shared.clone(),
        })
        .unwrap();
    let summary = deletion.summary();
    assert_eq!(summary.path, shared);
    assert!(
        summary
            .cleared
            .iter()
            .all(|c| c.field == ClearedFieldKind::Extends)
    );
}
