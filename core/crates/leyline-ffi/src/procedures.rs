//! Writing procedures (issue #98): the front matter in a form, the text
//! after it in the note editor, a rename or move, and a new procedure with
//! the sections that the check expects. A deletion goes through
//! [`OpenWorkspace::plan_deletion`] with the procedure's file, as a
//! resource's does. In a `.leyline` file, [`crate::single_file::OpenFile`]
//! checks the same change with `procedure_change`.
//!
//! Each action is one function: [`OpenWorkspace::save_procedure`] for a new
//! procedure, its fields, its text or both, and
//! [`OpenWorkspace::move_procedure`] for a rename or move.

use std::fmt;
use std::sync::Arc;

use leyline_core::model::{self, Id, Object};
use leyline_core::{self as core, Base, ProcedureChange, SecretCheck, Version};

use crate::OpenWorkspace;
use crate::convert;
use crate::objects::{NotAnObjectReason, NotEditableReason, ObjectWriteError};
use crate::types::Effect;

/// The front matter of a procedure as a form. Other fields of the front
/// matter stay as they are: `extends`, `checked`, `sources`, `tags`, and the
/// `versions` and `tags` of `applies_to`.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ProcedureForm {
    /// The title, which must not be empty.
    pub title: String,
    /// What it says it does. It never grants access.
    pub effect: Effect,
    /// Who looks after it, which must not be empty.
    pub owner: String,
    /// Platforms it applies to, as resources' `platform`; an empty list
    /// leaves them out.
    pub platforms: Vec<String>,
    /// Ids of the resources it applies to; an empty list leaves them out.
    /// A procedure in a space may name only resources of its own space.
    pub resources: Vec<String>,
}

/// A procedure's front matter as a form, with the version it was read at.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ProcedureEdit {
    /// The procedure's file.
    pub path: String,
    /// The version to name when saving.
    pub version: String,
    /// The fields.
    pub form: ProcedureForm,
}

/// A procedure that was saved, and the workspace read again.
#[derive(Clone, uniffi::Record)]
pub struct SavedProcedure {
    /// The file.
    pub path: String,
    /// The version that was written. The next save names it.
    pub version: String,
    /// The procedure's id: new for a new procedure.
    pub id: String,
    /// The workspace read again. The shell uses it in place of the one it
    /// called.
    pub workspace: Arc<OpenWorkspace>,
}

impl fmt::Debug for SavedProcedure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SavedProcedure")
            .field("path", &self.path)
            .field("version", &self.version)
            .field("id", &self.id)
            .finish_non_exhaustive()
    }
}

/// The text of a new procedure called `title` after its front matter: the
/// title as a level-1 heading, then the five sections that the check
/// expects, with their headings in English, as the check reads them.
// UniFFI passes owned values across the boundary.
#[allow(clippy::needless_pass_by_value)]
#[must_use]
#[uniffi::export]
pub fn new_procedure_text(title: String) -> String {
    core::new_procedure_text(&title)
}

fn effect(value: Effect) -> model::Effect {
    match value {
        Effect::Read => model::Effect::Read,
        Effect::Change => model::Effect::Change,
        Effect::Destructive => model::Effect::Destructive,
    }
}

pub(crate) fn core_procedure(form: &ProcedureForm) -> core::ProcedureForm {
    core::ProcedureForm {
        title: form.title.clone(),
        effect: effect(form.effect),
        owner: form.owner.clone(),
        platforms: form.platforms.clone(),
        resources: form.resources.iter().cloned().map(Id).collect(),
    }
}

fn procedure_form(procedure: &model::Procedure) -> ProcedureForm {
    let form = core::ProcedureForm::of(procedure);
    ProcedureForm {
        title: form.title,
        effect: convert::effect(form.effect),
        owner: form.owner,
        platforms: form.platforms,
        resources: form.resources.into_iter().map(|r| r.0).collect(),
    }
}

