//! What one save changed, for the commit that follows it in a git
//! workspace (ADR 0029, section 1).
//!
//! Every write that succeeds can say which paths it wrote, created or
//! removed, what it did and to which objects. A shell turns the action and
//! the names into a one-line message in its interface language, and gives
//! the paths and the message to [`crate::GitWorkspace::commit_save`], which
//! commits those paths and nothing else. Nothing here runs git, so the
//! `leyline` command, which builds no git, can use the same type.

use std::collections::BTreeSet;

use crate::model::Kind;

use super::DeletionPlan;

/// What a save did.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum SaveAction {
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
    /// Undo of a deletion: what it removed and cleared is back.
    Restore,
    /// Links fixed in notes.
    FixLinks,
}

/// What one save changed: the action, the objects it names and every path
/// it wrote.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SavedChange {
    /// What the save did.
    pub action: SaveAction,
    /// The kind of the object it named first; `None` for a note.
    pub kind: Option<Kind>,
    /// The names of the objects, as written in the workspace, the main one
    /// first. A note's title, or its file name.
    pub names: Vec<String>,
    /// Every path the save wrote, created or removed, relative to the
    /// workspace, in path order, each once. Nothing else is committed.
    pub paths: Vec<String>,
}

impl SavedChange {
    /// A change of these paths.
    #[must_use]
    pub fn new(
        action: SaveAction,
        kind: Option<Kind>,
        names: Vec<String>,
        paths: impl IntoIterator<Item = String>,
    ) -> SavedChange {
        let paths: BTreeSet<String> = paths.into_iter().filter(|p| !p.is_empty()).collect();
        SavedChange {
            action,
            kind,
            names,
            paths: paths.into_iter().collect(),
        }
    }

    /// The deletion in `plan`, done: every file it removed, the space's
    /// folder for a space, and every file whose references it cleared.
    ///
    /// The folder stands only for the tracked files below it that are gone
    /// now ([`crate::GitWorkspace::commit_save`] never takes an untracked
    /// file through a folder), so files that git tracked and Leyline does
    /// not read, which the person saw in the plan, leave the history too.
    #[must_use]
    pub fn deletion(plan: &DeletionPlan) -> SavedChange {
        SavedChange::new(
            SaveAction::Delete,
            Some(plan.kind),
            vec![plan.name.clone()],
            removed_paths(plan).chain(plan.leaves()),
        )
    }

    /// Undo of the deletion in `plan`: the files Leyline read and removed,
    /// and the files whose references it put back. Never the space's
    /// folder: files in it that Leyline does not read, such as another
    /// tool's file or `.DS_Store`, come back from the Trash with it, but
    /// Leyline never wrote them, so they are not committed by themselves.
    #[must_use]
    pub fn restored(plan: &DeletionPlan) -> SavedChange {
        SavedChange::new(
            SaveAction::Restore,
            Some(plan.kind),
            vec![plan.name.clone()],
            removed_paths(plan),
        )
    }
}

/// Each removed file Leyline read, which can be outside the space, such as
/// a jump route in another space, and each file whose references were
/// cleared.
fn removed_paths(plan: &DeletionPlan) -> impl Iterator<Item = String> + '_ {
    plan.removed
        .iter()
        .map(|r| r.path.clone())
        .chain(plan.changed_files().into_iter().map(str::to_owned))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paths_are_sorted_once_and_never_empty() {
        let change = SavedChange::new(
            SaveAction::Change,
            None,
            vec!["Backups".to_owned()],
            [
                "b".to_owned(),
                "a".to_owned(),
                "b".to_owned(),
                String::new(),
            ],
        );
        assert_eq!(change.paths, ["a", "b"]);
    }
}
