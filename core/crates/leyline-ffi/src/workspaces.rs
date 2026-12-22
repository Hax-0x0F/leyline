//! Making, cloning, renaming and forgetting workspaces (ADR 0030), shaped
//! for the shell.
//!
//! Every call that runs git runs the person's chosen git, so the shell
//! calls it off its main thread, after a person's click. The core does the
//! work ([`leyline_core::NewRepository`], [`leyline_core::GitWorkspace::set_remote`]);
//! this module copies its answers into plain records.

use std::collections::BTreeMap;
use std::sync::{Arc, Mutex};

use leyline_core as core;
use leyline_core::{GitError, Version};

use crate::OpenWorkspace;
use crate::git::{GitFailure, GitPaths, GitRepo, HostKeyPrompt};
use crate::logins::{KeychainError, KeychainStore, LoginsError};
use crate::objects::ObjectWriteError;
use crate::single_file::{OpenFile, PendingChange};
use crate::types::{WorkspaceLimits, WriteRefusal};

/// What the check of a clone's tree found.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum CloneProblemKind {
    /// A symbolic link.
    SymbolicLink,
    /// A submodule entry.
    Submodule,
    /// A `.gitmodules` file.
    SubmoduleFile,
    /// A part of the path named `.git`.
    GitName,
    /// Neither a file nor a folder.
    NotAFile,
    /// A name a `.leyline` file may not have.
    UnsafeName,
    /// A path that is too long.
    PathTooLong,
    /// Two names that differ only in case or Unicode form.
    SameName,
    /// A tracked file that differs from the commit right after the
    /// checkout: two names the disk took for one file.
    ChangedOnDisk,
    /// A file over the size limit.
    TooLarge,
    /// More files than the limit.
    TooManyFiles,
    /// Files over the limit in all.
    TooLargeInAll,
    /// No `leyline.yml` at the top.
    NoWorkspaceFile,
    /// A `leyline.yml` that is not a workspace file.
    NotAWorkspace,
}

/// Why a repository was not made, a clone not checked out, or a remote not
/// set.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Error)]
pub enum NewRepoFailure {
    /// A git failure as every git operation has them; `HostKey` asks the
    /// person, then the same call runs again.
    Git {
        /// The failure.
        failure: GitFailure,
    },
    /// The folder is a git repository already.
    AlreadyRepository,
    /// The folder is not empty, or the name is taken or not one a new
    /// folder may have.
    NotEmpty {
        /// The name that is there.
        name: String,
    },
    /// The remote has no branch to clone.
    EmptyRemote,
    /// The remote did not name a default branch that Leyline uses.
    NoDefaultBranch,
    /// A remote or upstream is set already; Leyline never changes one.
    RemoteExists {
        /// The key in `.git/config`.
        key: String,
    },
    /// The clone's tree failed a check; nothing was checked out.
    Refused {
        /// What was found.
        problem: CloneProblemKind,
        /// Where; empty for the tree as a whole.
        path: String,
        /// For two similar names, the other one.
        other: Option<String>,
    },
    /// The SSH URL holds a password, which SSH never takes from a URL.
    PasswordInUrl,
}

impl std::fmt::Display for NewRepoFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            NewRepoFailure::Git { failure } => write!(f, "{failure}"),
            NewRepoFailure::AlreadyRepository => f.write_str("the folder is a git repository"),
            NewRepoFailure::NotEmpty { name } => write!(f, "the folder is not empty: {name}"),
            NewRepoFailure::EmptyRemote => f.write_str("the remote has no branch"),
            NewRepoFailure::NoDefaultBranch => f.write_str("the remote names no default branch"),
            NewRepoFailure::RemoteExists { key } => write!(f, "{key} is set already"),
            NewRepoFailure::Refused { problem, path, .. } => {
                write!(f, "the clone was refused: {problem:?} at {path}")
            }
            NewRepoFailure::PasswordInUrl => f.write_str("the URL holds a password"),
        }
    }
}

impl std::error::Error for NewRepoFailure {}

fn problem(problem: core::CloneProblem) -> CloneProblemKind {
    use core::CloneProblem as P;
    match problem {
        P::SymbolicLink => CloneProblemKind::SymbolicLink,
        P::Submodule => CloneProblemKind::Submodule,
        P::SubmoduleFile => CloneProblemKind::SubmoduleFile,
        P::GitName => CloneProblemKind::GitName,
        P::UnsafeName => CloneProblemKind::UnsafeName,
        P::PathTooLong => CloneProblemKind::PathTooLong,
        P::SameName => CloneProblemKind::SameName,
        P::ChangedOnDisk => CloneProblemKind::ChangedOnDisk,
        P::TooLarge => CloneProblemKind::TooLarge,
        P::TooManyFiles => CloneProblemKind::TooManyFiles,
        P::TooLargeInAll => CloneProblemKind::TooLargeInAll,
        P::NoWorkspaceFile => CloneProblemKind::NoWorkspaceFile,
        P::NotAWorkspace => CloneProblemKind::NotAWorkspace,
        _ => CloneProblemKind::NotAFile,
    }
}

