//! Personal login slots that a person sets up on this computer (ADR 0004).
//!
//! Shared data names a personal login only by its slot: `account:
//! personal`, a slot and, for SSH, optionally a method. **Each person maps
//! the slot locally**: a user name, one or more methods and a preferred
//! one, and for one resource a whole other login if they need it ("it can
//! differ for one resource"). A slot is local state ([`LocalState`]): kept in
//! the platform's keychain, never in a workspace, and nothing in a workspace
//! can set it. [`named_login_slots`] only lists the slots that a workspace's
//! access entries name.
//!
//! **A new mapping asks again** (ADR 0004, *Binding*: "a local slot is bound
//! to the item or key that it points to"). Changing a slot drops what
//! depended on what it pointed to before:
//!
//! - every confirmed binding made through the slot that the slot no longer
//!   gives (another user name, item or key, or a `sudo` item it no longer
//!   has), so the next use asks a person;
//! - every remembered choice and local default that came from the slot and
//!   that it no longer gives, so auto never uses a login the person
//!   replaced.
//!
//! Removing a slot drops all of them. **Emergency limits are never
//! dropped**: an account remembered as emergency access through the slot
//! keeps its limits, and the slot's new user name and credentials on that
//! resource are remembered too, so a changed slot is still recognised (ADR
//! 0004, decided on 2026-12-02: the slot name and the item it pointed to are
//! both kept, and either keeps the limits). Stops stay.

use std::collections::{BTreeMap, BTreeSet};
use std::fmt;

use crate::binding::{Binding, Credential, Purpose};
use crate::emergency::{resources, slot_accounts};
use crate::local::{
    KeySlot, LocalLogin, LocalState, LoginSlot, MethodMapping, SeparateLogin, SlotForResource,
};
use crate::model::{Id, Login, LoginMethod, SecretRef};
use crate::resolve::Resolved;
use crate::ssh::ssh_user_is_valid;
use crate::workspace::Workspace;

/// A login that a person gives a slot, or a slot on one resource.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SlotLogin {
    /// The user name.
    pub user: String,
    /// The methods, at most one of each.
    pub methods: Vec<MethodMapping>,
    /// The method used when shared data names none. It must be one of the
    /// methods.
    pub preferred: Option<LoginMethod>,
}

/// The part of a slot that a [`SlotProblem`] is about.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SlotProblem {
    /// The slot's name is not a short name of lowercase letters, digits and
    /// hyphens, as in the schema.
    BadName,
    /// The user name is empty, too long, starts with a hyphen or holds a
    /// space, a control character or a character a shell would read.
    BadUser,
    /// The slot has no method.
    NoMethod,
    /// Two mappings of one method.
    TwoOfOneMethod(LoginMethod),
    /// The preferred method is not one of the slot's methods.
    PreferredMissing(LoginMethod),
    /// A key fingerprint that is not `SHA256:` and 43 characters of base64.
    BadFingerprint,
    /// A KDBX database alias that is not a short name.
    BadVaultAlias,
    /// A vault item without an id.
    BadItem,
    /// A certificate or ticket mapping with an empty part.
    BadCertificateOrTicket,
    /// A separate login for a slot that is not set up.
    NotSetUp,
}

impl fmt::Display for SlotProblem {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            SlotProblem::BadName => f.write_str("the slot's name is not a short name"),
            SlotProblem::BadUser => f.write_str("the user name cannot be used"),
            SlotProblem::NoMethod => f.write_str("the login has no method"),
            SlotProblem::TwoOfOneMethod(m) => write!(f, "two mappings of {}", m.as_str()),
            SlotProblem::PreferredMissing(m) => {
                write!(f, "the preferred method {} is not in the login", m.as_str())
            }
            SlotProblem::BadFingerprint => f.write_str("the key fingerprint is not SHA256:"),
            SlotProblem::BadVaultAlias => f.write_str("the database alias is not a short name"),
            SlotProblem::BadItem => f.write_str("the vault item has no id"),
            SlotProblem::BadCertificateOrTicket => {
                f.write_str("the certificate or ticket has an empty part")
            }
            SlotProblem::NotSetUp => f.write_str("the slot is not set up"),
        }
    }
}

impl std::error::Error for SlotProblem {}

/// What a change to a slot did.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct SlotChange {
    /// Whether anything changed; the same login again changes nothing.
    pub changed: bool,
    /// How many confirmed bindings were dropped: each use asks again.
    pub dropped_bindings: usize,
    /// How many remembered choices and local defaults were dropped.
    pub dropped_logins: usize,
}

