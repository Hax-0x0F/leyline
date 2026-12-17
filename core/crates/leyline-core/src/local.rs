//! Local state: each person's own choices on this computer (ADR 0004,
//! ADR 0013).
//!
//! Shared data suggests logins; local state holds what each person mapped,
//! chose, confirmed and was stopped by. It is never read from a workspace,
//! and nothing in a workspace can name or change it. **It holds no secret
//! values**: only references, user names, fingerprints, paths and bindings.
//!
//! It is stored in the platform's keychain, not in a plain file (decided on
//! 2026-12-02): the Keychain on macOS, Secret Service or `KWallet` on Linux.
//! The core does no keychain I/O itself. It encodes and decodes the state,
//! and reads and writes the bytes through a [`LocalStateStore`] that the
//! shell supplies, so the core does not depend on a platform.
//!
//! **Where the state is kept never depends on shared data.** The keychain
//! item is named by the location only, which the person chose on this
//! computer. The workspace id and mode, which shared data can change, are
//! inside the state. If they changed, or the folder moved (found through a
//! second item that names where each workspace id was last opened), the
//! state is carried over: emergency marks, stops, choices and mappings
//! stay, and every binding is dropped, because each names the old place.
//! So nothing is used automatically until a person confirms it again, and
//! a pull that changes the workspace id can never start from an empty
//! state (review B1, decided on 2026-12-02).

use std::collections::{BTreeMap, BTreeSet};
use std::fmt::{self, Write as _};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::binding::{Binding, CertificateIdentity, Credential, VaultItem, WorkspacePlace};
use crate::model::{Id, LoginMethod, SecretRef};

mod git;

pub use git::{
    GitAuthor, GitLocal, GitLocalProblem, GitRemoteLocal, MAX_GIT_AUDIENCE, MAX_GIT_AUTHOR,
    MAX_GIT_KEY_PATH,
};

/// The format of the stored state. A newer one is read-only.
pub const LOCAL_STATE_FORMAT: &str = "leyline.local/1";

/// The largest stored state that is read, in bytes.
pub const MAX_LOCAL_STATE: usize = 4 * 1024 * 1024;

/// One access entry of one resource. Stored as `<resource id>/<access id>`,
/// so it can be the key of a map.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(into = "String", try_from = "String")]
pub struct AccessKey {
    /// The resource.
    pub resource: Id,
    /// The access entry's id.
    pub access: String,
}

impl From<AccessKey> for String {
    fn from(key: AccessKey) -> String {
        format!("{}/{}", key.resource, key.access)
    }
}

impl TryFrom<String> for AccessKey {
    type Error = &'static str;

    fn try_from(text: String) -> Result<AccessKey, &'static str> {
        // Neither a resource id (a UUID) nor an access id (a slug) holds `/`.
        match text.split_once('/') {
            Some((resource, access))
                if !resource.is_empty() && !access.is_empty() && !access.contains('/') =>
            {
                Ok(AccessKey {
                    resource: Id(resource.to_owned()),
                    access: access.to_owned(),
                })
            }
            _ => Err("an access entry is `<resource id>/<access id>`"),
        }
    }
}

/// How a person logs in with one method, after mapping: what is used, never
/// a value.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(tag = "method", rename_all = "lowercase", deny_unknown_fields)]
pub enum MethodMapping {
    /// A password in a vault item or entry.
    Password {
        /// The item.
        item: VaultItem,
    },
    /// An SSH key, by its public key fingerprint.
    Key {
        /// `SHA256:` and the base64 fingerprint.
        fingerprint: String,
    },
    /// An SSH user certificate, by its identity.
    Certificate {
        /// The identity the person chose.
        identity: CertificateIdentity,
    },
    /// A Kerberos ticket of one principal, from one cache.
    Kerberos {
        /// The principal.
        principal: String,
        /// The ticket cache.
        cache: String,
    },
}

impl MethodMapping {
    /// The method.
    #[must_use]
    pub fn method(&self) -> LoginMethod {
        match self {
            MethodMapping::Password { .. } => LoginMethod::Password,
            MethodMapping::Key { .. } => LoginMethod::Key,
            MethodMapping::Certificate { .. } => LoginMethod::Certificate,
            MethodMapping::Kerberos { .. } => LoginMethod::Kerberos,
        }
    }
}

