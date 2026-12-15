//! Making a new workspace: writing its `leyline.yml` (issue #70), and
//! renaming one (ADR 0030, section 5).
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
    Base, Conflict, ConflictKind, Folders, NewText, Step, Version, WriteError, WritePlace,
    editable_text, git_check, good_new_name, keep_form, write_in,
};
use crate::diagnostic::{Diagnostic, Severity};
use crate::layout::{Expected, Place};
use crate::limits::Limits;
use crate::model::{Id, Kind};
use crate::reader::RawFile;
use crate::single_file::{FileChange, SingleFile};
use crate::source::{FolderSource, Source, check_part};
use crate::workspace::Workspace;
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

impl Workspace {
    /// Changes the workspace's `name` in `leyline.yml`, which must still be
    /// `base`, as a write like any other: a minimal edit of the file, checked
    /// as reading does. The folder's name on disk stays.
    ///
    /// # Errors
    ///
    /// `Conflict` if the file changed since `base` was read; `Invalid` for a
    /// name the file cannot hold, such as an empty one; `NotEditable` for a
    /// file that the core cannot edit in place; `NotWritable`,
    /// `GitOperation`, `Unsafe`, `NoSpace` and `Io` as for any write.
    pub fn rename_workspace(
        &self,
        folder: &FolderSource,
        name: &str,
        base: Version,
        limits: &Limits,
    ) -> Result<Version, WriteError> {
        self.writable(folder).map_err(WriteError::NotWritable)?;
        let in_git = git_check(folder)?;
        let target = WritePlace {
            folders: Vec::new(),
            fixed: 0,
            fresh: None,
            name: FILE,
        };
        let dir = Folders::open(folder, &target, false)?;
        let mut edit = |current: &str| self.renamed_text(current, name, base, limits);
        write_in(
            &dir,
            FILE,
            Base::Read(base),
            &mut NewText::Edit(&mut edit),
            limits,
            in_git,
            &mut |_| {},
        )
    }

    /// The text of `leyline.yml` with `name`, a minimal edit of `current`.
    fn renamed_text(
        &self,
        current: &str,
        name: &str,
        base: Version,
        limits: &Limits,
    ) -> Result<String, WriteError> {
        let (raw, _) = self.editable(FILE, base)?;
        let mut value = raw.clone();
        let Some(map) = value.as_object_mut() else {
            return Err(WriteError::NotAnObject(NotAnObject::WrongKind));
        };
        map.insert("name".to_owned(), Value::from(name));
        let text = yaml_edit::edit(current, &value, limits).map_err(WriteError::NotEditable)?;
        check(&text, limits)?;
        Ok(text)
    }
}

impl SingleFile {
    /// Checks a new `name` for the workspace in this file, as
    /// [`Workspace::rename_workspace`] does in a folder, and makes the new
    /// bytes of its `leyline.yml`. The file's name on disk stays.
    ///
    /// # Errors
    ///
    /// As [`Workspace::rename_workspace`], without the errors that come from
    /// a folder on disk. Nothing is written.
    pub fn workspace_rename_change(
        &self,
        name: &str,
        base: Version,
        limits: &Limits,
    ) -> Result<FileChange, WriteError> {
        self.can_write(limits).map_err(WriteError::NotWritable)?;
        let workspace = self.workspace(limits);
        let old = self
            .source()
            .read(FILE, limits.max_file_size)
            .map_err(|_| WriteError::Conflict(Conflict::new(ConflictKind::Removed, None)))?;
        let now = Version::of(&old);
        if now != base {
            return Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Changed,
                Some(now),
            )));
        }
        if std::str::from_utf8(&old).is_err() {
            return Err(WriteError::NotText);
        }
        let text = workspace.renamed_text(&editable_text(&old), name, base, limits)?;
        let bytes = keep_form(Some(&old), &text, limits)?;
        Ok(FileChange {
            path: FILE.to_owned(),
            version: Some(Version::of(&bytes)),
            bytes: Some(bytes),
            base: Base::Read(base),
            id: None,
            access: Vec::new(),
        })
    }
}

/// Makes a `.leyline` file called `file_name` in `folder` (ADR 0015, ADR
/// 0030, section 1): an archive with one entry, a new `leyline.yml` with a
/// new id and `name`. The file is written only if no file has that name,
/// and read back with the checks of any `.leyline` file.
///
/// # Errors
///
/// `Conflict` with `Exists` if the name is taken; `NotAnObject` with
/// `BadName` for a name that is not a new file's ending in `.leyline`;
/// `Invalid` for a name that the workspace file cannot hold; `Io`.
pub fn create_file_workspace(
    folder: &FolderSource,
    file_name: &str,
    name: &str,
    limits: &Limits,
) -> Result<CreatedWorkspace, WriteError> {
    use std::io::Write;

    use rustix::fs::{Mode, OFlags};

    let good = file_name.len() > ".leyline".len()
        && file_name.ends_with(".leyline")
        && !file_name.contains('/')
        && check_part(file_name).is_ok()
        && good_new_name(file_name);
    if !good {
        return Err(WriteError::NotAnObject(NotAnObject::BadName));
    }
    let id = Id(new_uuid()?);
    let text = workspace_text(&id, name);
    check(&text, limits)?;
    let files = std::collections::BTreeMap::from([(FILE.to_owned(), text.clone().into_bytes())]);
    let bytes = crate::single_file::zip::write(&files)
        .map_err(|_| WriteError::NotAnObject(NotAnObject::BadPath))?;
    // The archive is read back as any `.leyline` file before it is written.
    crate::archive::ArchiveSource::from_bytes(bytes.clone(), limits)
        .map_err(|e| WriteError::Io(std::io::Error::other(e.to_string())))?;
    let fd = match rustix::fs::openat(
        folder.root(),
        file_name,
        OFlags::WRONLY | OFlags::CREATE | OFlags::EXCL | OFlags::NOFOLLOW | OFlags::CLOEXEC,
        Mode::from_raw_mode(0o666),
    ) {
        Ok(fd) => fd,
        Err(rustix::io::Errno::EXIST) => {
            return Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Exists,
                None,
            )));
        }
        Err(errno) => return Err(WriteError::Io(errno.into())),
    };
    let mut file = std::fs::File::from(fd);
    let written = file.write_all(&bytes).and_then(|()| file.sync_all());
    if let Err(error) = written {
        let _ = rustix::fs::unlinkat(folder.root(), file_name, rustix::fs::AtFlags::empty());
        return Err(WriteError::Io(error));
    }
    Ok(CreatedWorkspace {
        id,
        version: Version::of(text.as_bytes()),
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
