//! Links in notes (ADR 0018, decided on 2026-12-04).
//!
//! A note links to an object with a relative path to its file and the
//! object's id in the fragment (`../resources/router.yml#id=<uuid>`), and to
//! another note with a relative path (`Backups%20old.md`). This module finds
//! such links in a note's text, outside code, and resolves them against the
//! workspace that was read: an object by its id wherever its file is now, a
//! note by its path. It reads only that workspace in memory. Nothing is
//! opened, loaded or followed, so a link can never reach a file outside the
//! workspace folder, through a symbolic link or otherwise.
//!
//! Fixing links is always a proposal first ([`LinkEdit`], [`NoteMove`]):
//! the shell shows it, and only the person's confirmation saves it, through
//! the ordinary note writes. The behaviour and its limits are in
//! `core/docs/note-links.md`.

mod fix;
mod parse;
mod target;

use std::ops::Range;

pub use fix::{EditsSaved, LinkChange, LinkEdit, LinkSaveError, NoteMove, NoteSecrets};
pub use parse::LinkForm;
pub use target::{LinkTarget, markdown_link, note_link, object_link};

use crate::model::Kind;
use crate::reader::collision_key;
use crate::workspace::{Content, Workspace};

/// The most links read in one note; the rest are left out.
pub const MAX_LINKS: usize = 10_000;

/// The most notes suggested for one broken link.
pub const MAX_SUGGESTIONS: usize = 20;

/// A link in a note's text.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NoteLink {
    /// The whole link, in bytes of the text: from `[` (or `!`, `<`) to its
    /// end. For a [`LinkForm::Definition`], the definition.
    pub range: Range<usize>,
    /// The destination as written, in bytes of the text, inside any `<>`.
    /// A [`LinkForm::Reference`] shares it with its definition, so fixing
    /// the definition fixes every use.
    pub destination: Range<usize>,
    /// The line where the link starts, from 1.
    pub line: u32,
    /// How the link is written.
    pub form: LinkForm,
    /// What the destination names.
    pub target: LinkTarget,
}

/// Every link in a note's text, outside fenced and indented code and code
/// spans, in the order they start, at most [`MAX_LINKS`]. `text` is the
/// note's text as [`Content::Note`] holds it.
#[must_use]
pub fn note_links(text: &str) -> Vec<NoteLink> {
    let found = parse::find(text);
    let starts = line_starts(text);
    found
        .into_iter()
        .take(MAX_LINKS)
        .map(|f| {
            let line = starts.partition_point(|s| *s <= f.range.start);
            NoteLink {
                target: target::classify(&text[f.destination.clone()], f.email),
                range: f.range,
                destination: f.destination,
                line: u32::try_from(line).unwrap_or(u32::MAX),
                form: f.form,
            }
        })
        .collect()
}

/// Where each line starts: after `\n`, `\r\n` or a bare `\r`, as
/// `CommonMark` and the rest of the core count lines.
fn line_starts(text: &str) -> Vec<usize> {
    let bytes = text.as_bytes();
    let mut starts = vec![0];
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'\r' if bytes.get(i + 1) == Some(&b'\n') => {
                i += 1;
                starts.push(i + 1);
            }
            b'\n' | b'\r' => starts.push(i + 1),
            _ => {}
        }
        i += 1;
    }
    starts
}

/// What a link leads to in the workspace.
#[derive(Clone, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum LinkState {
    /// The object with the link's id. Leyline opens it by its id, even if
    /// its file was renamed or moved.
    Object {
        /// The object's file now.
        path: String,
        /// Its kind, if the file names a valid one.
        kind: Option<Kind>,
        /// The fixed destination if the link's path no longer leads to the
        /// object's file: the path is out of date.
        stale: Option<String>,
        /// The link names an access entry that the object does not have,
        /// for example one that was removed. The object opens instead.
        access_missing: bool,
    },
    /// The note, or another Markdown file of the workspace such as a
    /// procedure, at the link's path.
    Note {
        /// Its path in the workspace.
        path: String,
    },
    /// The link leads nowhere in the workspace.
    Broken {
        /// Why.
        reason: Broken,
        /// For a note that is not found: notes with the same file name, the
        /// note's own space first, then by path; at most
        /// [`MAX_SUGGESTIONS`].
        suggestions: Vec<String>,
    },
    /// A web, mail or other link, which Leyline does not resolve.
    NotResolved,
}

/// Why a link leads nowhere.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum Broken {
    /// The path is absolute or goes above the workspace folder.
    OutsideWorkspace,
    /// No object has the link's id.
    NoObject,
    /// Several objects have the link's id, so the workspace check reports
    /// a duplicate id.
    SeveralObjects,
    /// No file read from the workspace is at the link's path.
    NoFile,
}

/// A link and what it leads to.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ResolvedLink {
    /// The link as written.
    pub link: NoteLink,
    /// What it leads to.
    pub state: LinkState,
}

impl ResolvedLink {
    /// Whether the link needs a fix: it is broken, or its path to an
    /// object is out of date.
    #[must_use]
    pub fn needs_fix(&self) -> bool {
        matches!(
            self.state,
            LinkState::Broken { .. } | LinkState::Object { stale: Some(_), .. }
        )
    }
}

