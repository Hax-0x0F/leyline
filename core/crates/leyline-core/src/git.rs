//! What git is doing in the working tree that holds a workspace (ADR 0003,
//! decided on 2026-12-02).
//!
//! A note is not written while a merge, rebase, cherry-pick or revert is in
//! progress, or when it holds conflict markers. Leyline finds this out by
//! reading names in the git directory, as git's own prompt does: this check
//! starts no git and reads none of git's settings. Commit, pull and push
//! are in `git_ops`.

use std::fmt;
use std::io::{self, Read};
use std::os::fd::OwnedFd;

use rustix::fs::{AtFlags, FileType, Mode, OFlags};

use crate::source::{Entry, FolderId, FolderSource, GitRepository, ReadError, Source, SourceKind};
use crate::{Limits, Report, Workspace};

/// A git operation that is in progress and not finished.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum GitOperation {
    /// `MERGE_HEAD` is in the git directory.
    Merge,
    /// `rebase-merge` or `rebase-apply` is (also `git am`).
    Rebase,
    /// `CHERRY_PICK_HEAD` is.
    CherryPick,
    /// `REVERT_HEAD` is.
    Revert,
}

impl GitOperation {
    /// The stable text form: `merge`, `rebase`, `cherry-pick` or `revert`.
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            GitOperation::Merge => "merge",
            GitOperation::Rebase => "rebase",
            GitOperation::CherryPick => "cherry-pick",
            GitOperation::Revert => "revert",
        }
    }
}

impl fmt::Display for GitOperation {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

/// The git state of a workspace folder, read now.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct GitState {
    /// Whether a `.git` was found in the folder or above it.
    pub in_tree: bool,
    /// The operation in progress, if the git directory could be read and
    /// shows one.
    pub operation: Option<GitOperation>,
}

impl crate::workspace::Workspace {
    /// The git operation in progress in the repository whose working tree
    /// holds the folder, read now, so a shell can say why notes are not
    /// written before a write is tried. `None` outside git.
    #[must_use]
    pub fn git_operation(&self, folder: &FolderSource) -> Option<GitOperation> {
        state(folder).operation
    }
}

/// A `.git` file of a linked worktree or submodule is a line
/// `gitdir: <path>`; it is never longer than this.
const GITFILE_LIMIT: u64 = 4096;

/// Reads the git state of `folder` now. `.git` is looked for as
/// [`crate::Source::git_repository`] does. A git directory that cannot be
/// opened shows no operation: git itself would fail there too.
pub(crate) fn state(folder: &FolderSource) -> GitState {
    let Some((dir, kind)) = find_dot_git(folder.root()) else {
        return GitState::default();
    };
    let operation = git_dir(&dir, kind).and_then(|git| operation(&git));
    GitState {
        in_tree: true,
        operation,
    }
}

/// The folder that holds `.git`, from `root` up to the top of its file
/// system, and what `.git` is: a folder or a file. A link does not count.
fn find_dot_git(root: &OwnedFd) -> Option<(OwnedFd, FileType)> {
    let mut dir = rustix::io::dup(root).ok()?;
    let mut stat = rustix::fs::fstat(&dir).ok()?;
    for _ in 0..4096 {
        if let Ok(git) = rustix::fs::statat(&dir, ".git", AtFlags::SYMLINK_NOFOLLOW) {
            let kind = FileType::from_raw_mode(git.st_mode);
            if matches!(kind, FileType::Directory | FileType::RegularFile) {
                return Some((dir, kind));
            }
        }
        let parent = rustix::fs::openat(
            &dir,
            "..",
            OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
            Mode::empty(),
        )
        .ok()?;
        let above = rustix::fs::fstat(&parent).ok()?;
        // The top of the file system, or another file system.
        if above.st_dev != stat.st_dev || above.st_ino == stat.st_ino {
            return None;
        }
        dir = parent;
        stat = above;
    }
    None
}

/// Opens the git directory: `.git` itself, or the folder that a `.git` file
/// names (`gitdir: <path>`, relative to the folder that holds the file).
fn git_dir(holder: &OwnedFd, kind: FileType) -> Option<OwnedFd> {
    let flags = OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC;
    if kind == FileType::Directory {
        return rustix::fs::openat(holder, ".git", flags | OFlags::NOFOLLOW, Mode::empty()).ok();
    }
    let file = rustix::fs::openat(
        holder,
        ".git",
        OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC,
        Mode::empty(),
    )
    .ok()?;
    if FileType::from_raw_mode(rustix::fs::fstat(&file).ok()?.st_mode) != FileType::RegularFile {
        return None;
    }
    let mut bytes = Vec::new();
    std::fs::File::from(file)
        .take(GITFILE_LIMIT)
        .read_to_end(&mut bytes)
        .ok()?;
    let text = std::str::from_utf8(&bytes).ok()?;
    let path = text.lines().next()?.strip_prefix("gitdir:")?.trim();
    if path.is_empty() || path.contains('\0') {
        return None;
    }
    // Like git, the path is followed as written: it names a folder of the
    // same repository, and only names in it are looked at.
    rustix::fs::openat(holder, path, flags, Mode::empty()).ok()
}

/// The operation that the names in the git directory show.
fn operation(git: &OwnedFd) -> Option<GitOperation> {
    let has = |name: &str| rustix::fs::statat(git, name, AtFlags::SYMLINK_NOFOLLOW).is_ok();
    if has("rebase-merge") || has("rebase-apply") {
        Some(GitOperation::Rebase)
    } else if has("MERGE_HEAD") {
        Some(GitOperation::Merge)
    } else if has("CHERRY_PICK_HEAD") {
        Some(GitOperation::CherryPick)
    } else if has("REVERT_HEAD") {
        Some(GitOperation::Revert)
    } else {
        None
    }
}

