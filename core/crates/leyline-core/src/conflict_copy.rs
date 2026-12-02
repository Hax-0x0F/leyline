//! Conflict copies that sync tools make (ADR 0003, decided on 2026-12-02).
//!
//! A sync tool that finds a file changed on two computers keeps both, and
//! gives one of them a new name. Leyline recognises only the name patterns
//! that were confirmed in the vendors' documentation, and only for notes:
//!
//! - **Syncthing:** `<name>.sync-conflict-<YYYYMMDD>-<HHMMSS>-<modifiedBy>.<ext>`.
//! - **Dropbox:** the words `conflicted copy` in the name, in any case. The
//!   documentation gives no exact layout; the usual one,
//!   `<name> (<who>'s conflicted copy <date>).<ext>`, also says which note
//!   the copy belongs to.
//!
//! Any other name is an ordinary file. A recognised copy is not read as a
//! note: the walk reports it as a `conflict-copy` of its note, and nothing
//! is merged or deleted.

use crate::workspace::Workspace;
use crate::{Code, Diagnostic};

/// What a note's file name says about it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum CopyOf {
    /// A conflict copy of the note with this file name, in the same folder.
    Note(String),
    /// A conflict copy whose note the name does not tell.
    Unknown,
}

const SYNCTHING: &str = ".sync-conflict-";
const DROPBOX: &str = "conflicted copy";

/// Whether `name`, a Markdown file in a notes folder, is a conflict copy, and
/// of which note. `None` for an ordinary note.
pub(crate) fn conflict_copy(name: &str) -> Option<CopyOf> {
    syncthing(name).or_else(|| dropbox(name))
}

/// `<stem>.sync-conflict-<8 digits>-<6 digits>-<letters and digits>.md`.
fn syncthing(name: &str) -> Option<CopyOf> {
    let at = name.rfind(SYNCTHING)?;
    let stem = &name[..at];
    let rest = &name[at + SYNCTHING.len()..];
    let (tag, extension) = match rest.find('.') {
        Some(dot) => (&rest[..dot], &rest[dot..]),
        None => (rest, ""),
    };
    let mut parts = tag.split('-');
    let (Some(date), Some(time), Some(device), None) =
        (parts.next(), parts.next(), parts.next(), parts.next())
    else {
        return None;
    };
    let digits = |s: &str, n: usize| s.len() == n && s.bytes().all(|b| b.is_ascii_digit());
    if !digits(date, 8)
        || !digits(time, 6)
        || device.is_empty()
        || !device.bytes().all(|b| b.is_ascii_alphanumeric())
    {
        return None;
    }
    if stem.is_empty() {
        return Some(CopyOf::Unknown);
    }
    Some(CopyOf::Note(format!("{stem}{extension}")))
}

/// The words `conflicted copy`, in any case. The note is the name without
/// the parentheses that hold them, if there are such parentheses.
fn dropbox(name: &str) -> Option<CopyOf> {
    let lower = name.to_ascii_lowercase();
    let at = lower.find(DROPBOX)?;
    let original = lower[..at].rfind(" (").and_then(|open| {
        let close = at + DROPBOX.len() + lower[at + DROPBOX.len()..].find(')')?;
        let original = format!("{}{}", &name[..open], &name[close + 1..]);
        let stem = original.strip_suffix(".md").unwrap_or(&original);
        (!stem.trim().is_empty()).then_some(original)
    });
    Some(original.map_or(CopyOf::Unknown, CopyOf::Note))
}

/// The diagnostic for a conflict copy at `path`, in the folder `folder`.
pub(crate) fn diagnostic(path: String, folder: &str, copy: &CopyOf) -> Diagnostic {
    match copy {
        CopyOf::Note(original) => {
            let note = crate::reader::join(folder, original);
            Diagnostic::new(
                Code::ConflictCopy,
                format!(
                    "This is a sync tool's conflict copy of the note {note}. It is not read as a note."
                ),
                "Compare it with the note, copy what is still needed into the note, then remove \
                 the copy. Leyline never merges or deletes it.",
            )
            .in_file(path)
            .related(note, None)
        }
        CopyOf::Unknown => Diagnostic::new(
            Code::ConflictCopy,
            "This is a sync tool's conflict copy, but its name does not say of which note. It is \
             not read as a note.",
            "Compare it with the notes in its folder, copy what is still needed, then remove the \
             copy. Leyline never merges or deletes it.",
        )
        .in_file(path),
    }
}