/// A slot that a workspace's access entries name.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct NamedSlot {
    /// The resources whose access entries name it, inherited ones too.
    pub resources: BTreeSet<Id>,
    /// The methods that shared data names for it, if any.
    pub methods: BTreeSet<LoginMethod>,
    /// The methods that shared data names for it on each resource, so a
    /// resource's separate login, which replaces the slot there, is checked
    /// for its own resource's methods.
    pub methods_by_resource: BTreeMap<Id, BTreeSet<LoginMethod>>,
    /// Whether an emergency entry names it.
    pub emergency: bool,
}

/// Whether `name` can be a slot's name: the schema's slug.
#[must_use]
pub fn slot_name_is_valid(name: &str) -> bool {
    let bytes = name.as_bytes();
    !bytes.is_empty()
        && bytes.len() <= 63
        && (bytes[0].is_ascii_lowercase() || bytes[0].is_ascii_digit())
        && bytes
            .iter()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || *b == b'-')
}

/// Whether `fingerprint` is an SSH key fingerprint as `ssh-keygen -l`
/// shows it: `SHA256:` and 43 characters of base64.
#[must_use]
pub fn key_fingerprint_is_valid(fingerprint: &str) -> bool {
    fingerprint.strip_prefix("SHA256:").is_some_and(|rest| {
        rest.len() == 43
            && rest
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'+' || b == b'/')
    })
}

fn check_mapping(mapping: &MethodMapping) -> Result<(), SlotProblem> {
    match mapping {
        MethodMapping::Password { item } => match item.reference() {
            SecretRef::Keepass {
                database, entry, ..
            } => {
                if !slot_name_is_valid(database) {
                    return Err(SlotProblem::BadVaultAlias);
                }
                if entry.as_str().is_empty() {
                    return Err(SlotProblem::BadItem);
                }
                Ok(())
            }
            SecretRef::Vaultwarden { item, .. } if item.as_str().is_empty() => {
                Err(SlotProblem::BadItem)
            }
            // `VaultItem` is never a `local` slot.
            _ => Ok(()),
        },
        MethodMapping::Key { fingerprint } => {
            if key_fingerprint_is_valid(fingerprint) {
                Ok(())
            } else {
                Err(SlotProblem::BadFingerprint)
            }
        }
        MethodMapping::Certificate { identity } => {
            if key_fingerprint_is_valid(&identity.ca_fingerprint) && !identity.key_id.is_empty() {
                Ok(())
            } else {
                Err(SlotProblem::BadCertificateOrTicket)
            }
        }
        MethodMapping::Kerberos { principal, cache } => {
            if principal.is_empty() || cache.is_empty() {
                Err(SlotProblem::BadCertificateOrTicket)
            } else {
                Ok(())
            }
        }
    }
}

impl SlotLogin {
    /// Checks the login by itself, without a vault or the agent: the rules
    /// above. The shell can call it while the person types.
    ///
    /// # Errors
    ///
    /// The first [`SlotProblem`] found.
    pub fn check(&self) -> Result<(), SlotProblem> {
        if !ssh_user_is_valid(&self.user) {
            return Err(SlotProblem::BadUser);
        }
        if self.methods.is_empty() {
            return Err(SlotProblem::NoMethod);
        }
        let mut seen = BTreeSet::new();
        for mapping in &self.methods {
            if !seen.insert(mapping.method()) {
                return Err(SlotProblem::TwoOfOneMethod(mapping.method()));
            }
            check_mapping(mapping)?;
        }
        if let Some(preferred) = self.preferred
            && !seen.contains(&preferred)
        {
            return Err(SlotProblem::PreferredMissing(preferred));
        }
        Ok(())
    }
}

/// Every slot that the workspace's access entries name, with the resources
/// that name it, inherited logins included. **Only names**: shared data
/// never says what a slot maps to, and nothing here changes one.
#[must_use]
pub fn named_login_slots(workspace: &Workspace) -> BTreeMap<String, NamedSlot> {
    let mut found: BTreeMap<String, NamedSlot> = BTreeMap::new();
    for resource in resources(workspace) {
        for access in &resource.access {
            if let Resolved::Set {
                value: Login::Personal { slot, method },
                ..
            } = &access.login
            {
                let named = found.entry(slot.clone()).or_default();
                named.resources.insert(resource.id.clone());
                named.methods.extend(*method);
                let on_resource = named
                    .methods_by_resource
                    .entry(resource.id.clone())
                    .or_default();
                on_resource.extend(*method);
                named.emergency |= access.emergency;
            }
        }
    }
    found
}

