//! Counts in words, not commits (ADR 0033, section 10): how many changes
//! are not sent, and whether changes from others are waiting.
//!
//! Each save is a commit (ADR 0029), so a change that is not sent is a
//! commit that is not on the remote. The shell says "3 changes not sent"
//! and "Changes from others are waiting" from these two numbers. The
//! commits themselves stay in [`GitWorkspace::status`] and the push sheet,
//! for More › Info. Nothing here reaches the remote: "waiting" is as of the
//! last fetch, which the app makes by itself (ADR 0029).

use super::runner::Call;
use super::{GitError, GitWorkspace};

/// What is not sent, and what is waiting, as of the last fetch.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SyncCounts {
    /// Changes here that the remote does not have yet. Before the first
    /// push, every change in the workspace.
    pub not_sent: u32,
    /// Whether the remote has changes that are not here yet.
    pub changes_waiting: bool,
}

impl GitWorkspace {
    /// How many changes are not sent, and whether changes from others are
    /// waiting. Reads only the repository: no call reaches the remote.
    ///
    /// # Errors
    ///
    /// [`GitError::NoUpstream`] for a workspace with no remote to send to,
    /// and the other errors of [`GitWorkspace::status`].
    pub fn sync_counts(&self) -> Result<SyncCounts, GitError> {
        let repo = self.repo()?;
        let count = |range: &str| -> Result<u32, GitError> {
            let out = self.ok(Call::new("rev-list", ["--count", range]))?;
            Ok(String::from_utf8_lossy(&out).trim().parse().unwrap_or(0))
        };
        let has_head = self.head()?.is_some();
        let not_sent = match (&repo.upstream, has_head) {
            (_, false) => 0,
            (Some(upstream), true) => count(&format!("{upstream}..HEAD"))?,
            // Never fetched or pushed: everything is still here only.
            (None, true) => count("HEAD")?,
        };
        let changes_waiting = match (&repo.upstream, has_head) {
            (Some(upstream), true) => count(&format!("HEAD..{upstream}"))? > 0,
            (Some(_), false) => true,
            (None, _) => false,
        };
        Ok(SyncCounts {
            not_sent,
            changes_waiting,
        })
    }
}
