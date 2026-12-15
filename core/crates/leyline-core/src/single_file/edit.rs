//! Notes, spaces, locations, resources and procedures in a `.leyline` file
//! (ADR 0015, ADR 0018, ADR 0023), and deleting spaces, locations, resources
//! and procedures.
//!
//! A change goes through the same checks as a write in a folder: the place
//! in the layout, names, the version it was based on, the look for secrets,
//! the form, the minimal edit of a YAML file and the check of the result.
//! What it makes is a [`FileChange`]: the new bytes of one file in the
//! archive, which [`SingleFile::save`] or [`SingleFile::save_copy`] then
//! write as a whole new archive. Checking and saving are apart so that the
//! same change can be saved as a copy where the file cannot be replaced.
//!
//! What differs from a folder:
//!
//! - **Conflicts come in two kinds.** A change based on another version of
//!   its file than the opened archive holds is a [`WriteError::Conflict`],
//!   as in a folder. A change of the archive on disk since it was opened is
//!   found by the save, which returns [`super::FileConflict`] with the
//!   comparison.
//! - **No git.** A `.leyline` file is never a git working tree, so conflict
//!   markers are ordinary text, as in a folder outside git.
//! - **Names** that differ only in case or Unicode form are compared with
//!   the paths in the archive, not with a folder on disk.

use std::collections::BTreeSet;

use super::{FileEdit, SingleFile};
use crate::limits::Limits;
use crate::model::Id;
use crate::reader::collision_key;
use crate::secrets::suspected_secrets;
use crate::source::Source;
use crate::workspace::Workspace;
use crate::write::{
    Base, Conflict, ConflictKind, DeleteTarget, DeletionPlan, NotWritable, NoteChange,
    ObjectChange, ProcedureChange, SecretCheck, Version, WriteError, editable_text, keep_form,
};

/// One checked change to a file in a `.leyline` file. Save it with
/// [`SingleFile::save`] or [`SingleFile::save_copy`], passing
/// [`FileChange::edits`].
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FileChange {
    /// The file's path in the workspace.
    pub path: String,
    /// The new bytes, or `None` for a removal.
    pub bytes: Option<Vec<u8>>,
    /// What the change was based on.
    pub base: Base,
    /// The file's version after the change, which the next change of it
    /// names; `None` for a removal.
    pub version: Option<Version>,
    /// For a space or resource, its id: new for a new object.
    pub id: Option<Id>,
    /// For a resource, its access entries' ids in the form's order.
    pub access: Vec<String>,
}

impl FileChange {
    /// The edit that [`SingleFile::save`] takes.
    #[must_use]
    pub fn edits(&self) -> Vec<FileEdit<'_>> {
        match (&self.bytes, self.base) {
            (Some(bytes), base) => vec![FileEdit::Put {
                path: &self.path,
                bytes,
                base,
            }],
            (None, Base::Read(base)) => vec![FileEdit::Remove {
                path: &self.path,
                base,
            }],
            // A removal always names a version; nothing to do otherwise.
            (None, Base::New) => Vec::new(),
        }
    }
}

impl SingleFile {
    /// Whether this file can be changed: the workspace in it must not open
    /// read-only, for any reason that [`crate::Report::read_only_reasons`]
    /// gives.
    ///
    /// # Errors
    ///
    /// [`NotWritable::ReadOnly`] with the reasons.
    pub fn can_write(&self, limits: &Limits) -> Result<(), NotWritable> {
        can_write(&self.workspace(limits))
    }

    /// Checks a note to save in this file, as [`Workspace::save_note`] does
    /// in a folder, and makes its new bytes.
    ///
    /// # Errors
    ///
    /// As [`Workspace::save_note`], without the errors that come from a
    /// folder on disk. Nothing is written.
    pub fn note_change(
        &self,
        change: &NoteChange<'_>,
        limits: &Limits,
    ) -> Result<FileChange, WriteError> {
        let workspace = self.workspace(limits);
        can_write(&workspace).map_err(WriteError::NotWritable)?;
        let new = change.base == Base::New;
        workspace
            .note_path(change.path, limits, new)
            .map_err(WriteError::NotANote)?;
        // As in a folder: the size first, which bounds the look for secrets.
        if change.text.len() as u64 > limits.max_file_size {
            return Err(WriteError::TooLarge {
                limit: limits.max_file_size,
            });
        }
        if change.secrets == SecretCheck::Look {
            let found = suspected_secrets(change.text);
            if !found.is_empty() {
                return Err(WriteError::SuspectedSecrets(found));
            }
        }
        let old = self.current(change.path, change.base, limits)?;
        if let Some(bytes) = &old
            && std::str::from_utf8(bytes).is_err()
        {
            return Err(WriteError::NotText);
        }
        let bytes = keep_form(old.as_deref(), change.text, limits)?;
        Ok(FileChange {
            path: change.path.to_owned(),
            version: Some(Version::of(&bytes)),
            bytes: Some(bytes),
            base: change.base,
            id: None,
            access: Vec::new(),
        })
    }

