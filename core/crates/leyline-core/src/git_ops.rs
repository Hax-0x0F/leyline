//! Commit, pull and push of a git workspace with the person's chosen git
//! (ADR 0025, decided by the user on 2026-12-08).
//!
//! The core starts the `git` program that the person chose, through one
//! runner ([`runner`]) that clears the environment, sets every switch of
//! ADR 0025, section 2, and refuses any argument of section 7 before git
//! starts. Before each operation the repository's own config is checked
//! against an allow list, and the workspace must be the repository's top
//! folder, have no `.gitmodules`, and be on a branch with an upstream.
//!
//! SSH remotes are reached with the key bound to them. An HTTPS remote
//! needs a token kept for its host ([`GitWorkspace::with_https`]); without
//! one configured it is refused with [`GitError::HttpsNotYet`].
//! Nothing here commits, pulls or pushes by itself: each operation is one
//! call from a shell, after a person's click. The `leyline` command does
//! not build this module (feature `git`).
//!
//! The behaviour and its limits are in `core/docs/git.md`.

mod auto;
mod counts;
mod create;
#[cfg(feature = "vault")]
mod https;
mod merge;
mod parse;
mod plan;
mod rename;
mod runner;
mod ssh;

use std::ffi::OsString;
use std::fmt;
use std::path::{Path, PathBuf};

use rustix::fs::{AtFlags, FileType};

pub use auto::{MAX_SAVE_MESSAGE, SaveCommit, SaveCommitted, SyncResult};
pub use counts::SyncCounts;
pub use create::{
    CloneProblem, CloneRefusal, Cloned, NEW_BRANCH, NewRepository, REMOTE, RemoteView, remote_view,
};
#[cfg(feature = "vault")]
pub use https::{DEFAULT_TOKEN_USER, HttpsAccess, TokenHost, TokenKeeper};
pub use parse::GIT_MINIMUM;
pub use plan::{
    MergePlan, MergePreview, PlanChange, PlanChoice, PlanFile, PlanOutcome, PlanResult, PlanSide,
};
pub use runner::{DEFAULT_GIT_TIMEOUT, GitCancel};

use crate::diagnostic::Diagnostic;
use crate::local::{GitAuthor, GitLocal};
use crate::message::Text;
use crate::source::{FolderSource, GitRepository, Source};
use crate::workspace::Workspace;
use parse::RemoteUrl;
use runner::{Call, CallStop, Runner};

/// The most commits listed as not pulled or not pushed.
pub const MAX_GIT_COMMITS: usize = 200;

/// The longest commit message, in bytes.
pub const MAX_COMMIT_MESSAGE: usize = 64 * 1024;

/// The programs and the known hosts file that the person chose on this
/// computer: local state, never shared data. Passed in by the shell for
/// each workspace.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GitSettings {
    /// The `git` program, by its absolute path.
    pub git: PathBuf,
    /// The `ssh` program, by its absolute path.
    pub ssh: PathBuf,
    /// Leyline's known hosts file, in the app's own folder. It need not
    /// exist yet.
    pub known_hosts: PathBuf,
}

/// What `git --version` said.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GitVersion {
    /// The whole line, such as `git version 2.54.0 (Apple Git-157)`.
    pub text: String,
    /// Major, minor and patch.
    pub number: (u32, u32, u32),
    /// A vendor's note after the number, such as `(Apple Git-157)`.
    pub vendor: Option<String>,
    /// Whether the number is older than the fix for GHSA-vp2w-7xxj-jvxr.
    /// The shell warns before each operation; the core does not refuse
    /// (decided by the user on 2026-12-08). A vendor's build may carry the
    /// fix under an older number, which the core cannot tell.
    pub lacks_security_fix: bool,
}

impl GitVersion {
    /// Runs `git --version` with the cleared environment and reads it.
    ///
    /// # Errors
    ///
    /// [`GitError::Program`] if it cannot start, [`GitError::NotGit`] if
    /// its answer is not git's.
    pub fn of(git: &Path) -> Result<GitVersion, GitError> {
        if !git.is_absolute() {
            return Err(GitError::BadSetting);
        }
        let output = runner::version(git)?;
        if !output.ok() {
            return Err(GitError::NotGit);
        }
        parse::version(&output.text()).ok_or(GitError::NotGit)
    }
}

/// What kind of change a file has.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum ChangeKind {
    /// New, or untracked.
    Added,
    /// Changed.
    Modified,
    /// Removed.
    Deleted,
    /// From a file to a link or back.
    TypeChanged,
    /// Renamed, as git found it.
    Renamed,
    /// In a merge conflict.
    Unmerged,
}

/// One changed file in the working tree.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GitChange {
    /// Its path in the workspace.
    pub path: String,
    /// What changed.
    pub kind: ChangeKind,
    /// Whether it is a file of the workspace layout, which Leyline reads
    /// and checks. Others are listed unchecked on the commit sheet.
    pub leyline: bool,
    /// Whether git tracks it already. Changes in tracked files block a
    /// pull.
    pub tracked: bool,
}

/// A commit, for the lists of commits not pulled or not pushed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GitCommitInfo {
    /// Its id.
    pub id: String,
    /// Its author's name.
    pub author: String,
    /// Its author's e-mail address.
    pub email: String,
    /// The author's date, ISO 8601.
    pub date: String,
    /// The first line of its message.
    pub message: String,
}

/// The state of a git workspace, read now.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GitStatus {
    /// The branch.
    pub branch: String,
    /// The remote's name.
    pub remote: String,
    /// The branch on the remote.
    pub remote_branch: String,
    /// The current commit, `None` before the first one.
    pub head: Option<String>,
    /// Changed files, in path order.
    pub changes: Vec<GitChange>,
    /// Commits on the remote's branch, as last fetched, that are not here,
    /// newest first, at most [`MAX_GIT_COMMITS`].
    pub not_pulled: Vec<GitCommitInfo>,
    /// How many there are in all.
    pub not_pulled_count: u32,
    /// Commits here that are not on the remote's branch, newest first, at
    /// most [`MAX_GIT_COMMITS`].
    pub not_pushed: Vec<GitCommitInfo>,
    /// How many there are in all.
    pub not_pushed_count: u32,
    /// Whether a merge is waiting for its conflicts to be resolved.
    pub merging: bool,
}

/// A commit that a person approved on the sheet.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GitCommitRequest<'a> {
    /// The checked paths, each one changed now. Nothing else is committed.
    pub paths: &'a [String],
    /// The message the person wrote.
    pub message: &'a str,
}

