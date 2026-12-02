//! Walking a workspace as untrusted input.
//!
//! The walk decides what to read: only regular files with one link, only in
//! the places that the layout gives, and within [`Limits`]. A [`Source`]
//! does the listing and reading.

use std::collections::BTreeMap;

use unicode_normalization::UnicodeNormalization;

use crate::diagnostic::{Code, Diagnostic};
use crate::layout::{Action, DirRole, Place, decide};
use crate::limits::Limits;
use crate::source::{EntryKind, ReadError, Source, SourceKind};

/// A file that was read, before it is parsed.
pub(crate) struct RawFile {
    pub path: String,
    pub place: Place,
    pub bytes: Vec<u8>,
}

/// Everything the walk found.
pub(crate) struct Walk {
    pub files: Vec<RawFile>,
    pub diagnostics: Vec<Diagnostic>,
}

const ARCHIVE_IGNORED: &str = "A .leyline file holds only the workspace layout. Remove it from \
                               the folder the file was made from, and make the file again.";

const LINK_HINT: &str = "Replace the link with the file or folder itself, or remove it. \
                         Leyline never follows links in a workspace.";

struct Walker<'a> {
    source: &'a dyn Source,
    archive: bool,
    limits: &'a Limits,
    files: Vec<RawFile>,
    diagnostics: Vec<Diagnostic>,
    entries: usize,
    total: u64,
    stopped: bool,
}

/// Reads the whole workspace from `source`.
pub(crate) fn walk(source: &dyn Source, limits: &Limits) -> Walk {
    let mut walker = Walker {
        source,
        archive: source.kind() == SourceKind::Archive,
        limits,
        files: Vec::new(),
        diagnostics: Vec::new(),
        entries: 0,
        total: 0,
        stopped: false,
    };
    walker.folder("", &DirRole::Root);
    Walk {
        files: walker.files,
        diagnostics: walker.diagnostics,
    }
}

pub(crate) fn join(dir: &str, name: &str) -> String {
    if dir.is_empty() {
        name.to_owned()
    } else {
        format!("{dir}/{name}")
    }
}

