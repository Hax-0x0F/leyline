//! Commit, pull and push of a git workspace, shaped for the shell's sheets
//! (ADR 0025).
//!
//! Every call runs the person's chosen git, so the shell calls it off its
//! main thread, one at a time for a workspace, and only after a person's
//! click. The core does the work ([`leyline_core::GitWorkspace`]); this
//! module copies its answers into plain records. The author, the key bound
//! to each remote and the record of pushes are local state, read from and
//! saved through [`Logins`].

use std::collections::BTreeMap;
use std::fmt;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use leyline_core as core;
use leyline_core::{GitError, GitWorkspace, Limits, Version};

use crate::OpenWorkspace;
use crate::convert::problem_text;
use crate::logins::{Logins, LoginsError};
use crate::types::ProblemText;

/// The programs and the known hosts file the person chose on this
/// computer. Absolute paths.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GitPaths {
    /// The `git` program.
    pub git: String,
    /// The `ssh` program.
    pub ssh: String,
    /// Leyline's known hosts file, in the app's own folder; it need not
    /// exist yet.
    pub known_hosts: String,
}

impl From<&GitPaths> for core::GitSettings {
    fn from(paths: &GitPaths) -> Self {
        core::GitSettings {
            git: PathBuf::from(&paths.git),
            ssh: PathBuf::from(&paths.ssh),
            known_hosts: PathBuf::from(&paths.known_hosts),
        }
    }
}

/// What `git --version` said, for the settings and the warning.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GitProgramInfo {
    /// The whole line.
    pub text: String,
    /// `major.minor.patch`.
    pub number: String,
    /// A vendor's note, such as `(Apple Git-157)`.
    pub vendor: Option<String>,
    /// Older than the fix for GHSA-vp2w-7xxj-jvxr: warn before each
    /// operation that a hostile server can run code on this computer
    /// during a pull or checkout, and how to install a fixed git. The
    /// person can go on.
    pub lacks_security_fix: bool,
    /// Older than the oldest git Leyline runs; nothing runs with it.
    pub too_old: bool,
}

fn program_info(version: &core::GitVersion) -> GitProgramInfo {
    let (a, b, c) = version.number;
    GitProgramInfo {
        text: version.text.clone(),
        number: format!("{a}.{b}.{c}"),
        vendor: version.vendor.clone(),
        lacks_security_fix: version.lacks_security_fix,
        too_old: version.number < core::GIT_MINIMUM,
    }
}

/// Runs `git --version` on the program at `git`, for the settings.
/// Worker-only.
///
/// # Errors
///
/// `Program`, `NotGit` or `BadSetting`.
#[uniffi::export]
#[allow(clippy::needless_pass_by_value)]
pub fn git_program_version(git: String) -> Result<GitProgramInfo, GitFailure> {
    let version = core::GitVersion::of(std::path::Path::new(&git))?;
    Ok(program_info(&version))
}

/// What kind of change a file has.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum GitChangeKind {
    /// New or untracked.
    Added,
    /// Changed.
    Modified,
    /// Removed.
    Deleted,
    /// From a file to a link or back.
    TypeChanged,
    /// Renamed.
    Renamed,
    /// In a merge conflict.
    Unmerged,
}

/// A changed file.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GitChangeInfo {
    /// Its path in the workspace.
    pub path: String,
    /// What changed.
    pub kind: GitChangeKind,
    /// A file of the workspace layout: checked by default on the commit
    /// sheet. Others are listed unchecked and marked as not Leyline's.
    pub leyline: bool,
    /// Whether git tracks it already.
    pub tracked: bool,
}

/// A commit in a list.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GitCommitSummary {
    /// Its id.
    pub id: String,
    /// The author's name.
    pub author: String,
    /// The author's e-mail address.
    pub email: String,
    /// The author's date, ISO 8601.
    pub date: String,
    /// The first line of the message.
    pub message: String,
}

/// The state of the workspace's repository.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GitStatusInfo {
    /// The branch.
    pub branch: String,
    /// The remote's name.
    pub remote: String,
    /// The branch on the remote.
    pub remote_branch: String,
    /// The current commit; `None` before the first.
    pub head: Option<String>,
    /// Changed files, in path order.
    pub changes: Vec<GitChangeInfo>,
    /// Commits on the remote, as last fetched, that are not here.
    pub not_pulled: Vec<GitCommitSummary>,
    /// How many in all.
    pub not_pulled_count: u32,
    /// Commits here that are not on the remote.
    pub not_pushed: Vec<GitCommitSummary>,
    /// How many in all.
    pub not_pushed_count: u32,
    /// A merge waits for its conflicts.
    pub merging: bool,
}

/// What the push sheet shows.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PushSheet {
    /// The remote's name.
    pub remote: String,
    /// Its URL as `.git/config` has it: pass it back in the approval.
    pub url: String,
    /// The URL without a user name or password, to show.
    pub shown_url: String,
    /// The host, in large type.
    pub host: String,
    /// The port, if the URL gives one.
    pub port: Option<u16>,
    /// The branch on the remote.
    pub remote_branch: String,
    /// The commit that would be pushed.
    pub head: String,
    /// The commits that would leave, newest first.
    pub commits: Vec<GitCommitSummary>,
    /// How many in all.
    pub commit_count: u32,
    /// Every file that one of them adds, changes or removes.
    pub files: Vec<GitChangeInfo>,
    /// Whether this computer pushed to this URL before. If not, ask a
    /// second confirmation that names the host.
    pub pushed_before: bool,
    /// The person's own description of who reads this remote.
    pub audience: Option<String>,
    /// The fingerprint of the key bound to this remote.
    pub key_fingerprint: Option<String>,
}