/// What the push sheet shows (ADR 0025, section 5).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PushInfo {
    /// The remote's name.
    pub remote: String,
    /// Its URL exactly as `.git/config` has it; local state is kept by it.
    pub url: String,
    /// The URL without a user name or password, for people to read.
    pub shown_url: String,
    /// The remote's host, shown in large type.
    pub host: String,
    /// Its port, if the URL gives one.
    pub port: Option<u16>,
    /// The branch on the remote that gets the commits.
    pub remote_branch: String,
    /// The commit that would be pushed.
    pub head: String,
    /// The commits that would leave, newest first, at most
    /// [`MAX_GIT_COMMITS`].
    pub commits: Vec<GitCommitInfo>,
    /// How many there are in all.
    pub commit_count: u32,
    /// The files they change, against the remote's branch.
    pub files: Vec<GitChange>,
    /// Whether this computer pushed to this URL before, from local state.
    /// A first push asks a second confirmation that names the host.
    pub pushed_before: bool,
    /// The person's own description of who reads this remote.
    pub audience: Option<String>,
    /// The fingerprint of the key bound to this remote, if one is.
    pub key_fingerprint: Option<String>,
}

/// The push that a person approved: exactly what the sheet showed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PushApproval {
    /// [`PushInfo::url`].
    pub url: String,
    /// [`PushInfo::remote_branch`].
    pub remote_branch: String,
    /// [`PushInfo::head`].
    pub head: String,
    /// Whether the person confirmed a first push to this URL a second
    /// time. Needed when [`PushInfo::pushed_before`] is false.
    pub new_remote_confirmed: bool,
}

/// What a pull did.
#[derive(Clone, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum PullResult {
    /// Nothing was new.
    NothingNew,
    /// The branch moved forward to the remote's commit.
    FastForward {
        /// The commit now.
        head: String,
    },
    /// Both had commits, and git merged them without a conflict.
    Merged {
        /// The merge commit.
        head: String,
    },
    /// The merge stopped at conflicts; these files are unmerged. Nothing
    /// but [`GitWorkspace::save_resolution`], [`GitWorkspace::finish_merge`]
    /// and [`GitWorkspace::abort_merge`] writes until it ends.
    Conflicts(Vec<String>),
}

/// One version of a file in a conflict.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ConflictSide {
    /// The text, if it is UTF-8 and within the file size limit.
    pub text: Option<String>,
    /// Its size in bytes.
    pub size: u64,
}

/// A file in a merge conflict, with the three versions from the index and
/// the file in the working tree now, which holds git's markers.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ConflictFile {
    /// Its path in the workspace.
    pub path: String,
    /// Whether it is a file of the workspace layout.
    pub leyline: bool,
    /// The common base, if the file was in it.
    pub base: Option<ConflictSide>,
    /// This computer's version, if it has the file.
    pub ours: Option<ConflictSide>,
    /// The remote's version, if it has the file.
    pub theirs: Option<ConflictSide>,
    /// The file in the working tree now, if there is one.
    pub working: Option<ConflictSide>,
    /// The version of the working file, which a resolution is based on.
    pub working_version: Option<crate::Version>,
}

/// How a person resolved one file.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Resolution<'a> {
    /// This text, without conflict markers.
    Text(&'a str),
    /// The file is removed.
    Delete,
}

/// A host key that `ssh` did not know, or that changed. The shell shows the
/// fingerprint and asks the person; [`GitWorkspace::confirm_host_key`]
/// keeps exactly this key.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HostKeyQuestion {
    /// The host.
    pub host: String,
    /// The port.
    pub port: u16,
    /// The key's type, such as `ssh-ed25519`.
    pub key_type: String,
    /// `SHA256:` and the fingerprint.
    pub fingerprint: String,
    /// Fingerprints that Leyline's known hosts file has for this host now:
    /// none for an unknown host, others for a changed key.
    pub previous: Vec<String>,
    /// The known hosts line `ssh` wrote for it.
    line: String,
}

impl HostKeyQuestion {
    /// Whether the host had another key before.
    #[must_use]
    pub fn changed(&self) -> bool {
        !self.previous.is_empty()
    }
}

/// An object that failed the check before a merge could finish.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MergeProblem {
    /// The file.
    pub path: String,
    /// The problem's code.
    pub code: String,
    /// The problem in English, as the CLI and logs give it.
    pub message: String,
    /// The problem as a text id and its arguments, for a shell to put in
    /// its own words, as with the check report.
    pub text: Text,
    /// How to fix it, as a text id and its arguments.
    pub fix: Text,
    /// The line, if there is one.
    pub line: Option<u32>,
}

impl MergeProblem {
    /// The merge problem for a check problem in a merged file.
    #[must_use]
    pub fn from_diagnostic(problem: &Diagnostic) -> MergeProblem {
        MergeProblem {
            path: problem.file.clone().unwrap_or_default(),
            code: problem.code.to_string(),
            message: problem.message.clone(),
            text: problem.text.clone(),
            fix: problem.fix.clone(),
            line: problem.line,
        }
    }
}

