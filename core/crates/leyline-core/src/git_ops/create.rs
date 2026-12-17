//! A git repository that Leyline makes: a new workspace's, a folder
//! workspace's that becomes one, and a clone (ADR 0030, sections 2 to 4).
//!
//! [`NewRepository::init`] runs `git init` through the runner, with the
//! branch named `main` on the command line and no template. The first
//! commit is a save's ([`GitWorkspace::commit_save`]), made once the
//! workspace is read again as a repository.
//!
//! [`GitWorkspace::set_remote`] writes the one remote, `origin`, and the
//! branch's upstream with `git config`, through the runner. It is the only
//! place besides a clone where Leyline writes git config, and it never
//! changes a remote that is there.
//!
//! [`NewRepository::clone_from`] makes what `git clone` would, in steps,
//! so that nothing reaches the working tree before the checks: the default
//! branch from `ls-remote --symref`, a fetch of that branch with the key
//! bound to the URL, the tree read from git's objects and checked
//! ([`check_tree`]), then a fast-forward of the unborn branch, which checks
//! the tree out with `core.symlinks=false`, and the upstream. The
//! fast-forward is `git merge --ff-only`, a call the runner already makes:
//! `checkout` stays on the list of ADR 0025, section 7.

use std::collections::BTreeMap;
use std::fmt;
use std::path::{Path, PathBuf};

use rustix::fs::{AtFlags, Dir, FileType, Mode, OFlags, openat};

use super::parse;
use super::runner::{Call, CallStop, GitCancel, Runner};
use super::{
    GIT_MINIMUM, GitError, GitSettings, GitVersion, GitWorkspace, HostKeyQuestion, HttpsOpt,
    access_for, network, remote_url_any, ssh, tracking_ref,
};
use crate::diagnostic::Code;
use crate::limits::Limits;
use unicode_normalization::UnicodeNormalization;

use crate::local::GitLocal;
use crate::source::{FolderSource, Source, check_part};

/// The name of the one remote that Leyline writes.
pub const REMOTE: &str = "origin";

/// The branch of a new repository.
pub const NEW_BRANCH: &str = "main";

/// The workspace file, which a clone must have at its top.
const WORKSPACE_FILE: &str = "leyline.yml";

/// What a clone checked out.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Cloned {
    /// The branch: the remote's default branch, with its upstream set.
    pub branch: String,
    /// The commit checked out.
    pub head: String,
}

/// What the check of a clone's tree found (ADR 0030, section 3).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum CloneProblem {
    /// A symbolic link (mode `120000`).
    SymbolicLink,
    /// A submodule entry (mode `160000`).
    Submodule,
    /// A `.gitmodules` file.
    SubmoduleFile,
    /// A part of the path is named `.git`, in any case.
    GitName,
    /// An entry that is neither a file nor a folder.
    NotAFile,
    /// A name that a `.leyline` file may not have: absolute, with `.`,
    /// `..` or an empty part, a backslash, a drive letter or a control
    /// character.
    UnsafeName,
    /// A path longer than [`Limits::max_path_length`].
    PathTooLong,
    /// Two names that differ only in case or Unicode form; `other` is the
    /// one seen first.
    SameName,
    /// After the checkout, git found a tracked file on disk that differs
    /// from the commit: two names the disk took for one file, in a way
    /// the name check does not know.
    ChangedOnDisk,
    /// A file of the workspace layout larger than
    /// [`Limits::max_file_size`].
    TooLarge,
    /// More files than [`Limits::max_entries`].
    TooManyFiles,
    /// Files larger in all than [`Limits::max_total_size`].
    TooLargeInAll,
    /// No `leyline.yml` at the top.
    NoWorkspaceFile,
    /// A `leyline.yml` that is not a workspace file, or fails its checks.
    NotAWorkspace,
}

/// Why a clone was not checked out: what was found, and where.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CloneRefusal {
    /// What was found.
    pub problem: CloneProblem,
    /// The path in the tree; empty for the tree as a whole.
    pub path: String,
    /// For [`CloneProblem::SameName`], the other name.
    pub other: Option<String>,
}

impl fmt::Display for CloneRefusal {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let path = &self.path;
        match self.problem {
            CloneProblem::SymbolicLink => write!(f, "{path} is a symbolic link"),
            CloneProblem::Submodule => write!(f, "{path} is a submodule"),
            CloneProblem::SubmoduleFile => write!(f, "{path} defines submodules"),
            CloneProblem::GitName => write!(f, "{path} has a part named .git"),
            CloneProblem::NotAFile => write!(f, "{path} is not a regular file"),
            CloneProblem::UnsafeName => write!(f, "{path} is not a safe relative path"),
            CloneProblem::PathTooLong => write!(f, "{path} is too long"),
            CloneProblem::SameName => write!(
                f,
                "{path} and {} differ only in case or Unicode form",
                self.other.as_deref().unwrap_or("")
            ),
            CloneProblem::ChangedOnDisk => {
                write!(
                    f,
                    "{path} on disk differs from the commit after the checkout"
                )
            }
            CloneProblem::TooLarge => write!(f, "{path} is larger than Leyline reads"),
            CloneProblem::TooManyFiles => f.write_str("the tree has more files than Leyline reads"),
            CloneProblem::TooLargeInAll => {
                f.write_str("the files are larger in all than Leyline reads")
            }
            CloneProblem::NoWorkspaceFile => f.write_str("there is no leyline.yml at the top"),
            CloneProblem::NotAWorkspace => {
                write!(f, "{path} is not a workspace file that passes its checks")
            }
        }
    }
}