/// The push a person approved.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PushApprovalValue {
    /// [`PushSheet::url`].
    pub url: String,
    /// [`PushSheet::remote_branch`].
    pub remote_branch: String,
    /// [`PushSheet::head`].
    pub head: String,
    /// The second confirmation of a first push to this URL.
    pub new_remote_confirmed: bool,
}

/// What a pull did.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum PullOutcome {
    /// Nothing was new.
    NothingNew,
    /// Moved forward to the remote's commit.
    FastForward {
        /// The commit now.
        head: String,
    },
    /// Merged without a conflict.
    Merged {
        /// The merge commit.
        head: String,
    },
    /// Stopped at conflicts in these files: show the merge sheet.
    Conflicts {
        /// The unmerged files.
        paths: Vec<String>,
    },
}

/// A pull's outcome and the workspace read again.
#[derive(uniffi::Record)]
pub struct PullDone {
    /// What happened.
    pub outcome: PullOutcome,
    /// The workspace read again from its folder.
    pub workspace: Arc<OpenWorkspace>,
}

/// A commit made, and the workspace read again.
#[derive(uniffi::Record)]
pub struct CommitDone {
    /// The new commit.
    pub commit: String,
    /// The workspace read again from its folder.
    pub workspace: Arc<OpenWorkspace>,
}

/// The commit of a save (ADR 0029).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SaveCommitDone {
    /// The new commit.
    pub commit: String,
    /// The files in it.
    pub paths: Vec<String>,
}

/// What a fetch by itself did after the fetch.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum SyncOutcome {
    /// Nothing on the remote's branch is not here.
    NothingNew,
    /// Moved forward to the remote's commit.
    FastForward {
        /// The commit now.
        head: String,
    },
    /// Both have commits: a person merges them (Merge…).
    Diverged,
    /// New commits wait for these files with uncommitted changes.
    Waiting {
        /// The files.
        paths: Vec<String>,
    },
}

/// A fetch by itself, and the workspace read again if the branch moved.
#[derive(uniffi::Record)]
pub struct SyncDone {
    /// What happened after the fetch.
    pub outcome: SyncOutcome,
    /// The workspace read again, after a fast-forward only.
    pub workspace: Option<Arc<OpenWorkspace>>,
}

/// One version of a file in a conflict.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ConflictText {
    /// The text, if it is UTF-8 and within the size limit.
    pub text: Option<String>,
    /// Its size in bytes.
    pub size: u64,
}

/// A file in a merge conflict.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ConflictFileInfo {
    /// Its path.
    pub path: String,
    /// A file of the workspace layout.
    pub leyline: bool,
    /// The common base.
    pub base: Option<ConflictText>,
    /// This computer's version.
    pub ours: Option<ConflictText>,
    /// The remote's version.
    pub theirs: Option<ConflictText>,
    /// The file in the working tree now, with git's markers.
    pub working: Option<ConflictText>,
    /// Its version: pass it back with the resolution.
    pub working_version: Option<String>,
}

/// A host key for the person to confirm.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct HostKeyPrompt {
    /// Pass it to [`GitRepo::confirm_host_key`].
    pub token: u64,
    /// The host.
    pub host: String,
    /// The port.
    pub port: u16,
    /// The key type, such as `ssh-ed25519`.
    pub key_type: String,
    /// `SHA256:` and the fingerprint.
    pub fingerprint: String,
    /// Fingerprints Leyline knew for this host: empty for a new host,
    /// others for a changed key.
    pub previous: Vec<String>,
}

/// An object that failed the check before a merge could finish.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct MergeProblemInfo {
    /// The file.
    pub path: String,
    /// The problem's code.
    pub code: String,
    /// The problem in English, for logs. The shell shows `text`.
    pub message: String,
    /// The problem as an id and arguments, as a check report's problem has.
    pub text: ProblemText,
    /// How to fix it, as an id and arguments.
    pub fix: ProblemText,
    /// The line, if known.
    pub line: Option<u32>,
}

impl From<core::MergeProblem> for MergeProblemInfo {
    fn from(problem: core::MergeProblem) -> Self {
        MergeProblemInfo {
            text: problem_text(&problem.text),
            fix: problem_text(&problem.fix),
            path: problem.path,
            code: problem.code,
            message: problem.message,
            line: problem.line,
        }
    }
}

/// The git settings of this workspace on this computer, for the sheets and
/// the settings.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GitLocalInfo {
    /// The author's name, if set.
    pub author_name: Option<String>,
    /// The author's e-mail address, if set.
    pub author_email: Option<String>,
    /// What is kept for each remote URL.
    pub remotes: Vec<GitRemoteInfo>,
}

/// What is kept for one remote URL.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GitRemoteInfo {
    /// The URL as `.git/config` has it.
    pub url: String,
    /// The bound public key file.
    pub key_file: Option<String>,
    /// The person's description of who reads it.
    pub audience: Option<String>,
    /// Whether this computer pushed to it.
    pub pushed: bool,
}

