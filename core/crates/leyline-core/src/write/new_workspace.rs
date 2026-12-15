//! Making a new workspace: writing its `leyline.yml` (issue #70).
//!
//! A new workspace is a folder with one file, `leyline.yml`, which holds its
//! kind, a new id and its name. It is written as a new space or resource
//! is: a private temporary file, a flush, and a rename that never replaces
//! a file. A folder that holds other files gets only `leyline.yml`; nothing
//! else in it is touched. A `leyline.yml` that is there already is never
//! overwritten.

use serde_json::{Map, Value};

use super::object::new_uuid;
use super::{
    Base, Folders, NewText, Step, Version, WriteError, WritePlace, git_check, good_new_name,
    write_in,
};
use crate::diagnostic::{Diagnostic, Severity};
use crate::layout::{Expected, Place};
use crate::limits::Limits;
use crate::model::{Id, Kind};
use crate::reader::RawFile;
use crate::source::{FolderSource, check_part};
use crate::write::NotAnObject;
use crate::yaml_edit;

/// The name of the workspace file at the top of a workspace.
const FILE: &str = "leyline.yml";

/// Where [`create_workspace`] writes `leyline.yml`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NewWorkspaceFolder<'a> {
    /// In the folder itself, which is there already and may hold other
    /// files.
    Here,
    /// In a new folder with this name, made inside the folder. A folder or
    /// file with that name that is there already is a conflict.
    New(&'a str),
}

/// A workspace that [`create_workspace`] made.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CreatedWorkspace {
    /// The new workspace's id: a new version 4 UUID.
    pub id: Id,
    /// The version of the `leyline.yml` that was written.
    pub version: Version,
}

/// Makes a workspace called `name`: writes `leyline.yml` with
/// `kind: workspace`, a new id and the name, in `folder` or in a new folder
/// inside it. Nothing else is written.
///
/// # Errors
///
/// - `Conflict` with `Exists` if `leyline.yml` is there already, or the new
///   folder is; `SimilarName` if a name differs from one there only in case
///   or Unicode form.
/// - `NotAnObject` with `BadName` if the new folder's name is not one that a
///   new folder may have, by the rules for a new space's folder.
/// - `Invalid` if the file would not pass its checks, such as for an empty
///   name.
/// - `GitOperation` while a git operation is in progress in the folder.
/// - `Unsafe`, `NoSpace` and `Io` as for any write.
///
/// After an error nothing is left: no file, and no folder that the call
/// made.
pub fn create_workspace(
    folder: &FolderSource,
    place: NewWorkspaceFolder<'_>,
    name: &str,
    limits: &Limits,
) -> Result<CreatedWorkspace, WriteError> {
    create_workspace_with(folder, place, name, limits, &mut |_| {})
}

pub(crate) fn create_workspace_with(
    folder: &FolderSource,
    place: NewWorkspaceFolder<'_>,
    name: &str,
    limits: &Limits,
    hook: &mut dyn FnMut(Step),
) -> Result<CreatedWorkspace, WriteError> {
    let folders = match place {
        NewWorkspaceFolder::Here => Vec::new(),
        NewWorkspaceFolder::New(child) => {
            if child.is_empty() || check_part(child).is_err() || child.contains('/') {
                return Err(WriteError::NotAnObject(NotAnObject::BadPath));
            }
            if !good_new_name(child) {
                return Err(WriteError::NotAnObject(NotAnObject::BadName));
            }
            vec![child]
        }
    };
    let id = Id(new_uuid()?);
    let text = workspace_text(&id, name);
    // Checked before any folder is made.
    check(&text, limits)?;
    let in_git = git_check(folder)?;
    let new_folder = !folders.is_empty();
    let target = WritePlace {
        folders,
        fixed: 0,
        // A new folder must be made by this call: one that is there already
        // may hold files that would join the new workspace.
        fresh: new_folder.then_some(0),
        name: FILE,
    };
    let mut dir = Folders::open(folder, &target, true)?;
    let result = write_in(
        &dir,
        FILE,
        Base::New,
        &mut NewText::Text(&text),
        limits,
        in_git,
        hook,
    );
    match result {
        Ok(_) => dir.sync_created(),
        Err(_) => dir.remove_created(),
    }
    Ok(CreatedWorkspace {
        id,
        version: result?,
    })
}

/// The text of a new `leyline.yml`, in the fixed order of a new file.
fn workspace_text(id: &Id, name: &str) -> String {
    let mut map = Map::new();
    map.insert("schema".to_owned(), Value::from("leyline/v0"));
    map.insert("kind".to_owned(), Value::from(Kind::Workspace.as_str()));
    map.insert("id".to_owned(), Value::from(id.as_str()));
    map.insert("name".to_owned(), Value::from(name));
    yaml_edit::render_new(&Value::Object(map))
}

/// Reads the new text as reading would, and refuses any error in it.
pub(crate) fn check(text: &str, limits: &Limits) -> Result<(), WriteError> {
    let raw = RawFile {
        path: FILE.to_owned(),
        place: Place {
            space: None,
            expected: Expected::Object(Kind::Workspace),
        },
        bytes: text.as_bytes().to_vec(),
    };
    let (_, problems) = crate::workspace::load(raw, limits);
    let errors: Vec<Diagnostic> = problems
        .into_iter()
        .filter(|p| p.severity() == Severity::Error)
        .collect();
    if errors.is_empty() {
        Ok(())
    } else {
        Err(WriteError::Invalid(errors))
    }
}

#[cfg(test)]
mod tests {
    use std::fs;

    use super::{NewWorkspaceFolder, create_workspace_with};
    use crate::limits::Limits;
    use crate::source::FolderSource;
    use crate::write::{ConflictKind, Step, WriteError};

    #[test]
    fn a_workspace_file_that_appears_during_the_write_is_kept() {
        let dir = tempfile::tempdir().expect("temp dir");
        let folder = FolderSource::open(dir.path()).expect("open");
        let theirs = "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0000-4000-8000-000000000001\nname: Theirs\n";
        let path = dir.path().join("leyline.yml");
        let error = create_workspace_with(
            &folder,
            NewWorkspaceFolder::Here,
            "Mine",
            &Limits::default(),
            &mut |step| {
                if step == Step::Commit {
                    fs::write(&path, theirs).expect("write");
                }
            },
        )
        .expect_err("refused");
        assert!(
            matches!(&error, WriteError::Conflict(c) if c.kind == ConflictKind::Exists),
            "{error:?}"
        );
        assert_eq!(fs::read_to_string(&path).expect("read"), theirs);
        let names: Vec<_> = fs::read_dir(dir.path())
            .expect("list")
            .map(|e| e.expect("entry").file_name())
            .collect();
        assert_eq!(names, ["leyline.yml"], "no temporary file is left");
    }
}
