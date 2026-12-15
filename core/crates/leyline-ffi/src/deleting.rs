//! Deleting a space, a location or a resource (ADR 0023, proposed; decided
//! by the user on 2026-12-14 for issues #92 and #93).
//!
//! The shell plans a deletion with [`OpenWorkspace::plan_deletion`] and
//! shows its [`DeletionSummary`] in one confirmation: what goes and every
//! reference in other files that is cleared. In a folder it then calls
//! [`OpenWorkspace::start_deletion`], which writes the cleared references
//! and gives the places to move to the Trash, moves each one, and calls
//! [`OpenWorkspace::finish_deletion`]. If a move fails, or for Undo, it puts
//! the moved items back and calls [`OpenWorkspace::restore_references`]. In a
//! `.leyline` file the deletion is one save of
//! [`crate::single_file::OpenFile::deletion_change`], and Undo one save of
//! [`crate::single_file::OpenFile::restore_change`] ([core: Deleting]).
//!
//! [core: Deleting]: ../../../docs/writing-objects.md#deleting-spaces-locations-and-resources

use std::sync::{Arc, Mutex};

use leyline_core::model::Kind;
use leyline_core::{self as core, DeleteTarget};

use crate::OpenWorkspace;
use crate::objects::ObjectWriteError;
use crate::types::FoundKind;

/// What to delete.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum DeletionTarget {
    /// The space in the space folder `folder`, with everything in it.
    Space {
        /// The space folder, as in `spaces/<folder>`.
        folder: String,
    },
    /// The location, resource or procedure in the file `path`.
    Object {
        /// The file.
        path: String,
    },
}

/// Why a file goes.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum RemovedReason {
    /// It holds the object the person deletes.
    Target,
    /// It is in the folder of the space the person deletes.
    InSpace,
    /// An event of a resource that goes.
    EventOfResource,
    /// An `undo` event of an event that goes.
    UndoOfEvent,
    /// A jump route through a resource that goes.
    JumpRoute,
}

/// What a deletion clears in another file.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ClearedFieldKind {
    /// A resource's parent: it moves to the top level of its space.
    Parent,
    /// The location of a resource or a network.
    Location,
    /// A link to a resource in another space.
    Link,
    /// The resource of an evidence item of a found resource.
    Evidence,
    /// An item of a procedure's `applies_to.resources`.
    AppliesTo,
    /// The route of an access entry, a network or a default.
    Route,
    /// An option of an `any` route.
    RouteOption,
    /// A procedure's `extends`, which names a shared procedure that goes.
    Extends,
}

/// A file that a deletion removes.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct RemovedObject {
    /// The file.
    pub path: String,
    /// The kind of object in it, or `Note`.
    pub kind: FoundKind,
    /// The object's id, as written.
    pub id: Option<String>,
    /// The object's name, or a procedure's title, as written.
    pub name: Option<String>,
    /// Why it goes.
    pub reason: RemovedReason,
    /// For a resource, how many access entries it has.
    pub access_entries: u32,
}

/// A reference in another file that a deletion clears.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ClearedReference {
    /// The file that changes.
    pub path: String,
    /// The kind of object in it.
    pub kind: FoundKind,
    /// Its id, as written.
    pub id: Option<String>,
    /// Its name, or a procedure's title, as written.
    pub name: Option<String>,
    /// What is cleared.
    pub field: ClearedFieldKind,
    /// The id it named, of an object that goes.
    pub target_id: String,
}