    /// Checks the removal of a note that is still the version `base`. The
    /// note's folders stay, as they need no entry in the archive.
    ///
    /// # Errors
    ///
    /// As [`Workspace::delete_note`], without the errors that come from a
    /// folder on disk. Nothing is written.
    pub fn note_removal(
        &self,
        path: &str,
        base: Version,
        limits: &Limits,
    ) -> Result<FileChange, WriteError> {
        let workspace = self.workspace(limits);
        can_write(&workspace).map_err(WriteError::NotWritable)?;
        workspace
            .note_path(path, limits, false)
            .map_err(WriteError::NotANote)?;
        self.current(path, Base::Read(base), limits)?;
        Ok(FileChange {
            path: path.to_owned(),
            bytes: None,
            base: Base::Read(base),
            version: None,
            id: None,
            access: Vec::new(),
        })
    }

    /// Checks a space or resource to save in this file, as
    /// [`Workspace::save_object`] does in a folder, and makes its new bytes:
    /// a minimal edit of an existing file, or a new file.
    ///
    /// # Errors
    ///
    /// As [`Workspace::save_object`], without the errors that come from a
    /// folder on disk. Nothing is written.
    pub fn object_change(
        &self,
        change: &ObjectChange<'_>,
        limits: &Limits,
    ) -> Result<FileChange, WriteError> {
        let workspace = self.workspace(limits);
        can_write(&workspace).map_err(WriteError::NotWritable)?;
        let prepared = workspace.prepare_object(change, limits)?;
        if let Some(fresh) = prepared.target.place.fresh {
            // A new space makes its folder. Files under that name already,
            // even without a readable space.yml, would join the new space.
            let folder = prepared.target.place.folders[..=fresh].join("/");
            if let Some(other) = self.taken_folder(&folder) {
                let mut conflict = Conflict::new(ConflictKind::Exists, None);
                conflict.other_name = Some(other);
                conflict.other_is_folder = true;
                return Err(WriteError::Conflict(conflict));
            }
        }
        let old = self.current(change.path, change.base, limits)?;
        let text = match (&prepared.new_text, &old) {
            (Some(text), _) => text.clone(),
            (None, Some(bytes)) => {
                if std::str::from_utf8(bytes).is_err() {
                    return Err(WriteError::NotText);
                }
                prepared.edit(&workspace, change.path, &editable_text(bytes), limits)?
            }
            (None, None) => {
                return Err(WriteError::Conflict(Conflict::new(
                    ConflictKind::Removed,
                    None,
                )));
            }
        };
        let bytes = keep_form(old.as_deref(), &text, limits)?;
        Ok(FileChange {
            path: change.path.to_owned(),
            version: Some(Version::of(&bytes)),
            bytes: Some(bytes),
            base: change.base,
            id: Some(prepared.id),
            access: prepared.access,
        })
    }

    /// Checks a procedure to save in this file, as
    /// [`Workspace::save_procedure`] does in a folder, and makes its new
    /// bytes: a minimal edit of the front matter and the new text after it,
    /// or a new file.
    ///
    /// # Errors
    ///
    /// As [`Workspace::save_procedure`], without the errors that come from
    /// a folder on disk. Nothing is written.
    pub fn procedure_change(
        &self,
        change: &ProcedureChange<'_>,
        limits: &Limits,
    ) -> Result<FileChange, WriteError> {
        let workspace = self.workspace(limits);
        can_write(&workspace).map_err(WriteError::NotWritable)?;
        let prepared = workspace.prepare_procedure(change, limits)?;
        let old = self.current(change.path, change.base, limits)?;
        let text = match (&prepared.new_text, &old) {
            (Some(text), _) => text.clone(),
            (None, Some(bytes)) => {
                if std::str::from_utf8(bytes).is_err() {
                    return Err(WriteError::NotText);
                }
                prepared.edit(&workspace, change.path, &editable_text(bytes), limits)?
            }
            (None, None) => {
                return Err(WriteError::Conflict(Conflict::new(
                    ConflictKind::Removed,
                    None,
                )));
            }
        };
        let bytes = keep_form(old.as_deref(), &text, limits)?;
        Ok(FileChange {
            path: change.path.to_owned(),
            version: Some(Version::of(&bytes)),
            bytes: Some(bytes),
            base: change.base,
            id: Some(prepared.id),
            access: Vec::new(),
        })
    }

