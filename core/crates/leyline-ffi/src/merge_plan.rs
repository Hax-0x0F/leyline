//! Merging a conflict by object and field, and the counts of changes in
//! words (ADR 0033, section 10), shaped for the shell.
//!
//! After a pull stops on a conflict, the shell asks for the plan
//! ([`GitRepo::merge_plan`]), shows what was combined and each place that
//! needs a choice, and asks again for a preview with the choices made so
//! far ([`GitRepo::merge_preview`]): it holds the result of each file and
//! the errors of Leyline's check, which block Finish. A click on Finish
//! calls [`GitRepo::finish_merge_plan`] with the plan's token and the
//! choices. Nothing is written or committed before that call, and it
//! refuses a plan that changed, a missing choice or a failing check before
//! it writes.
//!
//! The words of the interface are the shell's. A place is described by its
//! kind, the object's id or the file's path, and the field or heading.

use std::sync::Arc;

use leyline_core as core;

use crate::git::{
    CommitDone, ConflictFileInfo, ConflictText, GitFailure, GitRepo, MergeProblemInfo,
};
use crate::logins::Logins;

/// Where in a file a change or a choice is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum MergePlaceKind {
    /// A field of an object, or a section of a procedure's text
    /// (`(body) <heading>`).
    Field,
    /// A section of a note.
    Section,
    /// A whole object.
    Object,
    /// A whole note.
    Note,
    /// A whole file.
    File,
}

/// A place in a conflicted file.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct MergePlace {
    /// What it is.
    pub kind: MergePlaceKind,
    /// The object's id, for a field or an object.
    pub id: Option<String>,
    /// The file's path, for a section, a note or a file.
    pub path: Option<String>,
    /// The field, or the heading line of the section; empty for a whole
    /// object, note or file.
    pub name: String,
}

fn place(place: &core::DiffPlace) -> MergePlace {
    match place {
        core::DiffPlace::Field { id, field } => MergePlace {
            kind: MergePlaceKind::Field,
            id: Some(id.clone()),
            path: None,
            name: field.clone(),
        },
        core::DiffPlace::Section { path, heading } => MergePlace {
            kind: MergePlaceKind::Section,
            id: None,
            path: Some(path.clone()),
            name: heading.clone(),
        },
        core::DiffPlace::Object { id } => MergePlace {
            kind: MergePlaceKind::Object,
            id: Some(id.clone()),
            path: None,
            name: String::new(),
        },
        core::DiffPlace::Note { path } => MergePlace {
            kind: MergePlaceKind::Note,
            id: None,
            path: Some(path.clone()),
            name: String::new(),
        },
        core::DiffPlace::File { path } => MergePlace {
            kind: MergePlaceKind::File,
            id: None,
            path: Some(path.clone()),
            name: String::new(),
        },
        // Places added later are shown as a file without a path.
        _ => MergePlace {
            kind: MergePlaceKind::File,
            id: None,
            path: None,
            name: String::new(),
        },
    }
}

/// Who made a change that was combined.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum MergeChangedBy {
    /// This computer.
    Mine,
    /// The remote.
    Theirs,
    /// Both, in the same way.
    Both,
}

/// Why a place needs a choice.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum MergeChoiceWhy {
    /// Both sides changed it differently.
    BothChanged,
    /// One side deleted it and the other changed it.
    DeletedAndChanged,
    /// Both sides added it differently.
    BothAdded,
}

/// The side a person chose.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum MergeSide {
    /// This computer's version, or its deletion.
    Mine,
    /// The remote's version, or its deletion.
    Theirs,
}

impl From<MergeSide> for core::PlanSide {
    fn from(side: MergeSide) -> Self {
        match side {
            MergeSide::Mine => core::PlanSide::Mine,
            MergeSide::Theirs => core::PlanSide::Theirs,
        }
    }
}

/// One choice made.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct MergePick {
    /// [`MergeChoiceInfo::id`].
    pub id: u32,
    /// The side.
    pub side: MergeSide,
}