/// Everything a deletion changes, for its one confirmation.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct DeletionSummary {
    /// `Space`, `Location`, `Resource` or `Procedure`.
    pub kind: FoundKind,
    /// The object's file; `spaces/<space>/space.yml` for a space.
    pub path: String,
    /// The space folder; empty for a shared procedure.
    pub space: String,
    /// The object's id, as written.
    pub id: Option<String>,
    /// The object's name.
    pub name: String,
    /// Every file that goes, the object's own first.
    pub removed: Vec<RemovedObject>,
    /// Every reference in another file that is cleared.
    pub cleared: Vec<ClearedReference>,
    /// For a space in a folder: files in its folder that Leyline does not
    /// read. They go with the folder.
    pub other_files: Vec<String>,
    /// The files whose references are cleared.
    pub changed_files: Vec<String>,
    /// Whether the files are gone for good: a `.leyline` file has no
    /// Trash. Undo still brings them back while the app runs.
    pub gone_for_good: bool,
}

/// A planned deletion. It keeps what Undo needs while the app runs.
#[derive(uniffi::Object)]
pub struct Deletion {
    plan: core::DeletionPlan,
    summary: DeletionSummary,
    check: Mutex<Option<core::DeletionCheck>>,
}

#[uniffi::export]
impl Deletion {
    /// What the deletion changes.
    #[must_use]
    pub fn summary(&self) -> DeletionSummary {
        self.summary.clone()
    }
}

impl Deletion {
    pub(crate) fn new(plan: core::DeletionPlan, gone_for_good: bool) -> Arc<Deletion> {
        let summary = summary(&plan, gone_for_good);
        Arc::new(Deletion {
            plan,
            summary,
            check: Mutex::new(None),
        })
    }

    pub(crate) fn plan(&self) -> &core::DeletionPlan {
        &self.plan
    }
}

// UniFFI passes owned values across the boundary, so arguments are owned.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl OpenWorkspace {
    /// Plans the deletion of `target`, in a folder or a `.leyline` file.
    /// Reads the files whose references are cleared and changes nothing,
    /// so the shell calls it off its main thread.
    ///
    /// # Errors
    ///
    /// See [`ObjectWriteError`]: `NotEditable` with `Generated` for a
    /// generated resource, `NotCleared` for a file that names the object and
    /// cannot be changed here, `Invalid` for a result with new errors.
    pub fn plan_deletion(&self, target: DeletionTarget) -> Result<Arc<Deletion>, ObjectWriteError> {
        let target = match &target {
            DeletionTarget::Space { folder } => DeleteTarget::Space(folder),
            DeletionTarget::Object { path } => DeleteTarget::Object(path),
        };
        if let Some(file) = &self.file {
            let plan = file.plan_deletion(target)?;
            return Ok(Deletion::new(plan, true));
        }
        let folder = self.writing_folder()?;
        let plan = self
            .view
            .workspace()
            .plan_deletion(folder, target, &self.limits)?;
        Ok(Deletion::new(plan, false))
    }

    /// Checks every file of `deletion` on disk and writes the cleared
    /// references, then gives the places on this computer that the shell
    /// moves to the Trash, in order. Only in a folder.
    ///
    /// # Errors
    ///
    /// See [`ObjectWriteError`]. Nothing is changed after an error.
    pub fn start_deletion(&self, deletion: Arc<Deletion>) -> Result<Vec<String>, ObjectWriteError> {
        let folder = self.writing_folder()?;
        let check = self
            .view
            .workspace()
            .start_deletion(folder, &deletion.plan, &self.limits)?;
        let places = check
            .items
            .iter()
            .map(|item| item.location.display().to_string())
            .collect();
        *deletion
            .check
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(check);
        Ok(places)
    }

    /// Checks, after the shell moved every place to the Trash, that each
    /// left the workspace unchanged, and returns the workspace read again.
    ///
    /// # Errors
    ///
    /// `LeftInTrash` if something changed in between: it stays in the
    /// Trash. `NotTrashed` if another program renamed an item in the
    /// workspace. `Other` if an item was not moved, or the deletion was not
    /// started.
    pub fn finish_deletion(
        &self,
        deletion: Arc<Deletion>,
    ) -> Result<Arc<OpenWorkspace>, ObjectWriteError> {
        let folder = self.writing_folder()?;
        let check = deletion
            .check
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .take()
            .ok_or(ObjectWriteError::Other {
                message: "the deletion was not started".to_owned(),
            })?;
        let workspace = self
            .view
            .workspace()
            .finish_deletion(folder, check, &self.limits)?;
        Ok(self.reread_saved(
            folder,
            workspace,
            core::SavedChange::deletion(&deletion.plan),
        ))
    }

    /// Puts back every reference that `deletion` cleared, in files that
    /// still have the text the deletion wrote, and returns the workspace
    /// read again. For Undo, and after a move to the Trash failed, once
    /// the shell put back what it moved. Only in a folder. The workspace
    /// carries a `Restore` change for Undo, and none after a failed move.
    ///
    /// # Errors
    ///
    /// The first error; the other files are still put back. A file changed
    /// since is a `Conflict` and keeps its change.
    pub fn restore_references(
        &self,
        deletion: Arc<Deletion>,
    ) -> Result<Arc<OpenWorkspace>, ObjectWriteError> {
        let folder = self.writing_folder()?;
        // Started and not finished: the move to the Trash failed, and the
        // shell put back what it moved.
        let move_failed = deletion
            .check
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .take()
            .is_some();
        let workspace =
            self.view
                .workspace()
                .restore_references(folder, &deletion.plan, &self.limits)?;
        if move_failed {
            // Nothing was deleted, so there is nothing to commit (ADR 0029,
            // section 1). The files the plan names may hold another tool's
            // uncommitted change, which Leyline never commits by itself.
            return Ok(self.reread(folder, workspace));
        }
        // Undo is a new commit of what is back.
        Ok(self.reread_saved(
            folder,
            workspace,
            core::SavedChange::restored(&deletion.plan),
        ))
    }
}