/// Why a git operation did not run or did not finish.
#[derive(Clone, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum GitError {
    /// The program or a path in the settings is not absolute or not usable.
    BadSetting,
    /// The program could not be started.
    Program {
        /// The system's words.
        message: String,
    },
    /// The program did not answer as git does.
    NotGit,
    /// This git is older than [`GIT_MINIMUM`].
    TooOld {
        /// What it said.
        version: String,
    },
    /// The workspace is not a folder whose `.git` is a folder at its top.
    NotAtTop,
    /// Git refuses the repository because another user owns it. Leyline
    /// never sets `safe.directory`.
    NotSafe,
    /// The workspace has `.gitmodules`.
    Submodules,
    /// The repository's config has a key outside the allow list. Leyline
    /// never edits it; the person removes the key with another tool.
    ConfigKey {
        /// The key, as git lists it.
        key: String,
        /// The file, relative to the workspace.
        file: String,
    },
    /// The repository's config gives a key more than once that Leyline
    /// reads as one value, such as a second `remote.<name>.url`. Git would
    /// use a value the person never saw.
    ConfigRepeated {
        /// The key, as git lists it.
        key: String,
        /// The file, relative to the workspace.
        file: String,
    },
    /// A key on the allow list has a value that Leyline does not pass to
    /// git: a remote or branch name that is not plain, or a fetch refspec
    /// other than the standard one.
    ConfigValue {
        /// The key, as git lists it.
        key: String,
        /// The file, relative to the workspace.
        file: String,
    },
    /// No branch is checked out.
    Detached,
    /// The branch has no upstream branch on a remote.
    NoUpstream {
        /// The branch.
        branch: String,
    },
    /// The remote is HTTPS, which waits for Leyline's credential helper.
    HttpsNotYet {
        /// The URL without credentials.
        url: String,
    },
    /// The remote is neither SSH nor HTTPS.
    UnsupportedRemote {
        /// The URL without credentials.
        url: String,
    },
    /// No key is bound to the remote's URL in local state, or the URL
    /// changed since: bind one first.
    NotBound {
        /// The URL.
        url: String,
    },
    /// The key file is not an OpenSSH public key file.
    NotAPublicKey {
        /// The path.
        path: String,
    },
    /// The remote's host key is unknown or changed: ask the person.
    HostKey(Box<HostKeyQuestion>),
    /// `ssh` refused the host key, and its key could not be read.
    HostKeyUnreadable,
    /// The host key changed: Leyline never replaces a known key. The
    /// person removes the old one from Leyline's known hosts file after
    /// checking the new one with the host's administrator.
    HostKeyChanged {
        /// The host.
        host: String,
    },
    /// The remote is not SSH.
    NotSsh,
    /// No author is set in local state, or it is not valid.
    NoAuthor,
    /// The message is empty or too long.
    BadMessage,
    /// No path, or a path that is not a change in the working tree now.
    NotChanged {
        /// The path.
        path: String,
    },
    /// A saved file that git does not see: the repository's `.gitignore`
    /// leaves it out, or its name differs from the one git has only in
    /// case. The file stays written and is not committed.
    Unseen {
        /// The path.
        path: String,
    },
    /// A path that git cannot be given: absolute, with `..`, in `.git`.
    BadPath {
        /// The path.
        path: String,
    },
    /// A path that is not UTF-8.
    NotUtf8Path,
    /// Tracked files have changes; commit them before a pull.
    Uncommitted {
        /// The files.
        paths: Vec<String>,
    },
    /// A merge is waiting for its conflicts: resolve, finish or abort it.
    Merging,
    /// No merge is in progress.
    NotMerging,
    /// A file that would be merged has a `.gitattributes` setting that
    /// resolves conflicts by itself or changes the markers; the pull did
    /// not start.
    MergeAttribute {
        /// The file.
        path: String,
        /// The attribute and its value.
        attribute: String,
    },
    /// The text still has conflict markers.
    MarkersRemain {
        /// The file.
        path: String,
        /// The line of the first `<<<<<<<`.
        line: u32,
    },
    /// Files are still unmerged.
    Unresolved {
        /// The files.
        paths: Vec<String>,
    },
    /// Merged objects fail the check, so the merge is not committed.
    CheckFailed(Vec<MergeProblem>),
    /// The conflicts are not the ones the merge plan was made from; make
    /// the plan again.
    PlanChanged,
    /// Choices of the merge plan are not made yet.
    ChoicesMissing {
        /// Their ids.
        ids: Vec<u32>,
        /// The files that have them.
        paths: Vec<String>,
    },
    /// The choices made in these files do not fit together: the text they
    /// give does not read back as what was chosen. Nothing was written.
    ChoicesDoNotFit {
        /// The files.
        paths: Vec<String>,
    },
    /// Another program changed these files while the merge waited, so
    /// Finish wrote nothing.
    EditedElsewhere {
        /// The files.
        paths: Vec<String>,
    },
    /// The file changed after it was read; nothing was written.
    Changed {
        /// The file.
        path: String,
    },
    /// The branch, its commit or the remote changed since the sheet was
    /// shown; show it again.
    SheetOutOfDate,
    /// A first push to this URL needs a second confirmation.
    NewRemoteNotConfirmed,
    /// The remote refused the push, for example because it has commits
    /// that are not here. The only offer is a pull.
    PushRejected {
        /// Git's reason, such as `fetch first` or `non-fast-forward`.
        reason: String,
    },
    /// Writing the resolution failed.
    Write {
        /// Why, from the write.
        message: String,
    },
    /// The core built a call with an argument that ADR 0025, section 7,
    /// forbids. It never reaches git; this is a bug.
    Forbidden {
        /// The argument.
        argument: String,
    },
    /// The person cancelled the operation; git and its `ssh` were ended.
    Cancelled,
    /// A git call took longer than its time limit and was ended.
    TimedOut {
        /// The limit, in seconds.
        seconds: u64,
    },
    /// Git failed.
    Failed {
        /// Git's own words.
        message: String,
    },
    /// This git lacks the security fix of ADR 0025, section 1, so nothing
    /// is fetched or pulled by itself (ADR 0029, section 2). The person
    /// can still pull by hand after the warning.
    AutoPullOff {
        /// What `git --version` said.
        version: String,
    },
    /// The key bound to the remote is a security key, which needs a touch:
    /// a fetch by itself would wait for it. The person fetches by hand.
    NeedsTouch,
    /// The remote did not accept the key without the person: the key needs
    /// a passphrase, the agent asks for a confirmation or refused, or the
    /// remote does not know the key. `ssh` runs with `BatchMode=yes`, so it
    /// asks nothing; the person fetches by hand.
    KeyRefused {
        /// The words of `ssh` or the remote.
        message: String,
    },
    /// The remote could not be reached: offline, a name that does not
    /// resolve, or a connection that timed out.
    Unreachable {
        /// The words of `ssh`.
        message: String,
    },
    /// The folder has a git repository already (ADR 0030).
    AlreadyRepository,
    /// The folder for a clone is not empty, or a file or folder has its
    /// name already.
    NotEmpty {
        /// The name that is there.
        name: String,
    },
    /// The remote has no branch to clone.
    EmptyRemote,
    /// The remote did not name its default branch, or named one that
    /// Leyline does not pass to git.
    NoDefaultBranch,
    /// A remote or upstream is set already, and Leyline never changes one.
    RemoteExists {
        /// The key in `.git/config`.
        key: String,
    },
    /// The tree that a clone would check out failed a check; nothing was
    /// written to the working tree.
    CloneRefused(CloneRefusal),
    /// An SSH URL with a password after the user name. SSH never takes a
    /// password from a URL; the error does not carry the URL.
    PasswordInUrl,
}