/// Why a git operation did not run or did not finish.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Error)]
pub enum GitFailure {
    /// A program or path in the settings is not usable.
    BadSetting,
    /// The program could not start.
    Program {
        /// The system's words.
        message: String,
    },
    /// The chosen program is not git.
    NotGit,
    /// This git is older than Leyline runs.
    TooOld {
        /// What it said.
        version: String,
    },
    /// The workspace's `.git` folder is not at its top.
    NotAtTop,
    /// Git refuses a repository that another user owns.
    NotSafe,
    /// The workspace has submodules.
    Submodules,
    /// A key outside the allow list; the person removes it with another
    /// tool.
    ConfigKey {
        /// The key.
        key: String,
        /// The file.
        file: String,
    },
    /// A key that may be given once is given more than once, such as a
    /// second `remote.<name>.url`.
    ConfigRepeated {
        /// The key.
        key: String,
        /// The file.
        file: String,
    },
    /// A key on the allow list has a value Leyline does not pass to git.
    ConfigValue {
        /// The key.
        key: String,
        /// The file.
        file: String,
    },
    /// No branch is checked out.
    Detached,
    /// The branch has no upstream.
    NoUpstream {
        /// The branch.
        branch: String,
    },
    /// HTTPS remotes are not reached in this version.
    HttpsNotYet {
        /// The URL without credentials.
        url: String,
    },
    /// Neither SSH nor HTTPS.
    UnsupportedRemote {
        /// The URL without credentials.
        url: String,
    },
    /// An SSH URL with a password after the user name; SSH never takes one
    /// from a URL. The URL is not carried, since it holds the password.
    PasswordInUrl,
    /// No key is bound to the remote, or its URL changed: bind one.
    NotBound {
        /// The URL.
        url: String,
    },
    /// The key file is not a public key.
    NotAPublicKey {
        /// The path.
        path: String,
    },
    /// Ask the person about the host key, then try again.
    HostKey {
        /// The key.
        prompt: HostKeyPrompt,
    },
    /// The host key could not be read.
    HostKeyUnreadable,
    /// The host key changed; Leyline never replaces a known key.
    HostKeyChanged {
        /// The host.
        host: String,
    },
    /// The remote is not SSH.
    NotSsh,
    /// No author is set.
    NoAuthor,
    /// The message is empty or too long.
    BadMessage,
    /// The path has no change, or is not part of the merge.
    NotChanged {
        /// The path.
        path: String,
    },
    /// Not a path in the workspace.
    BadPath {
        /// The path.
        path: String,
    },
    /// A saved file that git does not see: `.gitignore` leaves it out, or
    /// its name differs from git's only in case. It stays written.
    Unseen {
        /// The path.
        path: String,
    },
    /// A path that is not UTF-8.
    NotUtf8Path,
    /// Commit these files first.
    Uncommitted {
        /// The files.
        paths: Vec<String>,
    },
    /// A merge waits for its conflicts.
    Merging,
    /// No merge is in progress.
    NotMerging,
    /// A `.gitattributes` setting would resolve a conflict by itself.
    MergeAttribute {
        /// The file.
        path: String,
        /// The attribute and its value.
        attribute: String,
    },
    /// Conflict markers remain.
    MarkersRemain {
        /// The file.
        path: String,
        /// The line.
        line: u32,
    },
    /// Files are still unmerged.
    Unresolved {
        /// The files.
        paths: Vec<String>,
    },
    /// Finish with a choice not made.
    ChoicesMissing {
        /// The files with a choice to make.
        paths: Vec<String>,
    },
    /// The choices made in a file do not fit together.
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
    /// Merged objects fail the check.
    CheckFailed {
        /// The problems.
        problems: Vec<MergeProblemInfo>,
    },
    /// The file changed after it was read.
    Changed {
        /// The file.
        path: String,
    },
    /// The branch changed since the sheet was shown.
    SheetOutOfDate,
    /// A first push needs the second confirmation.
    NewRemoteNotConfirmed,
    /// The remote refused the push; offer a pull.
    PushRejected {
        /// Git's reason.
        reason: String,
    },
    /// Writing failed.
    Write {
        /// Why.
        message: String,
    },
    /// A forbidden git argument: a bug in Leyline.
    Forbidden {
        /// The argument.
        argument: String,
    },
    /// The person cancelled; git and its `ssh` were ended.
    Cancelled,
    /// A git call took longer than its limit and was ended.
    TimedOut {
        /// The limit, in seconds.
        seconds: u64,
    },
    /// Git failed.
    Failed {
        /// Git's words.
        message: String,
    },
    /// A setting was refused, or local state was not saved.
    LocalState {
        /// Why.
        message: String,
    },
    /// The host key token is unknown or used.
    UnknownToken,
    /// The workspace was not read from a folder.
    NotFromFolder,
    /// This git lacks the security fix: nothing is fetched or pulled by
    /// itself (ADR 0029).
    AutoPullOff {
        /// What `git --version` said.
        version: String,
    },
    /// The key is a security key that needs a touch: fetch by hand.
    NeedsTouch,
    /// The remote did not accept the key without the person: fetch by
    /// hand.
    KeyRefused {
        /// The words of `ssh` or the remote.
        message: String,
    },
    /// The remote could not be reached.
    Unreachable {
        /// The words of `ssh`.
        message: String,
    },
}