/// Whether `mapping` gives exactly `credential`. A ticket is compared by
/// principal and cache: its service follows the address.
fn gives(mapping: &MethodMapping, credential: &Credential) -> bool {
    match (mapping, credential) {
        (MethodMapping::Password { item }, Credential::Vault { item: bound }) => item == bound,
        (MethodMapping::Key { fingerprint }, Credential::Key { fingerprint: bound }) => {
            fingerprint == bound
        }
        (MethodMapping::Certificate { identity }, Credential::Certificate(bound)) => {
            identity == bound
        }
        (
            MethodMapping::Kerberos { principal, cache },
            Credential::Ticket {
                principal: p,
                cache: c,
                ..
            },
        ) => principal == p && cache == c,
        _ => false,
    }
}

/// Whether the slot, as `resource` uses it, still gives `binding`.
fn slot_gives_binding(slot: Option<SlotForResource<'_>>, binding: &Binding) -> bool {
    let Some(slot) = slot else { return false };
    if slot.user != binding.account {
        return false;
    }
    match binding.purpose {
        Purpose::Login => slot.methods.iter().any(|m| gives(m, &binding.credential)),
        Purpose::Sudo => match (&binding.credential, slot.sudo) {
            (Credential::Vault { item }, Some(sudo)) => item == sudo,
            _ => false,
        },
    }
}

/// Whether a `local` key slot of the same name gives `binding`: a shared
/// login's personal key is bound with its slot's name too.
fn key_slot_gives(key: Option<&KeySlot>, binding: &Binding) -> bool {
    match (key, &binding.credential) {
        (Some(KeySlot::Key { fingerprint }), Credential::Key { fingerprint: bound }) => {
            fingerprint == bound
        }
        (Some(KeySlot::Certificate { identity }), Credential::Certificate(bound)) => {
            identity == bound
        }
        _ => false,
    }
}

/// Whether the slot, as one resource or the whole slot, still gives a
/// remembered login.
fn slot_gives_login(slot: Option<SlotForResource<'_>>, login: &LocalLogin) -> bool {
    slot.is_some_and(|slot| slot.user == login.user && slot.methods.contains(&login.mapping))
}

fn whole(slot: &LoginSlot) -> SlotForResource<'_> {
    SlotForResource {
        user: &slot.user,
        methods: &slot.methods,
        preferred: slot.preferred,
        sudo: slot.sudo.as_ref(),
        separate: false,
    }
}

impl LocalState {
    /// Sets personal login slot `name` to `login` on this computer: its
    /// user name, methods and preferred method. Its preferences for single
    /// resources, its `sudo` item and its separate logins stay. What depended on
    /// what it pointed to before is dropped (see the module). The same
    /// login again changes nothing.
    ///
    /// The caller saves the state at once.
    ///
    /// # Errors
    ///
    /// A [`SlotProblem`]; nothing changes.
    pub fn set_login_slot(
        &mut self,
        name: &str,
        login: SlotLogin,
    ) -> Result<SlotChange, SlotProblem> {
        if !slot_name_is_valid(name) {
            return Err(SlotProblem::BadName);
        }
        login.check()?;
        let slot = self
            .login_slots
            .entry(name.to_owned())
            .or_insert_with(|| LoginSlot {
                user: String::new(),
                methods: Vec::new(),
                preferred: None,
                per_resource: BTreeMap::new(),
                sudo: None,
                resources: BTreeMap::new(),
            });
        if slot.user == login.user
            && slot.methods == login.methods
            && slot.preferred == login.preferred
        {
            return Ok(SlotChange::default());
        }
        slot.user = login.user;
        slot.methods = login.methods;
        slot.preferred = login.preferred;
        // A preference for one resource names a method the slot may no
        // longer have; it then opens the picker, as a missing method does.
        Ok(self.after_slot_change(name))
    }

    /// Removes personal login slot `name` and its separate logins. Every binding,
    /// remembered choice and local default that came from it is dropped;
    /// emergency limits stay. Removing a slot that is not set up changes
    /// nothing.
    ///
    /// The caller saves the state at once.
    pub fn remove_login_slot(&mut self, name: &str) -> SlotChange {
        if self.login_slots.remove(name).is_none() {
            return SlotChange::default();
        }
        self.after_slot_change(name)
    }