/// A personal login slot as it is used for one resource that has its own
/// (ADR 0004: "it can differ for one resource"). It replaces the whole slot
/// there: its user name, methods and preferred method are never combined
/// with the slot's own, and the slot's `sudo` item does not apply.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SeparateLogin {
    /// The user name.
    pub user: String,
    /// The methods, at most one of each.
    pub methods: Vec<MethodMapping>,
    /// The method used when shared data names none.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub preferred: Option<LoginMethod>,
}

/// What a personal login slot maps to on this computer: one user name and
/// one or more methods.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct LoginSlot {
    /// The user name.
    pub user: String,
    /// The methods, at most one of each.
    pub methods: Vec<MethodMapping>,
    /// The method used when shared data names none.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub preferred: Option<LoginMethod>,
    /// A preferred method for one resource, which replaces `preferred` there.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub per_resource: BTreeMap<Id, LoginMethod>,
    /// The account's password for `sudo`, if it has one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sudo: Option<VaultItem>,
    /// Resources where the person uses another login for this slot. Each
    /// replaces the whole slot on its resource.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub resources: BTreeMap<Id, SeparateLogin>,
}

/// A personal login slot as one resource uses it: the resource's separate login
/// if it has one, else the slot itself with its preference for that
/// resource.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SlotForResource<'a> {
    /// The user name.
    pub user: &'a str,
    /// The methods.
    pub methods: &'a [MethodMapping],
    /// The method used when shared data names none.
    pub preferred: Option<LoginMethod>,
    /// The account's password for `sudo`; never a separate login's.
    pub sudo: Option<&'a VaultItem>,
    /// Whether this is the resource's separate login.
    pub separate: bool,
}

impl SlotForResource<'_> {
    /// The mapping of `method`, if this login has it.
    #[must_use]
    pub fn method(&self, method: LoginMethod) -> Option<&MethodMapping> {
        self.methods.iter().find(|m| m.method() == method)
    }
}

impl LoginSlot {
    /// The mapping of `method`, if the slot has it.
    #[must_use]
    pub fn method(&self, method: LoginMethod) -> Option<&MethodMapping> {
        self.methods.iter().find(|m| m.method() == method)
    }

    /// The slot as `resource` uses it: its separate login there, as a whole, or
    /// the slot with its preference for that resource.
    #[must_use]
    pub fn for_resource(&self, resource: &Id) -> SlotForResource<'_> {
        match self.resources.get(resource) {
            Some(own) => SlotForResource {
                user: &own.user,
                methods: &own.methods,
                preferred: own.preferred,
                sudo: None,
                separate: true,
            },
            None => SlotForResource {
                user: &self.user,
                methods: &self.methods,
                preferred: self.per_resource.get(resource).copied().or(self.preferred),
                sudo: self.sudo.as_ref(),
                separate: false,
            },
        }
    }
}

/// What a `local` key slot maps to: a key or a certificate.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase", deny_unknown_fields)]
pub enum KeySlot {
    /// An SSH key, by its public key fingerprint.
    Key {
        /// `SHA256:` and the base64 fingerprint.
        fingerprint: String,
    },
    /// An SSH user certificate, by its identity.
    Certificate {
        /// The identity the person chose.
        identity: CertificateIdentity,
    },
}

/// A login that a person set on this computer: their default for a space or
/// a resource, or a choice remembered for an access entry.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct LocalLogin {
    /// The user name.
    pub user: String,
    /// The one method, and what it uses.
    pub mapping: MethodMapping,
    /// The local slot it came from, if any.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub slot: Option<String>,
}

/// An account that was emergency access when this computer saw it (ADR
/// 0004). For a personal login, both the slot and what it pointed to are
/// kept, and either one keeps the limits (decided on 2026-12-02).
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct EmergencyAccount {
    /// The resource. An account is recognised on its resource only.
    pub resource: Id,
    /// The user name.
    pub user: String,
    /// The secret, key, certificate or ticket, if one was known.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub credential: Option<Credential>,
    /// The local slot, for a personal login.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub slot: Option<String>,
}

