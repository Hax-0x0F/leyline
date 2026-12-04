//! What this computer remembers about emergency access (ADR 0004).
//!
//! **The mark only adds limits.** Reading a workspace adds every entry
//! marked `emergency` and the accounts its login uses to local state, and
//! saves it before anything can choose a login. If shared data later drops
//! the mark, renames the entry or moves its login, the limits stay until a
//! person confirms the removal; even then, auto does not use the account
//! until a person chooses it again.
//!
//! The choice of logins needs an [`Observed`], which only
//! [`open_for_logins`] and [`EmergencyMemory::observe`] make, so no caller
//! can choose a login from a workspace whose marks were not remembered.

use std::collections::BTreeSet;
use std::fmt;

use crate::binding::{Credential, VaultItem, WorkspacePlace};
use crate::local::{
    AccessKey, EmergencyAccount, KeySlot, Loaded, LocalState, LocalStateError, LocalStateStore,
    SlotForResource, StoredVersion, load_local_state, save_local_state,
};
use crate::logins::recognised;
use crate::model::{Id, KeyRef, Kind, Login, LoginMethod, SecretRef};
use crate::resolve::{LookupError, Resolved, ResolvedResource};
use crate::workspace::Workspace;

/// Proof that the emergency marks of one load of a workspace were added to
/// local state and saved. It cannot be made any other way.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Observed {
    place: WorkspacePlace,
    generation: u64,
}

impl Observed {
    /// The workspace and location it was made for.
    #[must_use]
    pub fn place(&self) -> &WorkspacePlace {
        &self.place
    }

    /// The generation of the load: a counter that each reload increases.
    #[must_use]
    pub fn generation(&self) -> u64 {
        self.generation
    }

    pub(crate) fn covers(&self, place: &WorkspacePlace) -> bool {
        self.place == *place
    }

    #[cfg(test)]
    pub(crate) fn for_tests(place: WorkspacePlace, generation: u64) -> Observed {
        Observed { place, generation }
    }
}

/// A use of emergency access that worked, for the local log. It holds no
/// secret. The shell reminds the person that their rules may require
/// changing the password after use.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct EmergencyUse {
    /// The access entry.
    pub access: AccessKey,
    /// The account.
    pub account: String,
    /// Where the connection went.
    pub address: String,
    /// The port it went to.
    pub port: u16,
    /// The method.
    pub method: LoginMethod,
}

/// Why local state could not be opened for choosing logins. Nothing may
/// then be chosen automatically.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum OpenError {
    /// The workspace has no readable id, or another one than the place.
    OtherWorkspace,
    /// The stored state cannot be used ([`Loaded::Unreadable`]).
    Unreadable(LocalStateError),
    /// The marks could not be saved, so they are not relied on.
    NotSaved(LocalStateError),
}

impl fmt::Display for OpenError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            OpenError::OtherWorkspace => {
                f.write_str("the workspace is not the one this local state belongs to")
            }
            OpenError::Unreadable(e) => write!(f, "local state cannot be read: {e}"),
            OpenError::NotSaved(e) => write!(f, "emergency marks could not be saved: {e}"),
        }
    }
}

impl std::error::Error for OpenError {}

/// Local state opened for choosing logins.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Opened {
    /// The state, with the workspace's marks added.
    pub local: LocalState,
    /// What is stored now, for the next save.
    pub version: StoredVersion,
    /// The proof the choice of logins needs.
    pub observed: Observed,
    /// The place the state was carried over from, when the workspace's id
    /// or mode changed or it moved: every binding was dropped, and the
    /// shell tells the person why each use asks again.
    pub carried_from: Option<WorkspacePlace>,
}