impl fmt::Display for GitError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            GitError::BadSetting => f.write_str("the git or ssh program or a path is not usable"),
            GitError::Program { message } => write!(f, "the program could not run: {message}"),
            GitError::NotGit => f.write_str("the chosen program is not git"),
            GitError::TooOld { version } => write!(
                f,
                "{version} is too old; Leyline needs git {}.{}.{} or later",
                GIT_MINIMUM.0, GIT_MINIMUM.1, GIT_MINIMUM.2
            ),
            GitError::NotAtTop => f.write_str(
                "git operations run only in a workspace whose .git folder is at its top",
            ),
            GitError::NotSafe => {
                f.write_str("git refuses this repository because another user owns it")
            }
            GitError::Submodules => f.write_str("the workspace has submodules (.gitmodules)"),
            GitError::ConfigKey { key, file } => {
                write!(f, "{file} has the key {key}, which Leyline does not allow")
            }
            GitError::ConfigRepeated { key, file } => {
                write!(f, "{file} gives the key {key} more than once")
            }
            GitError::ConfigValue { key, file } => {
                write!(f, "{file} has a value of {key} that Leyline does not allow")
            }
            GitError::Detached => f.write_str("no branch is checked out"),
            GitError::NoUpstream { branch } => {
                write!(f, "the branch {branch} has no upstream branch on a remote")
            }
            GitError::HttpsNotYet { url } => write!(
                f,
                "{url} is an HTTPS remote; this version of Leyline reaches SSH remotes only"
            ),
            GitError::UnsupportedRemote { url } => {
                write!(f, "{url} is not an SSH remote")
            }
            GitError::NotBound { url } => write!(f, "no key is bound to {url}"),
            GitError::NotAPublicKey { path } => {
                write!(f, "{path} is not an OpenSSH public key file")
            }
            GitError::HostKey(question) => write!(
                f,
                "the host key of {} is {}: {}",
                question.host,
                if question.changed() {
                    "changed"
                } else {
                    "unknown"
                },
                question.fingerprint
            ),
            GitError::NotSsh => f.write_str("the remote is not an SSH remote"),
            GitError::NoAuthor => f.write_str("no author name and e-mail address are set"),
            GitError::BadMessage => f.write_str("the commit message is empty or too long"),
            GitError::NotChanged { path } => write!(f, "{path} has no change to commit"),
            GitError::BadPath { path } => write!(f, "{path} is not a path in the workspace"),
            GitError::Unseen { path } => write!(
                f,
                "git does not see {path}: .gitignore leaves it out, or its name differs only in case"
            ),
            GitError::NotUtf8Path => f.write_str("a path is not UTF-8"),
            GitError::Uncommitted { paths } => {
                write!(f, "{} file(s) have uncommitted changes", paths.len())
            }
            GitError::Changed { path } => write!(f, "{path} changed after it was read"),
            GitError::SheetOutOfDate => f.write_str("the branch changed since the sheet was shown"),
            GitError::NewRemoteNotConfirmed => {
                f.write_str("a first push to this remote needs a second confirmation")
            }
            GitError::PushRejected { reason } => write!(f, "the remote refused the push: {reason}"),
            GitError::Write { message } => f.write_str(message),
            GitError::Forbidden { argument } => {
                write!(f, "Leyline never runs git with {argument}")
            }
            GitError::Cancelled => f.write_str("the operation was cancelled"),
            GitError::TimedOut { seconds } => {
                write!(f, "git took longer than {seconds} seconds and was stopped")
            }
            GitError::Failed { message } => write!(f, "git failed: {message}"),
            _ => self.fmt_merge(f),
        }
    }
}

impl std::error::Error for GitError {}

impl GitError {
    /// The words of errors from a merge and its plan (ADR 0025, section 6;
    /// ADR 0033, section 10).
    fn fmt_merge(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            GitError::Merging => f.write_str("a merge is waiting for its conflicts"),
            GitError::NotMerging => f.write_str("no merge is in progress"),
            GitError::MergeAttribute { path, attribute } => {
                write!(f, "{path} has the attribute {attribute}")
            }
            GitError::MarkersRemain { path, line } => {
                write!(f, "{path} still has conflict markers at line {line}")
            }
            GitError::Unresolved { paths } => {
                write!(f, "{} file(s) are not resolved yet", paths.len())
            }
            GitError::CheckFailed(problems) => {
                write!(f, "{} problem(s) in merged objects", problems.len())
            }
            GitError::PlanChanged => f.write_str("the conflicts changed since the plan was made"),
            GitError::EditedElsewhere { paths } => write!(
                f,
                "{} changed while the merge waited, so nothing was written",
                paths.join(", ")
            ),
            GitError::ChoicesMissing { ids, .. } => {
                write!(f, "{} choice(s) are not made yet", ids.len())
            }
            GitError::ChoicesDoNotFit { paths } => write!(
                f,
                "the choices in {} do not fit together; choose one side for every place in them",
                paths.join(", ")
            ),
            _ => self.fmt_remote(f),
        }
    }

    /// The words of errors from making a repository and a clone
    /// (ADR 0030).
    fn fmt_new(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            GitError::AlreadyRepository => f.write_str("the folder is a git repository already"),
            GitError::NotEmpty { name } => write!(f, "the folder is not empty: {name}"),
            GitError::EmptyRemote => f.write_str("the remote has no branch to clone"),
            GitError::NoDefaultBranch => {
                f.write_str("the remote did not name a default branch that Leyline uses")
            }
            GitError::RemoteExists { key } => {
                write!(f, "{key} is set already, and Leyline does not change it")
            }
            GitError::CloneRefused(refusal) => write!(f, "the clone was refused: {refusal}"),
            GitError::PasswordInUrl => {
                f.write_str("the URL holds a password, which SSH never takes from a URL")
            }
            _ => Ok(()),
        }
    }

    /// The words of errors from reaching the remote, also by itself
    /// (ADR 0029).
    fn fmt_remote(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            GitError::HostKeyUnreadable => f.write_str("the host key could not be read"),
            GitError::HostKeyChanged { host } => {
                write!(
                    f,
                    "the host key of {host} changed; Leyline does not replace it"
                )
            }
            GitError::AutoPullOff { version } => write!(
                f,
                "{version} may lack a security fix, so nothing is fetched or pulled by itself"
            ),
            GitError::NeedsTouch => f.write_str(
                "the key is a security key that needs a touch, so nothing is fetched by itself",
            ),
            GitError::KeyRefused { message } => {
                write!(f, "the remote did not accept the key by itself: {message}")
            }
            GitError::Unreachable { message } => {
                write!(f, "the remote could not be reached: {message}")
            }
            _ => self.fmt_new(f),
        }
    }
}

/// A workspace whose git repository Leyline can work on, with the person's
/// chosen programs. Every operation checks the repository again first.
#[derive(Debug)]
pub struct GitWorkspace {
    settings: GitSettings,
    runner: Runner,
    version: GitVersion,
    folder: FolderSource,
    /// How an HTTPS remote is reached, if the shell supplied it.
    https: HttpsOpt,
}

/// How HTTPS remotes are reached: only with the `vault` feature, which
/// holds the sealed token. Without it nothing can be `Some`.
#[cfg(feature = "vault")]
type HttpsOpt = Option<HttpsAccess>;
#[cfg(not(feature = "vault"))]
type HttpsOpt = Option<std::convert::Infallible>;

/// The branch and remote, read for one operation.
#[derive(Debug, Clone)]
struct Repo {
    branch: String,
    remote: String,
    url: String,
    remote_branch: String,
    /// The remote-tracking ref of the upstream, if it was fetched.
    upstream: Option<String>,
    merging: bool,
    /// What `git --version` said for this operation.
    version: GitVersion,
}