impl Workspace {
    /// The conflict copies of the note at `path` that were found when the
    /// workspace was read, in path order. A copy is never a document of its
    /// own; the check reports each as `conflict-copy`.
    #[must_use]
    pub fn conflict_copies(&self, path: &str) -> Vec<&str> {
        let mut copies: Vec<&str> = self
            .problems()
            .iter()
            .filter(|d| d.code == Code::ConflictCopy && d.related.iter().any(|r| r.file == path))
            .filter_map(|d| d.file.as_deref())
            .collect();
        copies.sort_unstable();
        copies.dedup();
        copies
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[allow(clippy::unnecessary_wraps)]
    fn note(name: &str) -> Option<CopyOf> {
        Some(CopyOf::Note(name.to_owned()))
    }

    #[test]
    fn syncthing_names() {
        assert_eq!(
            conflict_copy("backups.sync-conflict-20261202-101530-ABCDEF7.md"),
            note("backups.md")
        );
        assert_eq!(
            conflict_copy("a.b.sync-conflict-20261202-101530-7QWERTY.md"),
            note("a.b.md")
        );
        assert_eq!(
            conflict_copy("README.sync-conflict-20261202-000000-AAAAAAA.md"),
            note("README.md")
        );
        assert_eq!(
            conflict_copy(".sync-conflict-20261202-101530-ABCDEF7.md"),
            Some(CopyOf::Unknown)
        );
        // Anything else is an ordinary note.
        for name in [
            "backups.md",
            "sync-conflict.md",
            "backups.sync-conflict-2026122-101530-ABCDEF7.md",
            "backups.sync-conflict-20261202-1015-ABCDEF7.md",
            "backups.sync-conflict-20261202-101530-.md",
            "backups.sync-conflict-20261202-101530-AB_C.md",
            "backups.sync-conflict-20261202-101530-ABC-D.md",
            "backups.sync-conflict-2026120a-101530-ABCDEF7.md",
            "backups.Sync-Conflict-20261202-101530-ABCDEF7.md",
            "conflict copy.md",
            "conflicted.md",
        ] {
            assert_eq!(conflict_copy(name), None, "{name}");
        }
    }

    #[test]
    fn dropbox_names() {
        assert_eq!(
            conflict_copy("backups (Alex's conflicted copy 2026-12-02).md"),
            note("backups.md")
        );
        assert_eq!(
            conflict_copy("Backups (Alex Example's Conflicted Copy 2026-12-02) (1).md"),
            note("Backups (1).md")
        );
        assert_eq!(
            conflict_copy("Plan (one) (Alex's conflicted copy 2026-12-02).md"),
            note("Plan (one).md")
        );
        // The words alone are a copy of a note that the name does not tell.
        assert_eq!(
            conflict_copy("conflicted copy of backups.md"),
            Some(CopyOf::Unknown)
        );
        assert_eq!(
            conflict_copy(" (Alex's conflicted copy 2026-12-02).md"),
            Some(CopyOf::Unknown)
        );
        assert_eq!(
            conflict_copy("backups (Alex's conflicted copy 2026-12-02.md"),
            Some(CopyOf::Unknown)
        );
    }

    #[test]
    fn hostile_names_do_not_panic() {
        for name in [
            "",
            ".md",
            "(",
            ")",
            ") conflicted copy (",
            "ż (ś conflicted copy ź).md",
            "ŻÓŁW (conflicted copy).md",
            ".sync-conflict-",
            ".sync-conflict-.sync-conflict-",
            "x.sync-conflict-20261202-101530-Ż.md",
        ] {
            let _ = conflict_copy(name);
        }
        assert_eq!(
            conflict_copy("ŻÓŁW (Ąę's conflicted copy).md"),
            note("ŻÓŁW.md")
        );
    }
}
