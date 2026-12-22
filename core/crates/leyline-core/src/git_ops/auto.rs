//! A commit for each save, and a fetch and fast-forward by themselves
//! (ADR 0029).
//!
//! [`GitWorkspace::commit_save`] is the one place where a save is committed:
//! every write path of a shell gives it the paths that the write changed
//! ([`crate::SavedChange`]) and a one-line message, and nothing else in the
//! working tree is part of the commit. It needs no remote, so a repository
//! without an upstream gets its commits too.
//!
//! [`GitWorkspace::fetch_by_itself`] fetches the upstream branch, and
//! [`GitWorkspace::fast_forward_if_clean`] moves forward to it only when that
//! cannot surprise anyone: the branch has no commit the remote lacks, and no
//! tracked file has an uncommitted change. A diverged branch waits for a
//! person's Merge…. [`GitWorkspace::sync`] runs both. The fetch may run
//! next to a save; the fast-forward runs where the shell's writes run. It
//! never asks the person anything: `ssh`
//! runs with `BatchMode=yes` and no askpass program, a security key that
//! needs a touch is not used, and an unknown host key stops it.

use std::collections::BTreeSet;
use std::ffi::OsString;
use std::path::Path;

use unicode_normalization::UnicodeNormalization;

use super::parse;
use super::runner::{Call, CallStop, GitCancel};
use super::ssh;
use super::{ChangeKind, GitError, GitWorkspace, author, author_switches, check_path};
use crate::local::GitLocal;

/// The longest message of a save's commit, in bytes: one line that names
/// the action and the objects.
pub const MAX_SAVE_MESSAGE: usize = 1024;

/// A save to commit: the paths it wrote and the line that says what it did.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SaveCommit<'a> {
    /// Every path the save wrote, created or removed, from
    /// [`crate::SavedChange::paths`]. A folder stands for every tracked
    /// file below it that changed or is gone, for a space whose folder
    /// went to the Trash; never for an untracked file.
    pub paths: &'a [String],
    /// One line in the interface language, written by Leyline, never by
    /// Claude.
    pub message: &'a str,
}

/// What [`GitWorkspace::commit_save`] did.
#[derive(Clone, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum SaveCommitted {
    /// A new commit, with exactly these paths.
    Commit {
        /// The commit.
        id: String,
        /// The files in it, in path order.
        paths: Vec<String>,
    },
    /// None of the paths differs from the last commit, for example a save
    /// of the same text, or a change that an earlier commit already took.
    NothingChanged,
}

/// What a fetch by itself, and the step after it, did.
#[derive(Clone, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum SyncResult {
    /// The remote's branch has nothing that is not here.
    NothingNew,
    /// The branch moved forward to the remote's commit.
    FastForward {
        /// The commit now.
        head: String,
    },
    /// Both have commits the other lacks: a person merges them, from the
    /// pull sheet. Nothing was merged.
    Diverged,
    /// The remote has new commits, but tracked files have changes that
    /// are not committed, so nothing moved.
    Waiting {
        /// The files.
        paths: Vec<String>,
    },
}