impl From<GitError> for NewRepoFailure {
    fn from(error: GitError) -> Self {
        match error {
            GitError::AlreadyRepository => NewRepoFailure::AlreadyRepository,
            GitError::NotEmpty { name } => NewRepoFailure::NotEmpty { name },
            GitError::EmptyRemote => NewRepoFailure::EmptyRemote,
            GitError::NoDefaultBranch => NewRepoFailure::NoDefaultBranch,
            GitError::RemoteExists { key } => NewRepoFailure::RemoteExists { key },
            GitError::PasswordInUrl => NewRepoFailure::PasswordInUrl,
            GitError::CloneRefused(refusal) => NewRepoFailure::Refused {
                problem: problem(refusal.problem),
                path: refusal.path,
                other: refusal.other,
            },
            other => NewRepoFailure::Git {
                failure: other.into(),
            },
        }
    }
}

fn program(message: String) -> NewRepoFailure {
    NewRepoFailure::Git {
        failure: GitFailure::Program { message },
    }
}

/// A remote's URL as the sheet shows it before the person confirms it.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct RemoteShown {
    /// The URL without a user name or password.
    pub shown: String,
    /// The host, shown in large type.
    pub host: String,
    /// The port, if the URL names one.
    pub port: Option<u16>,
}

/// What the sheet shows for `url`: the URL without credentials and its
/// host. Runs nothing.
///
/// # Errors
///
/// `Git` with `HttpsNotYet` or `UnsupportedRemote`: only SSH remotes that
/// git reads as Leyline does are reached in this version. `PasswordInUrl`
/// for a password after the user name.
#[uniffi::export]
#[allow(clippy::needless_pass_by_value)]
pub fn git_remote_view(url: String) -> Result<RemoteShown, NewRepoFailure> {
    let view = core::remote_view(url.trim())?;
    Ok(RemoteShown {
        shown: view.shown,
        host: view.host,
        port: view.port,
    })
}

/// Runs `git init` in the workspace folder at `path`, which has no `.git`,
/// with the branch `main` (ADR 0030, sections 2 and 4). The shell then
/// reads the workspace again and commits Leyline's own files as a save.
/// Worker-only.
///
/// # Errors
///
/// `AlreadyRepository`, and `Git` for an unusable program or an old git.
#[uniffi::export]
#[allow(clippy::needless_pass_by_value)]
pub fn git_init_workspace(paths: GitPaths, path: String) -> Result<(), NewRepoFailure> {
    let folder = core::FolderSource::open(std::path::Path::new(&path))
        .map_err(|e| program(e.to_string()))?;
    core::NewRepository::init(&(&paths).into(), &folder)?;
    Ok(())
}

/// What a clone checked out.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ClonedInfo {
    /// The workspace's folder, to open it.
    pub path: String,
    /// The branch.
    pub branch: String,
    /// The commit.
    pub head: String,
}

/// A clone in a new folder (ADR 0030, section 3): made by
/// [`git_clone_start`], filled by [`GitClone::run`]. After any failure but
/// a host key question, the shell moves the folder to the Trash.
#[derive(uniffi::Object)]
pub struct GitClone {
    inner: core::NewRepository,
    questions: Mutex<BTreeMap<u64, core::HostKeyQuestion>>,
    next_token: Mutex<u64>,
    running: Mutex<Option<core::GitCancel>>,
}

/// Makes the folder `name` in `parent`, empty, and runs `git init` in it,
/// for a clone. Worker-only.
///
/// # Errors
///
/// `NotEmpty` if the name is taken or not one a new folder may have, and
/// `Git` for an unusable program or an old git. No folder is left then.
#[uniffi::export]
#[allow(clippy::needless_pass_by_value)]
pub fn git_clone_start(
    paths: GitPaths,
    parent: String,
    name: String,
) -> Result<Arc<GitClone>, NewRepoFailure> {
    Ok(GitClone::new(new_folder(&paths, &parent, &name)?))
}