/// A remote's URL as the sheet shows it before the person confirms it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RemoteView {
    /// The URL without a user name or password.
    pub shown: String,
    /// The host, for large type.
    pub host: String,
    /// The port, if the URL names one.
    pub port: Option<u16>,
}

/// What the sheet shows for `url` before the person confirms it: the URL
/// without credentials, and its host.
///
/// # Errors
///
/// [`GitError::UnsupportedRemote`]: only SSH and HTTPS remotes are
/// reached, and only those that git reads as Leyline does; a plain
/// `http://` address is not one. [`GitError::PasswordInUrl`] for a password
/// after the user name.
pub fn remote_view(url: &str) -> Result<RemoteView, GitError> {
    check_url(url)?;
    let parsed = remote_url_any(url)?;
    let (parse::RemoteUrl::Ssh { host, port, .. } | parse::RemoteUrl::Https { host, port, .. }) =
        &parsed
    else {
        return Err(GitError::NotSsh);
    };
    Ok(RemoteView {
        shown: parsed.shown(url),
        host: host.clone(),
        port: *port,
    })
}

/// A URL that may be written to `.git/config`, to local state and passed
/// to git: no control character, not an option, and no password.
fn check_url(url: &str) -> Result<(), GitError> {
    if url.is_empty() || url.starts_with('-') || url.chars().any(char::is_control) {
        return Err(GitError::UnsupportedRemote {
            url: url.chars().filter(|c| !c.is_control()).collect(),
        });
    }
    if parse::ssh_password(url) || parse::https_password(url) {
        return Err(GitError::PasswordInUrl);
    }
    Ok(())
}

/// A git repository that Leyline made, before it holds a workspace that
/// [`GitWorkspace::open`] takes: the one a clone fills.
#[derive(Debug)]
pub struct NewRepository {
    settings: GitSettings,
    runner: Runner,
    folder: FolderSource,
    work_tree: PathBuf,
    /// How an HTTPS remote is reached, if the shell supplied it.
    https: HttpsOpt,
}

impl NewRepository {
    /// Lets the clone reach an HTTPS remote with the token that `access`
    /// keeps for its host ([`GitWorkspace::with_https`]).
    #[cfg(feature = "vault")]
    #[must_use]
    pub fn with_https(mut self, access: super::HttpsAccess) -> NewRepository {
        self.https = Some(access);
        self
    }

    /// Runs `git init` in `folder`, which has no `.git`, with the branch
    /// `main` and no template. Nothing else in the folder changes.
    ///
    /// # Errors
    ///
    /// [`GitError::AlreadyRepository`] if the folder has a `.git`; an
    /// unusable program or an old git; git's own failure.
    pub fn init(settings: &GitSettings, folder: &FolderSource) -> Result<NewRepository, GitError> {
        let work_tree = checked_path(settings, folder)?;
        if rustix::fs::statat(folder.root(), ".git", AtFlags::SYMLINK_NOFOLLOW).is_ok() {
            return Err(GitError::AlreadyRepository);
        }
        let repository = NewRepository {
            settings: settings.clone(),
            runner: Runner::new(&settings.git, &work_tree),
            folder: folder.try_clone().map_err(|e| io_error(&e))?,
            work_tree,
            https: None,
        };
        let output = repository.runner.run(Call::new(
            "init",
            ["-q", "--template=", "--initial-branch=main"],
        ))?;
        if !output.ok() {
            return Err(output.failed());
        }
        let is_dir = rustix::fs::statat(folder.root(), ".git", AtFlags::SYMLINK_NOFOLLOW)
            .is_ok_and(|s| FileType::from_raw_mode(s.st_mode) == FileType::Directory);
        if !is_dir {
            return Err(GitError::NotAtTop);
        }
        config(&repository.runner)?;
        Ok(repository)
    }

    /// Makes the folder `name` in `parent`, empty, and runs `git init` in
    /// it, for a clone. After an error no folder is left.
    ///
    /// # Errors
    ///
    /// [`GitError::NotEmpty`] if something has that name already, or the
    /// name is not one a new folder may have; and those of
    /// [`NewRepository::init`].
    pub fn init_in_new_folder(
        settings: &GitSettings,
        parent: &FolderSource,
        name: &str,
    ) -> Result<NewRepository, GitError> {
        let taken = || GitError::NotEmpty {
            name: name.to_owned(),
        };
        if name.is_empty()
            || name.contains('/')
            || check_part(name).is_err()
            || !crate::write::good_new_name(name)
        {
            return Err(taken());
        }
        let parent_path = checked_path(settings, parent)?;
        rustix::fs::mkdirat(parent.root(), name, Mode::from_raw_mode(0o755))
            .map_err(|_| taken())?;
        let made = rustix::fs::statat(parent.root(), name, AtFlags::SYMLINK_NOFOLLOW)
            .map_err(|_| taken())?;
        let path = parent_path.join(name);
        let remove = || {
            // Only the folder this call made, and only while it is still
            // that folder.
            if let Ok(now) = rustix::fs::statat(parent.root(), name, AtFlags::SYMLINK_NOFOLLOW)
                && now.st_ino == made.st_ino
                && now.st_dev == made.st_dev
            {
                let _ = std::fs::remove_dir_all(&path);
            }
        };
        let folder = match FolderSource::open(&path) {
            Ok(folder) if same_stat(&folder, &made) => folder,
            _ => {
                remove();
                return Err(taken());
            }
        };
        NewRepository::init(settings, &folder).inspect_err(|_| remove())
    }