impl Walker<'_> {
    fn report(&mut self, diagnostic: Diagnostic) {
        self.diagnostics.push(diagnostic);
    }

    #[allow(clippy::too_many_lines)]
    fn folder(&mut self, rel: &str, role: &DirRole) {
        let mut entries = match self.source.list(rel) {
            Ok(entries) => entries,
            Err(error) => {
                self.report(read_failed(rel, &error.to_string()));
                return;
            }
        };
        entries.sort_by(|a, b| a.name.cmp(&b.name));
        // macOS writes `._name` next to `name` on file systems without
        // extended attributes, such as FAT, exFAT and some network shares.
        // In a folder such a file is skipped like `.DS_Store`. A `.leyline`
        // file keeps the rule that every file outside the layout makes it
        // read-only, since saving would lose it.
        let apple_double: Vec<bool> = entries
            .iter()
            .map(|e| {
                !self.archive
                    && e.name.strip_prefix("._").is_some_and(|base| {
                        !base.is_empty()
                            && entries
                                .binary_search_by(|other| other.name.as_str().cmp(base))
                                .is_ok()
                    })
            })
            .collect();
        let entries: Vec<_> = entries
            .into_iter()
            .zip(apple_double)
            .filter_map(|(e, skip)| (!skip).then_some(e))
            .collect();
        self.collisions(rel, entries.iter().map(|e| e.name.as_str()));
        let mut seen_required = false;
        for entry in entries {
            if self.stopped {
                return;
            }
            self.entries += 1;
            if self.entries > self.limits.max_entries {
                self.stopped = true;
                self.report(
                    Diagnostic::new(
                        Code::TooManyFiles,
                        format!(
                            "The workspace has more than {} files and folders. The rest was not read.",
                            self.limits.max_entries
                        ),
                        "Check that the path is a workspace and not a larger folder. Remove \
                         files that do not belong in it.",
                    )
                    .in_file(rel),
                );
                return;
            }
            let name = entry.name;
            let path = join(rel, &name);
            if role.required_file() == Some(name.as_str()) {
                seen_required = true;
            }
            if entry.kind == EntryKind::InvalidName {
                self.report(
                    Diagnostic::new(
                        Code::FileNameNotUtf8,
                        "The name is not valid UTF-8, so it was not read.",
                        "Rename it with a UTF-8 name.",
                    )
                    .in_file(path),
                );
                continue;
            }
            if path.len() > self.limits.max_path_length
                || name.contains(['/', '\0'])
                || name == ".."
            {
                self.report(
                    Diagnostic::new(
                        Code::PathTooLong,
                        format!(
                            "The path is longer than {} bytes or not a plain name, so it was not read.",
                            self.limits.max_path_length
                        ),
                        "Use shorter file and folder names.",
                    )
                    .in_file(path),
                );
                continue;
            }
            let is_folder = entry.kind == EntryKind::Folder;
            let mut action = decide(role, &name, is_folder, self.limits);
            if matches!(action, Action::Ignore) {
                if !self.archive {
                    continue;
                }
                // Saving rewrites the whole archive, so even a file that a
                // folder may hold silently, such as `.DS_Store`, would be lost.
                action = Action::Unknown(ARCHIVE_IGNORED);
            }
            match entry.kind {
                EntryKind::Link { target } => {
                    let message = if target.as_deref().is_none_or(|t| leaves_workspace(rel, t)) {
                        "This is a symbolic link that may lead outside the workspace. It was not followed."
                    } else {
                        "This is a symbolic link. It was not followed."
                    };
                    self.report(
                        Diagnostic::new(Code::LinkNotFollowed, message, LINK_HINT).in_file(path),
                    );
                    continue;
                }
                EntryKind::Other => {
                    self.report(special(path));
                    continue;
                }
                EntryKind::File | EntryKind::Folder | EntryKind::InvalidName => {}
            }
            match action {
                Action::Ignore => {}
                Action::Unknown(hint) => {
                    let what = if is_folder { "folder" } else { "file" };
                    let consequence = if self.archive {
                        " Saving would lose it, so the workspace opens read-only."
                    } else {
                        ""
                    };
                    self.report(
                        Diagnostic::new(
                            Code::UnknownFile,
                            format!(
                                "This {what} is not part of the workspace layout, so it was not read.{consequence}"
                            ),
                            hint,
                        )
                        .in_file(path),
                    );
                }
                Action::TooDeep => self.report(
                    Diagnostic::new(
                        Code::TooDeep,
                        format!(
                            "Note folders are nested more than {} levels deep. This folder was not read.",
                            self.limits.max_note_depth
                        ),
                        "Move the notes to a folder that is less deep.",
                    )
                    .in_file(path),
                ),
                Action::ConflictCopy(copy) => {
                    self.report(crate::conflict_copy::diagnostic(path, rel, &copy));
                }
                Action::Descend(sub) => self.folder(&path, &sub),
                Action::Read(place) => self.file(path, place),
            }
        }
        if !seen_required && !self.stopped {
            self.missing_required(rel, role);
        }
    }

    fn missing_required(&mut self, rel: &str, role: &DirRole) {
        match role {
            DirRole::Root => self.report(Diagnostic::new(
                Code::WorkspaceFileMissing,
                "The folder has no leyline.yml, so it is not a Leyline workspace.",
                "Check the path. A workspace has leyline.yml at its top level, with \
                 `kind: workspace`, its id and its name.",
            )),
            DirRole::Space(_) => self.report(
                Diagnostic::new(
                    Code::SpaceFileMissing,
                    "This space folder has no space.yml.",
                    "Add space.yml with `kind: space`, an id and a name, or move the folder \
                     out of spaces/.",
                )
                .in_file(rel),
            ),
            _ => {}
        }
    }

    fn file(&mut self, path: String, place: Place) {
        let limit = self.limits.max_file_size;
        let bytes = match self.source.read(&path, limit) {
            Ok(bytes) if bytes.len() as u64 > limit => {
                self.report(too_large(path, limit));
                return;
            }
            Ok(bytes) => bytes,
            Err(ReadError::TooLarge) => {
                self.report(too_large(path, limit));
                return;
            }
            Err(ReadError::Link) => {
                self.report(
                    Diagnostic::new(
                        Code::LinkNotFollowed,
                        "This became a symbolic link while the workspace was read. It was not followed.",
                        LINK_HINT,
                    )
                    .in_file(path),
                );
                return;
            }
            Err(ReadError::NotRegular) => {
                self.report(special(path));
                return;
            }
            Err(ReadError::HardLink) => {
                self.report(
                    Diagnostic::new(
                        Code::HardLink,
                        "This file has more than one hard link, so it may be a file from outside the \
                         workspace. It was not read.",
                        "Replace it with a copy of its own.",
                    )
                    .in_file(path),
                );
                return;
            }
            Err(ReadError::Io(error)) => {
                self.report(read_failed(&path, &error.to_string()));
                return;
            }
        };
        self.total = self.total.saturating_add(bytes.len() as u64);
        if self.total > self.limits.max_total_size {
            self.stopped = true;
            self.report(
                Diagnostic::new(
                    Code::WorkspaceTooLarge,
                    format!(
                        "The workspace files add up to more than {} MiB. This file and the rest were not read.",
                        self.limits.max_total_size / (1024 * 1024)
                    ),
                    "Check that the path is a workspace. Remove large files that do not belong in it.",
                )
                .in_file(path),
            );
            return;
        }
        self.files.push(RawFile { path, place, bytes });
    }

    fn collisions<'n>(&mut self, rel: &str, names: impl Iterator<Item = &'n str>) {
        let mut groups: BTreeMap<String, Vec<String>> = BTreeMap::new();
        for name in names {
            let key = collision_key(name);
            groups.entry(key).or_default().push(name.to_owned());
        }
        for group in groups.into_values().filter(|g| g.len() > 1) {
            let listed = group
                .iter()
                .map(|n| format!("`{n}`"))
                .collect::<Vec<_>>()
                .join(", ");
            for name in &group {
                self.report(
                    Diagnostic::new(
                        Code::FileNameCollision,
                        format!(
                            "The names {listed} differ only in case or Unicode form. On systems that \
                             ignore case, only one of them can exist, so a copy can lose one."
                        ),
                        "Rename all but one of them.",
                    )
                    .in_file(join(rel, name)),
                );
            }
        }
    }
}

