//! Links in notes (ADR 0018, decided on 2026-12-04): finding and resolving
//! them, writing new ones, and the proposals that fix them.
//!
//! Every call that only reads uses the workspace in memory and opens
//! nothing. A proposal writes nothing: the shell shows it, and only after
//! the person's confirmation passes it back to
//! [`OpenWorkspace::save_link_edits`] or [`OpenWorkspace::move_note`], which
//! save through the ordinary note writes ([core: links in notes]).
//!
//! Text positions are given twice: in UTF-8 bytes, which the core uses and
//! which [`OpenWorkspace::propose_link_fix`] takes back, and in UTF-16 code
//! units, which `NSString` and `NSTextView` use.
//!
//! [core: links in notes]: ../../../docs/note-links.md

use std::fmt;
use std::sync::Arc;

use leyline_core::{self as core, SecretCheck, Version};

use crate::OpenWorkspace;
use crate::convert;
use crate::types::{NoteWriteError, SuspectedSecret};

/// How a link is written.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum LinkForm {
    /// `[text](destination)`.
    Inline,
    /// `![text](destination)`. Never loaded.
    Image,
    /// `[text][label]`, `[label][]` or `[label]`; its destination is in a
    /// definition, which a fix changes for every use.
    Reference,
    /// `[label]: destination` on a line of its own.
    Definition,
    /// `<https://…>` or `<name@example.com>`.
    Autolink,
}

/// What a link's destination names.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum LinkTarget {
    /// An object, by the id in the fragment.
    Object {
        /// The path as written, decoded, relative to the note.
        path: String,
        /// The object's id.
        id: String,
        /// One access entry's id.
        access: Option<String>,
    },
    /// Another note, by its relative path.
    Note {
        /// The path as written, decoded, relative to the note.
        path: String,
        /// The fragment after `#`, kept but not checked.
        fragment: Option<String>,
    },
    /// An `http` or `https` address. Show it before opening it.
    Web {
        /// The address as written.
        url: String,
    },
    /// An e-mail address.
    Mail {
        /// The address, without `mailto:`.
        address: String,
    },
    /// Anything else, which Leyline does not open.
    Other,
}

/// Why a link leads nowhere.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum BrokenLink {
    /// The path is absolute or goes above the workspace folder.
    OutsideWorkspace,
    /// No object has the id.
    NoObject,
    /// Several objects have the id.
    SeveralObjects,
    /// No file was read at the path.
    NoFile,
}

/// What a link leads to.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum LinkState {
    /// An object, opened by its id. A click opens its details, never a
    /// connection.
    Object {
        /// The object's file now.
        path: String,
        /// Its kind (`resource`, `procedure`, …), if valid.
        kind: Option<String>,
        /// The fixed destination when the link's path is out of date.
        stale_destination: Option<String>,
        /// The access entry named is gone; the object opens instead.
        access_missing: bool,
    },
    /// A note or procedure file at the link's path.
    Note {
        /// Its path in the workspace.
        path: String,
    },
    /// Leads nowhere.
    Broken {
        /// Why.
        reason: BrokenLink,
        /// Notes with the same file name, to offer as a fix.
        suggestions: Vec<String>,
    },
    /// Web, mail and other links.
    NotResolved,
}

/// A link in a note, resolved.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct NoteLink {
    /// The whole link, in UTF-8 bytes.
    pub start: u64,
    /// Its end, in UTF-8 bytes.
    pub end: u64,
    /// The destination as written, in UTF-8 bytes; pass this start to
    /// `propose_link_fix`.
    pub destination_start: u64,
    /// The destination's end, in UTF-8 bytes.
    pub destination_end: u64,
    /// The whole link, in UTF-16 code units.
    pub utf16_start: u64,
    /// Its end, in UTF-16 code units.
    pub utf16_end: u64,
    /// The line, from 1.
    pub line: u32,
    /// How it is written.
    pub form: LinkForm,
    /// What it names.
    pub target: LinkTarget,
    /// What it leads to.
    pub state: LinkState,
    /// Broken, or its path to an object is out of date.
    pub needs_fix: bool,
}

