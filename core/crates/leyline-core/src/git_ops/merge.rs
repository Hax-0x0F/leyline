//! Pull and conflicts (ADR 0025, section 6): `git fetch`, then a
//! fast-forward or a merge, never a rebase. A conflict is resolved by the
//! person, one file at a time; Finish commits the merge only when no file
//! is unmerged, no markers remain and every merged object passes the
//! check. Abort runs `git merge --abort`.

use std::collections::BTreeMap;
use std::ffi::OsString;

use super::parse;
use super::runner::{Call, CallStop, GitCancel};
use super::{
    ConflictFile, ConflictSide, GitError, GitWorkspace, MergeProblem, PullResult, Repo, Resolution,
    author, author_switches, check_path,
};
use crate::git::conflict_markers;
use crate::local::GitLocal;
use crate::write::{Base, Folders, NewText, WritePlace, write_in};
use crate::{Limits, Severity, Version, Workspace};

/// `merge` values that git resolves without a person: a named driver.
/// Built-in text and binary merges stop at a conflict.
fn merge_value_allowed(value: &str) -> bool {
    matches!(value, "unspecified" | "set" | "unset" | "text" | "binary")
}

impl GitWorkspace {
    /// Pulls: fetches the upstream remote, then moves forward to it, or
    /// merges it when both have commits. Refused while tracked files have
    /// uncommitted changes; Leyline never stashes. Unsaved text and drafts
    /// are outside the working tree and stay as they are.
    ///
    /// `cancel` and the time limit end the fetch. Once it is done, a
    /// cancel stops the pull before the merge starts; the local merge
    /// itself is never ended, so a pull is either not merged at all, or
    /// done, or a merge in progress with its conflicts.
    ///
    /// # Errors
    ///
    /// See [`GitError`]; [`GitError::Uncommitted`] lists the files to
    /// commit first; [`GitError::Cancelled`], [`GitError::TimedOut`].
    pub fn pull(&self, local: &GitLocal, cancel: &GitCancel) -> Result<PullResult, GitError> {
        let repo = self.repo()?;
        if repo.merging {
            return Err(GitError::Merging);
        }
        let author = author(local)?;
        let status = self.status_entries()?;
        let blocked: Vec<String> = status
            .entries
            .iter()
            .filter(|e| e.tracked)
            .map(|e| e.path.clone())
            .collect();
        if !blocked.is_empty() {
            return Err(GitError::Uncommitted { paths: blocked });
        }
        self.fetch_repo(&repo, local, cancel)?;
        if cancel.is_cancelled() {
            return Err(GitError::Cancelled);
        }
        // The fetch may have made the upstream ref for the first time.
        let repo = self.repo()?;
        let upstream = repo.upstream.clone().ok_or_else(|| GitError::NoUpstream {
            branch: repo.branch.clone(),
        })?;
        let head = self.head()?;
        let theirs = self.rev(&upstream)?;
        let Some(ours) = head else {
            return self.fast_forward(&upstream);
        };
        if ours == theirs || self.is_ancestor(&theirs, &ours)? {
            return Ok(PullResult::NothingNew);
        }
        if self.is_ancestor(&ours, &theirs)? {
            return self.fast_forward(&upstream);
        }
        self.check_merge_attributes(&repo, &ours, &theirs)?;
        let mut call = Call::new(
            "merge",
            [
                "--no-edit",
                "--no-gpg-sign",
                "--no-verify",
                "--no-ff",
                "--no-log",
                "--no-stat",
                "--no-autostash",
                "--",
                upstream.as_str(),
            ],
        );
        call.config = author_switches(&author);
        // Never ended halfway: see the method's documentation.
        call.stop = CallStop::Never;
        let output = self.runner.run(call)?;
        if output.ok() {
            return Ok(PullResult::Merged {
                head: self.head()?.ok_or_else(parse::bad_output)?,
            });
        }
        let unmerged = self.unmerged_paths()?;
        if crate::git::state(&self.folder).operation == Some(crate::GitOperation::Merge)
            && !unmerged.is_empty()
        {
            return Ok(PullResult::Conflicts(unmerged));
        }
        Err(output.failed())
    }