    /// Plans the deletion of `target`, as [`Workspace::plan_deletion`] does
    /// in a folder. The files that go are kept in the plan, with their
    /// bytes, for Undo: a file has no Trash.
    ///
    /// # Errors
    ///
    /// As [`Workspace::plan_deletion`], without the errors that come from a
    /// folder on disk. Nothing is written.
    pub fn plan_deletion(
        &self,
        target: DeleteTarget<'_>,
        limits: &Limits,
    ) -> Result<DeletionPlan, WriteError> {
        let workspace = self.workspace(limits);
        can_write(&workspace).map_err(WriteError::NotWritable)?;
        let mut plan = workspace.plan(&self.source, target, limits)?;
        // Every file that goes, also one outside a deleted space's folder,
        // such as a jump route in another space through one of its
        // resources, whose references the plan clears.
        let mut paths: BTreeSet<String> = plan.removed.iter().map(|r| r.path.clone()).collect();
        if let Some(prefix) = plan.space_prefix() {
            // Every file in the space's folder goes, also one that is not
            // read, which the archive would otherwise keep.
            paths.extend(
                self.source
                    .file_paths()
                    .into_iter()
                    .filter(|p| p.starts_with(&prefix)),
            );
        }
        for path in paths {
            let bytes = self
                .source
                .read(&path, u64::MAX)
                .map_err(|_| WriteError::Conflict(Conflict::new(ConflictKind::Changed, None)))?;
            plan.kept.push((path, bytes));
        }
        Ok(plan)
    }

    /// The changes that make the deletion of `plan` in this file: every
    /// file that goes is removed and every changed file is put, in one
    /// save. Each names the version that was planned.
    ///
    /// # Errors
    ///
    /// `Conflict` if a file is no longer that version in the opened file.
    pub fn deletion_change(
        &self,
        plan: &DeletionPlan,
        limits: &Limits,
    ) -> Result<Vec<FileChange>, WriteError> {
        can_write(&self.workspace(limits)).map_err(WriteError::NotWritable)?;
        if let Some(prefix) = plan.space_prefix() {
            // The space's folder must hold what was planned: a file added
            // since would stay in a folder without its space.yml.
            let now: BTreeSet<String> = self
                .source
                .file_paths()
                .into_iter()
                .filter(|p| p.starts_with(&prefix))
                .collect();
            let planned: BTreeSet<String> = plan
                .kept
                .iter()
                .map(|(path, _)| path)
                .filter(|p| p.starts_with(&prefix))
                .cloned()
                .collect();
            if now != planned {
                return Err(WriteError::Conflict(Conflict::new(
                    ConflictKind::Changed,
                    None,
                )));
            }
        }
        let mut changes = Vec::new();
        for (path, bytes) in &plan.kept {
            let base = Version::of(bytes);
            self.current(path, Base::Read(base), limits)?;
            changes.push(removal(path, base));
        }
        for edit in &plan.edits {
            let base = Version::of(&edit.old);
            self.current(&edit.path, Base::Read(base), limits)?;
            changes.push(put(&edit.path, &edit.new, Base::Read(base)));
        }
        Ok(changes)
    }

    /// The changes that undo the deletion of `plan`: the files that went
    /// come back, and changed files get their old bytes if they still have
    /// the bytes the deletion wrote.
    ///
    /// # Errors
    ///
    /// `Conflict` if a file is at a path that the deletion emptied, or a
    /// changed file changed again.
    pub fn restore_change(
        &self,
        plan: &DeletionPlan,
        limits: &Limits,
    ) -> Result<Vec<FileChange>, WriteError> {
        can_write(&self.workspace(limits)).map_err(WriteError::NotWritable)?;
        let mut changes = Vec::new();
        for (path, bytes) in &plan.kept {
            self.current(path, Base::New, limits)?;
            changes.push(put(path, bytes, Base::New));
        }
        for edit in &plan.edits {
            let base = Version::of(&edit.new);
            self.current(&edit.path, Base::Read(base), limits)?;
            changes.push(put(&edit.path, &edit.old, Base::Read(base)));
        }
        Ok(changes)
    }