/// The branch and the repository's config, read for one operation that
/// needs no remote.
#[derive(Debug, Clone)]
struct LocalRepo {
    branch: String,
    entries: Vec<(String, String)>,
    merging: bool,
    version: GitVersion,
}

impl GitWorkspace {
    /// Opens the git repository of `workspace`, read from `folder`, with the
    /// programs in `settings`. Runs `git --version` and checks the
    /// repository as every operation does.
    ///
    /// # Errors
    ///
    /// See [`GitError`]: an unusable program, an old git, or a repository
    /// that Leyline does not work on.
    pub fn open(
        settings: &GitSettings,
        workspace: &Workspace,
        folder: &FolderSource,
    ) -> Result<GitWorkspace, GitError> {
        if workspace.git_repository() != Some(GitRepository::AtTop)
            || workspace.folder != folder.folder_id()
        {
            return Err(GitError::NotAtTop);
        }
        if !settings.ssh.is_absolute() || !settings.known_hosts.is_absolute() {
            return Err(GitError::BadSetting);
        }
        let version = GitVersion::of(&settings.git)?;
        if version.number < GIT_MINIMUM {
            return Err(GitError::TooOld {
                version: version.text,
            });
        }
        let work_tree = crate::write::open_path(folder.root()).map_err(|_| GitError::NotAtTop)?;
        // The path names the same folder as the handle, so git works on the
        // folder that was read.
        let same = FolderSource::open(&work_tree)
            .ok()
            .and_then(|f| f.folder_id())
            .is_some_and(|id| Some(id) == folder.folder_id());
        if !same {
            return Err(GitError::NotAtTop);
        }
        let git = GitWorkspace {
            settings: settings.clone(),
            runner: Runner::new(&settings.git, &work_tree),
            version,
            folder: folder.try_clone().map_err(|e| GitError::Program {
                message: e.to_string(),
            })?,
            https: None,
        };
        // A repository without an upstream opens: its saves are committed
        // (ADR 0029); fetch, pull and push refuse it each time.
        git.local_repo()?;
        Ok(git)
    }

    /// Lets this workspace reach an HTTPS remote with the token that
    /// `access` keeps for the remote's host (ADR 0033, section 10). Without
    /// it an HTTPS remote is refused with [`GitError::HttpsNotYet`].
    #[cfg(feature = "vault")]
    #[must_use]
    pub fn with_https(mut self, access: HttpsAccess) -> GitWorkspace {
        self.https = Some(access);
        self
    }

    /// The version of git, read when the workspace was opened. The shell
    /// warns when [`GitVersion::lacks_security_fix`] is set.
    #[must_use]
    pub fn version(&self) -> &GitVersion {
        &self.version
    }

    /// Sets the time limit of each git call from now on; the default is
    /// [`DEFAULT_GIT_TIMEOUT`]. A call over it is ended
    /// ([`GitError::TimedOut`]), except the local merge of a pull.
    pub fn set_timeout(&self, timeout: std::time::Duration) {
        self.runner.set_timeout(timeout);
    }

    /// The arguments of every git call so far, in order, each starting
    /// with the fixed ones. For tests and diagnostics.
    #[must_use]
    pub fn calls(&self) -> Vec<Vec<String>> {
        self.runner.log()
    }

    /// The checks before every operation: git's version, the top folder,
    /// no submodules, the config allow list, a branch with an upstream.
    fn repo(&self) -> Result<Repo, GitError> {
        let local = self.local_repo()?;
        let branch = local.branch;
        let entries = local.entries;
        // Each key is there at most once (`config_problem`).
        let value = |key: String| {
            entries
                .iter()
                .find(|(k, _)| *k == key)
                .map(|(_, v)| v.clone())
        };
        let no_upstream = || GitError::NoUpstream {
            branch: branch.clone(),
        };
        let remote = value(format!("branch.{branch}.remote")).ok_or_else(no_upstream)?;
        let merge = value(format!("branch.{branch}.merge")).ok_or_else(no_upstream)?;
        let remote_branch = merge
            .strip_prefix("refs/heads/")
            .ok_or_else(no_upstream)?
            .to_owned();
        if remote == "." || remote.is_empty() {
            return Err(no_upstream());
        }
        let url = value(format!("remote.{remote}.url")).ok_or_else(no_upstream)?;
        // The ref that the core's own fetch refspec writes; not read from
        // the remote's fetch refspecs.
        let tracking = tracking_ref(&remote, &remote_branch);
        let upstream = self
            .runner
            .run(Call::new(
                "rev-parse",
                ["--verify", "-q", tracking.as_str()],
            ))?
            .ok()
            .then_some(tracking);
        Ok(Repo {
            branch,
            remote,
            url,
            remote_branch,
            upstream,
            merging: local.merging,
            version: local.version,
        })
    }