/// The key under which names collide: names that differ only in case or
/// Unicode form have the same key, as on the file systems of macOS and
/// Windows. A folder and a `.leyline` file use the same rule.
pub(crate) fn collision_key(name: &str) -> String {
    name.nfc()
        .collect::<String>()
        .to_lowercase()
        .nfc()
        .collect()
}

fn special(path: String) -> Diagnostic {
    Diagnostic::new(
        Code::SpecialFile,
        "This is a device, socket, pipe or other special file, so it was not read.",
        "Remove it from the workspace.",
    )
    .in_file(path)
}

fn read_failed(path: &str, error: &str) -> Diagnostic {
    let diagnostic = Diagnostic::new(
        Code::ReadFailed,
        format!("It could not be read: {error}."),
        "Check the permissions of the file or folder.",
    );
    if path.is_empty() {
        diagnostic
    } else {
        diagnostic.in_file(path)
    }
}

fn too_large(path: String, limit: u64) -> Diagnostic {
    Diagnostic::new(
        Code::FileTooLarge,
        format!(
            "The file is larger than {} KiB, so it was not read.",
            limit / 1024
        ),
        "Workspace objects and notes are small. Split the content, or move large files \
         out of the workspace.",
    )
    .in_file(path)
}

/// Whether a link target leaves the workspace, judged from its text alone.
fn leaves_workspace(rel_dir: &str, target: &str) -> bool {
    if target.starts_with('/') {
        return true;
    }
    let mut depth = rel_dir.split('/').filter(|p| !p.is_empty()).count();
    for part in target.split('/') {
        match part {
            "" | "." => {}
            ".." => match depth.checked_sub(1) {
                Some(d) => depth = d,
                None => return true,
            },
            _ => depth += 1,
        }
    }
    false
}

#[cfg(test)]
mod tests {
    use super::leaves_workspace;
    use crate::diagnostic::Code;

    /// Every code that the walk reports either skips a file, and so makes a
    /// `.leyline` file read-only, or is listed here as one that does not.
    #[test]
    fn every_walk_code_that_skips_a_file_is_known() {
        const READS_ON: [Code; 3] = [
            Code::WorkspaceFileMissing,
            Code::SpaceFileMissing,
            // Both names are still read; only a copy could lose one.
            Code::FileNameCollision,
        ];
        let source = include_str!("reader.rs");
        let source = &source[..source.find("#[cfg(test)]").expect("tests")];
        let mut found = 0;
        for code in Code::ALL {
            let variant = format!("{code:?}");
            if !source.contains(&format!("Code::{variant},"))
                && !source.contains(&format!("Code::{variant}\n"))
            {
                continue;
            }
            found += 1;
            assert!(
                code.skips_file() != READS_ON.contains(code),
                "{code}: say whether the walk skips the file (Code::skips_file)"
            );
        }
        assert!(found >= 14, "only {found} codes found in the walk");
    }

    #[test]
    fn link_targets() {
        assert!(leaves_workspace("spaces/lab", "/etc/hosts"));
        assert!(leaves_workspace("", "../outside"));
        assert!(leaves_workspace("spaces/lab", "../../../x"));
        assert!(!leaves_workspace("spaces/lab", "../../leyline.yml"));
        assert!(!leaves_workspace("spaces/lab/resources", "router.yml"));
    }
}