/// A link that needs a fix, and its note.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct LinkToFix {
    /// The note's path.
    pub note: String,
    /// The link.
    pub link: NoteLink,
}

/// One destination that a proposal changes.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct LinkChange {
    /// The line, from 1, before the change.
    pub line: u32,
    /// The destination as written.
    pub before: String,
    /// The destination after the change.
    pub after: String,
}

/// A proposed new text for one note, with links fixed. Show `changes` and
/// pass it back only after the person confirms.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct LinkEdit {
    /// The note's path.
    pub path: String,
    /// The version the proposal was made from.
    pub base_version: String,
    /// The whole new text.
    pub text: String,
    /// What changes.
    pub changes: Vec<LinkChange>,
}

/// A proposed rename or move of a note, with the links it needs fixed.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct NoteMoveProposal {
    /// The note's path now.
    pub from: String,
    /// Its new path.
    pub to: String,
    /// The version that was read.
    pub base_version: String,
    /// The note's own links fixed for its new folder; saved at `to`.
    pub own: Option<LinkEdit>,
    /// Notes that link to it, with those links fixed.
    pub edits: Vec<LinkEdit>,
    /// Files that link to it but are not written by Leyline, such as
    /// procedures: tell the person their links will break.
    pub unfixed: Vec<String>,
}

/// A note of a proposal whose text looks like it holds secrets.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct NoteSuspectedSecrets {
    /// The note's path.
    pub path: String,
    /// Each line and what it looks like.
    pub found: Vec<SuspectedSecret>,
}

/// A note of a proposal that was saved.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SavedLinkNote {
    /// Its path.
    pub path: String,
    /// The version written.
    pub version: String,
}

/// A note of a proposal that was not saved.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FailedLinkNote {
    /// Its path.
    pub path: String,
    /// Why, as for a single save.
    pub error: NoteWriteError,
}

/// What a confirmed proposal saved.
#[derive(Clone, uniffi::Record)]
pub struct LinksSaved {
    /// The workspace read again; the shell uses it in place of the old one.
    pub workspace: Arc<OpenWorkspace>,
    /// The notes saved. After a move, the moved note's own fixes are under
    /// its new path.
    pub saved: Vec<SavedLinkNote>,
    /// The notes not saved, such as one changed by another program; their
    /// links are listed again by `links_to_fix`.
    pub failed: Vec<FailedLinkNote>,
}

impl fmt::Debug for LinksSaved {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("LinksSaved")
            .field("saved", &self.saved)
            .field("failed", &self.failed)
            .finish_non_exhaustive()
    }
}

/// Why nothing of a proposal was saved.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Error)]
pub enum LinkSaveFailure {
    /// Texts look like they hold secrets. Nothing was written. Save again
    /// with `accept_suspected_secrets` only after the person chose to.
    SuspectedSecrets {
        /// Each note and its places.
        notes: Vec<NoteSuspectedSecrets>,
    },
    /// A check before any write, or the move itself, failed. Nothing was
    /// written, except as the error says for a move.
    Write {
        /// Why.
        error: NoteWriteError,
    },
}

impl fmt::Display for LinkSaveFailure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for LinkSaveFailure {}

impl From<core::LinkSaveError> for LinkSaveFailure {
    fn from(error: core::LinkSaveError) -> Self {
        match error {
            core::LinkSaveError::SuspectedSecrets(notes) => LinkSaveFailure::SuspectedSecrets {
                notes: notes
                    .into_iter()
                    .map(|n| NoteSuspectedSecrets {
                        path: n.path,
                        found: n
                            .found
                            .into_iter()
                            .map(|s| SuspectedSecret {
                                line: s.line,
                                kind: convert::secret_kind(s.kind),
                            })
                            .collect(),
                    })
                    .collect(),
            },
            core::LinkSaveError::Write(error) => LinkSaveFailure::Write {
                error: error.into(),
            },
            other => LinkSaveFailure::Write {
                error: NoteWriteError::Other {
                    message: other.to_string(),
                },
            },
        }
    }
}