/// What this computer remembers about emergency access. Marks are only
/// added by reading a workspace; a person removes them.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct EmergencyRecord {
    /// Access entries that were marked `emergency`.
    #[serde(default, skip_serializing_if = "BTreeSet::is_empty")]
    pub entries: BTreeSet<AccessKey>,
    /// Accounts that were emergency access.
    #[serde(default, skip_serializing_if = "BTreeSet::is_empty")]
    pub accounts: BTreeSet<EmergencyAccount>,
    /// Former emergency accounts whose removal a person confirmed, which
    /// auto does not use until a person chooses them again.
    #[serde(default, skip_serializing_if = "BTreeSet::is_empty")]
    pub needs_rechoice: BTreeSet<EmergencyAccount>,
}

impl EmergencyRecord {
    /// Whether `item` is the secret of a remembered emergency account on
    /// `resource`, whichever field of the entry or item it names. An
    /// account is recognised on its resource only (ADR 0004): the picker
    /// lists such an entry under emergency access for a connection to that
    /// resource, and a person who chooses it there gets the emergency path.
    /// The same entry on another resource is an ordinary login.
    #[must_use]
    pub fn names_item(&self, resource: &Id, item: &VaultItem) -> bool {
        self.accounts
            .iter()
            .any(|account| &account.resource == resource && names(account, item))
    }

    /// Whether `item` is the secret of a remembered emergency account on
    /// any resource. For a login that is not for one resource, such as a
    /// slot's everyday login, which never offers such an entry.
    #[must_use]
    pub fn names_item_on_any_resource(&self, item: &VaultItem) -> bool {
        self.accounts.iter().any(|account| names(account, item))
    }
}

fn names(account: &EmergencyAccount, item: &VaultItem) -> bool {
    matches!(&account.credential, Some(Credential::Vault { item: other }) if same_entry(other, item))
}

/// The same KDBX entry or Vaultwarden item, whatever field.
fn same_entry(a: &VaultItem, b: &VaultItem) -> bool {
    match (a.reference(), b.reference()) {
        (
            SecretRef::Keepass {
                database: da,
                entry: ea,
                ..
            },
            SecretRef::Keepass {
                database: db,
                entry: eb,
                ..
            },
        ) => da == db && ea == eb,
        (SecretRef::Vaultwarden { item: ia, .. }, SecretRef::Vaultwarden { item: ib, .. }) => {
            ia == ib
        }
        _ => false,
    }
}

/// Where a KDBX database alias points on this computer.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct KdbxDatabase {
    /// The path of the database file.
    pub path: String,
    /// The path of the key file, if it has one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub key_file: Option<String>,
}

/// A Vaultwarden account that a vault alias points to on this computer.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct VaultwardenAccount {
    /// The server's address.
    pub server: String,
    /// The account's e-mail address.
    pub email: String,
    /// A CA file for a server with a self-signed certificate, given only to
    /// `bw` (decided on 2026-12-02).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ca_file: Option<String>,
}

/// One person's local state for one workspace, as one computer opened it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct LocalState {
    /// The workspace this state belongs to. Every binding names it too.
    pub workspace: WorkspacePlace,
    /// Personal login slots.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub login_slots: BTreeMap<String, LoginSlot>,
    /// `local` secret slots, each mapped to a vault item.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub secret_slots: BTreeMap<String, VaultItem>,
    /// `local` key slots, each mapped to a key or certificate.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub key_slots: BTreeMap<String, KeySlot>,
    /// The person's default SSH login for a space.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub space_defaults: BTreeMap<Id, LocalLogin>,
    /// The person's default SSH login for one resource, which replaces the
    /// space's there.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub resource_defaults: BTreeMap<Id, LocalLogin>,
    /// Logins that a person chose in the picker and asked to remember, for
    /// one access entry each.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub choices: BTreeMap<AccessKey, LocalLogin>,
    /// Bindings that a person confirmed.
    #[serde(default, skip_serializing_if = "BTreeSet::is_empty")]
    pub bindings: BTreeSet<Binding>,
    /// Access entries stopped after a rejected login. Nothing tries them
    /// again by itself, also after a restart, until a person does
    /// (decided on 2026-12-02).
    #[serde(default, skip_serializing_if = "BTreeSet::is_empty")]
    pub stopped: BTreeSet<AccessKey>,
    /// The access entry opened last for each resource on this computer:
    /// a double click on the resource opens it again (ADR 0020). Never
    /// workspace data, so each person keeps their own.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub last_access: BTreeMap<Id, String>,
    /// Whether the person turned the reachability checks off for this
    /// workspace on this computer (ADR 0033). Off is stored; on, the default,
    /// is not. The results themselves are never stored.
    #[serde(default, skip_serializing_if = "is_false")]
    pub reachability_off: bool,
    /// Emergency marks and accounts that this computer has seen.
    #[serde(default, skip_serializing_if = "is_empty_record")]
    pub emergency: EmergencyRecord,
    /// KDBX database aliases.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub kdbx: BTreeMap<String, KdbxDatabase>,
    /// Vaultwarden vault aliases.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub vaultwarden: BTreeMap<String, VaultwardenAccount>,
    /// The alias used by a Vaultwarden reference that names none.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub default_vaultwarden: Option<String>,
    /// The author of commits and what this computer keeps for each git
    /// remote (ADR 0025).
    #[serde(default, skip_serializing_if = "GitLocal::is_empty")]
    pub git: GitLocal,
}