    fn fast_forward(&self, upstream: &str) -> Result<PullResult, GitError> {
        let mut call = Call::new(
            "merge",
            ["--ff-only", "--no-stat", "--no-verify", "--", upstream],
        );
        call.stop = CallStop::Never;
        self.ok(call)?;
        Ok(PullResult::FastForward {
            head: self.head()?.ok_or_else(parse::bad_output)?,
        })
    }

    fn rev(&self, name: &str) -> Result<String, GitError> {
        let spec = format!("{name}^{{commit}}");
        let out = self.ok(Call::new("rev-parse", ["--verify", "-q", spec.as_str()]))?;
        Ok(String::from_utf8_lossy(&out).trim().to_owned())
    }

    fn is_ancestor(&self, a: &str, b: &str) -> Result<bool, GitError> {
        let output = self
            .runner
            .run(Call::new("merge-base", ["--is-ancestor", a, b]))?;
        match output.code {
            Some(0) => Ok(true),
            Some(1) => Ok(false),
            _ => Err(output.failed()),
        }
    }

    /// Refuses a merge where a file changed on both sides has a `merge`
    /// attribute that names a driver (such as `union`, which keeps both
    /// sides without asking) or a `conflict-marker-size`, which changes the
    /// markers that Leyline looks for. Attributes are read from the
    /// working tree and from the remote's commit.
    fn check_merge_attributes(
        &self,
        repo: &Repo,
        ours: &str,
        theirs: &str,
    ) -> Result<(), GitError> {
        let base = self.ok(Call::new("merge-base", [ours, theirs]))?;
        let base = String::from_utf8_lossy(&base).trim().to_owned();
        let changed = |to: &str| -> Result<Vec<String>, GitError> {
            let bytes = self.ok(Call::new(
                "diff",
                [
                    "--no-ext-diff",
                    "--no-textconv",
                    "--no-renames",
                    "--name-only",
                    "-z",
                    base.as_str(),
                    to,
                    "--",
                ],
            ))?;
            parse::paths(&bytes)
        };
        let here = changed(ours)?;
        let there = changed(theirs)?;
        let both: Vec<String> = here.into_iter().filter(|p| there.contains(p)).collect();
        if both.is_empty() {
            return Ok(());
        }
        let _ = repo;
        for source in [None, Some(theirs)] {
            let mut args: Vec<OsString> = vec!["-z".into()];
            if let Some(source) = source {
                args.push(format!("--source={source}").into());
            }
            args.extend(["merge", "conflict-marker-size", "--"].map(OsString::from));
            args.extend(both.iter().map(OsString::from));
            let bytes = self.ok(Call::new("check-attr", args))?;
            for (path, attribute, value) in parse::attributes(&bytes) {
                let refused = match attribute.as_str() {
                    "merge" => !merge_value_allowed(&value),
                    "conflict-marker-size" => !matches!(value.as_str(), "unspecified" | "7"),
                    _ => false,
                };
                if refused {
                    return Err(GitError::MergeAttribute {
                        path,
                        attribute: format!("{attribute}={value}"),
                    });
                }
            }
        }
        Ok(())
    }

    fn unmerged_paths(&self) -> Result<Vec<String>, GitError> {
        let bytes = self.ok(Call::new("ls-files", ["-u", "-z"]))?;
        let mut paths: Vec<String> = parse::unmerged(&bytes)?
            .into_iter()
            .map(|(_, _, p)| p)
            .collect();
        paths.dedup();
        Ok(paths)
    }

    fn merging(&self) -> Result<Repo, GitError> {
        let repo = self.repo()?;
        if !repo.merging {
            return Err(GitError::NotMerging);
        }
        Ok(repo)
    }

    /// The unmerged files, each with the base, this computer's and the
    /// remote's version from the index, and the file in the working tree.
    ///
    /// # Errors
    ///
    /// [`GitError::NotMerging`] outside a merge.
    pub fn conflicts(&self, limits: &Limits) -> Result<Vec<ConflictFile>, GitError> {
        self.merging()?;
        let bytes = self.ok(Call::new("ls-files", ["-u", "-z"]))?;
        let mut files: BTreeMap<String, [Option<String>; 3]> = BTreeMap::new();
        for (stage, oid, path) in parse::unmerged(&bytes)? {
            if let Some(slot) = usize::from(stage)
                .checked_sub(1)
                .and_then(|i| files.entry(path).or_default().get_mut(i))
            {
                *slot = Some(oid);
            }
        }
        let mut out = Vec::new();
        for (path, [base, ours, theirs]) in files {
            let side = |oid: Option<String>| -> Result<Option<ConflictSide>, GitError> {
                oid.map(|oid| self.blob(&oid, limits)).transpose()
            };
            let working = self.read_working(&path, limits);
            out.push(ConflictFile {
                leyline: crate::layout::is_workspace_file(&path),
                base: side(base)?,
                ours: side(ours)?,
                theirs: side(theirs)?,
                working_version: working.as_ref().map(|b| Version::of(b)),
                working: working.map(|bytes| side_of(&bytes, limits)),
                path,
            });
        }
        Ok(out)
    }

