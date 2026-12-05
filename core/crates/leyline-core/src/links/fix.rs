//! Proposals that fix links, and saving them after the person's
//! confirmation (ADR 0018). A proposal only reads the workspace in memory;
//! a save goes through the ordinary note writes, with their version check,
//! the look for secrets, and the refusals during a git operation or with
//! conflict markers (ADR 0003).

use std::fmt;
use std::ops::Range;

use super::target::{relative, workspace_path};
use super::{LinkState, LinkTarget, NoteLink, note_link, note_links};
use crate::limits::Limits;
use crate::secrets::{SuspectedSecret, suspected_secrets};
use crate::source::FolderSource;
use crate::workspace::Workspace;
use crate::write::{
    Base, Conflict, ConflictKind, NoteChange, SecretCheck, Version, WriteError, git_check,
};

/// One destination that a proposal changes.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LinkChange {
    /// The line of the link, from 1, in the text before the change.
    pub line: u32,
    /// The destination as it was written.
    pub before: String,
    /// The destination after the change.
    pub after: String,
}

/// A proposed new text for one note, with its links fixed. Nothing is
/// written until the person confirms and the shell passes it to
/// [`Workspace::save_link_edits`] or [`Workspace::move_note`].
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LinkEdit {
    /// The note's path in the workspace.
    pub path: String,
    /// The version of the note that the proposal was made from. The save
    /// is a conflict if the note changed since.
    pub base: Version,
    /// The whole new text.
    pub text: String,
    /// The destinations that change, in the order of the text.
    pub changes: Vec<LinkChange>,
}

/// A proposed rename or move of a note, with the links that it needs
/// fixed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NoteMove {
    /// The note's path now.
    pub from: String,
    /// Its new path.
    pub to: String,
    /// The version of the note that was read.
    pub base: Version,
    /// The note's own text with its relative links fixed for the new
    /// folder, and its links to itself. `None` if none change. Its `path` is
    /// `from`; it is saved at `to` after the move.
    pub own: Option<LinkEdit>,
    /// Other notes that link to the note, with those links fixed, in path
    /// order.
    pub edits: Vec<LinkEdit>,
    /// Files that link to the note but are not notes, such as procedures.
    /// Leyline does not write them, so their links stay as they are.
    pub unfixed: Vec<String>,
}

/// A note in a proposal whose text looks like it holds secrets.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NoteSecrets {
    /// The note's path.
    pub path: String,
    /// Each place, by line and kind.
    pub found: Vec<SuspectedSecret>,
}

/// Why nothing of a proposal was saved.
#[derive(Debug)]
#[non_exhaustive]
pub enum LinkSaveError {
    /// Texts in the proposal look like they hold secrets. Nothing was
    /// written. Save again with [`SecretCheck::Accepted`] only after the
    /// person chose to.
    SuspectedSecrets(Vec<NoteSecrets>),
    /// A check before any write failed, or the move itself did. Nothing
    /// was written, except as [`WriteError`] describes for a move.
    Write(WriteError),
}

impl fmt::Display for LinkSaveError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            LinkSaveError::SuspectedSecrets(notes) => write!(
                f,
                "not written: {} notes have places that look like secrets",
                notes.len()
            ),
            LinkSaveError::Write(error) => error.fmt(f),
        }
    }
}

impl std::error::Error for LinkSaveError {}

/// What a confirmed proposal saved. Each note is saved on its own, so some
/// can fail, for example after another program changed them; the others
/// are saved.
#[derive(Debug)]
pub struct EditsSaved {
    /// The workspace read again after the writes.
    pub workspace: Workspace,
    /// Each note saved, with its new version, in the order of the
    /// proposal. After a move, the moved note's own fixes are saved at its
    /// new path.
    pub saved: Vec<(String, Version)>,
    /// Each note not saved, and why.
    pub failed: Vec<(String, WriteError)>,
}

/// The fragment of a destination, with its `#`, exactly as written, or an
/// empty text.
fn fragment(raw: &str) -> &str {
    raw.find('#').map_or("", |at| &raw[at..])
}

/// A proposal from replacements of destinations. A destination that two
/// links share (a reference definition) is changed once. `None` if nothing
/// changes.
fn edit(
    path: &str,
    base: Version,
    text: &str,
    replacements: Vec<(&NoteLink, String)>,
) -> Option<LinkEdit> {
    let mut changes: Vec<(Range<usize>, u32, String)> = Vec::new();
    for (link, after) in replacements {
        if text[link.destination.clone()] == after
            || changes.iter().any(|(r, _, _)| *r == link.destination)
        {
            continue;
        }
        changes.push((link.destination.clone(), link.line, after));
    }
    if changes.is_empty() {
        return None;
    }
    changes.sort_by_key(|(r, _, _)| r.start);
    let mut out = String::with_capacity(text.len());
    let mut at = 0;
    for (range, _, after) in &changes {
        out.push_str(&text[at..range.start]);
        out.push_str(after);
        at = range.end;
    }
    out.push_str(&text[at..]);
    Some(LinkEdit {
        path: path.to_owned(),
        base,
        text: out,
        changes: changes
            .into_iter()
            .map(|(range, line, after)| LinkChange {
                line,
                before: text[range].to_owned(),
                after,
            })
            .collect(),
    })
}