impl GitWorkspace {
    /// Commits exactly the files in `save.paths` that differ from the last
    /// commit, with `save.message`, as the author in `local`. Other
    /// changes in the working tree, also ones already staged, stay as they
    /// are. Nothing leaves the computer. Never amends or rewrites: an Undo
    /// is a save like any other, and gets a commit of its own.
    ///
    /// # Errors
    ///
    /// [`GitError::NoAuthor`] until the person gave a name and an address:
    /// the save stays written and waits. [`GitError::Unseen`] when nothing
    /// differs but git does not see a file among the paths. [`GitError::Merging`] during a
    /// merge, [`GitError::BadMessage`] for a message that is not one line,
    /// [`GitError::BadPath`], [`GitError::Detached`], and the refusals of
    /// every operation. Nothing is committed then.
    pub fn commit_save(
        &self,
        save: &SaveCommit<'_>,
        local: &GitLocal,
    ) -> Result<SaveCommitted, GitError> {
        let repo = self.local_repo()?;
        // Writes are refused during a merge, rebase, cherry-pick or revert,
        // so a save never reaches here then; a commit would join it.
        if repo.merging || crate::git::state(&self.folder).operation.is_some() {
            return Err(GitError::Merging);
        }
        let author = author(local)?;
        let message = save.message.trim();
        if message.is_empty()
            || message.len() > MAX_SAVE_MESSAGE
            || message.chars().any(char::is_control)
        {
            return Err(GitError::BadMessage);
        }
        if save.paths.is_empty() {
            return Err(GitError::NotChanged {
                path: String::new(),
            });
        }
        for path in save.paths {
            check_path(path)?;
        }
        let status = self.status_entries()?;
        // Git on macOS reports names in NFC (`core.precomposeunicode`),
        // while a file on disk, and so the save's path, can be NFD. Compare
        // both in NFC and give git its own form.
        let named: Vec<String> = save.paths.iter().map(|p| nfc(p)).collect();
        let mut paths = BTreeSet::new();
        for entry in &status.entries {
            let path = nfc(&entry.path);
            let exact = named.contains(&path);
            // A folder stands only for tracked files below it, removed or
            // changed: an untracked file there was never written by
            // Leyline, such as another tool's file or `.DS_Store` that
            // came back from the Trash with the folder.
            let below = entry.tracked
                && named.iter().any(|p| {
                    path.strip_prefix(p.as_str())
                        .is_some_and(|rest| rest.starts_with('/'))
                });
            if !exact && !below {
                continue;
            }
            if entry.kind == ChangeKind::Unmerged {
                return Err(GitError::Merging);
            }
            paths.insert(entry.path.clone());
        }
        if paths.is_empty() {
            self.check_seen(save.paths)?;
            return Ok(SaveCommitted::NothingChanged);
        }
        let paths: Vec<String> = paths.into_iter().collect();
        let mut add: Vec<OsString> = vec!["--all".into(), "--".into()];
        add.extend(paths.iter().map(OsString::from));
        self.ok(Call::new("add", add))?;
        // `--only` with the paths: the commit takes these files as they
        // are now, and nothing else that is staged.
        let mut args: Vec<OsString> = vec![
            "--no-verify".into(),
            "--no-gpg-sign".into(),
            "--cleanup=strip".into(),
            "--file=-".into(),
            "--only".into(),
            "--".into(),
        ];
        args.extend(paths.iter().map(OsString::from));
        let mut call = Call::new("commit", args);
        call.config = author_switches(&author);
        call.stdin = Some(format!("{message}\n").into_bytes());
        self.ok(call)?;
        Ok(SaveCommitted::Commit {
            id: self.head()?.ok_or_else(parse::bad_output)?,
            paths,
        })
    }

    /// Nothing among `paths` differs from the last commit: fine if git
    /// tracks each file that is there, as after a save of the same text.
    /// A file that git does not see, because the repository's `.gitignore`
    /// leaves it out or its name differs from git's only in case, would
    /// stay uncommitted without a word, so it is an error the shell shows.
    fn check_seen(&self, paths: &[String]) -> Result<(), GitError> {
        let files: Vec<&String> = paths.iter().filter(|p| self.is_file(p)).collect();
        if files.is_empty() {
            return Ok(());
        }
        let mut args: Vec<OsString> = vec!["-z".into(), "--".into()];
        args.extend(files.iter().map(OsString::from));
        let tracked: BTreeSet<String> = parse::paths(&self.ok(Call::new("ls-files", args))?)?
            .iter()
            .map(|p| nfc(p))
            .collect();
        match files.into_iter().find(|p| !tracked.contains(&nfc(p))) {
            Some(path) => Err(GitError::Unseen { path: path.clone() }),
            None => Ok(()),
        }
    }

