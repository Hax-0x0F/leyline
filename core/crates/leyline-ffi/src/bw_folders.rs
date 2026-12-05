//! The `bw` folders that no mapped Vaultwarden account uses, for the
//! settings (ADR 0004: "a folder that is no longer mapped stays until the
//! person removes it"). Listed and removed only when a person asks; never
//! by itself, and `bw` never runs for it.
//!
//! **In use** (`core/docs/local-state.md`, *Vault mappings*):
//! a folder is kept if any Vaultwarden account, under any alias, is mapped
//! in the local state of an open workspace (as its `Logins` holds it) or of
//! a remembered one (as the keychain holds it for that location), and if
//! it is the folder of a vault unlocked now. If any of those states cannot
//! be read, nothing is listed and nothing is removed.

use std::collections::BTreeSet;
use std::path::Path;
use std::sync::Arc;
use std::time::UNIX_EPOCH;

use leyline_core::{VaultwardenAccount, stored_vaultwarden_accounts};
use leyline_vault::bw_folders::{self, BwFolderName, FolderError, FolderProblem};

use crate::logins::{Keychain, KeychainStore, Logins};

/// Why a folder is listed but never removed.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum BwFolderProblem {
    /// It is, or holds, a symbolic link.
    Link,
    /// It is, or holds, something that is neither a folder nor a file.
    NotPlain,
    /// It is, or holds, an item of another user.
    OtherOwner,
    /// It is too deep.
    TooDeep,
    /// Part of it could not be read.
    Unreadable,
}

impl From<FolderProblem> for BwFolderProblem {
    fn from(problem: FolderProblem) -> Self {
        match problem {
            FolderProblem::Link => BwFolderProblem::Link,
            FolderProblem::NotPlain => BwFolderProblem::NotPlain,
            FolderProblem::OtherOwner => BwFolderProblem::OtherOwner,
            FolderProblem::TooDeep => BwFolderProblem::TooDeep,
            FolderProblem::Unreadable => BwFolderProblem::Unreadable,
        }
    }
}

/// One `bw` folder that no mapped account uses.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct BwFolderRow {
    /// Its name for `remove_bw_folders`: an account digest, or `shared`.
    pub name: String,
    /// The earlier folder of every account.
    pub shared: bool,
    /// The size of its files, in bytes.
    pub bytes: u64,
    /// Its latest change, in seconds since 1970, if known.
    pub modified: Option<i64>,
    /// Why it is never removed; `None` when it can be.
    pub problem: Option<BwFolderProblem>,
}

/// What `unused_bw_folders` found.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum BwFolders {
    /// The folders that no mapped account uses; perhaps none.
    Listed {
        /// Account folders by name, then the earlier shared folder.
        folders: Vec<BwFolderRow>,
    },
    /// The local state of an open or remembered workspace could not be
    /// read, so which folders are in use is unknown: every one is kept.
    Unsure,
    /// Leyline's `bw` folder could not be read, or is not a plain folder.
    Unreadable,
}

/// Why one folder was not removed.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum BwRemoveFailure {
    /// Which folders are in use is unknown; nothing was removed.
    Unsure,
    /// Not the name of a `bw` folder of Leyline's.
    NotABwFolder,
    /// A mapped account uses it now.
    InUse,
    /// Its vault is unlocked now.
    Unlocked,
    /// It is no longer there.
    Missing,
    /// Not a plain folder of this user; nothing in it was removed.
    Refused {
        /// Why.
        problem: BwFolderProblem,
    },
    /// Leyline's `bw` folder is not a plain folder.
    RootNotPlain,
    /// A step failed. What was removed before it stays removed.
    Failed,
}

impl From<FolderError> for BwRemoveFailure {
    fn from(error: FolderError) -> Self {
        match error {
            FolderError::RootNotPlain => BwRemoveFailure::RootNotPlain,
            FolderError::NotABwFolder => BwRemoveFailure::NotABwFolder,
            FolderError::InUse => BwRemoveFailure::InUse,
            FolderError::Unlocked => BwRemoveFailure::Unlocked,
            FolderError::Missing => BwRemoveFailure::Missing,
            FolderError::Refused(problem) => BwRemoveFailure::Refused {
                problem: problem.into(),
            },
            FolderError::Io(_) => BwRemoveFailure::Failed,
        }
    }
}

