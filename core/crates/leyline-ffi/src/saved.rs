//! What a write changed, kept with the workspace it returns, so the shell
//! commits every save in one place (ADR 0029, section 1).
//!
//! Each write of a folder workspace returns the workspace read again; this
//! one carries the write's [`SavedChange`] until the shell takes it, once,
//! when it puts that workspace in place. A workspace read for any other
//! reason carries none.

use std::sync::Arc;

use leyline_core::model::Kind;
use leyline_core::{FolderSource, SaveAction, SavedChange};

use crate::OpenWorkspace;
use crate::types::FoundKind;

/// What a save did, for its commit message.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum SaveActionKind {
    /// A new object or note.
    Add,
    /// A changed object or note.
    Change,
    /// An object or note removed, with what went with it.
    Delete,
    /// A note moved to another folder.
    Move,
    /// A note renamed in its folder.
    Rename,
    /// Undo of a deletion.
    Restore,
    /// Links fixed in notes.
    FixLinks,
}

/// What one save changed: the shell writes the commit's one line from the
/// action, the kind and the names, and commits exactly the paths.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SavedChangeInfo {
    /// What the save did.
    pub action: SaveActionKind,
    /// The kind of the object it named first; `Note` for a note.
    pub kind: FoundKind,
    /// The objects' names as written in the workspace, the main one first.
    pub names: Vec<String>,
    /// Every path the save wrote, created or removed.
    pub paths: Vec<String>,
}

fn kind(kind: Option<Kind>) -> FoundKind {
    match kind {
        None => FoundKind::Note,
        Some(Kind::Workspace) => FoundKind::Workspace,
        Some(Kind::Space) => FoundKind::Space,
        Some(Kind::Location) => FoundKind::Location,
        Some(Kind::Network) => FoundKind::Network,
        Some(Kind::Route) => FoundKind::Route,
        Some(Kind::Resource) => FoundKind::Resource,
        Some(Kind::Procedure) => FoundKind::Procedure,
        Some(Kind::Event) => FoundKind::Event,
    }
}

impl From<SavedChange> for SavedChangeInfo {
    fn from(change: SavedChange) -> Self {
        SavedChangeInfo {
            action: match change.action {
                SaveAction::Add => SaveActionKind::Add,
                SaveAction::Delete => SaveActionKind::Delete,
                SaveAction::Move => SaveActionKind::Move,
                SaveAction::Rename => SaveActionKind::Rename,
                SaveAction::Restore => SaveActionKind::Restore,
                SaveAction::FixLinks => SaveActionKind::FixLinks,
                _ => SaveActionKind::Change,
            },
            kind: kind(change.kind),
            names: change.names,
            paths: change.paths,
        }
    }
}

impl OpenWorkspace {
    /// The workspace read again after a write that changed `change`.
    pub(crate) fn reread_saved(
        &self,
        folder: &Arc<FolderSource>,
        workspace: leyline_core::Workspace,
        change: SavedChange,
    ) -> Arc<OpenWorkspace> {
        let read = self.reread(folder, workspace);
        read.keep_change(change);
        read
    }

    /// Keeps what the write that returned this workspace changed.
    pub(crate) fn keep_change(&self, change: SavedChange) {
        if !change.paths.is_empty() {
            *self
                .change
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(change);
        }
    }

    /// The name of the note or object in `path` in this workspace, or its
    /// file name.
    pub(crate) fn name_of(&self, path: &str) -> String {
        self.view.workspace().document(path).map_or_else(
            || {
                path.rsplit('/')
                    .next()
                    .unwrap_or(path)
                    .trim_end_matches(".md")
                    .to_owned()
            },
            |d| d.title().to_owned(),
        )
    }
}

#[uniffi::export]
impl OpenWorkspace {
    /// What the write that returned this workspace changed, once: the next
    /// call gives `None`. The shell takes it when it puts the workspace in
    /// place, and in a git workspace commits it.
    #[must_use]
    pub fn take_saved_change(&self) -> Option<SavedChangeInfo> {
        self.change
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .take()
            .map(SavedChangeInfo::from)
    }
}