/// Whether `id` can be an access entry's id: the schema's slug.
fn access_id_is_valid(id: &str) -> bool {
    crate::slots::slot_name_is_valid(id)
}

// serde's `skip_serializing_if` passes a reference.
#[allow(clippy::trivially_copy_pass_by_ref)]
fn is_false(value: &bool) -> bool {
    !*value
}

fn is_empty_record(record: &EmergencyRecord) -> bool {
    *record == EmergencyRecord::default()
}

/// A binding for another workspace than the state's.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct OtherWorkspace;

impl fmt::Display for OtherWorkspace {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("the binding is for another workspace or location")
    }
}

impl std::error::Error for OtherWorkspace {}

impl LocalState {
    /// An empty state for `workspace`.
    #[must_use]
    pub fn new(workspace: WorkspacePlace) -> LocalState {
        LocalState {
            workspace,
            login_slots: BTreeMap::new(),
            secret_slots: BTreeMap::new(),
            key_slots: BTreeMap::new(),
            space_defaults: BTreeMap::new(),
            resource_defaults: BTreeMap::new(),
            choices: BTreeMap::new(),
            bindings: BTreeSet::new(),
            stopped: BTreeSet::new(),
            last_access: BTreeMap::new(),
            reachability_off: false,
            emergency: EmergencyRecord::default(),
            kdbx: BTreeMap::new(),
            vaultwarden: BTreeMap::new(),
            default_vaultwarden: None,
            git: GitLocal::default(),
        }
    }

    /// Keeps a binding that a person confirmed.
    ///
    /// # Errors
    ///
    /// A binding for another workspace or location is refused.
    pub fn confirm_binding(&mut self, binding: Binding) -> Result<(), OtherWorkspace> {
        if binding.workspace != self.workspace {
            return Err(OtherWorkspace);
        }
        self.bindings.insert(binding);
        Ok(())
    }

    /// Whether a person confirmed exactly this binding.
    #[must_use]
    pub fn is_bound(&self, binding: &Binding) -> bool {
        self.bindings.contains(binding)
    }

    /// Forgets a binding.
    pub fn forget_binding(&mut self, binding: &Binding) {
        self.bindings.remove(binding);
    }

    /// Remembers a person's choice for one access entry.
    pub fn remember(&mut self, entry: AccessKey, login: LocalLogin) {
        self.choices.insert(entry, login);
    }

    /// Forgets the choice for one access entry.
    pub fn forget_choice(&mut self, entry: &AccessKey) {
        self.choices.remove(entry);
    }

    /// Stops an access entry after a rejected login.
    pub fn stop(&mut self, entry: AccessKey) {
        self.stopped.insert(entry);
    }

    /// Clears the stop, when a person chooses a login or tries again.
    pub fn clear_stop(&mut self, entry: &AccessKey) {
        self.stopped.remove(entry);
    }

    /// Whether an access entry is stopped.
    #[must_use]
    pub fn is_stopped(&self, entry: &AccessKey) -> bool {
        self.stopped.contains(entry)
    }