/// As [`git_clone_start`], for a remote over HTTPS: the clone reaches it
/// with the token that the keychain holds for its host
/// ([`crate::git_token::git_token_set`]), given to git through the askpass
/// program and only for that host, as
/// [`OpenWorkspace::open_git_https`] does. An SSH address still works, with
/// its key. Worker-only.
///
/// # Errors
///
/// As [`git_clone_start`], and `Git` with `BadSetting` for a path that is
/// not absolute. No folder is left then.
#[uniffi::export]
#[allow(clippy::needless_pass_by_value)]
pub fn git_clone_start_https(
    paths: GitPaths,
    parent: String,
    name: String,
    askpass: String,
    socket_folder: String,
    keychain: Arc<dyn KeychainStore>,
) -> Result<Arc<GitClone>, NewRepoFailure> {
    // Checked before the folder is made, so a refusal leaves nothing.
    let access = core::HttpsAccess::new(
        std::path::PathBuf::from(askpass),
        std::path::PathBuf::from(socket_folder),
        crate::git_token::keeper(keychain),
    )?;
    let inner = new_folder(&paths, &parent, &name)?;
    Ok(GitClone::new(inner.with_https(access)))
}

fn new_folder(
    paths: &GitPaths,
    parent: &str,
    name: &str,
) -> Result<core::NewRepository, NewRepoFailure> {
    let folder = core::FolderSource::open(std::path::Path::new(parent))
        .map_err(|e| program(e.to_string()))?;
    Ok(core::NewRepository::init_in_new_folder(
        &paths.into(),
        &folder,
        name,
    )?)
}

impl GitClone {
    fn new(inner: core::NewRepository) -> Arc<GitClone> {
        Arc::new(GitClone {
            inner,
            questions: Mutex::new(BTreeMap::new()),
            next_token: Mutex::new(1),
            running: Mutex::new(None),
        })
    }
}

fn locked<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl GitClone {
    /// The new folder.
    #[must_use]
    pub fn path(&self) -> String {
        self.inner.path().to_string_lossy().into_owned()
    }

    /// Fetches the remote at `url`, checks the tree and checks it out: an
    /// SSH remote with the public key in `key_file`, an HTTPS remote of a
    /// [`git_clone_start_https`] clone with its token (`key_file` is not
    /// read then, and may be `None`). Worker-only. Runs again after a host
    /// key question, from where it stopped. The shell binds an SSH key to
    /// the URL in the workspace's local state once it opens.
    ///
    /// # Errors
    ///
    /// `Refused` with what the check found; `Git` with `HostKey` (ask, then
    /// [`GitClone::confirm_host_key`] and run again), `Cancelled` and
    /// others; `EmptyRemote`, `NoDefaultBranch`.
    pub fn run(
        &self,
        url: String,
        key_file: Option<String>,
        limits: WorkspaceLimits,
    ) -> Result<ClonedInfo, NewRepoFailure> {
        let url = url.trim().to_owned();
        let mut local = core::GitLocal::default();
        // An HTTPS remote has a token and no key.
        if core::TokenHost::of_url(&url).is_none()
            && let Some(key_file) = &key_file
        {
            local
                .bind_key(&url, key_file)
                .map_err(|e| NewRepoFailure::Git {
                    failure: GitFailure::LocalState {
                        message: e.to_string(),
                    },
                })?;
        }
        let cancel = core::GitCancel::new();
        *locked(&self.running) = Some(cancel.clone());
        let limits: core::Limits = (&limits).into();
        let result = self.inner.clone_from(&url, &local, &cancel, &limits);
        *locked(&self.running) = None;
        match result {
            Ok(cloned) => Ok(ClonedInfo {
                path: self.path(),
                branch: cloned.branch,
                head: cloned.head,
            }),
            Err(GitError::HostKey(question)) => {
                let token = {
                    let mut next = locked(&self.next_token);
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
                locked(&self.questions).insert(token, *question);
                Err(NewRepoFailure::Git {
                    failure: GitFailure::HostKey { prompt },
                })
            }
            Err(other) => Err(other.into()),
        }
    }

    /// Keeps the host key the person confirmed for `token`, in Leyline's
    /// known hosts file. A changed key is never kept.
    ///
    /// # Errors
    ///
    /// `Git` with `UnknownToken` or `HostKeyChanged`.
    pub fn confirm_host_key(&self, token: u64) -> Result<(), NewRepoFailure> {
        let question = locked(&self.questions)
            .remove(&token)
            .ok_or(NewRepoFailure::Git {
                failure: GitFailure::UnknownToken,
            })?;
        self.inner.confirm_host_key(&question)?;
        Ok(())
    }

    /// Stops the clone's git call that runs now.
    pub fn cancel(&self) {
        if let Some(cancel) = locked(&self.running).as_ref() {
            cancel.cancel();
        }
    }
}

#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl GitRepo {
    /// The changed and untracked files, also without a remote or a
    /// commit, each marked as Leyline's or not.
    ///
    /// # Errors
    ///
    /// The refusals of every operation that needs no remote.
    pub fn changes(&self) -> Result<Vec<crate::git::GitChangeInfo>, GitFailure> {
        Ok(self
            .inner
            .changes()
            .map_err(GitFailure::from)?
            .into_iter()
            .map(crate::git::change)
            .collect())
    }

    /// Sets the workspace's one remote at `url`, which the person
    /// confirmed, and the branch's upstream (ADR 0030, section 2). Local:
    /// nothing reaches the remote. The first push goes through the push
    /// sheet.
    ///
    /// # Errors
    ///
    /// `RemoteExists` if another remote is set; `Git` with `HttpsNotYet`,
    /// `UnsupportedRemote`, `Merging` and the refusals of every operation.
    pub fn set_remote(&self, url: String) -> Result<(), NewRepoFailure> {
        self.inner.set_remote(url.trim())?;
        Ok(())
    }
}