impl fmt::Display for GitFailure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{self:?}")
    }
}

impl From<GitError> for GitFailure {
    fn from(error: GitError) -> Self {
        match error {
            GitError::BadSetting => GitFailure::BadSetting,
            GitError::Program { message } => GitFailure::Program { message },
            GitError::NotGit => GitFailure::NotGit,
            GitError::TooOld { version } => GitFailure::TooOld { version },
            GitError::NotAtTop => GitFailure::NotAtTop,
            GitError::NotSafe => GitFailure::NotSafe,
            GitError::Submodules => GitFailure::Submodules,
            GitError::ConfigKey { key, file } => GitFailure::ConfigKey { key, file },
            GitError::ConfigRepeated { key, file } => GitFailure::ConfigRepeated { key, file },
            GitError::ConfigValue { key, file } => GitFailure::ConfigValue { key, file },
            GitError::Detached => GitFailure::Detached,
            GitError::NoUpstream { branch } => GitFailure::NoUpstream { branch },
            GitError::HttpsNotYet { url } => GitFailure::HttpsNotYet { url },
            GitError::UnsupportedRemote { url } => GitFailure::UnsupportedRemote { url },
            GitError::PasswordInUrl => GitFailure::PasswordInUrl,
            GitError::NotBound { url } => GitFailure::NotBound { url },
            GitError::NotAPublicKey { path } => GitFailure::NotAPublicKey { path },
            // A host key needs the repository's token; see `GitRepo::run`.
            GitError::HostKey(_) | GitError::HostKeyUnreadable => GitFailure::HostKeyUnreadable,
            GitError::HostKeyChanged { host } => GitFailure::HostKeyChanged { host },
            GitError::NotSsh => GitFailure::NotSsh,
            GitError::NoAuthor => GitFailure::NoAuthor,
            GitError::BadMessage => GitFailure::BadMessage,
            GitError::NotChanged { path } => GitFailure::NotChanged { path },
            GitError::BadPath { path } => GitFailure::BadPath { path },
            GitError::Unseen { path } => GitFailure::Unseen { path },
            GitError::Uncommitted { paths } => GitFailure::Uncommitted { paths },
            GitError::Merging => GitFailure::Merging,
            GitError::NotMerging => GitFailure::NotMerging,
            GitError::MergeAttribute { path, attribute } => {
                GitFailure::MergeAttribute { path, attribute }
            }
            GitError::MarkersRemain { path, line } => GitFailure::MarkersRemain { path, line },
            GitError::Unresolved { paths } => GitFailure::Unresolved { paths },
            GitError::ChoicesMissing { paths, .. } => GitFailure::ChoicesMissing { paths },
            GitError::ChoicesDoNotFit { paths } => GitFailure::ChoicesDoNotFit { paths },
            GitError::EditedElsewhere { paths } => GitFailure::EditedElsewhere { paths },
            GitError::CheckFailed(problems) => GitFailure::CheckFailed {
                problems: problems.into_iter().map(MergeProblemInfo::from).collect(),
            },
            GitError::Changed { path } => GitFailure::Changed { path },
            // A merge plan is a sheet: one made from other conflicts is
            // shown again.
            GitError::SheetOutOfDate | GitError::PlanChanged => GitFailure::SheetOutOfDate,
            GitError::NewRemoteNotConfirmed => GitFailure::NewRemoteNotConfirmed,
            GitError::PushRejected { reason } => GitFailure::PushRejected { reason },
            GitError::Write { message } => GitFailure::Write { message },
            GitError::Forbidden { argument } => GitFailure::Forbidden { argument },
            // `NotUtf8Path`, `Failed` and variants added later.
            GitError::NotUtf8Path => GitFailure::NotUtf8Path,
            GitError::Cancelled => GitFailure::Cancelled,
            GitError::TimedOut { seconds } => GitFailure::TimedOut { seconds },
            GitError::AutoPullOff { version } => GitFailure::AutoPullOff { version },
            GitError::NeedsTouch => GitFailure::NeedsTouch,
            GitError::KeyRefused { message } => GitFailure::KeyRefused { message },
            GitError::Unreachable { message } => GitFailure::Unreachable { message },
            other => GitFailure::Failed {
                message: other.to_string(),
            },
        }
    }
}

// A mapper for `Logins::change_git`, which hands over the error.
#[allow(clippy::needless_pass_by_value)]
fn local_failure(error: LoginsError) -> GitFailure {
    GitFailure::LocalState {
        message: error.to_string(),
    }
}

fn kind(kind: core::ChangeKind) -> GitChangeKind {
    match kind {
        core::ChangeKind::Added => GitChangeKind::Added,
        core::ChangeKind::Deleted => GitChangeKind::Deleted,
        core::ChangeKind::TypeChanged => GitChangeKind::TypeChanged,
        core::ChangeKind::Renamed => GitChangeKind::Renamed,
        core::ChangeKind::Unmerged => GitChangeKind::Unmerged,
        _ => GitChangeKind::Modified,
    }
}

pub(crate) fn change(c: core::GitChange) -> GitChangeInfo {
    GitChangeInfo {
        path: c.path,
        kind: kind(c.kind),
        leyline: c.leyline,
        tracked: c.tracked,
    }
}

fn commit_summary(c: core::GitCommitInfo) -> GitCommitSummary {
    GitCommitSummary {
        id: c.id,
        author: c.author,
        email: c.email,
        date: c.date,
        message: c.message,
    }
}