    /// The access entry opened last for `resource` on this computer, if
    /// one was. It may name an entry that the resource no longer has.
    #[must_use]
    pub fn last_access(&self, resource: &Id) -> Option<&str> {
        self.last_access.get(resource).map(String::as_str)
    }

    /// Remembers that `access` of `resource` was opened. Returns whether
    /// the state changed: not when it was already the last one, and not
    /// for an id that is not the schema's slug, which is never stored.
    pub fn set_last_access(&mut self, resource: Id, access: &str) -> bool {
        if !access_id_is_valid(access) || self.last_access(&resource) == Some(access) {
            return false;
        }
        self.last_access.insert(resource, access.to_owned());
        true
    }

    /// Whether the reachability checks are on for this workspace on this
    /// computer. They are, unless the person turned them off.
    #[must_use]
    pub fn reachability_on(&self) -> bool {
        !self.reachability_off
    }

    /// Turns the reachability checks on or off for this workspace on this
    /// computer. Returns whether the state changed.
    pub fn set_reachability_on(&mut self, on: bool) -> bool {
        let changed = self.reachability_off == on;
        self.reachability_off = !on;
        changed
    }

    /// The state in its stored form: a JSON object with `format` and the
    /// state's fields.
    ///
    /// # Panics
    ///
    /// Never: the state is plain data with text keys, which JSON can always
    /// hold.
    #[must_use]
    pub fn encode(&self) -> Vec<u8> {
        serde_json::to_vec(&self.to_stored_value()).expect("a JSON value can always be written")
    }

    fn to_stored_value(&self) -> serde_json::Value {
        let mut value = serde_json::to_value(self).expect("local state is plain data");
        if let serde_json::Value::Object(map) = &mut value {
            map.insert(
                "format".to_owned(),
                serde_json::Value::String(LOCAL_STATE_FORMAT.to_owned()),
            );
        }
        value
    }

    /// Reads a stored state for `expected`.
    ///
    /// The state must be exactly what this version writes: it is read, written
    /// again and compared, so any field this version does not know, anywhere,
    /// refuses it. Leyline is the only writer of local state.
    ///
    /// # Errors
    ///
    /// See [`LocalStateError`]. A state that cannot be read is never
    /// replaced by an empty one, because an empty one would forget stops,
    /// bindings and emergency marks.
    pub fn decode(bytes: &[u8], expected: &WorkspacePlace) -> Result<LocalState, LocalStateError> {
        let state = LocalState::decode_stored(bytes)?;
        if state.workspace != *expected {
            return Err(LocalStateError::OtherWorkspace);
        }
        Ok(state)
    }

    /// The same state for the workspace at `place`: every binding is
    /// dropped, since each names the old place; emergency marks, stops,
    /// choices and mappings stay.
    #[must_use]
    pub fn carried_to(mut self, place: &WorkspacePlace) -> LocalState {
        self.workspace = place.clone();
        self.bindings.clear();
        self.git.carried();
        self
    }

    /// Reads a stored state for whatever place it names.
    fn decode_stored(bytes: &[u8]) -> Result<LocalState, LocalStateError> {
        if bytes.len() > MAX_LOCAL_STATE {
            return Err(LocalStateError::TooLarge);
        }
        let value: serde_json::Value =
            serde_json::from_slice(bytes).map_err(|_| LocalStateError::Damaged)?;
        let serde_json::Value::Object(mut map) = value.clone() else {
            return Err(LocalStateError::Damaged);
        };
        let format = map.remove("format");
        match format.as_ref().and_then(serde_json::Value::as_str) {
            Some(LOCAL_STATE_FORMAT) => {}
            Some(other) if other.starts_with("leyline.local/") => {
                return Err(LocalStateError::NewerFormat);
            }
            _ => return Err(LocalStateError::Damaged),
        }
        let state: LocalState = serde_json::from_value(serde_json::Value::Object(map))
            .map_err(|_| LocalStateError::Damaged)?;
        if state.to_stored_value() != value {
            return Err(LocalStateError::Damaged);
        }
        if state
            .bindings
            .iter()
            .any(|b| b.workspace != state.workspace)
        {
            return Err(LocalStateError::OtherWorkspace);
        }
        let twice = |methods: &[MethodMapping]| {
            let distinct: BTreeSet<LoginMethod> =
                methods.iter().map(MethodMapping::method).collect();
            distinct.len() != methods.len()
        };
        if state.login_slots.values().any(|slot| {
            twice(&slot.methods) || slot.resources.values().any(|own| twice(&own.methods))
        }) {
            return Err(LocalStateError::Damaged);
        }
        if !state.git.valid() {
            return Err(LocalStateError::Damaged);
        }
        // An access id is a slug, so the last entry opened cannot carry
        // anything else.
        if !state.last_access.values().all(|a| access_id_is_valid(a)) {
            return Err(LocalStateError::Damaged);
        }
        Ok(state)
    }
}