impl Workspace {
    /// The text of the note at `path`, if a note was read there.
    pub(crate) fn note_text(&self, path: &str) -> Option<&str> {
        match &self.document(path)?.content {
            Content::Note(text) => Some(text),
            _ => None,
        }
    }

    /// The links of the note at `note`, resolved. `None` if no note was
    /// read at that path.
    #[must_use]
    pub fn links(&self, note: &str) -> Option<Vec<ResolvedLink>> {
        Some(self.resolve_links(note, self.note_text(note)?))
    }

    /// The links in `text`, resolved as if it were the text of the note at
    /// `note`, such as the unsaved text in an editor. The note need not
    /// exist yet.
    #[must_use]
    pub fn resolve_links(&self, note: &str, text: &str) -> Vec<ResolvedLink> {
        note_links(text)
            .into_iter()
            .map(|link| ResolvedLink {
                state: self.resolve_link(note, &link.target),
                link,
            })
            .collect()
    }

    /// The links in every note of the workspace that need a fix
    /// ([`ResolvedLink::needs_fix`]), with the note's path, in path order.
    #[must_use]
    pub fn links_to_fix(&self) -> Vec<(String, ResolvedLink)> {
        let mut out = Vec::new();
        for document in self.documents().iter().filter(|d| d.is_note()) {
            for link in self.links(&document.path).unwrap_or_default() {
                if link.needs_fix() {
                    out.push((document.path.clone(), link));
                }
            }
        }
        out.sort_by(|a, b| a.0.cmp(&b.0));
        out
    }

    /// What `target`, written in the note at `note`, leads to. Only the
    /// workspace in memory is looked at.
    #[must_use]
    pub fn resolve_link(&self, note: &str, target: &LinkTarget) -> LinkState {
        match target {
            LinkTarget::Object { path, id, access } => {
                self.resolve_object(note, path, id, access.as_deref())
            }
            LinkTarget::Note { path, .. } => match target::workspace_path(note, path) {
                None => broken(Broken::OutsideWorkspace),
                Some(full)
                    if self
                        .document(&full)
                        .is_some_and(|d| d.is_note() || d.is_procedure()) =>
                {
                    LinkState::Note { path: full }
                }
                Some(full) => LinkState::Broken {
                    reason: Broken::NoFile,
                    suggestions: self.same_name(note, &full),
                },
            },
            _ => LinkState::NotResolved,
        }
    }

    fn resolve_object(&self, note: &str, path: &str, id: &str, access: Option<&str>) -> LinkState {
        let document = match self.index.with_id(id) {
            [] => return broken(Broken::NoObject),
            [only] => match self.documents().get(*only) {
                Some(d) => d,
                None => return broken(Broken::NoObject),
            },
            _ => return broken(Broken::SeveralObjects),
        };
        let file = document.object_file();
        let access_missing = access.is_some_and(|wanted| {
            !file
                .and_then(|f| f.raw.get("access"))
                .and_then(serde_json::Value::as_array)
                .is_some_and(|entries| {
                    entries
                        .iter()
                        .any(|e| e.get("id").and_then(serde_json::Value::as_str) == Some(wanted))
                })
        });
        let stale = (target::workspace_path(note, path).as_deref() != Some(&document.path))
            .then(|| object_link(note, &document.path, id, access));
        LinkState::Object {
            path: document.path.clone(),
            kind: file.and_then(|f| f.kind),
            stale,
            access_missing,
        }
    }

    /// Notes whose file name is `missing`'s, also in another case or
    /// Unicode form: the note's own space first.
    pub(crate) fn same_name(&self, note: &str, missing: &str) -> Vec<String> {
        let name = missing.rsplit('/').next().unwrap_or(missing);
        if name.is_empty() {
            return Vec::new();
        }
        let key = collision_key(name);
        // The note may not be saved yet, so its space comes from its path.
        let space = note
            .strip_prefix("spaces/")
            .and_then(|rest| rest.split('/').next())
            .map(str::to_owned);
        let mut found: Vec<(bool, &str)> = self
            .documents()
            .iter()
            .filter(|d| d.is_note() && d.path != missing)
            .filter(|d| {
                let other = d.path.rsplit('/').next().unwrap_or(&d.path);
                other == name || collision_key(other) == key
            })
            .map(|d| (d.space != space, d.path.as_str()))
            .collect();
        found.sort_unstable();
        found
            .into_iter()
            .take(MAX_SUGGESTIONS)
            .map(|(_, p)| p.to_owned())
            .collect()
    }

    /// The destination of a link from the note at `from` to the object with
    /// the id `id`, and to its access entry `access` if one is given. `None`
    /// if no single object has that id, or the object has no such access
    /// entry.
    #[must_use]
    pub fn link_to_object(&self, from: &str, id: &str, access: Option<&str>) -> Option<String> {
        let document = self.document_with_id(id)?;
        if let Some(wanted) = access {
            let entries = document.object_file()?.raw.get("access")?.as_array()?;
            if !entries
                .iter()
                .any(|e| e.get("id").and_then(serde_json::Value::as_str) == Some(wanted))
            {
                return None;
            }
        }
        Some(object_link(from, &document.path, id, access))
    }
}

fn broken(reason: Broken) -> LinkState {
    LinkState::Broken {
        reason,
        suggestions: Vec::new(),
    }
}

#[cfg(test)]
mod tests;