fn conflict_text(side: core::ConflictSide) -> ConflictText {
    ConflictText {
        text: side.text,
        size: side.size,
    }
}

/// The git repository of one open workspace. Each method runs git; the
/// shell calls it off its main thread, one at a time.
#[derive(uniffi::Object)]
pub struct GitRepo {
    pub(crate) inner: GitWorkspace,
    workspace: Arc<OpenWorkspace>,
    /// Host keys waiting for the person, by token.
    questions: Mutex<BTreeMap<u64, core::HostKeyQuestion>>,
    next_token: Mutex<u64>,
    /// The flag of the fetch, pull or push that runs now, for
    /// [`GitRepo::cancel`].
    running: Mutex<Option<core::GitCancel>>,
}

// UniFFI passes owned values across the boundary, so arguments are owned.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl OpenWorkspace {
    /// Opens the git repository of this workspace with the person's
    /// programs: runs `git --version` and the checks of every operation.
    /// Worker-only.
    ///
    /// # Errors
    ///
    /// See [`GitFailure`]: a program that cannot run, an old git, or a
    /// repository Leyline does not work on (with the reason).
    pub fn open_git(self: Arc<Self>, paths: GitPaths) -> Result<Arc<GitRepo>, GitFailure> {
        let folder = self.folder.as_ref().ok_or(GitFailure::NotFromFolder)?;
        let inner = GitWorkspace::open(&(&paths).into(), self.view.workspace(), folder)?;
        Ok(GitRepo::new(inner, self))
    }

    /// Opens the git repository as [`OpenWorkspace::open_git`] does, and
    /// lets it reach an HTTPS remote with the token that the keychain
    /// keeps for the remote's host (ADR 0033, section 10). `askpass` is the
    /// absolute path of `leyline-askpass` inside the app, `socket_folder`
    /// an absolute folder of this user's own for its private socket (the
    /// temporary folder), and `keychain` the one that holds the tokens
    /// ([`crate::git_token::git_token_set`]). The token goes to git only
    /// for that host and is never returned. Worker-only.
    ///
    /// # Errors
    ///
    /// As [`OpenWorkspace::open_git`], and `BadSetting` for a path that is
    /// not absolute.
    pub fn open_git_https(
        self: Arc<Self>,
        paths: GitPaths,
        askpass: String,
        socket_folder: String,
        keychain: Arc<dyn crate::logins::KeychainStore>,
    ) -> Result<Arc<GitRepo>, GitFailure> {
        let folder = self.folder.as_ref().ok_or(GitFailure::NotFromFolder)?;
        let access = core::HttpsAccess::new(
            PathBuf::from(askpass),
            PathBuf::from(socket_folder),
            crate::git_token::keeper(keychain),
        )?;
        let inner =
            GitWorkspace::open(&(&paths).into(), self.view.workspace(), folder)?.with_https(access);
        Ok(GitRepo::new(inner, self))
    }
}

impl GitRepo {
    fn new(inner: GitWorkspace, workspace: Arc<OpenWorkspace>) -> Arc<GitRepo> {
        Arc::new(GitRepo {
            inner,
            workspace,
            questions: Mutex::new(BTreeMap::new()),
            next_token: Mutex::new(1),
            running: Mutex::new(None),
        })
    }

    /// The core's error, with a host key kept under a new token.
    pub(crate) fn failure(&self, error: GitError) -> GitFailure {
        let GitError::HostKey(question) = error else {
            return error.into();
        };
        let token = {
            let mut next = self
                .next_token
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            let token = *next;
            *next += 1;
            token
        };
        let prompt = HostKeyPrompt {
            token,
            host: question.host.clone(),
            port: question.port,
            key_type: question.key_type.clone(),
            fingerprint: question.fingerprint.clone(),
            previous: question.previous.clone(),
        };
        self.questions
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .insert(token, *question);
        GitFailure::HostKey { prompt }
    }

    pub(crate) fn reread(&self) -> Result<Arc<OpenWorkspace>, GitFailure> {
        let folder = self
            .workspace
            .folder
            .as_ref()
            .ok_or(GitFailure::NotFromFolder)?;
        let workspace = core::Workspace::read(folder.as_ref(), &self.workspace.limits);
        Ok(self.workspace.reread(folder, workspace))
    }

    /// A new flag for a fetch, pull or push that starts now, kept so that
    /// [`GitRepo::cancel`] reaches it.
    fn start(&self) -> core::GitCancel {
        let cancel = core::GitCancel::new();
        *self
            .running
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(cancel.clone());
        cancel
    }

    pub(crate) fn limits(&self) -> &Limits {
        &self.workspace.limits
    }
}