    /// The checks that do not need a remote: git's version, the top
    /// folder, no submodules, the config allow list, and a branch, which
    /// may have no commit yet. A commit of a save needs only these
    /// (ADR 0029), so a repository without an upstream gets its commits.
    fn local_repo(&self) -> Result<LocalRepo, GitError> {
        let version = GitVersion::of(&self.settings.git)?;
        if version.number < GIT_MINIMUM {
            return Err(GitError::TooOld {
                version: version.text,
            });
        }
        let root = self.folder.root();
        let is_dir = rustix::fs::statat(root, ".git", AtFlags::SYMLINK_NOFOLLOW)
            .is_ok_and(|s| FileType::from_raw_mode(s.st_mode) == FileType::Directory);
        if !is_dir {
            return Err(GitError::NotAtTop);
        }
        // Each of these makes git keep config, refs or objects in another
        // folder, anywhere on the disk: a linked worktree's `commondir` and
        // `gitdir`, and borrowed objects. A `.git` copied by a sync tool
        // can name any path.
        for elsewhere in [
            ".git/commondir",
            ".git/gitdir",
            ".git/objects/info/alternates",
        ] {
            if rustix::fs::statat(root, elsewhere, AtFlags::SYMLINK_NOFOLLOW).is_ok() {
                return Err(GitError::NotAtTop);
            }
        }
        // Remotes defined in files of the old layout, which git reads for a
        // repository named without a `/`, such as `host:repo.git`.
        for folder in ["remotes", "branches"] {
            if let Some(name) = first_entry(root, folder) {
                return Err(GitError::ConfigKey {
                    key: format!("{folder}/{name}"),
                    file: format!(".git/{folder}/{name}"),
                });
            }
        }
        if rustix::fs::statat(root, ".gitmodules", AtFlags::SYMLINK_NOFOLLOW).is_ok() {
            return Err(GitError::Submodules);
        }
        let output = self.runner.run(Call::new(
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
        if entries.iter().any(|(k, v)| k == "core.bare" && v == "true") {
            return Err(GitError::NotAtTop);
        }
        let head = self.runner.run(Call::new("symbolic-ref", ["-q", "HEAD"]))?;
        if !head.ok() {
            return if head.code == Some(1) {
                Err(GitError::Detached)
            } else {
                Err(head.failed())
            };
        }
        let head = head.text();
        let branch = head
            .trim()
            .strip_prefix("refs/heads/")
            .ok_or(GitError::Detached)?
            .to_owned();
        Ok(LocalRepo {
            branch,
            entries,
            merging: crate::git::state(&self.folder).operation == Some(crate::GitOperation::Merge),
            version,
        })
    }

    fn ok(&self, call: Call<'_>) -> Result<Vec<u8>, GitError> {
        let output = self.runner.run(call)?;
        if output.ok() {
            Ok(output.stdout)
        } else {
            Err(output.failed())
        }
    }

    fn head(&self) -> Result<Option<String>, GitError> {
        let output = self
            .runner
            .run(Call::new("rev-parse", ["--verify", "-q", "HEAD"]))?;
        Ok(output
            .ok()
            .then(|| output.text().trim().to_owned())
            .filter(|h| !h.is_empty()))
    }

    fn commit_list(&self, range: &str) -> Result<(Vec<GitCommitInfo>, u32), GitError> {
        let count = self.ok(Call::new("rev-list", ["--count", range]))?;
        let count = String::from_utf8_lossy(&count).trim().parse().unwrap_or(0);
        let limit = format!("--max-count={MAX_GIT_COMMITS}");
        let list = self.ok(Call::new(
            "log",
            [
                "--no-ext-diff",
                "--no-textconv",
                "--no-color",
                limit.as_str(),
                parse::COMMIT_FORMAT,
                range,
                "--",
            ],
        ))?;
        Ok((parse::commits(&list), count))
    }

    fn status_entries(&self) -> Result<parse::Status, GitError> {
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
        parse::status(&bytes)
    }

    fn change(entry: parse::StatusEntry) -> GitChange {
        GitChange {
            leyline: crate::layout::is_workspace_file(&entry.path),
            path: entry.path,
            kind: entry.kind,
            tracked: entry.tracked,
        }
    }

    /// The changed files, and the commits not pulled and not pushed (as of
    /// the last fetch). Reads only the repository.
    ///
    /// # Errors
    ///
    /// See [`GitError`].
    pub fn status(&self) -> Result<GitStatus, GitError> {
        let repo = self.repo()?;
        let status = self.status_entries()?;
        let mut changes: Vec<GitChange> = status.entries.into_iter().map(Self::change).collect();
        changes.sort_by(|a, b| a.path.cmp(&b.path));
        let (mut not_pulled, mut not_pushed) = ((Vec::new(), 0), (Vec::new(), 0));
        if let Some(upstream) = &repo.upstream {
            not_pulled = self.commit_list(&format!("HEAD..{upstream}"))?;
            if status.head.is_some() {
                not_pushed = self.commit_list(&format!("{upstream}..HEAD"))?;
            }
        }
        Ok(GitStatus {
            branch: repo.branch,
            remote: repo.remote,
            remote_branch: repo.remote_branch,
            head: status.head,
            changes,
            not_pulled: not_pulled.0,
            not_pulled_count: not_pulled.1,
            not_pushed: not_pushed.0,
            not_pushed_count: not_pushed.1,
            merging: repo.merging,
        })
    }

    /// Commits exactly `request.paths` with `request.message`, as the
    /// author in `local`. Other changes, also ones already staged, stay as
    /// they are. Nothing leaves the computer.
    ///
    /// # Errors
    ///
    /// See [`GitError`]. Nothing is committed then.
    pub fn commit(
        &self,
        request: &GitCommitRequest<'_>,
        local: &GitLocal,
    ) -> Result<String, GitError> {
        let repo = self.repo()?;
        if repo.merging {
            return Err(GitError::Merging);
        }
        let author = author(local)?;
        let message = request.message.trim();
        if message.is_empty() || message.len() > MAX_COMMIT_MESSAGE || message.contains('\0') {
            return Err(GitError::BadMessage);
        }
        if request.paths.is_empty() {
            return Err(GitError::NotChanged {
                path: String::new(),
            });
        }
        let status = self.status_entries()?;
        for path in request.paths {
            check_path(path)?;
            if !status
                .entries
                .iter()
                .any(|e| e.path == *path && e.kind != ChangeKind::Unmerged)
            {
                return Err(GitError::NotChanged { path: path.clone() });
            }
        }
        let mut add: Vec<OsString> = vec!["--all".into(), "--".into()];
        add.extend(request.paths.iter().map(OsString::from));
        self.ok(Call::new("add", add))?;
        let mut args: Vec<OsString> = vec![
            "--no-verify".into(),
            "--no-gpg-sign".into(),
            "--cleanup=strip".into(),
            "--file=-".into(),
            "--only".into(),
            "--".into(),
        ];
        args.extend(request.paths.iter().map(OsString::from));
        let mut call = Call::new("commit", args);
        call.config = author_switches(&author);
        call.stdin = Some(format!("{message}\n").into_bytes());
        self.ok(call)?;
        self.head()?.ok_or_else(parse::bad_output)
    }

    /// How to reach the remote at `url`: the SSH command from the key bound
    /// to it, or the token kept for its HTTPS host.
    fn access_for(&self, url: &str, local: &GitLocal) -> Result<(RemoteUrl, Access), GitError> {
        access_for(&self.settings, &self.https, url, local)
    }

    /// Runs a call that reaches the remote; a refused host key becomes the
    /// question for the person.
    fn network(
        &self,
        call: Call<'_>,
        parsed: &RemoteUrl,
        access: Access,
        cancel: &GitCancel,
    ) -> Result<runner::Output, GitError> {
        network(&self.runner, &self.settings, call, parsed, access, cancel)
    }

    /// Fetches the upstream remote's branches, with the key bound to it.
    /// Changes no file in the working tree and never moves the branch.
    /// `cancel` ends it; a cancelled or timed-out fetch leaves the branch and
    /// working tree as they were, and remote-tracking refs either as they
    /// were or updated.
    ///
    /// # Errors
    ///
    /// See [`GitError`]; [`GitError::HostKey`] asks the person about the
    /// host key; [`GitError::Cancelled`], [`GitError::TimedOut`].
    pub fn fetch(&self, local: &GitLocal, cancel: &GitCancel) -> Result<(), GitError> {
        let repo = self.repo()?;
        self.fetch_repo(&repo, local, cancel)
    }

    fn fetch_repo(
        &self,
        repo: &Repo,
        local: &GitLocal,
        cancel: &GitCancel,
    ) -> Result<(), GitError> {
        let (parsed, access) = self.access_for(&repo.url, local)?;
        // The URL that was shown and bound, never the remote's name: git
        // would fetch from the remote's first URL and read its other keys.
        // Only the upstream branch, into its remote-tracking ref.
        let refspec = format!(
            "+refs/heads/{}:{}",
            repo.remote_branch,
            tracking_ref(&repo.remote, &repo.remote_branch)
        );
        let call = Call::new(
            "fetch",
            [
                "--no-tags",
                "--no-recurse-submodules",
                "--no-write-fetch-head",
                "--quiet",
                "--refmap=",
                "--",
                repo.url.as_str(),
                refspec.as_str(),
            ],
        );
        let output = self.network(call, &parsed, access, cancel)?;
        if output.ok() {
            return Ok(());
        }
        // A new repository's branch is on the remote only after its first
        // push (ADR 0030, section 2): until then there is nothing to fetch.
        if repo.upstream.is_none() && output.stderr.contains("couldn't find remote ref") {
            return Ok(());
        }
        Err(output.failed())
    }

    /// Keeps a host key that the person confirmed, in Leyline's known hosts
    /// file, in place of any other key for the same host.
    ///
    /// # Errors
    ///
    /// If the file cannot be written.
    pub fn confirm_host_key(&self, question: &HostKeyQuestion) -> Result<(), GitError> {
        ssh::confirm(&self.settings, question)
    }

    /// What the push sheet shows: the remote, its host, the branch, and
    /// the commits and files that would leave.
    ///
    /// # Errors
    ///
    /// See [`GitError`]. Reads only the repository and `local`.
    pub fn push_info(&self, local: &GitLocal) -> Result<PushInfo, GitError> {
        let repo = self.repo()?;
        if repo.merging {
            return Err(GitError::Merging);
        }
        let parsed = if self.https.is_some() {
            remote_url_any(&repo.url)?
        } else {
            remote_url(&repo.url)?
        };
        let (RemoteUrl::Ssh { host, port, .. } | RemoteUrl::Https { host, port, .. }) = &parsed
        else {
            return Err(GitError::NotSsh);
        };
        let head = self.head()?.ok_or_else(|| GitError::NotChanged {
            path: String::new(),
        })?;
        let (commits, files) = match &repo.upstream {
            Some(upstream) => {
                let commits = self.commit_list(&format!("{upstream}..HEAD"))?;
                let range = format!("{upstream}...HEAD");
                let bytes = self.ok(Call::new(
                    "diff",
                    [
                        "--no-ext-diff",
                        "--no-textconv",
                        "--no-renames",
                        "--name-status",
                        "-z",
                        range.as_str(),
                        "--",
                    ],
                ))?;
                (commits, parse::name_status(&bytes)?)
            }
            None => (self.commit_list("HEAD")?, Vec::new()),
        };
        let key_fingerprint = local
            .key_file(&repo.url)
            .and_then(|k| ssh::public_key_fingerprint(Path::new(k)).ok());
        Ok(PushInfo {
            shown_url: parsed.shown(&repo.url),
            host: host.clone(),
            port: *port,
            remote: repo.remote,
            remote_branch: repo.remote_branch,
            head,
            commit_count: commits.1,
            commits: commits.0,
            files: files
                .into_iter()
                .map(|(kind, path)| GitChange {
                    leyline: crate::layout::is_workspace_file(&path),
                    path,
                    kind,
                    tracked: true,
                })
                .collect(),
            pushed_before: local.pushed_before(&repo.url),
            audience: local.audience(&repo.url).map(str::to_owned),
            key_fingerprint,
            url: repo.url,
        })
    }

    /// Pushes exactly the commit that the sheet showed to the branch it
    /// named, never forced. The caller records the push in local state
    /// ([`GitLocal::record_push`]) when it succeeds. `cancel` ends it; then
    /// the remote either got the commit or did not (a remote updates its
    /// branch in one step), which the next fetch shows. Nothing local
    /// changes but the remote-tracking ref.
    ///
    /// # Errors
    ///
    /// [`GitError::SheetOutOfDate`] if anything on the sheet changed;
    /// [`GitError::PushRejected`] if the remote refused, for example
    /// because it has commits that are not here; [`GitError::Cancelled`],
    /// [`GitError::TimedOut`].
    pub fn push(
        &self,
        approval: &PushApproval,
        local: &GitLocal,
        cancel: &GitCancel,
    ) -> Result<(), GitError> {
        let repo = self.repo()?;
        if repo.merging {
            return Err(GitError::Merging);
        }
        let head = self.head()?;
        if repo.url != approval.url
            || repo.remote_branch != approval.remote_branch
            || head.as_deref() != Some(approval.head.as_str())
        {
            return Err(GitError::SheetOutOfDate);
        }
        if !local.pushed_before(&repo.url) && !approval.new_remote_confirmed {
            return Err(GitError::NewRemoteNotConfirmed);
        }
        if !approval.head.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err(GitError::SheetOutOfDate);
        }
        let (parsed, access) = self.access_for(&repo.url, local)?;
        let refspec = format!("{}:refs/heads/{}", approval.head, repo.remote_branch);
        // The one URL on the sheet, never the remote's name: git pushes to
        // every URL of a remote.
        let call = Call::new(
            "push",
            [
                "--porcelain",
                "--no-verify",
                "--recurse-submodules=no",
                "--no-follow-tags",
                "--",
                repo.url.as_str(),
                refspec.as_str(),
            ],
        );
        let output = self.network(call, &parsed, access, cancel)?;
        if output.ok() {
            // A push to a URL updates no remote-tracking ref; a fetch of the
            // branch does, so the commits no longer show as not pushed. The
            // push is done whatever the fetch does.
            let _ = self.fetch_repo(&repo, local, cancel);
            return Ok(());
        }
        let text = output.text();
        if let Some(line) = text.lines().find(|l| l.starts_with('!')) {
            let reason = line.rsplit_once('(').map_or_else(
                || line.to_owned(),
                |(_, r)| r.trim_end_matches(')').to_owned(),
            );
            return Err(GitError::PushRejected { reason });
        }
        Err(output.failed())
    }
}

/// The fingerprint (`SHA256:…`) of the OpenSSH public key file at `path`,
/// for the settings that bind a key to a remote. Anything that is not one
/// public key line is refused, and nothing of the file is returned.
///
/// # Errors
///
/// [`GitError::NotAPublicKey`].
pub fn git_public_key_fingerprint(path: &Path) -> Result<String, GitError> {
    ssh::public_key_fingerprint(path)
}

/// How a call reaches its remote.
#[derive(Clone, Debug)]
pub(crate) enum Access {
    /// The SSH command, from the key bound to the remote.
    Ssh(String),
    /// The token kept for the remote's HTTPS host.
    #[cfg(feature = "vault")]
    Https(https::HttpsPlan),
}

/// How to reach the remote at `url`: the SSH command from the key bound to
/// it in `local`, or, for an HTTPS remote when `https` is set, the token
/// kept for its host.
#[cfg_attr(
    not(feature = "vault"),
    allow(
        clippy::trivially_copy_pass_by_ref,
        reason = "`HttpsOpt` holds a value only with the vault feature"
    )
)]
fn access_for(
    settings: &GitSettings,
    https: &HttpsOpt,
    url: &str,
    local: &GitLocal,
) -> Result<(RemoteUrl, Access), GitError> {
    let parsed = if https.is_some() {
        remote_url_any(url)?
    } else {
        remote_url(url)?
    };
    #[cfg(feature = "vault")]
    if let Some(access) = https
        && let Some(plan) = https::HttpsPlan::new(access, &parsed)
    {
        return Ok((parsed, Access::Https(plan)));
    }
    let key = local.key_file(url).ok_or_else(|| GitError::NotBound {
        url: parsed.shown(url),
    })?;
    ssh::public_key_fingerprint(Path::new(key))?;
    let command = ssh::command(settings, Path::new(key))?;
    Ok((parsed, Access::Ssh(command)))
}