    /// The repository's folder.
    #[must_use]
    pub fn folder(&self) -> &FolderSource {
        &self.folder
    }

    /// The repository's folder, by its path.
    #[must_use]
    pub fn path(&self) -> &Path {
        &self.work_tree
    }

    /// The arguments of every git call so far. For tests.
    #[must_use]
    pub fn calls(&self) -> Vec<Vec<String>> {
        self.runner.log()
    }

    /// Keeps a host key that the person confirmed, as
    /// [`GitWorkspace::confirm_host_key`] does.
    ///
    /// # Errors
    ///
    /// If the known hosts file cannot be written.
    pub fn confirm_host_key(&self, question: &HostKeyQuestion) -> Result<(), GitError> {
        ssh::confirm(&self.settings, question)
    }

    /// Fills this new, empty repository from the remote at `url`, with the
    /// key bound to it in `local`: the default branch is fetched, its tree
    /// checked from git's objects, and only then checked out, with the
    /// upstream set (ADR 0030, section 3). Runs again after a host key
    /// question, from where it stopped. The caller moves the folder to the
    /// Trash after any error but a host key question.
    ///
    /// # Errors
    ///
    /// [`GitError::CloneRefused`] when the tree fails a check: nothing was
    /// written to the working tree. [`CloneProblem::ChangedOnDisk`] is the
    /// one refusal after the checkout, with the files written. [`GitError::EmptyRemote`],
    /// [`GitError::NoDefaultBranch`], [`GitError::NotEmpty`] if the folder
    /// has other files, [`GitError::HostKey`], [`GitError::NotBound`],
    /// [`GitError::HttpsNotYet`], [`GitError::Cancelled`] and git's own
    /// failures.
    pub fn clone_from(
        &self,
        url: &str,
        local: &GitLocal,
        cancel: &GitCancel,
        limits: &Limits,
    ) -> Result<Cloned, GitError> {
        check_url(url)?;
        let entries = self.check_fresh()?;
        let (parsed, access) = access_for(&self.settings, &self.https, url, local)?;
        let listed = network(
            &self.runner,
            &self.settings,
            Call::new("ls-remote", ["--symref", "--", url, "HEAD"]),
            &parsed,
            access.clone(),
            cancel,
        )?;
        if !listed.ok() {
            return Err(listed.failed());
        }
        let branch = default_branch(&listed.text())?;
        if branch != NEW_BRANCH {
            let head = format!("refs/heads/{branch}");
            self.ok(Call::new("symbolic-ref", ["HEAD", head.as_str()]))?;
        }
        let tracking = tracking_ref(REMOTE, &branch);
        let refspec = format!("+refs/heads/{branch}:{tracking}");
        let mut call = Call::new(
            "fetch",
            [
                "--no-tags",
                "--no-recurse-submodules",
                "--no-write-fetch-head",
                "--quiet",
                "--refmap=",
                "--",
                url,
                refspec.as_str(),
            ],
        );
        // Git checks every object it receives: malformed modes, duplicate
        // tree entries and the like fail the fetch.
        call.config = vec!["transfer.fsckObjects=true".to_owned()];
        let fetched = network(&self.runner, &self.settings, call, &parsed, access, cancel)?;
        if !fetched.ok() {
            if fetched.stderr.contains("couldn't find remote ref") {
                return Err(GitError::EmptyRemote);
            }
            return Err(fetched.failed());
        }
        if cancel.is_cancelled() {
            return Err(GitError::Cancelled);
        }
        // A branch tip may be a tag object: the commit it names is what
        // ls-tree and merge read, and what the clone reports.
        let tip = format!("{tracking}^{{commit}}");
        let commit = String::from_utf8_lossy(
            &self.ok(Call::new("rev-parse", ["--verify", "-q", tip.as_str()]))?,
        )
        .trim()
        .to_owned();
        if commit.is_empty() || !commit.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err(parse::bad_output());
        }
        self.check_commit(&commit, limits)?;
        // The unborn branch moves to the checked commit, and git checks its
        // tree out, with links as plain files. Once it started, it
        // finishes.
        let mut call = Call::new(
            "merge",
            [
                "--ff-only",
                "--no-stat",
                "--no-verify",
                "--",
                commit.as_str(),
            ],
        );
        call.stop = CallStop::Never;
        self.ok(call)?;
        // A net under the name check: a tracked file that differs from the
        // commit straight after the checkout means two names were one file
        // on this disk, whatever its folding. The caller moves the folder
        // to the Trash, as for any refusal.
        if let Some(path) = self.first_changed()? {
            return Err(GitError::CloneRefused(CloneRefusal {
                problem: CloneProblem::ChangedOnDisk,
                path,
                other: None,
            }));
        }
        write_remote(&self.runner, &entries, &branch, url)?;
        Ok(Cloned {
            branch,
            head: commit,
        })
    }

    /// Checks that the repository is the one [`NewRepository::init`] made,
    /// with nothing but `.git` in its folder and no commit, and gives its
    /// config.
    fn check_fresh(&self) -> Result<Vec<(String, String)>, GitError> {
        if let Some(name) = first_other_entry(&self.folder) {
            return Err(GitError::NotEmpty { name });
        }
        let head = self
            .runner
            .run(Call::new("rev-parse", ["--verify", "-q", "HEAD"]))?;
        if head.ok() {
            return Err(GitError::AlreadyRepository);
        }
        config(&self.runner)
    }

    /// Checks the tree of `commit` from git's objects, and its
    /// `leyline.yml` (ADR 0030, section 3).
    fn check_commit(&self, commit: &str, limits: &Limits) -> Result<(), GitError> {
        let listing = self.ok(Call::new(
            "ls-tree",
            ["-r", "-z", "-l", "--full-tree", commit],
        ))?;
        let tree = tree_entries(&listing)?;
        let workspace = check_tree(&tree, limits).map_err(GitError::CloneRefused)?;
        let mut call = Call::new("cat-file", ["blob", workspace.as_str()]);
        call.limit = usize::try_from(limits.max_file_size).unwrap_or(usize::MAX);
        let bytes = self.ok(call)?;
        let not_workspace = || {
            GitError::CloneRefused(CloneRefusal {
                problem: CloneProblem::NotAWorkspace,
                path: WORKSPACE_FILE.to_owned(),
                other: None,
            })
        };
        let text = std::str::from_utf8(&bytes).map_err(|_| not_workspace())?;
        crate::write::check_workspace_text(text, limits).map_err(|_| not_workspace())
    }

    /// The first tracked file whose state on disk differs from the index.
    fn first_changed(&self) -> Result<Option<String>, GitError> {
        let bytes = self.ok(Call::new(
            "status",
            [
                "--porcelain=v2",
                "-z",
                "--branch",
                "--untracked-files=all",
                "--no-renames",
                "--ignore-submodules=all",
            ],
        ))?;
        Ok(parse::status(&bytes)?
            .entries
            .into_iter()
            .find(|entry| entry.tracked)
            .map(|entry| entry.path))
    }

    fn ok(&self, call: Call<'_>) -> Result<Vec<u8>, GitError> {
        let output = self.runner.run(call)?;
        if output.ok() {
            Ok(output.stdout)
        } else {
            Err(output.failed())
        }
    }
}

