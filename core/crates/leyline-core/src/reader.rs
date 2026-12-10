//! Walking a workspace as untrusted input.
//!
//! The walk decides what to read: only regular files with one link, only in
//! the places that the layout gives, and within [`Limits`]. A [`Source`]
//! does the listing and reading.

use std::collections::BTreeMap;

use unicode_normalization::UnicodeNormalization;

use crate::diagnostic::{Code, Diagnostic};
use crate::layout::{Action, DirRole, Place, UnknownHint, decide};
use crate::limits::Limits;
use crate::message::{Arg, Join, text};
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
                        text::too_many_files(self.limits.max_entries),
                        text::too_many_files_fix(),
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
                        text::file_name_not_utf8(),
                        text::file_name_not_utf8_fix(),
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
                        text::path_too_long(self.limits.max_path_length),
                        text::path_too_long_fix(),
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
                action = Action::Unknown(UnknownHint::ArchiveLayoutOnly);
            }
            match entry.kind {
                EntryKind::Link { target } => {
                    let message = if target.as_deref().is_none_or(|t| leaves_workspace(rel, t)) {
                        text::link_may_leave()
                    } else {
                        text::link_not_followed()
                    };
                    self.report(
                        Diagnostic::new(Code::LinkNotFollowed, message, text::link_fix())
                            .in_file(path),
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
                    let message = match (is_folder, self.archive) {
                        (false, false) => text::unknown_file(),
                        (true, false) => text::unknown_folder(),
                        (false, true) => text::unknown_file_in_archive(),
                        (true, true) => text::unknown_folder_in_archive(),
                    };
                    self.report(
                        Diagnostic::new(Code::UnknownFile, message, hint.text()).in_file(path),
                    );
                }
                Action::TooDeep => self.report(
                    Diagnostic::new(
                        Code::TooDeep,
                        text::too_deep(self.limits.max_note_depth),
                        text::too_deep_fix(),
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
                text::workspace_file_missing(),
                text::workspace_file_missing_fix(),
            )),
            DirRole::Space(_) => self.report(
                Diagnostic::new(
                    Code::SpaceFileMissing,
                    text::space_file_missing(),
                    text::space_file_missing_fix(),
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
                        text::link_appeared(),
                        text::link_fix(),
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
                    Diagnostic::new(Code::HardLink, text::hard_link(), text::hard_link_fix())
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
                    text::workspace_too_large(self.limits.max_total_size / (1024 * 1024)),
                    text::workspace_too_large_fix(),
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
            for name in &group {
                self.report(
                    Diagnostic::new(
                        Code::FileNameCollision,
                        text::file_name_collision(Arg::values(&group, Join::List)),
                        text::file_name_collision_fix(),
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
        text::special_file(),
        text::special_file_fix(),
    )
    .in_file(path)
}

fn read_failed(path: &str, error: &str) -> Diagnostic {
    let diagnostic = Diagnostic::new(
        Code::ReadFailed,
        text::read_failed(Arg::detail(error)),
        text::read_failed_fix(),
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
        text::file_too_large(limit / 1024),
        text::file_too_large_fix(),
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