/// Runs a call that reaches the remote; a refused host key becomes the
/// question for the person. An HTTPS call gets its token through the
/// askpass program, once, and keeps nothing.
#[cfg_attr(
    not(feature = "vault"),
    allow(
        clippy::infallible_destructuring_match,
        reason = "SSH is the only way to reach a remote without the vault feature"
    )
)]
fn network(
    runner: &Runner,
    settings: &GitSettings,
    mut call: Call<'_>,
    parsed: &RemoteUrl,
    access: Access,
    cancel: &GitCancel,
) -> Result<runner::Output, GitError> {
    call.stop = CallStop::Cancel(cancel.clone());
    let command = match access {
        Access::Ssh(command) => command,
        #[cfg(feature = "vault")]
        Access::Https(plan) => return run_https(runner, call, &plan, parsed),
    };
    call.ssh = Some(command);
    let output = runner.run(call)?;
    if !output.ok() && ssh::host_key_refused(&output.stderr) {
        let stop = runner::Stop::Cancel(cancel.limit(runner.timeout()), cancel.clone());
        let question = ssh::probe(settings, parsed, &stop)?;
        // The words can come from the server after login. A key that
        // Leyline already knows is not a host key problem: report the
        // failure as git gave it.
        if question.previous.contains(&question.fingerprint) {
            return Ok(output);
        }
        return Err(GitError::HostKey(Box::new(question)));
    }
    Ok(output)
}