/// Why a stored state was not read.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum LocalStateError {
    /// Larger than [`MAX_LOCAL_STATE`].
    TooLarge,
    /// Not complete, or not exactly the format this version writes: an
    /// unknown field anywhere, such as `password`, refuses it.
    Damaged,
    /// A newer format. It is kept as it is and never rewritten.
    NewerFormat,
    /// It belongs to another workspace or location, or holds a binding that
    /// does.
    OtherWorkspace,
    /// The store could not be read or written.
    Store(StoreError),
    /// The stored state changed since it was loaded, so the save was
    /// refused and nothing was overwritten.
    Changed,
    /// The stored state is read-only, because it was not read or is newer.
    ReadOnly,
}

impl fmt::Display for LocalStateError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            LocalStateError::TooLarge => f.write_str("the local state is too large"),
            LocalStateError::Damaged => f.write_str("the local state is damaged"),
            LocalStateError::NewerFormat => {
                f.write_str("the local state was written by a newer version of Leyline")
            }
            LocalStateError::OtherWorkspace => {
                f.write_str("the local state belongs to another workspace or location")
            }
            LocalStateError::Store(error) => write!(f, "the keychain: {error}"),
            LocalStateError::Changed => {
                f.write_str("the local state changed since it was read; nothing was overwritten")
            }
            LocalStateError::ReadOnly => f.write_str("the local state is read-only"),
        }
    }
}

impl std::error::Error for LocalStateError {}

/// Where one workspace's local state is kept in the keychain.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct StoreKey {
    /// The keychain service: always [`StoreKey::SERVICE`].
    pub service: &'static str,
    /// The account: a digest of the location only, so shared data can
    /// never move the state to another item, and no path is used as a
    /// name.
    pub account: String,
    /// A label for people who look at the keychain.
    pub label: String,
}

fn digest_hex(parts: &[&str]) -> String {
    let mut hash = Sha256::new();
    hash.update(LOCAL_STATE_FORMAT.as_bytes());
    for part in parts {
        hash.update((part.len() as u64).to_be_bytes());
        hash.update(part.as_bytes());
    }
    let digest: [u8; 32] = hash.finalize().into();
    digest
        .iter()
        .fold(String::with_capacity(64), |mut text, byte| {
            let _ = write!(text, "{byte:02x}");
            text
        })
}

impl StoreKey {
    /// The keychain service of every local state item.
    pub const SERVICE: &'static str = "Leyline local state";

    /// The key for the workspace this computer opened at `place`: by its
    /// location only. The id and mode are inside the state.
    #[must_use]
    pub fn for_place(place: &WorkspacePlace) -> StoreKey {
        StoreKey::for_location(&place.location)
    }

    /// The key for the state of the workspace opened at `location`.
    #[must_use]
    pub fn for_location(location: &str) -> StoreKey {
        StoreKey {
            service: StoreKey::SERVICE,
            account: digest_hex(&["location", location]),
            label: format!("Leyline: local state for the workspace at {location}"),
        }
    }

    /// The key of the item that names where workspace `id` was last
    /// opened, so a moved folder finds its state.
    #[must_use]
    pub fn for_workspace_id(id: &Id) -> StoreKey {
        StoreKey {
            service: StoreKey::SERVICE,
            account: digest_hex(&["workspace id", id.as_str()]),
            label: format!("Leyline: where workspace {id} was last opened"),
        }
    }

    /// The key of a state item named by its account.
    fn of_account(account: String) -> StoreKey {
        StoreKey {
            service: StoreKey::SERVICE,
            label: String::new(),
            account,
        }
    }
}