fn found_kind(kind: Option<Kind>) -> FoundKind {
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

fn summary(plan: &core::DeletionPlan, gone_for_good: bool) -> DeletionSummary {
    DeletionSummary {
        kind: found_kind(Some(plan.kind)),
        path: plan.path.clone(),
        space: plan.space.clone(),
        id: plan.id.as_ref().map(ToString::to_string),
        name: plan.name.clone(),
        removed: plan
            .removed
            .iter()
            .map(|r| RemovedObject {
                path: r.path.clone(),
                kind: found_kind(r.kind),
                id: r.id.as_ref().map(ToString::to_string),
                name: r.name.clone(),
                reason: match r.because {
                    core::RemovedBecause::Target => RemovedReason::Target,
                    core::RemovedBecause::EventOfResource => RemovedReason::EventOfResource,
                    core::RemovedBecause::UndoOfEvent => RemovedReason::UndoOfEvent,
                    core::RemovedBecause::JumpRoute => RemovedReason::JumpRoute,
                    _ => RemovedReason::InSpace,
                },
                access_entries: u32::try_from(r.access).unwrap_or(u32::MAX),
            })
            .collect(),
        cleared: plan
            .cleared
            .iter()
            .map(|c| ClearedReference {
                path: c.path.clone(),
                kind: found_kind(c.kind),
                id: c.id.as_ref().map(ToString::to_string),
                name: c.name.clone(),
                field: match c.field {
                    core::ClearedField::Parent => ClearedFieldKind::Parent,
                    core::ClearedField::Location => ClearedFieldKind::Location,
                    core::ClearedField::Link => ClearedFieldKind::Link,
                    core::ClearedField::Evidence => ClearedFieldKind::Evidence,
                    core::ClearedField::AppliesTo => ClearedFieldKind::AppliesTo,
                    core::ClearedField::RouteOption => ClearedFieldKind::RouteOption,
                    core::ClearedField::Extends => ClearedFieldKind::Extends,
                    _ => ClearedFieldKind::Route,
                },
                target_id: c.target.to_string(),
            })
            .collect(),
        other_files: plan.other_files.clone(),
        changed_files: plan
            .changed_files()
            .into_iter()
            .map(str::to_owned)
            .collect(),
        gone_for_good,
    }
}