    fn blob(&self, oid: &str, limits: &Limits) -> Result<ConflictSide, GitError> {
        let size = self.ok(Call::new("cat-file", ["-s", oid]))?;
        let size: u64 = String::from_utf8_lossy(&size).trim().parse().unwrap_or(0);
        if size > limits.max_file_size {
            return Ok(ConflictSide { text: None, size });
        }
        let bytes = self.ok(Call::new("cat-file", ["blob", oid]))?;
        Ok(side_of(&bytes, limits))
    }

    /// The working tree's file at `path`, opened from the workspace's
    /// folder without following a link. `None` if it is missing or not a
    /// plain file.
    fn read_working(&self, path: &str, limits: &Limits) -> Option<Vec<u8>> {
        use std::io::Read;
        let (dir, name) = path.rsplit_once('/').unwrap_or(("", path));
        let folder = self.folder.folder(dir).ok()?;
        let fd = rustix::fs::openat(
            &folder,
            name,
            rustix::fs::OFlags::RDONLY
                | rustix::fs::OFlags::NOFOLLOW
                | rustix::fs::OFlags::NONBLOCK
                | rustix::fs::OFlags::CLOEXEC,
            rustix::fs::Mode::empty(),
        )
        .ok()?;
        let stat = rustix::fs::fstat(&fd).ok()?;
        if rustix::fs::FileType::from_raw_mode(stat.st_mode) != rustix::fs::FileType::RegularFile {
            return None;
        }
        let mut bytes = Vec::new();
        std::fs::File::from(fd)
            .take(limits.max_file_size + 1)
            .read_to_end(&mut bytes)
            .ok()?;
        Some(bytes)
    }

    /// Paths that a resolution may write during the merge: those unmerged
    /// and those the merge staged.
    fn merge_paths(&self) -> Result<Vec<String>, GitError> {
        let mut paths = self.unmerged_paths()?;
        let staged = self.ok(Call::new(
            "diff",
            [
                "--cached",
                "--no-ext-diff",
                "--no-textconv",
                "--no-renames",
                "--name-only",
                "-z",
                "HEAD",
                "--",
            ],
        ))?;
        paths.extend(parse::paths(&staged)?);
        paths.sort();
        paths.dedup();
        Ok(paths)
    }

    /// Saves the person's resolution of one file during a merge, then marks
    /// it resolved. This is the only write the core allows while a merge is
    /// in progress. `base` is [`ConflictFile::working_version`], or `None`
    /// when the working tree has no file there.
    ///
    /// # Errors
    ///
    /// [`GitError::MarkersRemain`] if the text has conflict markers,
    /// [`GitError::Changed`] if the file changed since it was read,
    /// [`GitError::NotChanged`] for a path that is not part of the merge.
    pub fn save_resolution(
        &self,
        path: &str,
        base: Option<Version>,
        resolution: Resolution<'_>,
        limits: &Limits,
    ) -> Result<(), GitError> {
        self.merging()?;
        check_path(path)?;
        if !self.merge_paths()?.iter().any(|p| p == path) {
            return Err(GitError::NotChanged {
                path: path.to_owned(),
            });
        }
        let now = self.read_working(path, limits).map(|b| Version::of(&b));
        if now != base {
            return Err(GitError::Changed {
                path: path.to_owned(),
            });
        }
        match resolution {
            Resolution::Text(text) => {
                if let Some(line) = conflict_markers(text) {
                    return Err(GitError::MarkersRemain {
                        path: path.to_owned(),
                        line,
                    });
                }
                if text.len() as u64 > limits.max_file_size {
                    return Err(write_error(&crate::WriteError::TooLarge {
                        limit: limits.max_file_size,
                    }));
                }
                let parts: Vec<&str> = path.split('/').collect();
                let (name, folders) = parts.split_last().ok_or_else(|| GitError::BadPath {
                    path: path.to_owned(),
                })?;
                let place = WritePlace {
                    folders: folders.to_vec(),
                    fixed: folders.len(),
                    // Every folder is there already: a resolution makes none.
                    fresh: None,
                    name,
                };
                let new = base.is_none();
                let dir = Folders::open(&self.folder, &place, new).map_err(|e| write_error(&e))?;
                let base = base.map_or(Base::New, Base::Read);
                // The file on disk holds git's markers, which an ordinary
                // write refuses: this one replaces them.
                write_in(
                    &dir,
                    name,
                    base,
                    &mut NewText::Text(text),
                    limits,
                    false,
                    &mut |_| {},
                )
                .map_err(|e| match e {
                    crate::WriteError::Conflict(_) => GitError::Changed {
                        path: path.to_owned(),
                    },
                    other => write_error(&other),
                })?;
                self.ok(Call::new("add", ["--", path]))?;
            }
            Resolution::Delete => {
                self.ok(Call::new("rm", ["-q", "--ignore-unmatch", "--", path]))?;
            }
        }
        Ok(())
    }

