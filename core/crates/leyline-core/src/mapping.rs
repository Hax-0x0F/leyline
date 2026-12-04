//! Where each vault alias points on this computer (ADR 0004).
//!
//! Shared data names a vault only by its alias: a KDBX database alias, or
//! the person's default Vaultwarden account until references name a
//! Vaultwarden alias. **Each person maps it locally**, to a database file
//! (and an optional key file), or to a Vaultwarden server and account. The
//! mapping is local state ([`LocalState`]): it is kept in the platform's
//! keychain, never in a workspace, and nothing in a workspace can set it.
//! [`named_vaults`] only lists the aliases a workspace's references name.
//!
//! **A new mapping asks again** (ADR 0004, *Binding*): changing or removing
//! a mapping drops every binding that names an item of that vault, so no
//! secret is read from the new place until a person confirms its use.
//! Emergency marks, stops and remembered choices stay.
//!
//! **A path is stored as the person chose it**: it is checked, never
//! changed, resolved or made canonical, and the core does not look at the
//! file. Checks refuse what can never work or can confuse a person: an
//! empty or relative path, control characters, a Vaultwarden server that is
//! not HTTPS (`bw` refuses plain HTTP), or a server address with a user
//! name, a query or a fragment.

use std::collections::BTreeSet;
use std::fmt::{self, Write as _};

use sha2::{Digest, Sha256};

use crate::binding::{Binding, Credential};
use crate::local::{KdbxDatabase, LocalState, VaultwardenAccount};
use crate::model::{Defaults, Login, Object, SecretRef};
use crate::vault::VaultId;
use crate::workspace::Workspace;

/// The longest path that is stored, in bytes.
pub const MAX_MAPPING_PATH: usize = 4096;

/// The longest Vaultwarden server address, in bytes.
pub const MAX_VAULTWARDEN_SERVER: usize = 2048;

/// The longest Vaultwarden account (e-mail address), in bytes.
pub const MAX_VAULTWARDEN_EMAIL: usize = 254;

/// The alias under which the default Vaultwarden account is kept when the
/// person maps it for the first time (a suffix is added if it is taken).
pub const DEFAULT_VAULTWARDEN_ALIAS: &str = "default";

/// What a vault alias points to on this computer.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum VaultMapping {
    /// A KDBX database file, with its key file if it has one.
    Kdbx(KdbxDatabase),
    /// A Vaultwarden server and account.
    Vaultwarden(VaultwardenAccount),
}

impl VaultMapping {
    /// The name of this vault's quick unlock item in the macOS Keychain
    /// (ADR 0004, decided on 2026-12-03): a digest of where the vault is on
    /// this computer, the KDBX file and key file, or the Vaultwarden server
    /// and account, never of an alias from shared data, so a pull cannot
    /// choose which item is read. A remapped vault has another name. The
    /// CA file is left out: it does not change the password. 64 lowercase
    /// hexadecimal characters.
    #[must_use]
    pub fn quick_unlock_key(&self) -> String {
        match self {
            VaultMapping::Kdbx(db) => digest(&[
                Some(QUICK_UNLOCK_KEY_FORMAT),
                Some("kdbx"),
                Some(&db.path),
                db.key_file.as_deref(),
            ]),
            VaultMapping::Vaultwarden(account) => digest(&[
                Some(QUICK_UNLOCK_KEY_FORMAT),
                Some("vaultwarden"),
                Some(&account.server),
                Some(&account.email),
            ]),
        }
    }
}

impl VaultwardenAccount {
    /// The name of this account's own folder for `bw`'s data, inside the
    /// app's `bw` folder: a digest of the server and account. `bw` stays
    /// logged in to one account in its folder, so a remapped vault gets
    /// another folder, where `bw` is logged out and logs in to the new
    /// account (review C2). The CA file is left out. 64 lowercase
    /// hexadecimal characters.
    #[must_use]
    pub fn bw_folder(&self) -> String {
        digest(&[
            Some(BW_FOLDER_FORMAT),
            Some(&self.server),
            Some(&self.email),
        ])
    }
}