#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl GitRepo {
    /// The git version read when the repository was opened.
    #[must_use]
    pub fn version(&self) -> GitProgramInfo {
        program_info(self.inner.version())
    }

    /// Changed files and the commits not pulled and not pushed, as of the
    /// last fetch.
    ///
    /// # Errors
    ///
    /// See [`GitFailure`].
    pub fn status(&self) -> Result<GitStatusInfo, GitFailure> {
        let s = self.inner.status().map_err(|e| self.failure(e))?;
        Ok(GitStatusInfo {
            branch: s.branch,
            remote: s.remote,
            remote_branch: s.remote_branch,
            head: s.head,
            changes: s.changes.into_iter().map(change).collect(),
            not_pulled: s.not_pulled.into_iter().map(commit_summary).collect(),
            not_pulled_count: s.not_pulled_count,
            not_pushed: s.not_pushed.into_iter().map(commit_summary).collect(),
            not_pushed_count: s.not_pushed_count,
            merging: s.merging,
        })
    }

    /// Commits exactly `paths` with the person's `message`, as the author
    /// in local state. Local only.
    ///
    /// # Errors
    ///
    /// See [`GitFailure`]; nothing is committed then.
    pub fn commit(
        &self,
        paths: Vec<String>,
        message: String,
        logins: Arc<Logins>,
    ) -> Result<CommitDone, GitFailure> {
        let local = logins.git_local();
        let commit = self
            .inner
            .commit(
                &core::GitCommitRequest {
                    paths: &paths,
                    message: &message,
                },
                &local,
            )
            .map_err(|e| self.failure(e))?;
        Ok(CommitDone {
            commit,
            workspace: self.reread()?,
        })
    }

    /// Commits exactly the changed files among `paths`, the paths a save
    /// wrote ([`crate::saved::SavedChangeInfo::paths`]), with Leyline's
    /// one-line `message` in the interface language, as the author in local
    /// state (ADR 0029). Local only; needs no remote. `None` when no path
    /// differs from the last commit.
    ///
    /// # Errors
    ///
    /// `NoAuthor` until the person gave one: the save waits. `Merging`,
    /// `BadMessage`, `BadPath` and the refusals of every operation;
    /// nothing is committed then.
    pub fn commit_save(
        &self,
        paths: Vec<String>,
        message: String,
        logins: Arc<Logins>,
    ) -> Result<Option<SaveCommitDone>, GitFailure> {
        let local = logins.git_local();
        let done = self
            .inner
            .commit_save(
                &core::SaveCommit {
                    paths: &paths,
                    message: &message,
                },
                &local,
            )
            .map_err(|e| self.failure(e))?;
        Ok(match done {
            core::SaveCommitted::Commit { id, paths } => Some(SaveCommitDone { commit: id, paths }),
            _ => None,
        })
    }

    /// Fetches the upstream branch by itself (ADR 0029, section 2): never
    /// asks the person anything, and changes no file, the index or the
    /// branch, so the shell runs it apart from its writes. `seconds`
    /// limits each git call. Then the shell calls
    /// [`GitRepo::fast_forward_if_clean`] where its writes run.
    ///
    /// # Errors
    ///
    /// `AutoPullOff`, `NeedsTouch`, `NotBound`, `HostKey`, `KeyRefused`,
    /// `Unreachable` and others: the status says what to do.
    pub fn fetch_by_itself(&self, logins: Arc<Logins>, seconds: u32) -> Result<(), GitFailure> {
        let cancel =
            core::GitCancel::with_limit(std::time::Duration::from_secs(u64::from(seconds.max(1))));
        *self
            .running
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(cancel.clone());
        let result = self.inner.fetch_by_itself(&logins.git_local(), &cancel);
        // A later Cancel must not reach a call that ended.
        let mut running = self
            .running
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if running.as_ref().is_some_and(|r| r.same(&cancel)) {
            *running = None;
        }
        drop(running);
        result.map_err(|e| self.failure(e))
    }

    /// Moves forward to the upstream branch as the last fetch left it,
    /// when that cannot surprise anyone: never merges, never reaches the
    /// remote, and runs where the shell's writes run, so no save lands
    /// between the check of the files and the merge.
    ///
    /// # Errors
    ///
    /// `AutoPullOff`, `Merging` and others.
    pub fn fast_forward_if_clean(&self) -> Result<SyncDone, GitFailure> {
        let result = self
            .inner
            .fast_forward_if_clean()
            .map_err(|e| self.failure(e))?;
        let (outcome, moved) = match result {
            core::SyncResult::FastForward { head } => (SyncOutcome::FastForward { head }, true),
            core::SyncResult::Diverged => (SyncOutcome::Diverged, false),
            core::SyncResult::Waiting { paths } => (SyncOutcome::Waiting { paths }, false),
            _ => (SyncOutcome::NothingNew, false),
        };
        Ok(SyncDone {
            outcome,
            workspace: if moved { Some(self.reread()?) } else { None },
        })
    }

    /// Fetches the remote, with the key bound to it.
    ///
    /// # Errors
    ///
    /// See [`GitFailure`]; `HostKey` asks the person first.
    pub fn fetch(&self, logins: Arc<Logins>) -> Result<(), GitFailure> {
        self.inner
            .fetch(&logins.git_local(), &self.start())
            .map_err(|e| self.failure(e))
    }

    /// What the push sheet shows. Reads only the repository and local
    /// state.
    ///
    /// # Errors
    ///
    /// See [`GitFailure`].
    pub fn push_info(&self, logins: Arc<Logins>) -> Result<PushSheet, GitFailure> {
        let i = self
            .inner
            .push_info(&logins.git_local())
            .map_err(|e| self.failure(e))?;
        Ok(PushSheet {
            remote: i.remote,
            url: i.url,
            shown_url: i.shown_url,
            host: i.host,
            port: i.port,
            remote_branch: i.remote_branch,
            head: i.head,
            commits: i.commits.into_iter().map(commit_summary).collect(),
            commit_count: i.commit_count,
            files: i.files.into_iter().map(change).collect(),
            pushed_before: i.pushed_before,
            audience: i.audience,
            key_fingerprint: i.key_fingerprint,
        })
    }

    /// Pushes exactly what the sheet showed, after the person's click, and
    /// records the push in local state.
    ///
    /// # Errors
    ///
    /// `SheetOutOfDate` if anything changed since the sheet; `PushRejected`
    /// when the remote refused (offer a pull); `HostKey` asks the person.
    pub fn push(&self, approval: PushApprovalValue, logins: Arc<Logins>) -> Result<(), GitFailure> {
        let approval = core::PushApproval {
            url: approval.url,
            remote_branch: approval.remote_branch,
            head: approval.head,
            new_remote_confirmed: approval.new_remote_confirmed,
        };
        self.inner
            .push(&approval, &logins.git_local(), &self.start())
            .map_err(|e| self.failure(e))?;
        logins.change_git(
            |git| {
                git.record_push(&approval.url);
                Ok(())
            },
            local_failure,
        )
    }

    /// Pulls: fetch, then a fast-forward or a merge. Unsaved text and
    /// drafts stay where they are.
    ///
    /// # Errors
    ///
    /// `Uncommitted` lists files to commit first; `HostKey` asks the
    /// person.
    pub fn pull(&self, logins: Arc<Logins>) -> Result<PullDone, GitFailure> {
        let result = self
            .inner
            .pull(&logins.git_local(), &self.start())
            .map_err(|e| self.failure(e))?;
        let outcome = match result {
            core::PullResult::FastForward { head } => PullOutcome::FastForward { head },
            core::PullResult::Merged { head } => PullOutcome::Merged { head },
            core::PullResult::Conflicts(paths) => PullOutcome::Conflicts { paths },
            _ => PullOutcome::NothingNew,
        };
        Ok(PullDone {
            outcome,
            workspace: self.reread()?,
        })
    }

    /// The unmerged files with their three versions and the working file.
    ///
    /// # Errors
    ///
    /// `NotMerging` outside a merge.
    pub fn conflicts(&self) -> Result<Vec<ConflictFileInfo>, GitFailure> {
        let files = self
            .inner
            .conflicts(self.limits())
            .map_err(|e| self.failure(e))?;
        Ok(files
            .into_iter()
            .map(|f| ConflictFileInfo {
                path: f.path,
                leyline: f.leyline,
                base: f.base.map(conflict_text),
                ours: f.ours.map(conflict_text),
                theirs: f.theirs.map(conflict_text),
                working: f.working.map(conflict_text),
                working_version: f.working_version.map(|v| v.to_string()),
            })
            .collect())
    }

    /// Saves the person's resolution of `path`: `text`, or `None` to remove
    /// the file. `working_version` is [`ConflictFileInfo::working_version`].
    ///
    /// # Errors
    ///
    /// `MarkersRemain`, `Changed`, `NotChanged` and others; nothing is
    /// written then.
    pub fn save_resolution(
        &self,
        path: String,
        working_version: Option<String>,
        text: Option<String>,
    ) -> Result<(), GitFailure> {
        let base = match working_version {
            Some(v) => Some(Version::parse(&v).ok_or(GitFailure::Changed { path: path.clone() })?),
            None => None,
        };
        let resolution = match &text {
            Some(text) => core::Resolution::Text(text),
            None => core::Resolution::Delete,
        };
        self.inner
            .save_resolution(&path, base, resolution, self.limits())
            .map_err(|e| self.failure(e))
    }

    /// Commits the merge when every file is resolved and every merged
    /// object passes the check.
    ///
    /// # Errors
    ///
    /// `Unresolved`, `MarkersRemain`, `CheckFailed` and others.
    pub fn finish_merge(&self, logins: Arc<Logins>) -> Result<CommitDone, GitFailure> {
        let commit = self
            .inner
            .finish_merge(&logins.git_local(), self.limits())
            .map_err(|e| self.failure(e))?;
        Ok(CommitDone {
            commit,
            workspace: self.reread()?,
        })
    }

    /// Aborts the merge, after the shell's confirmation that resolved text
    /// is lost and no commit is.
    ///
    /// # Errors
    ///
    /// `NotMerging` outside a merge.
    pub fn abort_merge(&self) -> Result<Arc<OpenWorkspace>, GitFailure> {
        self.inner.abort_merge().map_err(|e| self.failure(e))?;
        self.reread()
    }

    /// Stops the fetch, pull or push that runs now, from any thread: git
    /// and its `ssh` are ended, and the operation fails with `Cancelled`.
    /// A pull whose fetch is done stops before its merge; a merge that
    /// started is never ended, so the repository is never left halfway.
    pub fn cancel(&self) {
        if let Some(cancel) = self
            .running
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .as_ref()
        {
            cancel.cancel();
        }
    }

    /// Sets the time limit of each git call; the default is ten minutes.
    pub fn set_timeout_seconds(&self, seconds: u32) {
        self.inner
            .set_timeout(std::time::Duration::from_secs(u64::from(seconds.max(1))));
    }

    /// Keeps the host key the person confirmed, for a host Leyline did not
    /// know. Each token is used once.
    ///
    /// # Errors
    ///
    /// `UnknownToken`; `HostKeyChanged` for a changed key, which is never
    /// replaced; or the file could not be written.
    pub fn confirm_host_key(&self, token: u64) -> Result<(), GitFailure> {
        let question = self
            .questions
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .remove(&token)
            .ok_or(GitFailure::UnknownToken)?;
        if question.changed() {
            return Err(GitFailure::HostKeyChanged {
                host: question.host,
            });
        }
        self.inner
            .confirm_host_key(&question)
            .map_err(GitFailure::from)
    }

    /// Suggestions for a broken link to `missing` in the note at `note`:
    /// the note git recorded it was renamed to first, then notes with the
    /// same file name.
    #[must_use]
    pub fn note_suggestions(&self, note: String, missing: String) -> Vec<String> {
        self.workspace
            .view
            .workspace()
            .note_suggestions(&note, &missing, Some(&self.inner))
    }
}