impl GitWorkspace {
    /// The changed and untracked files, read only from the repository,
    /// also without a remote or a commit: the first commit of a folder
    /// that became a repository takes Leyline's own files among them, and
    /// lists the others (ADR 0030, section 4).
    ///
    /// # Errors
    ///
    /// The refusals of every operation that needs no remote.
    pub fn changes(&self) -> Result<Vec<super::GitChange>, GitError> {
        self.local_repo()?;
        let mut changes: Vec<super::GitChange> = self
            .status_entries()?
            .entries
            .into_iter()
            .map(GitWorkspace::change)
            .collect();
        changes.sort_by(|a, b| a.path.cmp(&b.path));
        Ok(changes)
    }

    /// Sets the workspace's one remote, `origin`, at `url`, and the
    /// current branch's upstream to the same branch there (ADR 0030,
    /// section 2). The first push then goes through the push sheet. A
    /// remote or upstream that is there already is never changed: the
    /// same values again are fine, so a call that stopped halfway can run
    /// again.
    ///
    /// # Errors
    ///
    /// [`GitError::RemoteExists`] if another remote or upstream is set;
    /// [`GitError::HttpsNotYet`] and [`GitError::UnsupportedRemote`] for a
    /// URL that is not SSH; [`GitError::Merging`]; and the refusals of
    /// every operation.
    pub fn set_remote(&self, url: &str) -> Result<(), GitError> {
        remote_view(url)?;
        let repo = self.local_repo()?;
        if repo.merging {
            return Err(GitError::Merging);
        }
        write_remote(&self.runner, &repo.entries, &repo.branch, url)
    }
}

/// The path of `folder`, checked to name the same folder, after the checks
/// of the settings and git's version.
fn checked_path(settings: &GitSettings, folder: &FolderSource) -> Result<PathBuf, GitError> {
    if !settings.ssh.is_absolute() || !settings.known_hosts.is_absolute() {
        return Err(GitError::BadSetting);
    }
    let version = GitVersion::of(&settings.git)?;
    if version.number < GIT_MINIMUM {
        return Err(GitError::TooOld {
            version: version.text,
        });
    }
    let path = crate::write::open_path(folder.root()).map_err(|_| GitError::NotAtTop)?;
    let same = FolderSource::open(&path)
        .ok()
        .and_then(|f| f.folder_id())
        .is_some_and(|id| Some(id) == folder.folder_id());
    if !same {
        return Err(GitError::NotAtTop);
    }
    Ok(path)
}

fn same_stat(folder: &FolderSource, stat: &rustix::fs::Stat) -> bool {
    rustix::fs::fstat(folder.root())
        .is_ok_and(|s| s.st_ino == stat.st_ino && s.st_dev == stat.st_dev)
}