/// An error of a [`LocalStateStore`], in words the shell chose. It must not
/// hold the stored bytes.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct StoreError(pub String);

impl fmt::Display for StoreError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

/// The platform's keychain, as the shell supplies it: the Keychain on
/// macOS, Secret Service or `KWallet` on Linux. It reads and writes one
/// item's bytes; the core decides what they hold.
pub trait LocalStateStore {
    /// The bytes of the item, or `None` if there is none.
    ///
    /// # Errors
    ///
    /// If the keychain cannot be read, for example while it is locked.
    fn load(&self, key: &StoreKey) -> Result<Option<Vec<u8>>, StoreError>;

    /// Replaces the item's bytes, or creates it.
    ///
    /// # Errors
    ///
    /// If the keychain cannot be written.
    fn save(&mut self, key: &StoreKey, bytes: &[u8]) -> Result<(), StoreError>;
}

/// The version of a stored state: the SHA-256 of its bytes, or nothing
/// stored yet.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum StoredVersion {
    /// No item existed.
    Absent,
    /// The item's bytes had this digest.
    Digest([u8; 32]),
}

impl StoredVersion {
    fn of(bytes: Option<&[u8]>) -> StoredVersion {
        match bytes {
            None => StoredVersion::Absent,
            Some(bytes) => StoredVersion::Digest(Sha256::digest(bytes).into()),
        }
    }
}

/// A state as it was loaded, with what is needed to save it safely.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Loaded {
    /// The state, and the version it was read from. A new workspace gets an
    /// empty state with [`StoredVersion::Absent`].
    Ready {
        /// The state.
        state: Box<LocalState>,
        /// What was stored when it was read.
        version: StoredVersion,
    },
    /// The stored state belonged to the workspace as it was before: its
    /// id or mode changed (a pull, or a `.git` folder added or removed), or
    /// it was opened at another location. The state is carried over with
    /// [`LocalState::carried_to`]: limits stay and every binding is
    /// dropped. **Save it before using it**, so the next load finds it here.
    CarriedOver {
        /// The carried state, for the place now.
        state: Box<LocalState>,
        /// The place it belonged to.
        from: WorkspacePlace,
        /// What is stored now under this place's key.
        version: StoredVersion,
    },
    /// The stored state could not be used. **Callers must not act as if it
    /// were empty**: nothing may be done automatically, because its stops,
    /// bindings and emergency marks are unknown. It is never overwritten.
    Unreadable(LocalStateError),
}

/// Loads the local state of `place` from `store`.
///
/// The item at `place`'s location is used whatever workspace id or mode it
/// names; if they differ, it is carried over. With no item at the location,
/// the item where the same workspace id was last opened is carried over (a
/// moved folder). Only when neither exists is the state new and empty.
#[must_use]
pub fn load_local_state(store: &dyn LocalStateStore, place: &WorkspacePlace) -> Loaded {
    let key = StoreKey::for_place(place);
    match store.load(&key) {
        Err(error) => Loaded::Unreadable(LocalStateError::Store(error)),
        Ok(Some(bytes)) => match LocalState::decode_stored(&bytes) {
            Ok(state) if state.workspace == *place => Loaded::Ready {
                state: Box::new(state),
                version: StoredVersion::of(Some(&bytes)),
            },
            Ok(state) => Loaded::CarriedOver {
                from: state.workspace.clone(),
                state: Box::new(state.carried_to(place)),
                version: StoredVersion::of(Some(&bytes)),
            },
            Err(error) => Loaded::Unreadable(error),
        },
        Ok(None) => match moved_state(store, place, &key) {
            Ok(Some(state)) => Loaded::CarriedOver {
                from: state.workspace.clone(),
                state: Box::new(state.carried_to(place)),
                version: StoredVersion::Absent,
            },
            Ok(None) => Loaded::Ready {
                state: Box::new(LocalState::new(place.clone())),
                version: StoredVersion::Absent,
            },
            Err(error) => Loaded::Unreadable(error),
        },
    }
}