fn picks(picks: &[MergePick]) -> Vec<(u32, core::PlanSide)> {
    picks.iter().map(|p| (p.id, p.side.into())).collect()
}

/// A change that was combined without a choice.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct MergeChange {
    /// Where.
    pub place: MergePlace,
    /// Who made it.
    pub by: MergeChangedBy,
}

/// A place that needs the person's choice.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct MergeChoiceInfo {
    /// Pass it back in a [`MergePick`].
    pub id: u32,
    /// Where.
    pub place: MergePlace,
    /// Why.
    pub why: MergeChoiceWhy,
    /// The base's text of this place.
    pub base: Option<String>,
    /// This computer's text; `None` if it deleted the place.
    pub mine: Option<String>,
    /// The remote's text; `None` if it deleted the place.
    pub theirs: Option<String>,
}

/// One conflicted file in the plan.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct MergePlanFile {
    /// Its path.
    pub path: String,
    /// What was combined.
    pub changes: Vec<MergeChange>,
    /// What needs a choice.
    pub choices: Vec<MergeChoiceInfo>,
    /// For a file that is not Leyline's: its three versions, to resolve
    /// with `save_resolution` as before. Other files have `None`.
    pub by_hand: Option<ConflictFileInfo>,
}

/// The plan for the conflicts of a pull.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct MergePlanInfo {
    /// Pass it back with the choices. A plan whose token is out of date
    /// is refused (`SheetOutOfDate`).
    pub token: String,
    /// Each conflicted file.
    pub files: Vec<MergePlanFile>,
}

/// What a file becomes.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum MergeResultKind {
    /// A new text.
    Text,
    /// The file is deleted.
    Deleted,
    /// A choice is missing, or the choices do not fit together.
    Open,
}

/// One file of the preview.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct MergeResultInfo {
    /// Its path.
    pub path: String,
    /// What it becomes.
    pub kind: MergeResultKind,
    /// The text, for `Text`.
    pub text: Option<String>,
}

/// The merged result for the choices made so far.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct MergePreviewInfo {
    /// The choices that are not made.
    pub missing: Vec<u32>,
    /// Files whose choices do not fit together. The person chooses
    /// differently in them, such as one side for every place.
    pub unfit: Vec<String>,
    /// Errors of Leyline's check in the merged files. They block Finish.
    pub problems: Vec<MergeProblemInfo>,
    /// Files that another program changed while the merge waited. They
    /// block Finish.
    pub edited: Vec<String>,
    /// The resolved files.
    pub results: Vec<MergeResultInfo>,
    /// Every choice is made and fits the others, and the check passes.
    pub can_finish: bool,
}

/// What is not sent and what is waiting, in words, not commits.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SyncCountsInfo {
    /// Changes here that the remote does not have: "3 changes not sent".
    pub not_sent: u32,
    /// The remote has changes that are not here: "Changes from others
    /// are waiting". As of the last fetch.
    pub changes_waiting: bool,
}

fn conflict_text(side: core::ConflictSide) -> ConflictText {
    ConflictText {
        text: side.text,
        size: side.size,
    }
}

fn by_hand(file: core::ConflictFile) -> ConflictFileInfo {
    ConflictFileInfo {
        path: file.path,
        leyline: file.leyline,
        base: file.base.map(conflict_text),
        ours: file.ours.map(conflict_text),
        theirs: file.theirs.map(conflict_text),
        working: file.working.map(conflict_text),
        working_version: file.working_version.map(|v| v.to_string()),
    }
}

fn plan_file(file: core::PlanFile) -> MergePlanFile {
    MergePlanFile {
        changes: file
            .changes
            .iter()
            .map(|c| MergeChange {
                place: place(&c.place),
                by: match c.by {
                    core::ChangedBy::Mine => MergeChangedBy::Mine,
                    core::ChangedBy::Theirs => MergeChangedBy::Theirs,
                    _ => MergeChangedBy::Both,
                },
            })
            .collect(),
        choices: file
            .choices
            .into_iter()
            .map(|c| MergeChoiceInfo {
                id: c.id,
                place: place(&c.place),
                why: match c.why {
                    core::ChoiceNeeded::DeletedAndChanged => MergeChoiceWhy::DeletedAndChanged,
                    core::ChoiceNeeded::NoBase => MergeChoiceWhy::BothAdded,
                    _ => MergeChoiceWhy::BothChanged,
                },
                base: c.base,
                mine: c.mine,
                theirs: c.theirs,
            })
            .collect(),
        by_hand: file.manual.map(by_hand),
        path: file.path,
    }
}