    /// Commits the merge, after checking that no file is unmerged, no
    /// merged file has markers, the working tree matches what is staged,
    /// and every merged object of the workspace passes the check.
    ///
    /// # Errors
    ///
    /// [`GitError::Unresolved`], [`GitError::MarkersRemain`],
    /// [`GitError::CheckFailed`] and others; nothing is committed then.
    pub fn finish_merge(&self, local: &GitLocal, limits: &Limits) -> Result<String, GitError> {
        self.merging()?;
        let author = author(local)?;
        let unmerged = self.unmerged_paths()?;
        if !unmerged.is_empty() {
            return Err(GitError::Unresolved { paths: unmerged });
        }
        let merged = self.merge_paths()?;
        let unstaged = self.ok(Call::new(
            "diff",
            [
                "--no-ext-diff",
                "--no-textconv",
                "--no-renames",
                "--name-only",
                "-z",
                "--",
            ],
        ))?;
        if let Some(path) = parse::paths(&unstaged)?
            .into_iter()
            .find(|p| merged.contains(p))
        {
            return Err(GitError::Changed { path });
        }
        for path in &merged {
            if let Some(bytes) = self.read_working(path, limits)
                && let Some(line) = conflict_markers(&String::from_utf8_lossy(&bytes))
            {
                return Err(GitError::MarkersRemain {
                    path: path.clone(),
                    line,
                });
            }
        }
        let workspace = Workspace::read(&self.folder, limits);
        let problems: Vec<MergeProblem> = workspace
            .check()
            .problems
            .into_iter()
            .filter(|p| {
                p.code.severity() == Severity::Error
                    && p.file.as_ref().is_some_and(|f| merged.contains(f))
            })
            .map(|p| MergeProblem {
                path: p.file.clone().unwrap_or_default(),
                code: p.code.to_string(),
                message: p.message.clone(),
                line: p.line,
            })
            .collect();
        if !problems.is_empty() {
            return Err(GitError::CheckFailed(problems));
        }
        let mut call = Call::new(
            "commit",
            [
                "--no-edit",
                "--no-verify",
                "--no-gpg-sign",
                "--cleanup=strip",
            ],
        );
        call.config = author_switches(&author);
        self.ok(call)?;
        self.head()?.ok_or_else(parse::bad_output)
    }

    /// Ends the merge with `git merge --abort`: the working tree and branch
    /// go back to before the pull. Resolved text is lost; no commit is.
    ///
    /// # Errors
    ///
    /// [`GitError::NotMerging`] outside a merge.
    pub fn abort_merge(&self) -> Result<(), GitError> {
        self.merging()?;
        self.ok(Call::new("merge", ["--abort"]))?;
        Ok(())
    }
}

fn side_of(bytes: &[u8], limits: &Limits) -> ConflictSide {
    let size = bytes.len() as u64;
    let text = (size <= limits.max_file_size)
        .then(|| std::str::from_utf8(bytes).ok().map(str::to_owned))
        .flatten();
    ConflictSide { text, size }
}

fn write_error(error: &crate::WriteError) -> GitError {
    GitError::Write {
        message: error.to_string(),
    }
}