#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl Logins {
    /// The git settings of this workspace on this computer.
    #[must_use]
    pub fn git_settings(&self) -> GitLocalInfo {
        let git = self.git_local();
        GitLocalInfo {
            author_name: git.author.as_ref().map(|a| a.name.clone()),
            author_email: git.author.as_ref().map(|a| a.email.clone()),
            remotes: git
                .remotes
                .iter()
                .map(|(url, r)| GitRemoteInfo {
                    url: url.clone(),
                    key_file: r.key_file.clone(),
                    audience: r.audience.clone(),
                    pushed: r.pushed,
                })
                .collect(),
        }
    }

    /// Sets the author of commits, entered or confirmed by the person;
    /// saved at once. Worker-only.
    ///
    /// # Errors
    ///
    /// `LocalState` if it is not valid or not saved.
    pub fn set_git_author(&self, name: String, email: String) -> Result<(), GitFailure> {
        self.change_git(
            |git| {
                git.set_author(core::GitAuthor { name, email })
                    .map_err(|p| GitFailure::LocalState {
                        message: p.to_string(),
                    })
            },
            local_failure,
        )
    }

    /// Binds the remote at `url` to the public key file the person chose.
    /// Worker-only.
    ///
    /// # Errors
    ///
    /// `NotAPublicKey` if the file is not one, `LocalState` otherwise.
    pub fn bind_git_key(&self, url: String, key_file: String) -> Result<(), GitFailure> {
        // The path is checked first, so only a `.pub` file is opened; it
        // must be a public key now. Only its path is kept.
        core::GitLocal::default()
            .bind_key(&url, &key_file)
            .map_err(|p| GitFailure::LocalState {
                message: p.to_string(),
            })?;
        public_key_check(&key_file)?;
        self.change_git(
            |git| {
                git.bind_key(&url, &key_file)
                    .map_err(|p| GitFailure::LocalState {
                        message: p.to_string(),
                    })
            },
            local_failure,
        )
    }

    /// Removes the key binding of `url`. Worker-only.
    ///
    /// # Errors
    ///
    /// `LocalState` if it was not saved.
    pub fn unbind_git_key(&self, url: String) -> Result<(), GitFailure> {
        self.change_git(
            |git| {
                git.unbind_key(&url);
                Ok(())
            },
            local_failure,
        )
    }

    /// Sets or clears the person's description of who reads `url`.
    /// Worker-only.
    ///
    /// # Errors
    ///
    /// `LocalState` if it is not valid or not saved.
    pub fn set_git_audience(&self, url: String, text: Option<String>) -> Result<(), GitFailure> {
        self.change_git(
            |git| {
                git.set_audience(&url, text.as_deref())
                    .map_err(|p| GitFailure::LocalState {
                        message: p.to_string(),
                    })
            },
            local_failure,
        )
    }
}