/// SHA-256 of `parts`, each with its length, or a marker for none, as 64
/// lowercase hexadecimal characters.
fn digest(parts: &[Option<&str>]) -> String {
    let mut hash = Sha256::new();
    for part in parts {
        match part {
            None => hash.update([0u8]),
            Some(text) => {
                hash.update([1u8]);
                hash.update((text.len() as u64).to_be_bytes());
                hash.update(text.as_bytes());
            }
        }
    }
    let digest: [u8; 32] = hash.finalize().into();
    digest
        .iter()
        .fold(String::with_capacity(64), |mut text, byte| {
            let _ = write!(text, "{byte:02x}");
            text
        })
}

/// What [`VaultwardenAccount::bw_folder`] hashes first.
const BW_FOLDER_FORMAT: &str = "leyline.bw-folder/1";

/// What [`VaultMapping::quick_unlock_key`] hashes first, so a later change
/// of what it covers gives other names.
const QUICK_UNLOCK_KEY_FORMAT: &str = "leyline.quick-unlock/1";

/// The part of a mapping that a [`MappingProblem`] is about.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MappingField {
    /// The vault's alias.
    Alias,
    /// The KDBX database file.
    Database,
    /// The KDBX key file.
    KeyFile,
    /// The Vaultwarden server's address.
    Server,
    /// The Vaultwarden account (e-mail address).
    Email,
    /// The CA file for a Vaultwarden server with a self-signed certificate.
    CaFile,
}

/// Why a mapping was refused. Nothing was changed.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MappingProblem {
    /// The field is empty.
    Empty(MappingField),
    /// A path that does not start with `/`.
    NotAbsolute(MappingField),
    /// A control character, such as a line break or a zero byte.
    ControlCharacter(MappingField),
    /// Longer than the limit for the field.
    TooLong(MappingField),
    /// The server's address does not start with `https://`.
    NotHttps,
    /// The server's address has no host, has a user name, a query, a
    /// fragment, a space, or a port that is not a number from 1 to 65535.
    BadServer,
    /// The account is not one e-mail address.
    BadEmail,
    /// The alias is not a slug (`a-z`, `0-9` and `-`, as in shared data).
    BadAlias,
    /// A KDBX mapping for a Vaultwarden vault, or the other way round.
    WrongKind,
}

impl fmt::Display for MappingProblem {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            MappingProblem::Empty(field) => write!(f, "{field:?} is empty"),
            MappingProblem::NotAbsolute(field) => write!(f, "{field:?} is not a full path"),
            MappingProblem::ControlCharacter(field) => {
                write!(f, "{field:?} has a control character")
            }
            MappingProblem::TooLong(field) => write!(f, "{field:?} is too long"),
            MappingProblem::NotHttps => f.write_str("the server's address is not HTTPS"),
            MappingProblem::BadServer => f.write_str("the server's address cannot be used"),
            MappingProblem::BadEmail => f.write_str("the account is not an e-mail address"),
            MappingProblem::BadAlias => f.write_str("the vault alias is not valid"),
            MappingProblem::WrongKind => f.write_str("the mapping is for another kind of vault"),
        }
    }
}

impl std::error::Error for MappingProblem {}

/// What a change of a mapping did.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct MappingChange {
    /// Whether the mapping changed. Setting the same mapping again changes
    /// nothing and drops nothing.
    pub changed: bool,
    /// How many confirmed bindings were dropped, because they named an item
    /// of this vault: each of those uses asks a person again.
    pub dropped_bindings: usize,
}

fn check_path(field: MappingField, path: &str) -> Result<(), MappingProblem> {
    if path.is_empty() {
        return Err(MappingProblem::Empty(field));
    }
    if path.len() > MAX_MAPPING_PATH {
        return Err(MappingProblem::TooLong(field));
    }
    if path.chars().any(char::is_control) {
        return Err(MappingProblem::ControlCharacter(field));
    }
    if !path.starts_with('/') {
        return Err(MappingProblem::NotAbsolute(field));
    }
    Ok(())
}

fn check_optional_path(field: MappingField, path: Option<&str>) -> Result<(), MappingProblem> {
    path.map_or(Ok(()), |p| check_path(field, p))
}