// UniFFI passes owned values across the boundary, so arguments are owned.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl OpenWorkspace {
    /// The front matter of the procedure in `path` as a form. Reads only
    /// memory.
    ///
    /// # Errors
    ///
    /// `NotAnObject` with `NoSuchFile` if no procedure was read there;
    /// `NotEditable` with `NotChecked` if it does not pass its checks;
    /// `NotWritable` if nothing can be written here.
    pub fn edit_procedure(&self, path: String) -> Result<ProcedureEdit, ObjectWriteError> {
        if let Some(refusal) = self.refusal() {
            return Err(ObjectWriteError::NotWritable { refusal });
        }
        let document =
            self.view
                .workspace()
                .document(&path)
                .ok_or(ObjectWriteError::NotAnObject {
                    reason: NotAnObjectReason::NoSuchFile,
                })?;
        let Some(Object::Procedure(procedure)) = document.object() else {
            return Err(ObjectWriteError::NotEditable {
                reason: NotEditableReason::NotChecked,
                field: None,
                message: core::NotEditable::NotChecked.to_string(),
            });
        };
        Ok(ProcedureEdit {
            path,
            version: document.version.to_string(),
            form: procedure_form(procedure),
        })
    }

    /// Saves the procedure at `path`: its front matter from `form`, its
    /// text after the front matter from `text`, or both; `None` keeps that
    /// part as it is. `base_version` is the version it was read at, or
    /// `None` for a new procedure, which needs `form`, gets a new id and,
    /// without `text`, the sections that the check expects. The core looks
    /// for secrets in the fields, then in the text, unless
    /// `accept_suspected_secrets`. Writes files, so the shell calls it off
    /// its main thread.
    ///
    /// # Errors
    ///
    /// See [`ObjectWriteError`]: `SuspectedSecrets` for the fields,
    /// `SuspectedSecretsInText` for the text. Nothing is written after an
    /// error.
    pub fn save_procedure(
        &self,
        path: String,
        form: Option<ProcedureForm>,
        text: Option<String>,
        base_version: Option<String>,
        accept_suspected_secrets: bool,
    ) -> Result<SavedProcedure, ObjectWriteError> {
        let folder = self.writing_folder()?;
        let base = match base_version {
            None => Base::New,
            Some(v) => Base::Read(Version::parse(&v).ok_or(ObjectWriteError::BadVersion)?),
        };
        let form = form.as_ref().map(core_procedure);
        let change = ProcedureChange {
            path: &path,
            form: form.as_ref(),
            text: text.as_deref(),
            base,
            secrets: if accept_suspected_secrets {
                SecretCheck::Accepted
            } else {
                SecretCheck::Look
            },
        };
        let action = if base == Base::New {
            core::SaveAction::Add
        } else {
            core::SaveAction::Change
        };
        let saved = self
            .view
            .workspace()
            .save_procedure(folder, &change, &self.limits)?;
        let read = self.reread(folder, saved.workspace);
        // In a git workspace the save is one commit of its file (ADR 0029).
        read.keep_change(core::SavedChange::new(
            action,
            Some(model::Kind::Procedure),
            vec![read.name_of(&saved.path)],
            [saved.path.clone()],
        ));
        Ok(SavedProcedure {
            path: saved.path,
            version: saved.version.to_string(),
            id: saved.id.to_string(),
            workspace: read,
        })
    }

    /// Renames or moves the procedure at `from`, still `base_version`, to
    /// `to`: another name, another space's `procedures`, or the shared
    /// `procedures`. It keeps its id. Returns the workspace read again.
    /// Only in a folder, as for notes.
    ///
    /// # Errors
    ///
    /// See [`ObjectWriteError`]: `Invalid` if it would not pass the checks
    /// at `to`, such as one that names resources of its space moved to
    /// another; `Conflict` with `Exists` if `to` is taken.
    pub fn move_procedure(
        &self,
        from: String,
        to: String,
        base_version: String,
    ) -> Result<Arc<OpenWorkspace>, ObjectWriteError> {
        let folder = self.writing_folder()?;
        let base = Version::parse(&base_version).ok_or(ObjectWriteError::BadVersion)?;
        let name = self.name_of(&from);
        let workspace =
            self.view
                .workspace()
                .move_procedure(folder, &from, &to, base, &self.limits)?;
        let folder_of = |p: &str| p.rsplit_once('/').map_or("", |(f, _)| f).to_owned();
        let action = if folder_of(&from) == folder_of(&to) {
            core::SaveAction::Rename
        } else {
            core::SaveAction::Move
        };
        // One commit of the file that left and the file that came.
        Ok(self.reread_saved(
            folder,
            workspace,
            core::SavedChange::new(action, Some(model::Kind::Procedure), vec![name], [from, to]),
        ))
    }

    /// A free path for a new procedure called `title`, in the space folder
    /// `space`, or among the shared procedures for `None`. `None` if there
    /// is no such space.
    #[must_use]
    pub fn suggest_procedure_path(&self, space: Option<String>, title: String) -> Option<String> {
        self.view
            .workspace()
            .suggest_procedure_path(space.as_deref(), &title, &self.limits)
    }
}