fn io_error(error: &std::io::Error) -> GitError {
    GitError::Program {
        message: error.to_string(),
    }
}

/// The repository's own config, checked against the allow list.
fn config(runner: &Runner) -> Result<Vec<(String, String)>, GitError> {
    let output = runner.run(Call::new(
        "config",
        ["--local", "--list", "--no-includes", "-z"],
    ))?;
    if !output.ok() {
        return Err(output.failed());
    }
    let entries = parse::config_entries(&output.stdout);
    if let Some(problem) = parse::config_problem(&entries) {
        return Err(problem);
    }
    Ok(entries)
}

/// Writes `remote.origin.url`, its standard fetch refspec, and `branch`'s
/// upstream, each only if it is not there with the same value. Any other
/// remote or upstream key is a remote that is there already.
fn write_remote(
    runner: &Runner,
    entries: &[(String, String)],
    branch: &str,
    url: &str,
) -> Result<(), GitError> {
    check_url(url)?;
    if !parse::plain_name(branch) {
        return Err(GitError::Detached);
    }
    let wanted = [
        (format!("remote.{REMOTE}.url"), url.to_owned()),
        (
            format!("remote.{REMOTE}.fetch"),
            format!("+refs/heads/*:refs/remotes/{REMOTE}/*"),
        ),
        (format!("branch.{branch}.remote"), REMOTE.to_owned()),
        (
            format!("branch.{branch}.merge"),
            format!("refs/heads/{branch}"),
        ),
    ];
    for (key, value) in entries {
        let remote_key = key.starts_with("remote.") || key.starts_with("branch.");
        if remote_key && !wanted.iter().any(|(k, v)| k == key && v == value) {
            return Err(GitError::RemoteExists { key: key.clone() });
        }
    }
    for (key, value) in &wanted {
        if entries.iter().any(|(k, v)| k == key && v == value) {
            continue;
        }
        let output = runner.run(Call::new(
            "config",
            ["--local", "--", key.as_str(), value.as_str()],
        ))?;
        if !output.ok() {
            return Err(output.failed());
        }
    }
    let entries = config(runner)?;
    if wanted
        .iter()
        .all(|(k, v)| entries.iter().any(|(ek, ev)| ek == k && ev == v))
    {
        Ok(())
    } else {
        Err(parse::bad_output())
    }
}

/// The default branch that `git ls-remote --symref -- <url> HEAD` names.
fn default_branch(listing: &str) -> Result<String, GitError> {
    let mut branch = None;
    let mut has_head = false;
    for line in listing.lines() {
        if let Some(rest) = line.strip_prefix("ref: ") {
            if let Some((target, "HEAD")) = rest.split_once('\t') {
                branch = target.strip_prefix("refs/heads/").map(str::to_owned);
                if branch.is_none() {
                    return Err(GitError::NoDefaultBranch);
                }
            }
        } else if line
            .split_once('\t')
            .is_some_and(|(_, name)| name == "HEAD")
        {
            has_head = true;
        }
    }
    if !has_head {
        return Err(GitError::EmptyRemote);
    }
    match branch {
        Some(name) if parse::plain_name(&name) => Ok(name),
        _ => Err(GitError::NoDefaultBranch),
    }
}

/// One entry of `git ls-tree -r -z -l`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct TreeEntry {
    pub(crate) mode: String,
    pub(crate) object: String,
    /// `None` for a submodule, which has no size.
    pub(crate) size: Option<u64>,
    pub(crate) path: String,
}

/// The entries of `git ls-tree -r -z -l`: `<mode> <type> <object>
/// <size>\t<path>`, each ended by NUL.
pub(crate) fn tree_entries(bytes: &[u8]) -> Result<Vec<TreeEntry>, GitError> {
    let mut entries = Vec::new();
    for record in bytes.split(|b| *b == 0).filter(|r| !r.is_empty()) {
        let text = std::str::from_utf8(record).map_err(|_| GitError::NotUtf8Path)?;
        let (head, path) = text.split_once('\t').ok_or_else(parse::bad_output)?;
        let mut fields = head.split_whitespace();
        let (Some(mode), Some(_kind), Some(object), Some(size), None) = (
            fields.next(),
            fields.next(),
            fields.next(),
            fields.next(),
            fields.next(),
        ) else {
            return Err(parse::bad_output());
        };
        if !object.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err(parse::bad_output());
        }
        entries.push(TreeEntry {
            mode: mode.to_owned(),
            object: object.to_owned(),
            size: size.parse().ok(),
            path: path.to_owned(),
        });
    }
    Ok(entries)
}