fn bad_version() -> LinkSaveFailure {
    LinkSaveFailure::Write {
        error: NoteWriteError::BadVersion,
    }
}

fn form(value: core::LinkForm) -> LinkForm {
    match value {
        core::LinkForm::Inline => LinkForm::Inline,
        core::LinkForm::Image => LinkForm::Image,
        core::LinkForm::Reference => LinkForm::Reference,
        core::LinkForm::Definition => LinkForm::Definition,
        _ => LinkForm::Autolink,
    }
}

fn target(value: core::LinkTarget) -> LinkTarget {
    match value {
        core::LinkTarget::Object { path, id, access } => LinkTarget::Object { path, id, access },
        core::LinkTarget::Note { path, fragment } => LinkTarget::Note { path, fragment },
        core::LinkTarget::Web { url } => LinkTarget::Web { url },
        core::LinkTarget::Mail { address } => LinkTarget::Mail { address },
        _ => LinkTarget::Other,
    }
}

fn state(value: core::LinkState) -> LinkState {
    match value {
        core::LinkState::Object {
            path,
            kind,
            stale,
            access_missing,
        } => LinkState::Object {
            path,
            kind: kind.map(|k| k.as_str().to_owned()),
            stale_destination: stale,
            access_missing,
        },
        core::LinkState::Note { path } => LinkState::Note { path },
        core::LinkState::Broken {
            reason,
            suggestions,
        } => LinkState::Broken {
            reason: match reason {
                core::Broken::OutsideWorkspace => BrokenLink::OutsideWorkspace,
                core::Broken::NoObject => BrokenLink::NoObject,
                core::Broken::SeveralObjects => BrokenLink::SeveralObjects,
                _ => BrokenLink::NoFile,
            },
            suggestions,
        },
        _ => LinkState::NotResolved,
    }
}

/// Byte positions in `text` as UTF-16 positions, in one pass.
fn utf16_positions(text: &str, bytes: &[usize]) -> Vec<u64> {
    let mut sorted: Vec<usize> = bytes.to_vec();
    sorted.sort_unstable();
    sorted.dedup();
    let mut found = Vec::with_capacity(sorted.len());
    let mut units: u64 = 0;
    let mut next = sorted.iter().peekable();
    for (at, c) in text.char_indices() {
        while next.peek().is_some_and(|b| **b <= at) {
            found.push(units);
            next.next();
        }
        units += c.len_utf16() as u64;
    }
    while next.next().is_some() {
        found.push(units);
    }
    bytes
        .iter()
        .map(|b| found[sorted.partition_point(|s| s < b)])
        .collect()
}

fn links(text: &str, resolved: Vec<core::ResolvedLink>) -> Vec<NoteLink> {
    let bytes: Vec<usize> = resolved
        .iter()
        .flat_map(|r| [r.link.range.start, r.link.range.end])
        .collect();
    let units = utf16_positions(text, &bytes);
    resolved
        .into_iter()
        .zip(units.chunks(2))
        .map(|(r, u)| NoteLink {
            start: r.link.range.start as u64,
            end: r.link.range.end as u64,
            destination_start: r.link.destination.start as u64,
            destination_end: r.link.destination.end as u64,
            utf16_start: u[0],
            utf16_end: u[1],
            line: r.link.line,
            needs_fix: r.needs_fix(),
            form: form(r.link.form),
            target: target(r.link.target),
            state: state(r.state),
        })
        .collect()
}

fn edit_out(value: core::LinkEdit) -> LinkEdit {
    LinkEdit {
        path: value.path,
        base_version: value.base.to_string(),
        text: value.text,
        changes: value
            .changes
            .into_iter()
            .map(|c| LinkChange {
                line: c.line,
                before: c.before,
                after: c.after,
            })
            .collect(),
    }
}