    /// Whether `path` is a regular file in the workspace, not following a
    /// link.
    fn is_file(&self, path: &str) -> bool {
        let (dir, name) = path.rsplit_once('/').unwrap_or(("", path));
        self.folder.folder(dir).is_ok_and(|folder| {
            rustix::fs::statat(&folder, name, rustix::fs::AtFlags::SYMLINK_NOFOLLOW)
                .is_ok_and(|s| rustix::fs::FileType::from_raw_mode(s.st_mode).is_file())
        })
    }

    /// Fetches the upstream branch with the key bound to it, then moves
    /// forward to it when this branch has nothing the remote lacks and no
    /// tracked file has an uncommitted change: [`GitWorkspace::fetch_by_itself`]
    /// and then [`GitWorkspace::fast_forward_if_clean`]. A shell that
    /// writes files runs the two apart, so a slow fetch never holds its
    /// writes.
    ///
    /// # Errors
    ///
    /// Those of both steps.
    pub fn sync(&self, local: &GitLocal, cancel: &GitCancel) -> Result<SyncResult, GitError> {
        self.fetch_by_itself(local, cancel)?;
        self.fast_forward_if_clean()
    }

    /// Fetches the upstream branch with the key bound to it, and changes
    /// nothing else. Never asks the person anything: run when the
    /// workspace opens, every few minutes and before the push sheet
    /// (ADR 0029, section 2). `cancel` ends it, and its own time limit if
    /// it has one.
    ///
    /// The fetch writes only objects and `refs/remotes/...`, under git's
    /// own locks, and never the index, the branch or a file in the working
    /// tree (`--no-write-fetch-head`, `gc.auto=0`). So it may run while a
    /// save is written or committed.
    ///
    /// # Errors
    ///
    /// [`GitError::AutoPullOff`] with a git that lacks the security fix,
    /// before anything runs; [`GitError::NeedsTouch`] for a security key;
    /// [`GitError::NotBound`] without a key; [`GitError::HostKey`] for an
    /// unknown or changed host key, which the person checks with a fetch
    /// by hand; [`GitError::KeyRefused`] when the remote did not take the
    /// key without the person; [`GitError::Unreachable`] offline;
    /// [`GitError::Merging`]; and the refusals of every operation.
    pub fn fetch_by_itself(&self, local: &GitLocal, cancel: &GitCancel) -> Result<(), GitError> {
        let repo = self.repo()?;
        if repo.version.lacks_security_fix {
            return Err(GitError::AutoPullOff {
                version: repo.version.text,
            });
        }
        if repo.merging || crate::git::state(&self.folder).operation.is_some() {
            return Err(GitError::Merging);
        }
        if let Some(key) = local.key_file(&repo.url)
            && ssh::needs_touch(Path::new(key))
        {
            return Err(GitError::NeedsTouch);
        }
        self.fetch_repo(&repo, local, cancel).map_err(by_itself)?;
        if cancel.is_cancelled() {
            return Err(GitError::Cancelled);
        }
        Ok(())
    }