/// Checks the tree a clone would check out, as a `.leyline` file's
/// entries are checked (ADR 0030, section 3): no link, submodule or
/// `.gitmodules`, no part named `.git`, safe and distinct names for every
/// file, and the size limits. The limit of a single file applies to the
/// files the workspace layout reads, which are the only ones Leyline
/// loads; every file counts towards the total size and the number of
/// files, so a team's 2 MiB PDF clones. Gives the object of `leyline.yml`
/// at the top.
///
/// # Errors
///
/// The first problem, with its path.
pub(crate) fn check_tree(entries: &[TreeEntry], limits: &Limits) -> Result<String, CloneRefusal> {
    let refuse = |problem: CloneProblem, path: &str| CloneRefusal {
        problem,
        path: path.to_owned(),
        other: None,
    };
    if entries.len() > limits.max_entries {
        return Err(refuse(CloneProblem::TooManyFiles, ""));
    }
    // The folded path, and the path as spelled and whether it is a file.
    let mut seen: BTreeMap<String, (String, bool)> = BTreeMap::new();
    let mut total: u64 = 0;
    let mut workspace = None;
    for entry in entries {
        let path = entry.path.as_str();
        match entry.mode.as_str() {
            "100644" | "100755" => {}
            "120000" => return Err(refuse(CloneProblem::SymbolicLink, path)),
            "160000" => return Err(refuse(CloneProblem::Submodule, path)),
            _ => return Err(refuse(CloneProblem::NotAFile, path)),
        }
        if matches!(protected_form(path).as_str(), ".gitmodules" | "gitmod~1") {
            return Err(refuse(CloneProblem::SubmoduleFile, path));
        }
        if path
            .split('/')
            .any(|p| matches!(protected_form(p).as_str(), ".git" | "git~1"))
        {
            return Err(refuse(CloneProblem::GitName, path));
        }
        if let Err(problem) = crate::archive::check_name(path, limits) {
            let kind = if problem.code == Code::ArchivePathTooLong {
                CloneProblem::PathTooLong
            } else {
                CloneProblem::UnsafeName
            };
            return Err(refuse(kind, path));
        }
        // Each folder on the way, then the file: a name that differs from
        // one seen before only in case or Unicode form would be the same
        // file on this computer's disk. An exact repeat of a file, or a
        // file where a folder was, is refused too.
        let parts: Vec<&str> = path.split('/').collect();
        let mut key = String::new();
        for (index, part) in parts.iter().enumerate() {
            if index > 0 {
                key.push('/');
            }
            key.push_str(&fold_key(part));
            let spelled = parts[..=index].join("/");
            let file = index + 1 == parts.len();
            match seen.get(&key) {
                Some((other, was_file)) if *other != spelled || file || *was_file => {
                    return Err(CloneRefusal {
                        problem: CloneProblem::SameName,
                        path: spelled,
                        other: Some(other.clone()),
                    });
                }
                Some(_) => {}
                None => {
                    seen.insert(key.clone(), (spelled, file));
                }
            }
        }
        let size = entry.size.unwrap_or(u64::MAX);
        if size > limits.max_file_size && crate::layout::is_workspace_file(path) {
            return Err(refuse(CloneProblem::TooLarge, path));
        }
        total = total.saturating_add(size);
        if total > limits.max_total_size {
            return Err(refuse(CloneProblem::TooLargeInAll, ""));
        }
        if path == WORKSPACE_FILE {
            workspace = Some(entry.object.clone());
        }
    }
    workspace.ok_or_else(|| refuse(CloneProblem::NoWorkspaceFile, WORKSPACE_FILE))
}

/// A name as a case-insensitive disk compares it: canonical decomposition,
/// then full case folding, then composition. Full folding (Unicode
/// `CaseFolding.txt`, status C and F) is taken as lowercase after
/// uppercase, repeated until nothing changes, so `ſ`, `ς`, `ϐ`, `ß`, `ẞ`,
/// `ﬀ`, the Kelvin sign and the Ohm sign meet `s`, `σ`, `β`, `ss`, `ff`, `k`
/// and `ω`, as they do on APFS. It folds a few more pairs than APFS, such
/// as the dotless `ı` with `i`: a refusal too many, never one too few.
fn fold_key(name: &str) -> String {
    let mut key: String = name.nfd().collect();
    // Two rounds reach the end for every character (`ẞ` to `ß` to `ss`);
    // the bound only keeps a future table from looping.
    for _ in 0..4 {
        let next: String = key.to_uppercase().to_lowercase().nfd().collect();
        if next == key {
            break;
        }
        key = next;
    }
    key.nfc().collect()
}

/// A name as git's path protections compare it with `.git` and
/// `.gitmodules`: without the code points that HFS+ ignores, without what
/// NTFS drops (trailing dots and spaces, a `:` stream), and folded. Git
/// itself refuses such a path (`core.protectHFS` and `core.protectNTFS`
/// in the runner's switches); this check names it before anything is
/// written.
fn protected_form(name: &str) -> String {
    let kept: String = name
        .chars()
        .filter(|c| {
            !matches!(
                c,
                '\u{200c}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{206a}'..='\u{206f}' | '\u{feff}'
            )
        })
        .collect();
    let kept = kept.split(':').next().unwrap_or_default();
    fold_key(kept.trim_end_matches(['.', ' ']))
}