/// The Vaultwarden accounts that the state saved for `location` maps,
/// under any alias, so their `bw` folders are kept (ADR 0004). The state
/// is read as it is stored, whatever workspace it names, and never
/// carried over or saved. No item maps nothing.
///
/// # Errors
///
/// If the item cannot be read, or is damaged or newer: then which accounts
/// it maps is unknown, and callers keep every `bw` folder.
pub fn stored_vaultwarden_accounts(
    store: &dyn LocalStateStore,
    location: &str,
) -> Result<Vec<VaultwardenAccount>, LocalStateError> {
    match store
        .load(&StoreKey::for_location(location))
        .map_err(LocalStateError::Store)?
    {
        None => Ok(Vec::new()),
        Some(bytes) => Ok(LocalState::decode_stored(&bytes)?
            .vaultwarden
            .into_values()
            .collect()),
    }
}

/// The state of the same workspace id at the location where it was last
/// opened, if that is another one and still holds it.
///
/// # Errors
///
/// If the items cannot be read or are damaged: then nothing is known, and
/// the state must not be taken as new.
fn moved_state(
    store: &dyn LocalStateStore,
    place: &WorkspacePlace,
    key: &StoreKey,
) -> Result<Option<LocalState>, LocalStateError> {
    let Some(account) = store
        .load(&StoreKey::for_workspace_id(&place.id))
        .map_err(LocalStateError::Store)?
    else {
        return Ok(None);
    };
    let account = String::from_utf8(account).map_err(|_| LocalStateError::Damaged)?;
    if account.len() != 64 || !account.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(LocalStateError::Damaged);
    }
    if account == key.account {
        return Ok(None);
    }
    let Some(bytes) = store
        .load(&StoreKey::of_account(account))
        .map_err(LocalStateError::Store)?
    else {
        return Ok(None);
    };
    let state = LocalState::decode_stored(&bytes)?;
    Ok((state.workspace.id == place.id).then_some(state))
}

/// Saves `state` if the stored item is still the `version` it was loaded
/// from, and returns the new version.
///
/// The check reads the item again just before writing. A keychain has no
/// compare-and-swap, so another writer between that read and the write is
/// not detected; Leyline writes local state from one place in the app.
///
/// # Errors
///
/// [`LocalStateError::Changed`] if the item changed, and the store's errors.
pub fn save_local_state(
    store: &mut dyn LocalStateStore,
    state: &LocalState,
    version: StoredVersion,
) -> Result<StoredVersion, LocalStateError> {
    let key = StoreKey::for_place(&state.workspace);
    let now = store.load(&key).map_err(LocalStateError::Store)?;
    if StoredVersion::of(now.as_deref()) != version {
        return Err(LocalStateError::Changed);
    }
    let bytes = state.encode();
    store.save(&key, &bytes).map_err(LocalStateError::Store)?;
    // Where this workspace id was last opened, so a moved folder finds its
    // state. If this fails, the state is saved; a later move would then
    // start without it (the threat model names this limit).
    let _ = store.save(
        &StoreKey::for_workspace_id(&state.workspace.id),
        key.account.as_bytes(),
    );
    Ok(StoredVersion::of(Some(&bytes)))
}

/// A store in memory, for tests and for a shell's own tests.
#[derive(Clone, Debug, Default)]
pub struct MemoryStore {
    items: BTreeMap<String, Vec<u8>>,
}

impl MemoryStore {
    /// An empty store.
    #[must_use]
    pub fn new() -> MemoryStore {
        MemoryStore::default()
    }

    /// Replaces an item's bytes directly, as another program could.
    pub fn put(&mut self, key: &StoreKey, bytes: Vec<u8>) {
        self.items.insert(key.account.clone(), bytes);
    }

    /// The number of items.
    #[must_use]
    pub fn len(&self) -> usize {
        self.items.len()
    }

    /// Whether the store is empty.
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.items.is_empty()
    }
}

impl LocalStateStore for MemoryStore {
    fn load(&self, key: &StoreKey) -> Result<Option<Vec<u8>>, StoreError> {
        Ok(self.items.get(&key.account).cloned())
    }

    fn save(&mut self, key: &StoreKey, bytes: &[u8]) -> Result<(), StoreError> {
        self.items.insert(key.account.clone(), bytes.to_vec());
        Ok(())
    }
}

#[cfg(test)]
mod tests;