/// Runs a call with the token of its HTTPS host, handed to git once.
#[cfg(feature = "vault")]
fn run_https(
    runner: &Runner,
    mut call: Call<'_>,
    plan: &https::HttpsPlan,
    parsed: &RemoteUrl,
) -> Result<runner::Output, GitError> {
    let grant = plan.start(&parsed.shown(""))?;
    call.env.clone_from(&grant.env);
    let output = runner.run(call);
    grant.finish();
    output
}

fn author(local: &GitLocal) -> Result<GitAuthor, GitError> {
    let author = local.author.clone().ok_or(GitError::NoAuthor)?;
    author.check().map_err(|_| GitError::NoAuthor)?;
    Ok(author)
}

fn author_switches(author: &GitAuthor) -> Vec<String> {
    vec![
        format!("user.name={}", author.name),
        format!("user.email={}", author.email),
    ]
}

/// The remote at `url` when no token is configured: SSH only. An HTTPS
/// address is named, so the person is not told only that it is not SSH.
fn remote_url(url: &str) -> Result<RemoteUrl, GitError> {
    let parsed = RemoteUrl::parse(url);
    if matches!(parsed, RemoteUrl::Https { .. }) || is_http(url) {
        return Err(GitError::HttpsNotYet {
            url: strip_credentials(url),
        });
    }
    remote_url_any(url)
}

fn is_http(url: &str) -> bool {
    let lower = url.to_ascii_lowercase();
    lower.starts_with("https://") || lower.starts_with("http://")
}

/// The remote at `url`, SSH or HTTPS.
fn remote_url_any(url: &str) -> Result<RemoteUrl, GitError> {
    // A remote that holds a password, written by another tool: name it, so
    // the person is not told only that the address is not usable.
    if parse::ssh_password(url) || parse::https_password(url) {
        return Err(GitError::PasswordInUrl);
    }
    let parsed = RemoteUrl::parse(url);
    match parsed {
        RemoteUrl::Ssh { .. } | RemoteUrl::Https { .. } => Ok(parsed),
        RemoteUrl::Local | RemoteUrl::Other => Err(GitError::UnsupportedRemote {
            url: strip_credentials(url),
        }),
    }
}

/// A URL without the user name and password of its authority.
fn strip_credentials(url: &str) -> String {
    match url.split_once("://") {
        Some((scheme, rest)) => {
            let end = rest.find('/').unwrap_or(rest.len());
            let authority = &rest[..end];
            let host = authority.rsplit_once('@').map_or(authority, |(_, h)| h);
            format!("{scheme}://{host}{}", &rest[end..])
        }
        None => url.to_owned(),
    }
}

/// The remote-tracking ref that the core's fetch writes for `branch` of
/// `remote`. Both names are plain ([`parse::plain_name`]).
fn tracking_ref(remote: &str, branch: &str) -> String {
    format!("refs/remotes/{remote}/{branch}")
}

/// The name of the first entry in `.git/<folder>`, if it has one. A link
/// or a file in its place counts as an entry.
fn first_entry(root: &std::os::fd::OwnedFd, folder: &str) -> Option<String> {
    use rustix::fs::{Dir, Mode, OFlags, openat};
    let path = format!(".git/{folder}");
    let stat = rustix::fs::statat(root, path.as_str(), AtFlags::SYMLINK_NOFOLLOW).ok()?;
    if FileType::from_raw_mode(stat.st_mode) != FileType::Directory {
        return Some(String::new());
    }
    let Ok(fd) = openat(
        root,
        path.as_str(),
        OFlags::RDONLY | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC,
        Mode::empty(),
    ) else {
        return Some(String::new());
    };
    let Ok(dir) = Dir::read_from(&fd) else {
        return Some(String::new());
    };
    dir.filter_map(Result::ok)
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .find(|n| n != "." && n != "..")
}

/// A path that may be given to git: relative, in the workspace, not in
/// `.git`.
fn check_path(path: &str) -> Result<(), GitError> {
    let bad = path.is_empty()
        || path.starts_with('/')
        || path.contains('\0')
        || path
            .split('/')
            .any(|p| p.is_empty() || p == "." || p == ".." || p.eq_ignore_ascii_case(".git"));
    if bad {
        return Err(GitError::BadPath {
            path: path.to_owned(),
        });
    }
    Ok(())
}

#[cfg(test)]
mod tests;