/// The fingerprint of the public key file, or `NotAPublicKey`.
fn public_key_check(path: &str) -> Result<String, GitFailure> {
    core::git_public_key_fingerprint(std::path::Path::new(path)).map_err(GitFailure::from)
}

#[cfg(test)]
mod tests {
    use super::MergeProblemInfo;
    use crate::types::ProblemArgValue;
    use leyline_core::message::{phrase, text};
    use leyline_core::{Code, Diagnostic, MergeProblem};

    /// A merge that fails the check gives the shell the same text ids and
    /// arguments as the check report, so the shell can translate them.
    #[test]
    fn merge_problems_cross_with_their_text_ids() {
        let problem = Diagnostic::new(
            Code::MissingReference,
            text::missing_reference("parent", "11111111-1111-4111-8111-111111111111"),
            text::missing_reference_fix(phrase::resource()),
        )
        .in_file("spaces/lab/resources/router01.yml");
        let info = MergeProblemInfo::from(MergeProblem::from_diagnostic(&problem));
        assert_eq!(info.path, "spaces/lab/resources/router01.yml");
        assert_eq!(info.message, problem.message);
        assert_eq!(info.text.id, "missing_reference");
        assert_eq!(info.fix.id, "missing_reference_fix");
        let field = info
            .text
            .args
            .iter()
            .find(|a| a.name == "field")
            .expect("field");
        assert_eq!(
            field.value,
            ProblemArgValue::Value {
                value: "parent".to_owned()
            }
        );
        assert!(matches!(
            info.fix.args.first().map(|a| &a.value),
            Some(ProblemArgValue::Phrase { phrase }) if phrase.id == "phrase_resource"
        ));
    }
}