/// Checks a Vaultwarden server's address: `https://`, a host, an optional
/// port and path; no user name, query, fragment or space.
fn check_server(server: &str) -> Result<(), MappingProblem> {
    if server.is_empty() {
        return Err(MappingProblem::Empty(MappingField::Server));
    }
    if server.len() > MAX_VAULTWARDEN_SERVER {
        return Err(MappingProblem::TooLong(MappingField::Server));
    }
    if server.chars().any(char::is_control) {
        return Err(MappingProblem::ControlCharacter(MappingField::Server));
    }
    let Some(rest) = server
        .get(..8)
        .filter(|scheme| scheme.eq_ignore_ascii_case("https://"))
        .map(|_| &server[8..])
    else {
        return Err(MappingProblem::NotHttps);
    };
    if rest.chars().any(char::is_whitespace) || rest.contains(['?', '#', '@', '\\']) {
        return Err(MappingProblem::BadServer);
    }
    let authority = rest.split('/').next().unwrap_or_default();
    let (host, port) = if let Some(bracketed) = authority.strip_prefix('[') {
        let Some((host, after)) = bracketed.split_once(']') else {
            return Err(MappingProblem::BadServer);
        };
        match after {
            "" => (host, None),
            _ => match after.strip_prefix(':') {
                Some(port) => (host, Some(port)),
                None => return Err(MappingProblem::BadServer),
            },
        }
    } else {
        match authority.split_once(':') {
            Some((host, port)) => (host, Some(port)),
            None => (authority, None),
        }
    };
    let bracketed = authority.starts_with('[');
    if host.is_empty() || (!bracketed && host.contains(['[', ']'])) {
        return Err(MappingProblem::BadServer);
    }
    if let Some(port) = port
        && !(port.bytes().all(|b| b.is_ascii_digit()) && port.parse::<u16>().is_ok_and(|p| p > 0))
    {
        return Err(MappingProblem::BadServer);
    }
    Ok(())
}

fn check_email(email: &str) -> Result<(), MappingProblem> {
    if email.is_empty() {
        return Err(MappingProblem::Empty(MappingField::Email));
    }
    if email.len() > MAX_VAULTWARDEN_EMAIL {
        return Err(MappingProblem::TooLong(MappingField::Email));
    }
    if email.chars().any(char::is_control) {
        return Err(MappingProblem::ControlCharacter(MappingField::Email));
    }
    match email.split_once('@') {
        Some((local, domain))
            if !local.is_empty()
                && !domain.is_empty()
                && !domain.contains('@')
                && !email.chars().any(char::is_whitespace) =>
        {
            Ok(())
        }
        _ => Err(MappingProblem::BadEmail),
    }
}

/// Whether `alias` is a slug, as shared data's aliases are.
fn check_alias(alias: &str) -> Result<(), MappingProblem> {
    let bytes = alias.as_bytes();
    let ok = !bytes.is_empty()
        && bytes.len() <= 63
        && (bytes[0].is_ascii_lowercase() || bytes[0].is_ascii_digit())
        && bytes
            .iter()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || *b == b'-');
    if ok {
        Ok(())
    } else {
        Err(MappingProblem::BadAlias)
    }
}

impl VaultMapping {
    /// Checks the mapping by itself, without a vault: the rules above. The
    /// shell can call it while the person types.
    ///
    /// # Errors
    ///
    /// The first [`MappingProblem`] found.
    pub fn check(&self) -> Result<(), MappingProblem> {
        match self {
            VaultMapping::Kdbx(database) => {
                check_path(MappingField::Database, &database.path)?;
                check_optional_path(MappingField::KeyFile, database.key_file.as_deref())
            }
            VaultMapping::Vaultwarden(account) => {
                check_server(&account.server)?;
                check_email(&account.email)?;
                check_optional_path(MappingField::CaFile, account.ca_file.as_deref())
            }
        }
    }
}

/// Checks that `vault` can be mapped: a valid alias.
fn check_vault(vault: &VaultId) -> Result<(), MappingProblem> {
    match vault {
        VaultId::Kdbx(alias) | VaultId::Vaultwarden(Some(alias)) => check_alias(alias),
        VaultId::Vaultwarden(None) => Ok(()),
    }
}