    /// The bytes at `path` in the opened archive, checked against `base`:
    /// nothing for [`Base::New`], where a name that differs only in case or
    /// Unicode form is a conflict too; that version for [`Base::Read`].
    fn current(
        &self,
        path: &str,
        base: Base,
        limits: &Limits,
    ) -> Result<Option<Vec<u8>>, WriteError> {
        let paths = self.source.file_paths();
        let here = paths.iter().any(|p| p == path);
        let bytes =
            if here {
                Some(self.source.read(path, limits.max_file_size).map_err(|_| {
                    WriteError::Conflict(Conflict::new(ConflictKind::Changed, None))
                })?)
            } else {
                None
            };
        let now = bytes.as_deref().map(Version::of);
        match (base, now) {
            (Base::New, Some(now)) => Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Exists,
                Some(now),
            ))),
            (Base::New, None) => match similar(&paths, path) {
                Some((other, folder)) => {
                    let mut conflict = Conflict::new(ConflictKind::SimilarName, None);
                    conflict.other_name = Some(other);
                    conflict.other_is_folder = folder;
                    Err(WriteError::Conflict(conflict))
                }
                None => Ok(None),
            },
            (Base::Read(_), None) => Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Removed,
                None,
            ))),
            (Base::Read(base), Some(now)) if base != now => Err(WriteError::Conflict(
                Conflict::new(ConflictKind::Changed, Some(now)),
            )),
            (Base::Read(_), Some(_)) => Ok(bytes),
        }
    }

    /// The name of a folder in the archive that is `folder`. One that
    /// differs only in case or Unicode form is a `SimilarName` conflict,
    /// found with the file's own path.
    fn taken_folder(&self, folder: &str) -> Option<String> {
        let prefix = format!("{folder}/");
        self.source
            .file_paths()
            .iter()
            .any(|p| p.starts_with(&prefix))
            .then(|| folder.rsplit('/').next().unwrap_or(folder).to_owned())
    }
}

impl Workspace {
    /// Whether this workspace, read from a `.leyline` file, can be changed
    /// through [`SingleFile`]: not when it opens read-only, for any reason
    /// that [`crate::Report::read_only_reasons`] gives. Reads only memory.
    ///
    /// # Errors
    ///
    /// [`NotWritable::ReadOnly`] with the reasons.
    pub fn writable_as_file(&self) -> Result<(), NotWritable> {
        can_write(self)
    }
}

/// A change that removes `path`, which had the version `base`.
fn removal(path: &str, base: Version) -> FileChange {
    FileChange {
        path: path.to_owned(),
        bytes: None,
        base: Base::Read(base),
        version: None,
        id: None,
        access: Vec::new(),
    }
}

/// A change that puts `bytes` at `path`.
fn put(path: &str, bytes: &[u8], base: Base) -> FileChange {
    FileChange {
        path: path.to_owned(),
        bytes: Some(bytes.to_vec()),
        base,
        version: Some(Version::of(bytes)),
        id: None,
        access: Vec::new(),
    }
}

/// Why nothing can be written in this workspace from a `.leyline` file.
fn can_write(workspace: &Workspace) -> Result<(), NotWritable> {
    let reasons = workspace.read_only_reasons();
    if reasons.is_empty() {
        Ok(())
    } else {
        Err(NotWritable::ReadOnly(reasons))
    }
}

/// A name on the way to the new file `path` that differs from a name in
/// the archive, in the same folder, only in case or Unicode form: that
/// other name, and whether it is a folder.
fn similar(paths: &[String], path: &str) -> Option<(String, bool)> {
    let new: Vec<&str> = path.split('/').collect();
    for other in paths {
        let parts: Vec<&str> = other.split('/').collect();
        for (i, (a, b)) in new.iter().zip(&parts).enumerate() {
            if a == b {
                continue;
            }
            if collision_key(a) == collision_key(b) {
                return Some(((*b).to_owned(), i + 1 < parts.len()));
            }
            break;
        }
    }
    None
}