/// Loads the local state of `place`, adds the emergency marks of
/// `workspace`, and saves it, before any login can be chosen. Call it after
/// each load or reload of a workspace, with a `generation` that a reload
/// increases.
///
/// # Errors
///
/// See [`OpenError`].
pub fn open_for_logins(
    store: &mut dyn LocalStateStore,
    workspace: &Workspace,
    place: &WorkspacePlace,
    generation: u64,
) -> Result<Opened, OpenError> {
    let (mut local, version, carried_from) = match load_local_state(store, place) {
        Loaded::Ready { state, version } => (*state, version, None),
        // Saved at once, so the limits it carries are kept here from now on.
        Loaded::CarriedOver {
            state,
            from,
            version,
        } => {
            let version = save_local_state(store, &state, version).map_err(OpenError::NotSaved)?;
            (*state, version, Some(from))
        }
        Loaded::Unreadable(e) => return Err(OpenError::Unreadable(e)),
    };
    let (observed, version) =
        EmergencyMemory::observe(workspace, generation, &mut local, store, version)?;
    Ok(Opened {
        local,
        version,
        observed,
        carried_from,
    })
}

/// Remembering marks, and removing them only when a person confirms.
#[derive(Debug)]
pub struct EmergencyMemory;

impl EmergencyMemory {
    /// Adds every marked entry of `workspace`, and the accounts their logins
    /// use, to `local`, and saves it if it changed. Nothing is removed.
    ///
    /// # Errors
    ///
    /// [`OpenError::OtherWorkspace`], or [`OpenError::NotSaved`].
    pub fn observe(
        workspace: &Workspace,
        generation: u64,
        local: &mut LocalState,
        store: &mut dyn LocalStateStore,
        version: StoredVersion,
    ) -> Result<(Observed, StoredVersion), OpenError> {
        match workspace.identity() {
            Some((id, _)) if *id == local.workspace.id => {}
            _ => return Err(OpenError::OtherWorkspace),
        }
        let before = local.emergency.clone();
        for resource in resources(workspace) {
            for access in resource.access.iter().filter(|a| a.emergency) {
                local.emergency.entries.insert(AccessKey {
                    resource: resource.id.clone(),
                    access: access.id.clone(),
                });
                if let Resolved::Set { value, .. } = &access.login {
                    let accounts = accounts_of(value, &resource.id, local);
                    local.emergency.accounts.extend(accounts);
                }
            }
        }
        let version = if local.emergency == before {
            version
        } else {
            save_local_state(store, local, version).map_err(OpenError::NotSaved)?
        };
        let observed = Observed {
            place: local.workspace.clone(),
            generation,
        };
        Ok((observed, version))
    }

    /// Entries that this computer remembers as emergency access, and that
    /// `workspace` no longer marks, or no longer has. A person confirms each
    /// before its limits go. An entry whose resource cannot be read is not
    /// listed: its limits stay.
    #[must_use]
    pub fn pending_removals(workspace: &Workspace, local: &LocalState) -> Vec<AccessKey> {
        local
            .emergency
            .entries
            .iter()
            .filter(|entry| match workspace.resolve_resource(&entry.resource) {
                Ok(resource) => !resource
                    .access
                    .iter()
                    .any(|a| a.id == entry.access && a.emergency),
                Err(LookupError::NotFound { .. }) => true,
                Err(_) => false,
            })
            .cloned()
            .collect()
    }

    /// A person confirmed that `entry` is no longer emergency access. Its
    /// mark goes, and every remembered account on its resource that no
    /// entry still marks waits until a person chooses it again. Returns
    /// whether anything changed; an entry that is still marked, or not
    /// pending, is left as it is. The caller saves local state.
    pub fn confirm_removed(
        workspace: &Workspace,
        local: &mut LocalState,
        entry: &AccessKey,
    ) -> bool {
        if !EmergencyMemory::pending_removals(workspace, local).contains(entry) {
            return false;
        }
        local.emergency.entries.remove(entry);
        let still_marked: BTreeSet<EmergencyAccount> =
            match workspace.resolve_resource(&entry.resource) {
                Ok(resource) => resource
                    .access
                    .iter()
                    .filter(|a| a.emergency)
                    .filter_map(|a| a.login.value())
                    .flat_map(|login| accounts_of(login, &resource.id, local))
                    .collect(),
                Err(_) => BTreeSet::new(),
            };
        let released: Vec<EmergencyAccount> = local
            .emergency
            .accounts
            .iter()
            .filter(|a| a.resource == entry.resource && !still_marked.contains(a))
            .cloned()
            .collect();
        for account in released {
            local.emergency.accounts.remove(&account);
            local.emergency.needs_rechoice.insert(account);
        }
        true
    }
}