fn login_vault(login: &Login, found: &mut BTreeSet<VaultId>) {
    if let Login::Shared {
        secret: Some(secret),
        ..
    } = login
    {
        match secret {
            SecretRef::Keepass { database, .. } => {
                found.insert(VaultId::Kdbx(database.clone()));
            }
            // A Vaultwarden reference names no alias yet: the person's
            // default account.
            SecretRef::Vaultwarden { .. } => {
                found.insert(VaultId::Vaultwarden(None));
            }
            // A `local` slot is mapped by each person; what it points to is
            // local state, listed by `LocalState::named_vaults`.
            SecretRef::Local { .. } => {}
        }
    }
}

fn defaults_vaults(defaults: Option<&Defaults>, found: &mut BTreeSet<VaultId>) {
    let Some(defaults) = defaults else { return };
    for protocol in [&defaults.ssh, &defaults.rdp, &defaults.winbox]
        .into_iter()
        .flatten()
    {
        if let Some(login) = &protocol.login {
            login_vault(login, found);
        }
    }
}

/// The vaults that the workspace's secret references name: each KDBX
/// database alias, and the default Vaultwarden account if any reference is
/// a Vaultwarden item. **Only names**: shared data never says where a vault
/// is, and nothing here changes a mapping.
#[must_use]
pub fn named_vaults(workspace: &Workspace) -> BTreeSet<VaultId> {
    let mut found = BTreeSet::new();
    for document in workspace.documents() {
        match document.object() {
            Some(Object::Space(space)) => defaults_vaults(space.defaults.as_ref(), &mut found),
            Some(Object::Location(location)) => {
                defaults_vaults(location.defaults.as_ref(), &mut found);
            }
            Some(Object::Resource(resource)) => {
                for access in &resource.access {
                    if let Some(login) = &access.login {
                        login_vault(login, &mut found);
                    }
                }
            }
            _ => {}
        }
    }
    found
}

fn binding_vault(binding: &Binding) -> Option<VaultId> {
    match &binding.credential {
        Credential::Vault { item } => Some(VaultId::of(item)),
        _ => None,
    }
}

impl LocalState {
    /// The alias of the default Vaultwarden account, if it is mapped.
    fn default_vaultwarden_alias(&self) -> Option<&str> {
        self.default_vaultwarden
            .as_deref()
            .filter(|alias| self.vaultwarden.contains_key(*alias))
    }

    /// The vault whose items name `vault`'s bindings: a Vaultwarden alias
    /// that is the default one stands for the default account.
    fn as_item_vault(&self, vault: &VaultId) -> VaultId {
        match vault {
            VaultId::Vaultwarden(Some(alias))
                if self.default_vaultwarden.as_deref() == Some(alias.as_str()) =>
            {
                VaultId::Vaultwarden(None)
            }
            other => other.clone(),
        }
    }

    /// Where `vault` points on this computer, if it is mapped.
    #[must_use]
    pub fn mapping(&self, vault: &VaultId) -> Option<VaultMapping> {
        match vault {
            VaultId::Kdbx(alias) => self.kdbx.get(alias).cloned().map(VaultMapping::Kdbx),
            VaultId::Vaultwarden(None) => self
                .default_vaultwarden_alias()
                .and_then(|alias| self.vaultwarden.get(alias))
                .cloned()
                .map(VaultMapping::Vaultwarden),
            VaultId::Vaultwarden(Some(alias)) => self
                .vaultwarden
                .get(alias)
                .cloned()
                .map(VaultMapping::Vaultwarden),
        }
    }

    /// Every vault mapped on this computer: each KDBX alias, the default
    /// Vaultwarden account, and other Vaultwarden aliases by name.
    #[must_use]
    pub fn mapped_vaults(&self) -> BTreeSet<VaultId> {
        let default = self.default_vaultwarden_alias();
        let mut vaults: BTreeSet<VaultId> = self.kdbx.keys().cloned().map(VaultId::Kdbx).collect();
        for alias in self.vaultwarden.keys() {
            if Some(alias.as_str()) == default {
                vaults.insert(VaultId::Vaultwarden(None));
            } else {
                vaults.insert(VaultId::Vaultwarden(Some(alias.clone())));
            }
        }
        vaults
    }