#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl OpenWorkspace {
    /// The version of `leyline.yml` as read, which a rename names.
    #[must_use]
    pub fn workspace_file_version(&self) -> Option<String> {
        self.view
            .workspace()
            .document("leyline.yml")
            .map(|d| d.version.to_string())
    }

    /// Changes `name` in this folder's `leyline.yml`, which must still be
    /// `base_version`, and reads the workspace again; in a git workspace
    /// the change is committed as a save. The folder keeps its name.
    ///
    /// # Errors
    ///
    /// See [`ObjectWriteError`]: `NotWritable` for a `.leyline` file (use
    /// [`OpenFile::workspace_rename_change`]), `Conflict` if the file
    /// changed, `Invalid` for an empty name.
    pub fn rename_workspace(
        &self,
        name: String,
        base_version: String,
    ) -> Result<Arc<OpenWorkspace>, ObjectWriteError> {
        let Some(folder) = self.folder.as_ref() else {
            return Err(ObjectWriteError::NotWritable {
                refusal: if self.file.is_some() {
                    WriteRefusal::Archive
                } else {
                    WriteRefusal::NotFromFolder
                },
            });
        };
        let base = Version::parse(&base_version).ok_or(ObjectWriteError::BadVersion)?;
        let name = name.trim().to_owned();
        self.view
            .workspace()
            .rename_workspace(folder, &name, base, &self.limits)?;
        let workspace = core::Workspace::read(folder.as_ref(), &self.limits);
        let change = core::SavedChange::new(
            core::SaveAction::Change,
            Some(core::model::Kind::Workspace),
            vec![name],
            ["leyline.yml".to_owned()],
        );
        Ok(self.reread_saved(folder, workspace, change))
    }
}

#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl OpenFile {
    /// Checks a new `name` for the workspace in this file, whose
    /// `leyline.yml` must still be `base_version`. Save it as any change.
    ///
    /// # Errors
    ///
    /// See [`ObjectWriteError`]. Nothing is written.
    pub fn workspace_rename_change(
        &self,
        name: String,
        base_version: String,
    ) -> Result<Arc<PendingChange>, ObjectWriteError> {
        self.writable()
            .map_err(|refusal| ObjectWriteError::NotWritable { refusal })?;
        let base = Version::parse(&base_version).ok_or(ObjectWriteError::BadVersion)?;
        let inner = self
            .lock()
            .workspace_rename_change(name.trim(), base, &self.limits)?;
        Ok(PendingChange::one(inner))
    }
}

/// Removes keychain items: the shell's keychain, for Forget on This
/// Computer (ADR 0030, section 5).
#[uniffi::export(with_foreign)]
pub trait KeychainEraser: Send + Sync {
    /// Removes the item; one that is not there is not an error.
    ///
    /// # Errors
    ///
    /// If the keychain cannot be changed.
    fn delete(&self, service: String, account: String) -> Result<(), KeychainError>;
}

/// Forgets a workspace's local state on this computer: the item of its
/// `location`, and the item of `workspace_id` if it names that location
/// (another copy's is kept). The workspace's files are not touched.
/// Worker-only.
///
/// # Errors
///
/// `LocalState` if the keychain cannot be read or changed.
#[uniffi::export]
#[allow(clippy::needless_pass_by_value)]
pub fn forget_local_state(
    location: String,
    workspace_id: Option<String>,
    keychain: Arc<dyn KeychainStore>,
    eraser: Arc<dyn KeychainEraser>,
) -> Result<(), LoginsError> {
    let failed = |e: KeychainError| LoginsError::LocalState {
        message: e.to_string(),
    };
    let key = core::StoreKey::for_location(&location);
    if let Some(id) = workspace_id {
        let id_key = core::StoreKey::for_workspace_id(&core::model::Id(id));
        let named = keychain
            .load(id_key.service.to_owned(), id_key.account.clone())
            .map_err(failed)?;
        if named.as_deref() == Some(key.account.as_bytes()) {
            eraser
                .delete(id_key.service.to_owned(), id_key.account)
                .map_err(failed)?;
        }
    }
    eraser
        .delete(key.service.to_owned(), key.account)
        .map_err(failed)
}