/// One folder that was not removed, and why.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct BwFolderFailed {
    /// The name that was asked for.
    pub name: String,
    /// Why.
    pub failure: BwRemoveFailure,
}

/// What `remove_bw_folders` did.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct BwRemoval {
    /// The folders removed, in the order asked.
    pub removed: Vec<String>,
    /// The folders not removed, in the order asked.
    pub failed: Vec<BwFolderFailed>,
}

/// The folders to keep: in use, and of unlocked vaults. `None` if a state
/// cannot be read.
fn kept(
    keychain: Arc<dyn KeychainStore>,
    open: &[Arc<Logins>],
    remembered: &[String],
) -> Option<(BTreeSet<String>, BTreeSet<String>)> {
    let mut in_use = BTreeSet::new();
    let mut unlocked = BTreeSet::new();
    for logins in open {
        let (used, opened) = logins.kept_bw_folders();
        in_use.extend(used);
        unlocked.extend(opened);
    }
    let store = Keychain(keychain);
    for location in remembered {
        let accounts = stored_vaultwarden_accounts(&store, location).ok()?;
        in_use.extend(accounts.iter().map(VaultwardenAccount::bw_folder));
    }
    Some((in_use, unlocked))
}

/// The `bw` folders in `bw_data` (Leyline's `bw` folder, as `HelperPaths`
/// names it) that no mapped account uses. `open` are the logins of every
/// open workspace; `remembered` the locations of the open and remembered
/// workspaces, as `open_logins` was given them. Reads the keychain and the
/// file system: worker-only.
#[uniffi::export]
// UniFFI passes owned values across the boundary.
#[allow(clippy::needless_pass_by_value)]
pub fn unused_bw_folders(
    bw_data: String,
    keychain: Arc<dyn KeychainStore>,
    open: Vec<Arc<Logins>>,
    remembered: Vec<String>,
) -> BwFolders {
    let Some((in_use, unlocked)) = kept(keychain, &open, &remembered) else {
        return BwFolders::Unsure;
    };
    match bw_folders::unused_bw_folders(Path::new(&bw_data), &in_use, &unlocked) {
        Ok(found) => BwFolders::Listed {
            folders: found
                .into_iter()
                .map(|f| BwFolderRow {
                    shared: f.name == BwFolderName::Shared,
                    name: f.name.as_str().to_owned(),
                    bytes: f.bytes,
                    modified: f
                        .modified
                        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                        .and_then(|d| i64::try_from(d.as_secs()).ok()),
                    problem: f.problem.map(Into::into),
                })
                .collect(),
        },
        Err(_) => BwFolders::Unreadable,
    }
}

/// Removes the `bw` folders `names` on a person's request, after checking
/// again which are in use, as `unused_bw_folders` does. Each is removed or
/// refused on its own. Worker-only.
#[uniffi::export]
// UniFFI passes owned values across the boundary.
#[allow(clippy::needless_pass_by_value)]
pub fn remove_bw_folders(
    bw_data: String,
    keychain: Arc<dyn KeychainStore>,
    open: Vec<Arc<Logins>>,
    remembered: Vec<String>,
    names: Vec<String>,
) -> BwRemoval {
    let Some((in_use, unlocked)) = kept(keychain, &open, &remembered) else {
        return BwRemoval {
            removed: Vec::new(),
            failed: names
                .into_iter()
                .map(|name| BwFolderFailed {
                    name,
                    failure: BwRemoveFailure::Unsure,
                })
                .collect(),
        };
    };
    let mut removal = BwRemoval {
        removed: Vec::new(),
        failed: Vec::new(),
    };
    for name in names {
        match bw_folders::remove_bw_folder(Path::new(&bw_data), &name, &in_use, &unlocked) {
            Ok(()) => removal.removed.push(name),
            Err(e) => removal.failed.push(BwFolderFailed {
                name,
                failure: e.into(),
            }),
        }
    }
    removal
}