    /// The vaults that this person's own choices name: items in their login
    /// and secret slots, defaults and remembered choices.
    #[must_use]
    pub fn named_vaults(&self) -> BTreeSet<VaultId> {
        let mut found = BTreeSet::new();
        let mut add = |mapping: &crate::local::MethodMapping| {
            if let crate::local::MethodMapping::Password { item } = mapping {
                found.insert(VaultId::of(item));
            }
        };
        for slot in self.login_slots.values() {
            slot.methods.iter().for_each(&mut add);
        }
        for login in self
            .space_defaults
            .values()
            .chain(self.resource_defaults.values())
            .chain(self.choices.values())
        {
            add(&login.mapping);
        }
        for item in self
            .secret_slots
            .values()
            .chain(self.login_slots.values().filter_map(|s| s.sudo.as_ref()))
        {
            found.insert(VaultId::of(item));
        }
        found
    }

    /// Drops every binding that names an item of `vault`, and returns how
    /// many.
    fn drop_bindings_of(&mut self, vault: &VaultId) -> usize {
        let before = self.bindings.len();
        self.bindings
            .retain(|binding| binding_vault(binding).as_ref() != Some(vault));
        before - self.bindings.len()
    }

    /// Maps `vault` to `mapping` on this computer. If the mapping changes,
    /// every binding that names an item of the vault is dropped, so each use
    /// asks a person again (ADR 0004: a new mapping asks again). The same
    /// mapping again changes nothing. A path is kept exactly as given.
    ///
    /// The caller saves the state at once.
    ///
    /// # Errors
    ///
    /// A [`MappingProblem`]: an invalid alias, the other kind of vault, or
    /// a field that [`VaultMapping::check`] refuses. Nothing changes.
    pub fn set_mapping(
        &mut self,
        vault: &VaultId,
        mapping: VaultMapping,
    ) -> Result<MappingChange, MappingProblem> {
        check_vault(vault)?;
        mapping.check()?;
        if self.mapping(vault).as_ref() == Some(&mapping) {
            return Ok(MappingChange::default());
        }
        let item_vault = self.as_item_vault(vault);
        match (vault, mapping) {
            (VaultId::Kdbx(alias), VaultMapping::Kdbx(database)) => {
                self.kdbx.insert(alias.clone(), database);
            }
            (VaultId::Vaultwarden(None), VaultMapping::Vaultwarden(account)) => {
                let alias = match self.default_vaultwarden.clone() {
                    Some(alias) => alias,
                    None => self.free_vaultwarden_alias(),
                };
                self.vaultwarden.insert(alias.clone(), account);
                self.default_vaultwarden = Some(alias);
            }
            (VaultId::Vaultwarden(Some(alias)), VaultMapping::Vaultwarden(account)) => {
                self.vaultwarden.insert(alias.clone(), account);
            }
            _ => return Err(MappingProblem::WrongKind),
        }
        Ok(MappingChange {
            changed: true,
            dropped_bindings: self.drop_bindings_of(&item_vault),
        })
    }

    /// Forgets where `vault` points on this computer, and drops every
    /// binding that names an item of it. Emergency marks, stops and
    /// remembered choices stay. The caller saves the state at once.
    pub fn remove_mapping(&mut self, vault: &VaultId) -> MappingChange {
        if self.mapping(vault).is_none() {
            return MappingChange::default();
        }
        let item_vault = self.as_item_vault(vault);
        match vault {
            VaultId::Kdbx(alias) => {
                self.kdbx.remove(alias);
            }
            VaultId::Vaultwarden(None) => {
                if let Some(alias) = self.default_vaultwarden.take() {
                    self.vaultwarden.remove(&alias);
                }
            }
            VaultId::Vaultwarden(Some(alias)) => {
                self.vaultwarden.remove(alias);
                if self.default_vaultwarden.as_deref() == Some(alias.as_str()) {
                    self.default_vaultwarden = None;
                }
            }
        }
        MappingChange {
            changed: true,
            dropped_bindings: self.drop_bindings_of(&item_vault),
        }
    }

