//! Moving notes to the Trash and keeping drafts (ADR 0018, decided on
//! 2026-12-02).
//!
//! The Trash is the platform's: the shell moves the file there, between
//! [`OpenWorkspace::check_for_trash`] and [`OpenWorkspace::after_trash`],
//! which check it before and after so that a change in between is never
//! lost silently ([core: Moving a note to the Trash]). Drafts are local
//! state: the shell chooses their folder outside every workspace, and the
//! core refuses one inside the workspace.
//!
//! [core: Moving a note to the Trash]: ../../../README.md

use std::path::Path;
use std::sync::Arc;

use leyline_core::{Drafts, Version, WorkspaceDrafts};

use crate::OpenWorkspace;
use crate::convert;
use crate::types::{DraftFailure, NoteDraft, NoteWriteError};

/// A note that passed the checks before it is moved to the Trash.
#[derive(uniffi::Object)]
pub struct TrashTarget {
    check: leyline_core::TrashCheck,
}

#[uniffi::export]
impl TrashTarget {
    /// The note's path in the workspace.
    #[must_use]
    pub fn path(&self) -> String {
        self.check.path.clone()
    }

    /// Where the note is on this computer now: the file that the shell
    /// moves to the Trash, and nothing else.
    #[must_use]
    pub fn location(&self) -> String {
        self.check.location.display().to_string()
    }
}

// UniFFI passes owned values across the boundary, so arguments are owned.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl OpenWorkspace {
    /// Checks the note in `path` before the shell moves it to the Trash: it
    /// is still `base_version`, no git operation is in progress, and it is
    /// not protected. Reads files, so the shell calls it off its main
    /// thread, with the move and [`OpenWorkspace::after_trash`] right after.
    ///
    /// # Errors
    ///
    /// See [`NoteWriteError`]. Nothing is changed.
    pub fn check_for_trash(
        &self,
        path: String,
        base_version: String,
    ) -> Result<Arc<TrashTarget>, NoteWriteError> {
        let folder = self.writing_folder()?;
        let base = Version::parse(&base_version).ok_or(NoteWriteError::BadVersion)?;
        let check = self
            .view
            .workspace()
            .check_for_trash(folder, &path, base, &self.limits)?;
        Ok(Arc::new(TrashTarget { check }))
    }

    /// Checks what the shell moved to the Trash, now at `trashed_location`,
    /// and returns the workspace read again.
    ///
    /// # Errors
    ///
    /// `Conflict` with `Changed` if the note changed after the check: it was
    /// put back. `LeftInTrash` if what is in the Trash is not the note that
    /// was checked or not its version, and it was not put back.
    pub fn after_trash(
        &self,
        target: Arc<TrashTarget>,
        trashed_location: String,
    ) -> Result<Arc<OpenWorkspace>, NoteWriteError> {
        let folder = self.writing_folder()?;
        let workspace = self.view.workspace().after_trash(
            folder,
            &target.check,
            Path::new(&trashed_location),
            &self.limits,
        )?;
        Ok(self.reread(folder, workspace))
    }

    /// The drafts of this workspace in `drafts`, by a key made from the
    /// workspace folder's real path and its id.
    ///
    /// # Errors
    ///
    /// `InsideWorkspace` if the drafts folder is the workspace folder or
    /// inside it; `Other` for a workspace that was not read from a folder.
    pub fn drafts(&self, drafts: Arc<DraftFolder>) -> Result<Arc<NoteDrafts>, DraftFailure> {
        let Some(folder) = &self.folder else {
            return Err(DraftFailure::Other {
                message: "the workspace was not read from a folder".to_owned(),
            });
        };
        let path = std::fs::canonicalize(self.view.path())
            .unwrap_or_else(|_| Path::new(self.view.path()).to_path_buf());
        let id = self
            .view
            .workspace()
            .identity()
            .map(|(id, _)| id.as_str().to_owned());
        let inner = drafts.inner.for_workspace(folder, &path, id.as_deref())?;
        Ok(Arc::new(NoteDrafts { inner }))
    }
}

/// The folder of drafts on this computer.
#[derive(uniffi::Object)]
pub struct DraftFolder {
    inner: Drafts,
}

/// Opens the drafts folder at `path`, outside every workspace, and makes it,
/// readable only by this user, if it is missing.
///
/// # Errors
///
/// If it cannot be made or opened.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn open_drafts(path: String) -> Result<Arc<DraftFolder>, DraftFailure> {
    let inner = Drafts::open(Path::new(&path)).map_err(|e| DraftFailure::Other {
        message: e.to_string(),
    })?;
    Ok(Arc::new(DraftFolder { inner }))
}

/// The drafts of one workspace. Each call reads or writes one small file, so
/// the shell calls them off its main thread.
#[derive(uniffi::Object)]
pub struct NoteDrafts {
    inner: WorkspaceDrafts,
}

#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl NoteDrafts {
    /// Keeps `text` as the draft of `note`, based on `base_version`.
    ///
    /// # Errors
    ///
    /// See [`DraftFailure`].
    pub fn save(
        &self,
        note: String,
        base_version: Option<String>,
        text: String,
    ) -> Result<(), DraftFailure> {
        let base = match base_version {
            None => None,
            Some(v) => Some(Version::parse(&v).ok_or(DraftFailure::BadVersion)?),
        };
        Ok(self.inner.save(&note, base, &text)?)
    }

    /// The draft of `note`, if one is kept.
    #[must_use]
    pub fn load(&self, note: String) -> Option<NoteDraft> {
        self.inner.load(&note).map(convert::draft)
    }

    /// Every draft of the workspace, by note path.
    #[must_use]
    pub fn list(&self) -> Vec<NoteDraft> {
        self.inner.list().into_iter().map(convert::draft).collect()
    }

    /// Removes the draft of `note`, after Save or Cancel.
    ///
    /// # Errors
    ///
    /// An error from the system.
    pub fn remove(&self, note: String) -> Result<(), DraftFailure> {
        Ok(self.inner.remove(&note)?)
    }
}