/// The line, from 1, where the first complete set of git conflict markers
/// starts: a line `<<<<<<<` (alone or with a space and a label), later a
/// line `=======`, and later a line `>>>>>>>`. A setext heading's
/// `=======` alone is not a conflict. `None` if there is no such set.
#[must_use]
pub fn conflict_markers(text: &str) -> Option<u32> {
    let mut start: Option<usize> = None;
    let mut separator = false;
    for (index, line) in text.split('\n').enumerate() {
        let line = line.strip_suffix('\r').unwrap_or(line);
        if marker(line, '<') {
            start = Some(index + 1);
            separator = false;
        } else if start.is_some() && line == "=======" {
            separator = true;
        } else if separator && marker(line, '>') {
            return start.and_then(|line| u32::try_from(line).ok());
        }
    }
    None
}

/// The check of a workspace folder during a merge, with this computer's side
/// of every conflict: a file that holds git's markers is read without the
/// base and the other side. It counts what is wrong apart from the conflict
/// itself, which waits for the person and is no fault of the workspace. It
/// is only for that count: [`crate::Workspace::check`] still reports the
/// markers, and finishing a merge refuses them.
#[must_use]
pub fn check_this_computers_side(source: &dyn Source, limits: &Limits) -> Report {
    Workspace::read(&ThisComputersSide(source), limits).check()
}

struct ThisComputersSide<'a>(&'a dyn Source);

impl Source for ThisComputersSide<'_> {
    fn list(&self, folder: &str) -> io::Result<Vec<Entry>> {
        self.0.list(folder)
    }

    fn read(&self, path: &str, limit: u64) -> Result<Vec<u8>, ReadError> {
        let bytes = self.0.read(path, limit)?;
        Ok(match std::str::from_utf8(&bytes) {
            Ok(text) if conflict_markers(text).is_some() => {
                this_computers_side(text).map_or(bytes, String::into_bytes)
            }
            _ => bytes,
        })
    }

    fn kind(&self) -> SourceKind {
        self.0.kind()
    }

    fn folder_id(&self) -> Option<FolderId> {
        self.0.folder_id()
    }

    fn git_repository(&self) -> Option<GitRepository> {
        self.0.git_repository()
    }
}

/// `text` with each conflict replaced by its first side, which is this
/// computer's in a merge. `None` if a conflict does not close.
fn this_computers_side(text: &str) -> Option<String> {
    #[derive(PartialEq)]
    enum Part {
        Common,
        Ours,
        Dropped,
    }
    let mut part = Part::Common;
    let mut out = String::with_capacity(text.len());
    for whole in text.split_inclusive('\n') {
        let line = whole.strip_suffix('\n').unwrap_or(whole);
        let line = line.strip_suffix('\r').unwrap_or(line);
        match part {
            Part::Common if marker(line, '<') => part = Part::Ours,
            // `|||||||` starts the base, which `diff3` markers add.
            Part::Ours if marker(line, '|') || line == "=======" => part = Part::Dropped,
            Part::Dropped if marker(line, '>') => part = Part::Common,
            Part::Common | Part::Ours => out.push_str(whole),
            Part::Dropped => {}
        }
    }
    (part == Part::Common).then_some(out)
}

fn marker(line: &str, c: char) -> bool {
    let mut chars = line.chars();
    (0..7).all(|_| chars.next() == Some(c)) && matches!(chars.next(), None | Some(' '))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn this_computers_side_of_each_conflict() {
        let text = "a\n<<<<<<< HEAD\nmine\n=======\ntheirs\n>>>>>>> other\nb\r\n\
                    <<<<<<< HEAD\r\nmine2\r\n||||||| base\r\nwas\r\n=======\r\ntheirs2\r\n>>>>>>> other\r\n";
        assert_eq!(
            this_computers_side(text).as_deref(),
            Some("a\nmine\nb\r\nmine2\r\n")
        );
        assert_eq!(this_computers_side("<<<<<<< HEAD\nmine\n=======\n"), None);
    }

    #[test]
    fn markers() {
        let conflict = "# Note\n<<<<<<< HEAD\nours\n=======\ntheirs\n>>>>>>> branch\n";
        assert_eq!(conflict_markers(conflict), Some(2));
        assert_eq!(
            conflict_markers("a\r\n<<<<<<<\r\nx\r\n=======\r\ny\r\n>>>>>>>\r\n"),
            Some(2)
        );
        // diff3 style keeps the base between `|||||||` and `=======`.
        assert_eq!(
            conflict_markers("<<<<<<< ours\na\n||||||| base\nb\n=======\nc\n>>>>>>> theirs"),
            Some(1)
        );
        for text in [
            "Title\n=======\n",
            "<<<<<<< HEAD\nonly the start\n",
            "<<<<<<< HEAD\n>>>>>>> branch\n",
            "=======\n<<<<<<< x\n>>>>>>> y\n",
            "<<<<<<<< eight\n=======\n>>>>>>> y\n",
            "<<<<<<<x\n=======\n>>>>>>> y\n",
            "<<<<<<< x\n========\n>>>>>>> y\n",
            " <<<<<<< x\n=======\n>>>>>>> y\n",
            "",
        ] {
            assert_eq!(conflict_markers(text), None, "{text:?}");
        }
    }
}