/// The path in the workspace that a link to a note or an object leads to
/// by its path, if it stays inside the workspace.
fn linked_path(note: &str, link: &NoteLink) -> Option<String> {
    match &link.target {
        LinkTarget::Note { path, .. } | LinkTarget::Object { path, .. } => {
            workspace_path(note, path)
        }
        _ => None,
    }
}

/// The notes saved, with their versions, and those that failed.
type Outcome = (Vec<(String, Version)>, Vec<(String, WriteError)>);

fn parent(path: &str) -> &str {
    path.rsplit_once('/').map_or("", |(dir, _)| dir)
}

impl Workspace {
    /// A proposal that fixes every link of the note at `note` whose path to
    /// an object is out of date. `None` if there is no such note or nothing
    /// to fix.
    #[must_use]
    pub fn propose_stale_fixes(&self, note: &str) -> Option<LinkEdit> {
        let text = self.note_text(note)?;
        let links = self.links(note)?;
        let replacements = links
            .iter()
            .filter_map(|l| match &l.state {
                LinkState::Object {
                    stale: Some(after), ..
                } => Some((&l.link, after.clone())),
                _ => None,
            })
            .collect();
        edit(note, self.document(note)?.version, text, replacements)
    }

    /// A proposal that points the link to a note whose destination starts
    /// at byte `destination_start` of the note at `note` to the note at
    /// `to`, such as a suggestion of a broken link. Its fragment is kept.
    /// `None` if there is no such link to a note, or no note at `to`.
    #[must_use]
    pub fn propose_link_fix(
        &self,
        note: &str,
        destination_start: usize,
        to: &str,
    ) -> Option<LinkEdit> {
        let text = self.note_text(note)?;
        if !self.document(to)?.is_note() {
            return None;
        }
        let links = note_links(text);
        let link = links.iter().find(|l| {
            l.destination.start == destination_start && matches!(l.target, LinkTarget::Note { .. })
        })?;
        let after = format!(
            "{}{}",
            note_link(note, to),
            fragment(&text[link.destination.clone()])
        );
        edit(
            note,
            self.document(note)?.version,
            text,
            vec![(link, after)],
        )
    }

