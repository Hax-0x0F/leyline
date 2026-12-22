//! The files that a push would send (ADR 0025, section 5).

use std::collections::BTreeMap;

use super::runner::Call;
use super::{ChangeKind, GitChange, GitError, GitWorkspace, parse};

impl GitWorkspace {
    /// Every file that a commit of `range` adds, changes or removes, in path
    /// order. This is not the difference between the two ends of `range`: a
    /// file that one commit adds and a later one removes is sent too. All of
    /// the range is read, also past [`super::MAX_GIT_COMMITS`].
    pub(super) fn sent_files(&self, range: &str) -> Result<Vec<GitChange>, GitError> {
        let bytes = self.ok(Call::new(
            "log",
            [
                "--no-ext-diff",
                "--no-textconv",
                "--no-color",
                "--topo-order",
                "--no-renames",
                // A merge lists what differs from each of its parents, such
                // as a file written while resolving a conflict.
                "--diff-merges=combined",
                "--name-status",
                "-z",
                "--format=",
                range,
                "--",
            ],
        ))?;
        // The newest commit comes first: the newest and the oldest change.
        let mut files = BTreeMap::new();
        for (kind, path) in parse::name_status(&bytes)? {
            files.entry(path).or_insert((kind, kind)).1 = kind;
        }
        Ok(files
            .into_iter()
            .map(|(path, (newest, oldest))| GitChange {
                leyline: crate::layout::is_workspace_file(&path),
                path,
                kind: match (newest, oldest) {
                    (ChangeKind::Deleted, _) => ChangeKind::Deleted,
                    (_, ChangeKind::Added) => ChangeKind::Added,
                    // Removed and added again.
                    (ChangeKind::Added, _) => ChangeKind::Modified,
                    (kind, _) => kind,
                },
                tracked: true,
            })
            .collect())
    }
}