    /// Gives personal login slot `name` another login on `resource`, which
    /// replaces the whole slot there.
    ///
    /// The caller saves the state at once.
    ///
    /// # Errors
    ///
    /// A [`SlotProblem`], or [`SlotProblem::NotSetUp`] if the slot is not
    /// set up; nothing changes.
    pub fn set_separate_login(
        &mut self,
        name: &str,
        resource: &Id,
        login: SlotLogin,
    ) -> Result<SlotChange, SlotProblem> {
        if !slot_name_is_valid(name) {
            return Err(SlotProblem::BadName);
        }
        login.check()?;
        let slot = self
            .login_slots
            .get_mut(name)
            .ok_or(SlotProblem::NotSetUp)?;
        let own = SeparateLogin {
            user: login.user,
            methods: login.methods,
            preferred: login.preferred,
        };
        if slot.resources.get(resource) == Some(&own) {
            return Ok(SlotChange::default());
        }
        slot.resources.insert(resource.clone(), own);
        Ok(self.after_slot_change(name))
    }

    /// Removes the separate login of slot `name` on `resource`: the slot itself
    /// is used there again.
    ///
    /// The caller saves the state at once.
    pub fn remove_separate_login(&mut self, name: &str, resource: &Id) -> SlotChange {
        let removed = self
            .login_slots
            .get_mut(name)
            .is_some_and(|slot| slot.resources.remove(resource).is_some());
        if !removed {
            return SlotChange::default();
        }
        self.after_slot_change(name)
    }

    /// Drops what slot `name` no longer gives, and remembers its new
    /// accounts on each resource where it was emergency access.
    fn after_slot_change(&mut self, name: &str) -> SlotChange {
        let slot = self.login_slots.get(name).cloned();
        let key = self.key_slots.get(name).cloned();
        let for_resource = |resource: &Id| slot.as_ref().map(|s| s.for_resource(resource));

        let before = self.bindings.len();
        self.bindings.retain(|binding| {
            binding.slot.as_deref() != Some(name)
                || slot_gives_binding(for_resource(&binding.resource), binding)
                || key_slot_gives(key.as_ref(), binding)
        });
        let dropped_bindings = before - self.bindings.len();

        let from_slot = |login: &LocalLogin| login.slot.as_deref() == Some(name);
        let mut dropped_logins = 0;
        self.choices.retain(|entry, login| {
            let keep = !from_slot(login) || slot_gives_login(for_resource(&entry.resource), login);
            dropped_logins += usize::from(!keep);
            keep
        });
        self.resource_defaults.retain(|resource, login| {
            let keep = !from_slot(login) || slot_gives_login(for_resource(resource), login);
            dropped_logins += usize::from(!keep);
            keep
        });
        self.space_defaults.retain(|_, login| {
            let keep = !from_slot(login) || slot_gives_login(slot.as_ref().map(whole), login);
            dropped_logins += usize::from(!keep);
            keep
        });

        // The mark only adds limits: where the slot was an emergency
        // account, or one waiting to be chosen again, its new accounts on
        // that resource are remembered next to the old ones.
        if let Some(slot) = &slot {
            let grow = |accounts: &BTreeSet<crate::local::EmergencyAccount>| {
                let resources: BTreeSet<Id> = accounts
                    .iter()
                    .filter(|a| a.slot.as_deref() == Some(name))
                    .map(|a| a.resource.clone())
                    .collect();
                resources
                    .iter()
                    .flat_map(|r| slot_accounts(name, &slot.for_resource(r), r))
                    .collect::<Vec<_>>()
            };
            let accounts = grow(&self.emergency.accounts);
            self.emergency.accounts.extend(accounts);
            let waiting = grow(&self.emergency.needs_rechoice);
            self.emergency.needs_rechoice.extend(waiting);
        }

        SlotChange {
            changed: true,
            dropped_bindings,
            dropped_logins,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fingerprints_and_names() {
        assert!(key_fingerprint_is_valid(
            "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
        ));
        assert!(!key_fingerprint_is_valid(
            "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
        ));
        assert!(!key_fingerprint_is_valid(
            "MD5:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
        ));
        assert!(!key_fingerprint_is_valid(
            "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
        ));
        assert!(slot_name_is_valid("admin"));
        assert!(slot_name_is_valid("ops-admin-2"));
        assert!(!slot_name_is_valid("Admin"));
        assert!(!slot_name_is_valid("-admin"));
        assert!(!slot_name_is_valid(""));
        assert!(!slot_name_is_valid(&"a".repeat(64)));
    }
}