fn edit_in(value: LinkEdit) -> Result<core::LinkEdit, LinkSaveFailure> {
    Ok(core::LinkEdit {
        base: Version::parse(&value.base_version).ok_or_else(bad_version)?,
        path: value.path,
        text: value.text,
        changes: value
            .changes
            .into_iter()
            .map(|c| core::LinkChange {
                line: c.line,
                before: c.before,
                after: c.after,
            })
            .collect(),
    })
}

fn secrets(accept: bool) -> SecretCheck {
    if accept {
        SecretCheck::Accepted
    } else {
        SecretCheck::Look
    }
}

/// The destination of a link from the note at `from` to the note at `to`,
/// both paths in the workspace, with spaces as `%20`.
#[uniffi::export]
#[must_use]
#[allow(clippy::needless_pass_by_value)]
pub fn note_link_destination(from: String, to: String) -> String {
    core::note_link(&from, &to)
}

/// A whole link, `[text](destination)`, with the text escaped.
#[uniffi::export]
#[must_use]
#[allow(clippy::needless_pass_by_value)]
pub fn markdown_link(text: String, destination: String) -> String {
    core::markdown_link(&text, &destination)
}

// UniFFI passes owned values across the boundary, so arguments are owned.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl OpenWorkspace {
    /// The links of the saved note at `note`, resolved. `None` if no note
    /// was read there.
    #[must_use]
    pub fn note_links(&self, note: String) -> Option<Vec<NoteLink>> {
        let workspace = self.view.workspace();
        let resolved = workspace.links(&note)?;
        let text = match &workspace.document(&note)?.content {
            core::Content::Note(text) => text.as_str(),
            _ => return None,
        };
        Some(links(text, resolved))
    }

    /// The links in `text`, the unsaved text of the note at `note` in an
    /// editor, resolved against this workspace.
    #[must_use]
    pub fn links_in_text(&self, note: String, text: String) -> Vec<NoteLink> {
        let resolved = self.view.workspace().resolve_links(&note, &text);
        links(&text, resolved)
    }

    /// Every link in the workspace's notes that needs a fix: broken, or
    /// with an out-of-date path to an object.
    #[must_use]
    pub fn links_to_fix(&self) -> Vec<LinkToFix> {
        let workspace = self.view.workspace();
        let found = workspace.links_to_fix();
        let mut out = Vec::with_capacity(found.len());
        for (note, link) in found {
            let Some(core::Content::Note(text)) = workspace.document(&note).map(|d| &d.content)
            else {
                continue;
            };
            if let Some(link) = links(text, vec![link]).pop() {
                out.push(LinkToFix { note, link });
            }
        }
        out
    }

    /// The destination of a link from the note at `from` to the object with
    /// `id`, and its access entry `access` if given. `None` if no single
    /// object has the id, or it has no such access entry.
    #[must_use]
    pub fn link_to_object(
        &self,
        from: String,
        id: String,
        access: Option<String>,
    ) -> Option<String> {
        self.view
            .workspace()
            .link_to_object(&from, &id, access.as_deref())
    }

    /// A proposal that fixes the out-of-date paths to objects in the note
    /// at `note`, or `None` if there are none.
    #[must_use]
    pub fn propose_stale_fixes(&self, note: String) -> Option<LinkEdit> {
        self.view
            .workspace()
            .propose_stale_fixes(&note)
            .map(edit_out)
    }

    /// A proposal that points the note link whose destination starts at
    /// byte `destination_start` of the note at `note` to the note at `to`.
    /// `None` if there is no such link or no note at `to`.
    #[must_use]
    pub fn propose_link_fix(
        &self,
        note: String,
        destination_start: u64,
        to: String,
    ) -> Option<LinkEdit> {
        let start = usize::try_from(destination_start).ok()?;
        self.view
            .workspace()
            .propose_link_fix(&note, start, &to)
            .map(edit_out)
    }

    /// A proposal to rename or move the note at `from` to `to`, with the
    /// notes that link to it. Writes nothing.
    ///
    /// # Errors
    ///
    /// `NotANote` for a path that is not a note or not a valid new name;
    /// `Conflict` with `Exists` if `to` is taken.
    pub fn propose_note_move(
        &self,
        from: String,
        to: String,
    ) -> Result<NoteMoveProposal, NoteWriteError> {
        let plan = self
            .view
            .workspace()
            .propose_note_move(&from, &to, &self.limits)?;
        Ok(NoteMoveProposal {
            from: plan.from,
            to: plan.to,
            base_version: plan.base.to_string(),
            own: plan.own.map(edit_out),
            edits: plan.edits.into_iter().map(edit_out).collect(),
            unfixed: plan.unfixed,
        })
    }

    /// Saves proposals the person confirmed. Writes files, so the shell
    /// calls it off its main thread.
    ///
    /// # Errors
    ///
    /// See [`LinkSaveFailure`]; nothing was written then.
    pub fn save_link_edits(
        &self,
        edits: Vec<LinkEdit>,
        accept_suspected_secrets: bool,
    ) -> Result<LinksSaved, LinkSaveFailure> {
        let folder = self
            .writing_folder()
            .map_err(|error| LinkSaveFailure::Write { error })?;
        let edits = edits
            .into_iter()
            .map(edit_in)
            .collect::<Result<Vec<_>, _>>()?;
        let saved = self.view.workspace().save_link_edits(
            folder,
            &edits,
            secrets(accept_suspected_secrets),
            &self.limits,
        )?;
        let names = saved.saved.iter().map(|(p, _)| self.name_of(p)).collect();
        let change = core::SavedChange::new(
            core::SaveAction::FixLinks,
            None,
            names,
            saved.saved.iter().map(|(p, _)| p.clone()),
        );
        Ok(self.links_saved(folder, saved, change))
    }

    /// Renames or moves a note as the person confirmed, then saves its own
    /// fixes and those of the notes that link to it. To move without
    /// fixing links, clear `own` and `edits`. Writes files, so the shell
    /// calls it off its main thread.
    ///
    /// # Errors
    ///
    /// See [`LinkSaveFailure`]; nothing was written then.
    pub fn move_note(
        &self,
        proposal: NoteMoveProposal,
        accept_suspected_secrets: bool,
    ) -> Result<LinksSaved, LinkSaveFailure> {
        let folder = self
            .writing_folder()
            .map_err(|error| LinkSaveFailure::Write { error })?;
        let plan = core::NoteMove {
            base: Version::parse(&proposal.base_version).ok_or_else(bad_version)?,
            from: proposal.from,
            to: proposal.to,
            own: proposal.own.map(edit_in).transpose()?,
            edits: proposal
                .edits
                .into_iter()
                .map(edit_in)
                .collect::<Result<Vec<_>, _>>()?,
            unfixed: proposal.unfixed,
        };
        let saved = self.view.workspace().move_note(
            folder,
            &plan,
            secrets(accept_suspected_secrets),
            &self.limits,
        )?;
        let folder_of = |p: &str| p.rsplit_once('/').map_or("", |(f, _)| f).to_owned();
        let action = if folder_of(&plan.from) == folder_of(&plan.to) {
            core::SaveAction::Rename
        } else {
            core::SaveAction::Move
        };
        let change = core::SavedChange::new(
            action,
            None,
            vec![self.name_of(&plan.from)],
            [plan.from.clone(), plan.to.clone()]
                .into_iter()
                .chain(saved.saved.iter().map(|(p, _)| p.clone())),
        );
        Ok(self.links_saved(folder, saved, change))
    }
}

impl OpenWorkspace {
    fn links_saved(
        &self,
        folder: &Arc<core::FolderSource>,
        saved: core::EditsSaved,
        change: core::SavedChange,
    ) -> LinksSaved {
        LinksSaved {
            saved: saved
                .saved
                .into_iter()
                .map(|(path, version)| SavedLinkNote {
                    path,
                    version: version.to_string(),
                })
                .collect(),
            failed: saved
                .failed
                .into_iter()
                .map(|(path, error)| FailedLinkNote {
                    path,
                    error: error.into(),
                })
                .collect(),
            workspace: self.reread_saved(folder, saved.workspace, change),
        }
    }
}
