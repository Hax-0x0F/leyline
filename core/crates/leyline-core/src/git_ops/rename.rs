//! The rename that git recorded for a note that is gone (issue #54,
//! ADR 0025, section 10).
//!
//! `git log --follow` follows a file back from a path that exists; from a
//! path that is gone it shows only the commit that deleted it (`D`), not
//! the rename (tested with git 2.56.1 on 2026-12-08). So the core asks for
//! that commit with `git log --follow -M --name-status -z`, then reads the
//! renames of that commit with `git diff-tree -M` and takes the one from the
//! missing path. A chain of renames is followed a few steps, until a path
//! that the workspace has.

use super::runner::Call;
use super::{GitError, GitWorkspace, check_path, parse};
use crate::workspace::Workspace;

/// The most renames followed from one path.
const MAX_STEPS: usize = 8;

impl GitWorkspace {
    /// The path that the file at `missing` was renamed to in the history of
    /// the current branch, if git found a rename, followed while the new
    /// path is gone too. Runs git with the same switches as every other
    /// call. `None` if git recorded none.
    ///
    /// # Errors
    ///
    /// See [`GitError`]; the repository is checked first.
    pub fn renamed(&self, missing: &str) -> Result<Option<String>, GitError> {
        self.repo()?;
        check_path(missing)?;
        let mut path = missing.to_owned();
        let mut found = None;
        for _ in 0..MAX_STEPS {
            let Some(next) = self.renamed_once(&path)? else {
                break;
            };
            if self.read_working_exists(&next) {
                return Ok(Some(next));
            }
            found = Some(next.clone());
            path = next;
        }
        Ok(found)
    }

    fn renamed_once(&self, path: &str) -> Result<Option<String>, GitError> {
        let log = self.ok(Call::new(
            "log",
            [
                "--follow",
                "-M",
                "--name-status",
                "-z",
                "--no-ext-diff",
                "--no-textconv",
                "--no-color",
                "--max-count=1",
                "--format=%x00%H",
                "--",
                path,
            ],
        ))?;
        // `\0<commit>\n\0<status>\0<path>\0…`: the first field after the
        // leading NUL is the newest commit that touched the path.
        let commit = log
            .split(|b| *b == 0)
            .map(|f| String::from_utf8_lossy(f).trim().to_owned())
            .find(|f| !f.is_empty())
            .filter(|c| c.len() >= 40 && c.bytes().all(|b| b.is_ascii_hexdigit()));
        let Some(commit) = commit else {
            return Ok(None);
        };
        let parent = format!("{commit}^");
        let output = self.runner.run(Call::new(
            "diff-tree",
            [
                "-r",
                "-M",
                "--name-status",
                "-z",
                "--no-ext-diff",
                "--no-textconv",
                "--no-commit-id",
                parent.as_str(),
                commit.as_str(),
            ],
        ))?;
        if !output.ok() {
            // The root commit has no parent: no rename.
            return Ok(None);
        }
        Ok(parse::renames(&output.stdout)
            .into_iter()
            .find(|(old, _)| old == path)
            .map(|(_, new)| new))
    }

    fn read_working_exists(&self, path: &str) -> bool {
        let (dir, name) = path.rsplit_once('/').unwrap_or(("", path));
        self.folder.folder(dir).is_ok_and(|folder| {
            rustix::fs::statat(&folder, name, rustix::fs::AtFlags::SYMLINK_NOFOLLOW).is_ok()
        })
    }
}

impl Workspace {
    /// Suggestions for a broken link to the note at `missing`, written in
    /// the note at `note`: first the note that git recorded `missing` was
    /// renamed to, if `git` is given and the workspace has that note, then
    /// notes with the same file name ([`crate::LinkState::Broken`]). At
    /// most [`crate::MAX_SUGGESTIONS`]. A git error leaves only the second
    /// source.
    #[must_use]
    pub fn note_suggestions(
        &self,
        note: &str,
        missing: &str,
        git: Option<&GitWorkspace>,
    ) -> Vec<String> {
        let mut out = Vec::new();
        if let Some(git) = git
            && let Ok(Some(renamed)) = git.renamed(missing)
            && self
                .document(&renamed)
                .is_some_and(crate::Document::is_note)
        {
            out.push(renamed);
        }
        for path in self.same_name(note, missing) {
            if !out.contains(&path) {
                out.push(path);
            }
        }
        out.truncate(crate::MAX_SUGGESTIONS);
        out
    }
}