/// The first name in the folder other than `.git`, if any.
fn first_other_entry(folder: &FolderSource) -> Option<String> {
    let fd = openat(
        folder.root(),
        ".",
        OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
        Mode::empty(),
    )
    .ok()?;
    let dir = Dir::read_from(&fd).ok()?;
    dir.filter_map(Result::ok)
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .find(|n| n != "." && n != ".." && n != ".git")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(mode: &str, size: Option<u64>, path: &str) -> TreeEntry {
        TreeEntry {
            mode: mode.to_owned(),
            object: "0123456789abcdef0123456789abcdef01234567".to_owned(),
            size,
            path: path.to_owned(),
        }
    }

    fn refused(entries: &[TreeEntry]) -> CloneRefusal {
        check_tree(entries, &Limits::default()).expect_err("refused")
    }

    #[test]
    fn a_tree_with_a_workspace_file_and_plain_files_passes() {
        let tree = [
            entry("100644", Some(60), "leyline.yml"),
            entry("100755", Some(10), "spaces/lab/space.yml"),
            entry("100644", Some(10), "README.md"),
        ];
        let object = check_tree(&tree, &Limits::default()).expect("passes");
        assert_eq!(object, tree[0].object);
    }

    #[test]
    fn links_submodules_and_git_names_are_refused_with_their_path() {
        let base = entry("100644", Some(60), "leyline.yml");
        let cases = [
            (
                entry("120000", Some(5), "docs/link"),
                CloneProblem::SymbolicLink,
            ),
            (entry("160000", None, "vendor/lib"), CloneProblem::Submodule),
            (
                entry("100644", Some(5), ".gitmodules"),
                CloneProblem::SubmoduleFile,
            ),
            (
                entry("100644", Some(5), ".GitModules"),
                CloneProblem::SubmoduleFile,
            ),
            (
                entry("100644", Some(5), "a/.GIT/config"),
                CloneProblem::GitName,
            ),
            (
                entry("100644", Some(5), ".git\u{200c}/config"),
                CloneProblem::GitName,
            ),
            (
                entry("100644", Some(5), "a/\u{feff}.Git/hooks/x"),
                CloneProblem::GitName,
            ),
            (
                entry("100644", Some(5), ".git. /config"),
                CloneProblem::GitName,
            ),
            (
                entry("100644", Some(5), "GIT~1/config"),
                CloneProblem::GitName,
            ),
            (
                entry("100644", Some(5), ".gitmodules\u{200d}"),
                CloneProblem::SubmoduleFile,
            ),
            (entry("100644", Some(5), "a\\b"), CloneProblem::UnsafeName),
            (entry("040000", None, "folder"), CloneProblem::NotAFile),
        ];
        for (bad, problem) in cases {
            let found = refused(&[base.clone(), bad.clone()]);
            assert_eq!(found.problem, problem, "{bad:?}");
            assert_eq!(found.path, bad.path);
        }
    }

    #[test]
    fn names_that_differ_only_in_case_or_unicode_form_are_refused() {
        let found = refused(&[
            entry("100644", Some(60), "leyline.yml"),
            entry("100644", Some(1), "spaces/Lab/space.yml"),
            entry("100644", Some(1), "spaces/lab/notes/a.md"),
        ]);
        assert_eq!(found.problem, CloneProblem::SameName);
        assert_eq!(found.path, "spaces/lab");
        assert_eq!(found.other.as_deref(), Some("spaces/Lab"));
        let found = refused(&[
            entry("100644", Some(60), "leyline.yml"),
            entry("100644", Some(1), "r\u{e9}sum\u{e9}.md"),
            entry("100644", Some(1), "re\u{301}sume\u{301}.md"),
        ]);
        assert_eq!(found.problem, CloneProblem::SameName);
    }

    #[test]
    fn names_that_apfs_folds_together_are_refused() {
        // Each pair names one file on an APFS volume (observed on macOS).
        for (first, second) in [
            ("notes.md", "note\u{17f}.md"),
            ("\u{3c3}.md", "\u{3c2}.md"),
            ("\u{3b2}.md", "\u{3d0}.md"),
            ("stra\u{df}e.md", "strasse.md"),
            ("stra\u{1e9e}e.md", "strasse.md"),
            ("\u{fb00}.md", "ff.md"),
            ("\u{212a}.md", "k.md"),
            ("\u{2126}.md", "\u{3c9}.md"),
            ("spaces/\u{17f}/a.md", "spaces/S/b.md"),
        ] {
            let found = refused(&[
                entry("100644", Some(60), "leyline.yml"),
                entry("100644", Some(1), first),
                entry("100644", Some(1), second),
            ]);
            assert_eq!(found.problem, CloneProblem::SameName, "{first} {second}");
        }
    }

    #[test]
    fn a_repeated_path_or_a_file_where_a_folder_is_is_refused() {
        for second in ["notes/a.md", "notes"] {
            let found = refused(&[
                entry("100644", Some(60), "leyline.yml"),
                entry("100644", Some(1), "notes/a.md"),
                entry("100644", Some(1), second),
            ]);
            assert_eq!(found.problem, CloneProblem::SameName, "{second}");
        }
        let found = refused(&[
            entry("100644", Some(60), "leyline.yml"),
            entry("100644", Some(1), "notes"),
            entry("100644", Some(1), "notes/a.md"),
        ]);
        assert_eq!(found.problem, CloneProblem::SameName);
    }

    #[test]
    fn the_limits_of_a_single_file_apply() {
        let limits = Limits {
            max_file_size: 100,
            max_total_size: 150,
            max_entries: 3,
            ..Limits::default()
        };
        let too_large = check_tree(
            &[
                entry("100644", Some(60), "leyline.yml"),
                entry("100644", Some(101), "spaces/lab/space.yml"),
            ],
            &limits,
        )
        .expect_err("refused");
        assert_eq!(too_large.problem, CloneProblem::TooLarge);
        assert_eq!(too_large.path, "spaces/lab/space.yml");
        // A file the layout does not read counts only towards the total.
        check_tree(
            &[
                entry("100644", Some(10), "leyline.yml"),
                entry("100644", Some(120), "docs/manual.pdf"),
            ],
            &limits,
        )
        .expect("a large file outside the layout passes");
        let in_all = check_tree(
            &[
                entry("100644", Some(60), "leyline.yml"),
                entry("100644", Some(100), "a.md"),
            ],
            &limits,
        )
        .expect_err("refused");
        assert_eq!(in_all.problem, CloneProblem::TooLargeInAll);
        let many = check_tree(
            &[
                entry("100644", Some(1), "leyline.yml"),
                entry("100644", Some(1), "a.md"),
                entry("100644", Some(1), "b.md"),
                entry("100644", Some(1), "c.md"),
            ],
            &limits,
        )
        .expect_err("refused");
        assert_eq!(many.problem, CloneProblem::TooManyFiles);
    }

    #[test]
    fn a_tree_without_a_workspace_file_at_the_top_is_refused() {
        let found = refused(&[entry("100644", Some(60), "sub/leyline.yml")]);
        assert_eq!(found.problem, CloneProblem::NoWorkspaceFile);
    }

    #[test]
    fn the_key_folds_what_apfs_folds() {
        // Pairs that name one file on an APFS volume (observed on macOS).
        for (a, b) in [
            ("e\u{301}", "\u{e9}"),
            ("\u{1c5}", "\u{1c6}"),
            ("\u{ab70}", "\u{13a0}"),
            ("\u{1f88}", "\u{1f00}\u{3b9}"),
            ("\u{fb06}", "st"),
            ("\u{17f}", "s"),
            ("\u{df}", "ss"),
        ] {
            assert_eq!(fold_key(a), fold_key(b), "{a} {b}");
        }
        assert_ne!(fold_key("a"), fold_key("a\u{200c}"));
    }

    /// The git on `PATH`, which this test needs.
    fn system_git() -> PathBuf {
        let path = std::env::var_os("PATH").expect("PATH");
        std::env::split_paths(&path)
            .map(|dir| dir.join("git"))
            .find(|candidate| candidate.is_file())
            .expect("git must be installed for this test; it never skips")
    }

    #[test]
    fn a_tracked_file_that_differs_after_the_checkout_is_found() {
        let dir = tempfile::tempdir().expect("temp dir");
        let base = std::fs::canonicalize(dir.path()).expect("canonical");
        let git = system_git();
        let settings = GitSettings {
            git: git.clone(),
            ssh: PathBuf::from("/usr/bin/false"),
            known_hosts: base.join("known_hosts"),
        };
        let parent = FolderSource::open(&base).expect("parent");
        let made = NewRepository::init_in_new_folder(&settings, &parent, "Clone").expect("init");
        assert_eq!(made.first_changed(), Ok(None));
        // As when a second name overwrote the first on a disk that took
        // them for one file: the index holds one content, the disk another.
        std::fs::write(made.path().join("notes.md"), "first\n").expect("write");
        for args in [
            &["add", "--", "notes.md"][..],
            &["commit", "-q", "--no-verify", "-m", "Seed"],
        ] {
            let status = std::process::Command::new(&git)
                .args([
                    "-c",
                    "user.name=Setup",
                    "-c",
                    "user.email=setup@example.com",
                ])
                .args(args)
                .current_dir(made.path())
                .env("GIT_CONFIG_GLOBAL", "/dev/null")
                .env("GIT_CONFIG_NOSYSTEM", "1")
                .status()
                .expect("git");
            assert!(status.success(), "{args:?}");
        }
        assert_eq!(made.first_changed(), Ok(None));
        std::fs::write(made.path().join("notes.md"), "second, longer\n").expect("write");
        assert_eq!(made.first_changed(), Ok(Some("notes.md".to_owned())));
    }

    #[test]
    fn the_default_branch_comes_from_the_symbolic_ref() {
        let listing =
            "ref: refs/heads/trunk\tHEAD\n0123456789abcdef0123456789abcdef01234567\tHEAD\n";
        assert_eq!(default_branch(listing).expect("branch"), "trunk");
        assert_eq!(default_branch(""), Err(GitError::EmptyRemote));
        assert_eq!(
            default_branch("0123456789abcdef0123456789abcdef01234567\tHEAD\n"),
            Err(GitError::NoDefaultBranch)
        );
        assert_eq!(
            default_branch("ref: refs/heads/-x\tHEAD\n0123\tHEAD\n"),
            Err(GitError::NoDefaultBranch)
        );
    }

    #[test]
    fn ls_tree_records_are_read_with_paths_that_have_spaces() {
        let bytes = b"100644 blob 0123456789abcdef0123456789abcdef01234567      12\tnotes/a b.md\x00160000 commit 0123456789abcdef0123456789abcdef01234567       -\tvendor\0";
        let entries = tree_entries(bytes).expect("entries");
        assert_eq!(entries[0].path, "notes/a b.md");
        assert_eq!(entries[0].size, Some(12));
        assert_eq!(entries[1].size, None);
    }
}