    /// An alias for the default Vaultwarden account that no other account
    /// uses.
    fn free_vaultwarden_alias(&self) -> String {
        if !self.vaultwarden.contains_key(DEFAULT_VAULTWARDEN_ALIAS) {
            return DEFAULT_VAULTWARDEN_ALIAS.to_owned();
        }
        // One more than there are accounts is always enough.
        (2..=self.vaultwarden.len() + 2)
            .map(|n| format!("{DEFAULT_VAULTWARDEN_ALIAS}-{n}"))
            .find(|alias| !self.vaultwarden.contains_key(alias))
            .unwrap_or_default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn kdbx(path: &str, key: Option<&str>) -> VaultMapping {
        VaultMapping::Kdbx(KdbxDatabase {
            path: path.to_owned(),
            key_file: key.map(str::to_owned),
        })
    }

    fn vw(server: &str, email: &str) -> VaultMapping {
        VaultMapping::Vaultwarden(VaultwardenAccount {
            server: server.to_owned(),
            email: email.to_owned(),
            ca_file: None,
        })
    }

    #[test]
    fn each_vaultwarden_account_has_its_own_bw_folder() {
        let account = |server: &str, email: &str, ca: Option<&str>| VaultwardenAccount {
            server: server.to_owned(),
            email: email.to_owned(),
            ca_file: ca.map(str::to_owned),
        };
        let ops = account("https://vault.example.com", "ops@example.com", None);
        let folder = ops.bw_folder();
        assert_eq!(folder.len(), 64);
        assert!(
            folder
                .bytes()
                .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
        );
        assert_eq!(
            folder,
            account(
                "https://vault.example.com",
                "ops@example.com",
                Some("/ca/lab.pem")
            )
            .bw_folder(),
            "the CA file is left out"
        );
        assert_ne!(
            folder,
            account("https://vault.example.com", "dev@example.com", None).bw_folder()
        );
        assert_ne!(
            folder,
            account("https://other.example.com", "ops@example.com", None).bw_folder()
        );
        let VaultMapping::Vaultwarden(same) = vw("https://vault.example.com", "ops@example.com")
        else {
            unreachable!()
        };
        assert_ne!(
            folder,
            VaultMapping::Vaultwarden(same).quick_unlock_key(),
            "not the quick unlock item's name"
        );
    }

    #[test]
    fn the_quick_unlock_key_names_the_place_not_the_alias() {
        let key = kdbx("/v/lab.kdbx", None).quick_unlock_key();
        assert_eq!(key.len(), 64);
        assert!(
            key.bytes()
                .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
        );
        assert_eq!(key, kdbx("/v/lab.kdbx", None).quick_unlock_key(), "stable");
        // Pinned: items already in the Keychain keep their names.
        assert_eq!(
            key,
            "c1d896addea9422fd6e0322ff464f07452c99918346fe79cefd10b23eeb69b29"
        );
        assert_eq!(
            vw("https://a.example.com", "b@example.com").quick_unlock_key(),
            "9cff06e4f54d76181e1b16909b957b58605ae041a87ee266d7d7cbdd239055e2"
        );
        // Another file, key file or account is another item.
        let others = [
            kdbx("/v/other.kdbx", None),
            kdbx("/v/lab.kdbx", Some("/k/lab.key")),
            kdbx("/v/lab.kdbx", Some("")),
            vw("https://vault.example.com", "ops@example.com"),
        ];
        for other in &others {
            assert_ne!(other.quick_unlock_key(), key, "{other:?}");
        }
        // Parts cannot run into each other.
        assert_ne!(
            vw("https://a.example.com", "b@example.com").quick_unlock_key(),
            vw("https://a.example.comb", "@example.com").quick_unlock_key()
        );
        assert_ne!(
            vw("https://vault.example.com", "ops@example.com").quick_unlock_key(),
            vw("https://vault.example.com", "dev@example.com").quick_unlock_key()
        );
        // The CA file does not change the password, so not the item.
        let with_ca = VaultMapping::Vaultwarden(VaultwardenAccount {
            server: "https://vault.example.com".to_owned(),
            email: "ops@example.com".to_owned(),
            ca_file: Some("/ca/lab.pem".to_owned()),
        });
        assert_eq!(
            with_ca.quick_unlock_key(),
            vw("https://vault.example.com", "ops@example.com").quick_unlock_key()
        );
    }

    #[test]
    fn paths_must_be_full_and_plain() {
        assert_eq!(kdbx("/v/lab.kdbx", None).check(), Ok(()));
        assert_eq!(
            kdbx("/v/a b/é.kdbx", Some("/k/a.key")).check(),
            Ok(()),
            "spaces and other letters are kept"
        );
        assert_eq!(
            kdbx("", None).check(),
            Err(MappingProblem::Empty(MappingField::Database))
        );
        assert_eq!(
            kdbx("lab.kdbx", None).check(),
            Err(MappingProblem::NotAbsolute(MappingField::Database))
        );
        assert_eq!(
            kdbx("~/lab.kdbx", None).check(),
            Err(MappingProblem::NotAbsolute(MappingField::Database))
        );
        assert_eq!(
            kdbx("/v/lab\n.kdbx", None).check(),
            Err(MappingProblem::ControlCharacter(MappingField::Database))
        );
        assert_eq!(
            kdbx("/v/lab.kdbx", Some("key")).check(),
            Err(MappingProblem::NotAbsolute(MappingField::KeyFile))
        );
        assert_eq!(
            kdbx(&format!("/{}", "a".repeat(MAX_MAPPING_PATH)), None).check(),
            Err(MappingProblem::TooLong(MappingField::Database))
        );
    }

    #[test]
    fn servers_must_be_https_without_credentials() {
        for good in [
            "https://vault.example.com",
            "HTTPS://vault.example.com/",
            "https://vault.example.com:8443/base",
            "https://192.0.2.10",
            "https://[2001:db8::1]:8443",
        ] {
            assert_eq!(vw(good, "ops@example.com").check(), Ok(()), "{good}");
        }
        let cases = [
            ("", MappingProblem::Empty(MappingField::Server)),
            ("http://vault.example.com", MappingProblem::NotHttps),
            ("vault.example.com", MappingProblem::NotHttps),
            ("https://", MappingProblem::BadServer),
            (
                "https://ops:pw@vault.example.com",
                MappingProblem::BadServer,
            ),
            ("https://vault.example.com/?x=1", MappingProblem::BadServer),
            ("https://vault.example.com/#a", MappingProblem::BadServer),
            ("https://vault example.com", MappingProblem::BadServer),
            ("https://vault.example.com:0", MappingProblem::BadServer),
            ("https://vault.example.com:99999", MappingProblem::BadServer),
            ("https://vault.example.com:+1", MappingProblem::BadServer),
            ("https://[2001:db8::1", MappingProblem::BadServer),
            (
                "https://vault.example.com\u{7}",
                MappingProblem::ControlCharacter(MappingField::Server),
            ),
        ];
        for (server, problem) in cases {
            assert_eq!(
                vw(server, "ops@example.com").check(),
                Err(problem),
                "{server:?}"
            );
        }
    }

    #[test]
    fn accounts_are_one_email_address() {
        assert_eq!(
            vw("https://v.example.com", "ops@example.com").check(),
            Ok(())
        );
        for bad in ["ops", "@example.com", "ops@", "a@b@c", "o ps@example.com"] {
            assert_eq!(
                vw("https://v.example.com", bad).check(),
                Err(MappingProblem::BadEmail),
                "{bad}"
            );
        }
        assert_eq!(
            vw("https://v.example.com", "").check(),
            Err(MappingProblem::Empty(MappingField::Email))
        );
    }

    #[test]
    fn aliases_are_slugs() {
        assert_eq!(check_alias("lab"), Ok(()));
        assert_eq!(check_alias("lab-2"), Ok(()));
        for bad in ["", "-lab", "Lab", "lab/x", "lab x", &"a".repeat(64)] {
            assert_eq!(check_alias(bad), Err(MappingProblem::BadAlias), "{bad}");
        }
    }
}