    /// A proposal to rename or move the note at `from` to `to`: the notes
    /// that link to it with those links fixed, and the note's own relative
    /// links fixed for its new folder.
    ///
    /// # Errors
    ///
    /// `NotANote` if `from` is not a note that was read or `to` is not a
    /// path a new note may have; `Conflict` with `Exists` if a file was
    /// read at `to`.
    pub fn propose_note_move(
        &self,
        from: &str,
        to: &str,
        limits: &Limits,
    ) -> Result<NoteMove, WriteError> {
        self.note_path(from, limits, false)
            .map_err(WriteError::NotANote)?;
        self.note_path(to, limits, true)
            .map_err(WriteError::NotANote)?;
        let Some(document) = self.document(from).filter(|d| d.is_note()) else {
            return Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Removed,
                None,
            )));
        };
        if from == to || self.document(to).is_some() {
            return Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Exists,
                self.document(to).map(|d| d.version),
            )));
        }
        let own = self.note_text(from).and_then(|text| {
            let moved = parent(from) != parent(to);
            let links = note_links(text);
            let replacements = links
                .iter()
                .filter_map(|link| {
                    let target = linked_path(from, link)?;
                    let target = if target == from {
                        to.to_owned()
                    } else {
                        target
                    };
                    // In the same folder, only links to the note itself
                    // change; elsewhere every relative link does.
                    (moved || target == to).then(|| {
                        let raw = &text[link.destination.clone()];
                        (link, format!("{}{}", relative(to, &target), fragment(raw)))
                    })
                })
                .collect();
            edit(from, document.version, text, replacements)
        });
        let mut edits = Vec::new();
        let mut unfixed = Vec::new();
        for other in self.documents().iter().filter(|d| d.path != from) {
            if other.is_note() {
                let Some(text) = self.note_text(&other.path) else {
                    continue;
                };
                let links = note_links(text);
                let replacements = links
                    .iter()
                    .filter(|l| matches!(l.target, LinkTarget::Note { .. }))
                    .filter(|l| linked_path(&other.path, l).as_deref() == Some(from))
                    .map(|l| {
                        let raw = &text[l.destination.clone()];
                        (
                            l,
                            format!("{}{}", note_link(&other.path, to), fragment(raw)),
                        )
                    })
                    .collect();
                if let Some(e) = edit(&other.path, other.version, text, replacements) {
                    edits.push(e);
                }
            } else if let Some(body) = other.object_file().and_then(|f| f.body.as_ref())
                && note_links(&body.text).iter().any(|l| {
                    matches!(l.target, LinkTarget::Note { .. })
                        && linked_path(&other.path, l).as_deref() == Some(from)
                })
            {
                unfixed.push(other.path.clone());
            }
        }
        edits.sort_by(|a, b| a.path.cmp(&b.path));
        unfixed.sort();
        Ok(NoteMove {
            from: from.to_owned(),
            to: to.to_owned(),
            base: document.version,
            own,
            edits,
            unfixed,
        })
    }

    /// Checks that can refuse a whole proposal before anything is written:
    /// the workspace, git, and with [`SecretCheck::Look`] the look for
    /// secrets in every text.
    fn check_edits<'a>(
        &self,
        folder: &FolderSource,
        edits: impl Iterator<Item = &'a LinkEdit>,
        secrets: SecretCheck,
    ) -> Result<(), LinkSaveError> {
        self.writable(folder)
            .map_err(|e| LinkSaveError::Write(WriteError::NotWritable(e)))?;
        git_check(folder).map_err(LinkSaveError::Write)?;
        if secrets == SecretCheck::Look {
            let found: Vec<NoteSecrets> = edits
                .filter_map(|e| {
                    let found = suspected_secrets(&e.text);
                    (!found.is_empty()).then(|| NoteSecrets {
                        path: e.path.clone(),
                        found,
                    })
                })
                .collect();
            if !found.is_empty() {
                return Err(LinkSaveError::SuspectedSecrets(found));
            }
        }
        Ok(())
    }

    fn save_edits<'a>(
        &self,
        folder: &FolderSource,
        edits: impl Iterator<Item = (&'a str, &'a LinkEdit)>,
        secrets: SecretCheck,
        limits: &Limits,
    ) -> Outcome {
        let mut saved = Vec::new();
        let mut failed = Vec::new();
        for (path, e) in edits {
            let change = NoteChange {
                path,
                text: &e.text,
                base: Base::Read(e.base),
                secrets,
            };
            match self.save_note_with(folder, &change, limits, &mut |_| {}) {
                Ok(version) => saved.push((path.to_owned(), version)),
                Err(error) => failed.push((path.to_owned(), error)),
            }
        }
        (saved, failed)
    }

    /// Saves proposals that the person confirmed, each as an ordinary save
    /// of a note, and reads the workspace again.
    ///
    /// # Errors
    ///
    /// If the workspace cannot be written, a git operation is in progress,
    /// or with [`SecretCheck::Look`] a text looks like it holds a secret.
    /// Nothing was written then. A note that fails on its own is in
    /// [`EditsSaved::failed`].
    pub fn save_link_edits(
        &self,
        folder: &FolderSource,
        edits: &[LinkEdit],
        secrets: SecretCheck,
        limits: &Limits,
    ) -> Result<EditsSaved, LinkSaveError> {
        self.check_edits(folder, edits.iter(), secrets)?;
        let (saved, failed) = self.save_edits(
            folder,
            edits.iter().map(|e| (e.path.as_str(), e)),
            secrets,
            limits,
        );
        Ok(EditsSaved {
            workspace: Workspace::read(folder, limits),
            saved,
            failed,
        })
    }

    /// Renames or moves a note as the person confirmed: the move first,
    /// then the note's own fixes at its new path, then each note in
    /// `plan.edits`. To move without fixing links, the shell leaves `own`
    /// and `edits` out of the plan.
    ///
    /// # Errors
    ///
    /// As [`Workspace::save_link_edits`], and any error of the move itself
    /// ([`WriteError`]), after which nothing was written. A note whose fix
    /// fails after the move is in [`EditsSaved::failed`]; its link stays
    /// broken and is listed again by [`Workspace::links_to_fix`].
    pub fn move_note(
        &self,
        folder: &FolderSource,
        plan: &NoteMove,
        secrets: SecretCheck,
        limits: &Limits,
    ) -> Result<EditsSaved, LinkSaveError> {
        self.check_edits(folder, plan.own.iter().chain(&plan.edits), secrets)?;
        self.move_note_file(folder, &plan.from, &plan.to, plan.base, limits)
            .map_err(LinkSaveError::Write)?;
        let own = plan.own.iter().map(|e| (plan.to.as_str(), e));
        let others = plan.edits.iter().map(|e| (e.path.as_str(), e));
        let (saved, failed) = self.save_edits(folder, own.chain(others), secrets, limits);
        Ok(EditsSaved {
            workspace: Workspace::read(folder, limits),
            saved,
            failed,
        })
    }
}