/// Every resource of the workspace that resolves.
pub(crate) fn resources(workspace: &Workspace) -> Vec<ResolvedResource> {
    let mut ids: Vec<Id> = workspace
        .documents()
        .iter()
        .filter_map(|d| d.object_file())
        .filter(|f| f.kind == Some(Kind::Resource))
        .filter_map(|f| f.id().map(|id| Id(id.to_owned())))
        .collect();
    ids.sort();
    ids.dedup();
    ids.iter()
        .filter_map(|id| workspace.resolve_resource(id).ok())
        .collect()
}

/// The accounts that personal login slot `slot` gives on `resource`, as it
/// is used there: by user name and each credential, and by slot.
pub(crate) fn slot_accounts(
    slot: &str,
    mapped: &SlotForResource<'_>,
    resource: &Id,
) -> Vec<EmergencyAccount> {
    let account = |credential: Option<Credential>| EmergencyAccount {
        resource: resource.clone(),
        user: mapped.user.to_owned(),
        credential,
        slot: Some(slot.to_owned()),
    };
    if mapped.methods.is_empty() {
        return vec![account(None)];
    }
    mapped
        .methods
        .iter()
        .map(|mapping| account(Some(recognised(mapping))))
        .collect()
}

/// The accounts a login of an emergency entry uses on `resource`: by user
/// name and credential, and for a personal login also by slot (decided on
/// 2026-12-02: both are kept, and either keeps the limits).
fn accounts_of(login: &Login, resource: &Id, local: &LocalState) -> Vec<EmergencyAccount> {
    let account =
        |user: &str, credential: Option<Credential>, slot: Option<&str>| EmergencyAccount {
            resource: resource.clone(),
            user: user.to_owned(),
            credential,
            slot: slot.map(str::to_owned),
        };
    let mut accounts = Vec::new();
    match login {
        Login::Personal { slot, .. } => match local.login_slots.get(slot) {
            Some(mapped) => accounts.extend(slot_accounts(
                slot,
                &mapped.for_resource(resource),
                resource,
            )),
            None => accounts.push(account("", None, Some(slot))),
        },
        Login::Shared { user, secret, key } => {
            let user = user.as_deref().unwrap_or("");
            if let Some(secret) = secret {
                match secret {
                    SecretRef::Local { slot } => {
                        let credential = local
                            .secret_slots
                            .get(slot)
                            .map(|item| Credential::Vault { item: item.clone() });
                        accounts.push(account(user, credential, Some(slot)));
                    }
                    other => {
                        if let Ok(item) = VaultItem::new(other.clone()) {
                            accounts.push(account(user, Some(Credential::Vault { item }), None));
                        }
                    }
                }
            }
            if let Some(key) = key {
                match key {
                    KeyRef::SshAgent { fingerprint } => accounts.push(account(
                        user,
                        Some(Credential::Key {
                            fingerprint: fingerprint.clone(),
                        }),
                        None,
                    )),
                    KeyRef::Local { slot } => {
                        let credential = local.key_slots.get(slot).map(|k| match k {
                            KeySlot::Key { fingerprint } => Credential::Key {
                                fingerprint: fingerprint.clone(),
                            },
                            KeySlot::Certificate { identity } => {
                                Credential::Certificate(identity.clone())
                            }
                        });
                        accounts.push(account(user, credential, Some(slot)));
                    }
                }
            }
        }
    }
    accounts
}