    /// Moves forward to the upstream branch as the last fetch left it,
    /// when this branch has no commit the remote lacks and no tracked file
    /// has an uncommitted change. Never merges and never reaches the
    /// remote. A shell runs it where its writes run, one at a time, so no
    /// save lands between the check of the files and the merge.
    ///
    /// # Errors
    ///
    /// [`GitError::AutoPullOff`] with a git that lacks the security fix;
    /// [`GitError::Merging`] during a merge, rebase, cherry-pick or
    /// revert; and the refusals of every operation.
    pub fn fast_forward_if_clean(&self) -> Result<SyncResult, GitError> {
        // The fetch may have made the upstream ref for the first time.
        let repo = self.repo()?;
        if repo.version.lacks_security_fix {
            return Err(GitError::AutoPullOff {
                version: repo.version.text,
            });
        }
        if repo.merging || crate::git::state(&self.folder).operation.is_some() {
            return Err(GitError::Merging);
        }
        let Some(upstream) = repo.upstream else {
            return Ok(SyncResult::NothingNew);
        };
        let theirs = self.rev(&upstream)?;
        let ours = self.head()?;
        if let Some(ours) = &ours {
            if *ours == theirs || self.is_ancestor(&theirs, ours)? {
                return Ok(SyncResult::NothingNew);
            }
            if !self.is_ancestor(ours, &theirs)? {
                return Ok(SyncResult::Diverged);
            }
        }
        let status = self.status_entries()?;
        let waiting: Vec<String> = status
            .entries
            .iter()
            .filter(|e| e.tracked)
            .map(|e| e.path.clone())
            .collect();
        if !waiting.is_empty() {
            return Ok(SyncResult::Waiting { paths: waiting });
        }
        let mut call = Call::new(
            "merge",
            [
                "--ff-only",
                "--no-stat",
                "--no-verify",
                "--",
                upstream.as_str(),
            ],
        );
        // Once it started, it finishes, so the working tree is never left
        // halfway.
        call.stop = CallStop::Never;
        self.ok(call)?;
        Ok(SyncResult::FastForward {
            head: self.head()?.ok_or_else(parse::bad_output)?,
        })
    }
}

/// `text` in Unicode's composed form (NFC).
fn nfc(text: &str) -> String {
    text.nfc().collect()
}

/// A failed fetch by itself, in the words the status needs: what stopped
/// it, and so what the person does.
fn by_itself(error: GitError) -> GitError {
    let GitError::Failed { message } = error else {
        return error;
    };
    let lower = message.to_ascii_lowercase();
    let refused = [
        "permission denied",
        "agent refused operation",
        "sign_and_send_pubkey",
        "too many authentication failures",
        "no more authentication methods",
        "confirm user presence",
    ];
    // The first is also how libcurl's "Could not resolve host:" starts.
    let unreachable = [
        "could not resolve host",
        "couldn't connect to server",
        "network is unreachable",
        "no route to host",
        "connection timed out",
        "operation timed out",
        "connection refused",
        "connection closed by",
        "connection reset",
    ];
    if refused.iter().any(|w| lower.contains(w)) {
        GitError::KeyRefused { message }
    } else if unreachable.iter().any(|w| lower.contains(w)) {
        GitError::Unreachable { message }
    } else {
        GitError::Failed { message }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_words_of_ssh_say_why_a_fetch_by_itself_stopped() {
        let failed = |m: &str| GitError::Failed {
            message: m.to_owned(),
        };
        assert!(matches!(
            by_itself(failed("git@example.com: Permission denied (publickey).")),
            GitError::KeyRefused { .. }
        ));
        assert!(matches!(
            by_itself(failed(
                "sign_and_send_pubkey: signing failed: agent refused operation"
            )),
            GitError::KeyRefused { .. }
        ));
        assert!(matches!(
            by_itself(failed("ssh: Could not resolve hostname example.com")),
            GitError::Unreachable { .. }
        ));
        assert!(matches!(
            by_itself(failed("fatal: something else")),
            GitError::Failed { .. }
        ));
        // git 2.54.0 over HTTPS with `LC_ALL=C`, seen on 2026-12-22.
        for offline in [
            "fatal: unable to access 'https://example.com/x.git/': \
             Could not resolve host: example.com",
            "fatal: unable to access 'https://example.com/x.git/': \
             Failed to connect to example.com port 443 after 4 ms: Couldn't connect to server",
        ] {
            assert!(
                matches!(by_itself(failed(offline)), GitError::Unreachable { .. }),
                "{offline}"
            );
        }
        assert_eq!(by_itself(GitError::NeedsTouch), GitError::NeedsTouch);
    }
}