#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl GitRepo {
    /// The conflicts of a pull merged by object and field: what was
    /// combined, and each place that needs a choice. Reads only.
    ///
    /// # Errors
    ///
    /// `NotMerging` outside a merge.
    pub fn merge_plan(&self) -> Result<MergePlanInfo, GitFailure> {
        let plan = self
            .inner
            .merge_plan(self.limits())
            .map_err(|e| self.failure(e))?;
        Ok(MergePlanInfo {
            token: plan.token,
            files: plan.files.into_iter().map(plan_file).collect(),
        })
    }

    /// The result for `picks` and Leyline's check on it. Writes nothing.
    ///
    /// # Errors
    ///
    /// `SheetOutOfDate` if the conflicts are not those of `token`.
    pub fn merge_preview(
        &self,
        token: String,
        picks: Vec<MergePick>,
    ) -> Result<MergePreviewInfo, GitFailure> {
        let preview = self
            .inner
            .merge_preview(&token, &self::picks(&picks), self.limits())
            .map_err(|e| self.failure(e))?;
        let can_finish = preview.can_finish();
        Ok(MergePreviewInfo {
            edited: preview.edited,
            missing: preview.missing,
            unfit: preview.unfit,
            problems: preview
                .problems
                .into_iter()
                .map(MergeProblemInfo::from)
                .collect(),
            results: preview
                .results
                .into_iter()
                .map(|r| match r.outcome {
                    core::PlanOutcome::Text(text) => MergeResultInfo {
                        path: r.path,
                        kind: MergeResultKind::Text,
                        text: Some(text),
                    },
                    core::PlanOutcome::Deleted => MergeResultInfo {
                        path: r.path,
                        kind: MergeResultKind::Deleted,
                        text: None,
                    },
                    core::PlanOutcome::Open => MergeResultInfo {
                        path: r.path,
                        kind: MergeResultKind::Open,
                        text: None,
                    },
                })
                .collect(),
            can_finish,
        })
    }

    /// Finish: the person confirmed the plan with these choices. Writes the
    /// resolved files and commits the merge, after the plan, the choices
    /// and the check have been verified, with nothing written before.
    ///
    /// # Errors
    ///
    /// `SheetOutOfDate` for a plan that changed, `ChoicesMissing` for files
    /// with a choice not made, `ChoicesDoNotFit` for files whose choices do
    /// not fit together, `Unresolved` for files left to resolve by hand, and
    /// `CheckFailed` with the problems that block Finish.
    pub fn finish_merge_plan(
        &self,
        token: String,
        picks: Vec<MergePick>,
        logins: Arc<Logins>,
    ) -> Result<CommitDone, GitFailure> {
        let commit = self
            .inner
            .finish_merge_plan(
                &token,
                &self::picks(&picks),
                &logins.git_local(),
                self.limits(),
            )
            .map_err(|e| self.failure(e))?;
        Ok(CommitDone {
            commit,
            workspace: self.reread()?,
        })
    }

    /// How many changes are not sent, and whether changes from others are
    /// waiting, as of the last fetch. Reads only the repository.
    ///
    /// # Errors
    ///
    /// `NoUpstream` for a workspace with no remote.
    pub fn sync_counts(&self) -> Result<SyncCountsInfo, GitFailure> {
        let counts = self.inner.sync_counts().map_err(|e| self.failure(e))?;
        Ok(SyncCountsInfo {
            not_sent: counts.not_sent,
            changes_waiting: counts.changes_waiting,
        })
    }
}
