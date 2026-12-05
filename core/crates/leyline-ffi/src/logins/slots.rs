//! Personal login slots, for the settings (ADR 0004).
//!
//! A person sets up what their personal login slots map to on this
//! computer: a user name, one or more methods and a preferred one, and for
//! one resource a whole other login. **Local state only**, saved in the
//! keychain at once; shared data only names slots. **No value goes in or
//! comes back**: a vault entry is named by its vault, id and field, and a
//! key by its fingerprint. Every call here is a person's action.
//!
//! Worker-only: every call that takes `Logins`' lock. The free function
//! `check_slot_login` is allowed on the main thread.

use std::collections::BTreeSet;

use leyline_core::model::{Id, LoginMethod, SecretRef};
use leyline_core::{LocalState, MethodMapping, SlotChange, SlotLogin, SlotProblem, VaultItem};

use super::{Logins, ShownText, State, parse_vault, shown};

/// A method that the shell can set up in a slot. Certificates and tickets
/// stay off until their tests pass (ADR 0004).
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum SlotMethodKind {
    /// A password in a vault entry.
    Password,
    /// An SSH key in the agent.
    Key,
    /// An SSH certificate: shown, never set up from the shell yet.
    Certificate,
    /// A Kerberos ticket: shown, never set up from the shell yet.
    Kerberos,
}

impl From<LoginMethod> for SlotMethodKind {
    fn from(method: LoginMethod) -> Self {
        match method {
            LoginMethod::Password => SlotMethodKind::Password,
            LoginMethod::Key => SlotMethodKind::Key,
            LoginMethod::Certificate => SlotMethodKind::Certificate,
            LoginMethod::Kerberos => SlotMethodKind::Kerberos,
        }
    }
}

impl From<SlotMethodKind> for LoginMethod {
    fn from(kind: SlotMethodKind) -> Self {
        match kind {
            SlotMethodKind::Password => LoginMethod::Password,
            SlotMethodKind::Key => LoginMethod::Key,
            SlotMethodKind::Certificate => LoginMethod::Certificate,
            SlotMethodKind::Kerberos => LoginMethod::Kerberos,
        }
    }
}

/// One method of a slot, as the person sets it up: what is used, never a
/// value.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum SlotMethodValue {
    /// A vault entry chosen in the picker: `kdbx:<alias>` or
    /// `vaultwarden`, its id and the field that holds the password.
    VaultEntry {
        /// `kdbx:<alias>` or `vaultwarden`.
        vault: String,
        /// The entry UUID or item id.
        id: String,
        /// The field.
        field: String,
    },
    /// A key in the SSH agent, by its fingerprint.
    Key {
        /// `SHA256:` and 43 characters of base64.
        fingerprint: String,
    },
}

/// A login that a person gives a slot, or a slot on one resource.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SlotLoginValue {
    /// The user name.
    pub user: String,
    /// The methods, at most one of each.
    pub methods: Vec<SlotMethodValue>,
    /// The method used when shared data names none; one of the methods.
    pub preferred: Option<SlotMethodKind>,
}

/// One method of a slot as it is set up: metadata only.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SlotMethodInfo {
    /// The method.
    pub kind: SlotMethodKind,
    /// For a password: `kdbx:<alias>` or `vaultwarden`.
    pub vault: Option<String>,
    /// For a password: the entry UUID or item id.
    pub item_id: Option<String>,
    /// For a password: the field.
    pub field: Option<String>,
    /// For a key: its fingerprint; for a certificate: its CA's.
    pub fingerprint: Option<String>,
    /// For a certificate or a ticket: its key id or principal, as text.
    pub detail: Option<ShownText>,
}

/// A slot's login, or its login on one resource.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SlotLoginInfo {
    /// The user name, exactly.
    pub user: String,
    /// The same, for people.
    pub shown_user: ShownText,
    /// The methods.
    pub methods: Vec<SlotMethodInfo>,
    /// The preferred method.
    pub preferred: Option<SlotMethodKind>,
}

/// A resource, by its file and name.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SlotResource {
    /// The resource's file.
    pub file: String,
    /// Its name, for people.
    pub name: ShownText,
}

/// A resource's own login for a slot.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SeparateLoginInfo {
    /// The resource, if this workspace still has it; else its id.
    pub resource: Option<SlotResource>,
    /// The resource's id.
    pub resource_id: String,
    /// The login there.
    pub login: SlotLoginInfo,
}

/// Whether a slot can be used.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum SlotStatus {
    /// Not set up on this computer: an entry that names it opens the picker.
    NotSetUp,
    /// Set up, with every method that shared data names for it. On a
    /// resource with its own login for the slot, that login is checked
    /// instead of the slot's.
    SetUp,
    /// Set up, but without a method that shared data names: those entries
    /// open the picker and send nothing.
    MissingMethods {
        /// The methods that shared data names and the login a resource
        /// uses lacks: the slot's, or the resource's own.
        methods: Vec<SlotMethodKind>,
    },
}

/// A personal login slot, for the settings.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct LoginSlotRow {
    /// The slot's name.
    pub name: String,
    /// Whether the workspace's access entries name it.
    pub named_by_workspace: bool,
    /// The resources whose access entries name it, by name.
    pub resources: Vec<SlotResource>,
    /// The methods that shared data names for it.
    pub shared_methods: Vec<SlotMethodKind>,
    /// Whether an emergency entry names it.
    pub emergency: bool,
    /// Whether it is set up.
    pub status: SlotStatus,
    /// Its login, if it is set up.
    pub login: Option<SlotLoginInfo>,
    /// Resources with their own login for it.
    pub separate_logins: Vec<SeparateLoginInfo>,
}

/// Why a slot was not changed, as a stable rule.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum SlotCheck {
    /// The slot's name is not a short name of lowercase letters, digits and
    /// hyphens.
    BadName,
    /// The user name is empty, too long, starts with a hyphen, or holds a
    /// space or a character a shell would read.
    BadUser,
    /// No method.
    NoMethod,
    /// Two methods of one kind.
    TwoOfOneMethod,
    /// The preferred method is not one of the methods.
    PreferredMissing,
    /// A key fingerprint that is not `SHA256:` and 43 characters of base64.
    BadFingerprint,
    /// A vault that is not `kdbx:<alias>` or `vaultwarden`, or an alias
    /// that is not a short name.
    BadVault,
    /// A vault entry without an id.
    BadItem,
    /// A certificate or ticket with an empty part.
    BadCertificateOrTicket,
    /// A resource's own login for a slot that is not set up.
    NotSetUp,
}

impl From<SlotProblem> for SlotCheck {
    fn from(problem: SlotProblem) -> Self {
        match problem {
            SlotProblem::BadName => SlotCheck::BadName,
            SlotProblem::BadUser => SlotCheck::BadUser,
            SlotProblem::NoMethod => SlotCheck::NoMethod,
            SlotProblem::TwoOfOneMethod(_) => SlotCheck::TwoOfOneMethod,
            SlotProblem::PreferredMissing(_) => SlotCheck::PreferredMissing,
            SlotProblem::BadFingerprint => SlotCheck::BadFingerprint,
            SlotProblem::BadVaultAlias => SlotCheck::BadVault,
            SlotProblem::BadItem => SlotCheck::BadItem,
            SlotProblem::BadCertificateOrTicket => SlotCheck::BadCertificateOrTicket,
            SlotProblem::NotSetUp => SlotCheck::NotSetUp,
        }
    }
}

/// Why a slot was not changed. Nothing changed.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Error)]
pub enum SlotFailure {
    /// The login breaks a rule.
    Invalid {
        /// Which rule.
        check: SlotCheck,
    },
    /// The resource's file is not a resource of this workspace.
    UnknownResource,
    /// Local state could not be saved; the slot is as it was.
    LocalState {
        /// What happened.
        message: String,
    },
}

impl std::fmt::Display for SlotFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for SlotFailure {}

/// What changing a slot did.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SlotSaved {
    /// Whether the slot changed; the same login again changes nothing.
    pub changed: bool,
    /// How many confirmed uses were dropped: each asks a person again (ADR
    /// 0004: a new mapping asks again).
    pub dropped_bindings: u32,
    /// How many remembered choices and local defaults from the slot were
    /// dropped, because the slot no longer gives them.
    pub dropped_logins: u32,
}

fn invalid(problem: SlotProblem) -> SlotFailure {
    SlotFailure::Invalid {
        check: problem.into(),
    }
}

fn mapping_of(value: SlotMethodValue) -> Result<MethodMapping, SlotFailure> {
    match value {
        SlotMethodValue::VaultEntry { vault, id, field } => {
            let reference = match parse_vault(&vault) {
                Some(leyline_core::VaultId::Kdbx(alias)) => SecretRef::Keepass {
                    database: alias,
                    entry: Id(id),
                    field: Some(field).filter(|f| !f.is_empty()),
                },
                // References name no Vaultwarden alias yet: the default
                // account only.
                Some(leyline_core::VaultId::Vaultwarden(None)) => SecretRef::Vaultwarden {
                    item: Id(id),
                    field: Some(field).filter(|f| !f.is_empty()),
                },
                _ => {
                    return Err(SlotFailure::Invalid {
                        check: SlotCheck::BadVault,
                    });
                }
            };
            let item = VaultItem::new(reference).map_err(|_| SlotFailure::Invalid {
                check: SlotCheck::BadItem,
            })?;
            Ok(MethodMapping::Password { item })
        }
        SlotMethodValue::Key { fingerprint } => Ok(MethodMapping::Key { fingerprint }),
    }
}

fn login_of(value: SlotLoginValue) -> Result<SlotLogin, SlotFailure> {
    let methods = value
        .methods
        .into_iter()
        .map(mapping_of)
        .collect::<Result<Vec<_>, _>>()?;
    Ok(SlotLogin {
        user: value.user,
        methods,
        preferred: value.preferred.map(Into::into),
    })
}

fn method_info(mapping: &MethodMapping) -> SlotMethodInfo {
    let empty = SlotMethodInfo {
        kind: mapping.method().into(),
        vault: None,
        item_id: None,
        field: None,
        fingerprint: None,
        detail: None,
    };
    match mapping {
        MethodMapping::Password { item } => {
            let (vault, id) = match item.reference() {
                SecretRef::Keepass {
                    database, entry, ..
                } => (format!("kdbx:{database}"), entry.0.clone()),
                SecretRef::Vaultwarden { item, .. } => ("vaultwarden".to_owned(), item.0.clone()),
                SecretRef::Local { slot } => (format!("local:{slot}"), String::new()),
            };
            SlotMethodInfo {
                vault: Some(vault),
                item_id: Some(id),
                field: item.reference().field().map(str::to_owned),
                ..empty
            }
        }
        MethodMapping::Key { fingerprint } => SlotMethodInfo {
            fingerprint: Some(fingerprint.clone()),
            ..empty
        },
        MethodMapping::Certificate { identity } => SlotMethodInfo {
            fingerprint: Some(identity.ca_fingerprint.clone()),
            detail: Some(shown(&identity.key_id)),
            ..empty
        },
        MethodMapping::Kerberos { principal, .. } => SlotMethodInfo {
            detail: Some(shown(principal)),
            ..empty
        },
    }
}

fn login_info(
    user: &str,
    methods: &[MethodMapping],
    preferred: Option<LoginMethod>,
) -> SlotLoginInfo {
    SlotLoginInfo {
        user: user.to_owned(),
        shown_user: shown(user),
        methods: methods.iter().map(method_info).collect(),
        preferred: preferred.map(Into::into),
    }
}

fn saved(change: SlotChange) -> SlotSaved {
    SlotSaved {
        changed: change.changed,
        dropped_bindings: u32::try_from(change.dropped_bindings).unwrap_or(u32::MAX),
        dropped_logins: u32::try_from(change.dropped_logins).unwrap_or(u32::MAX),
    }
}

impl State {
    /// The id of the resource in `file`, if it is one of this workspace.
    pub(super) fn resource_id(&self, file: &str) -> Option<Id> {
        let core = self.workspace.view.workspace();
        core.documents()
            .iter()
            .find(|d| d.path == file)
            .and_then(|d| d.object_file())
            .filter(|f| f.kind == Some(leyline_core::model::Kind::Resource))
            .and_then(|f| f.id())
            .map(|id| Id(id.to_owned()))
    }

    fn slot_resource(&self, id: &Id) -> Option<SlotResource> {
        let file = self.workspace.view.resource_file(id.as_str())?;
        let name = self
            .workspace
            .view
            .workspace()
            .resolve_resource(id)
            .map_or_else(|_| file.clone(), |r| r.name);
        Some(SlotResource {
            file,
            name: shown(&name),
        })
    }

    /// Saves a changed slot at once, or puts the state back; then
    /// confirmation steps through the slot that wait for a click are
    /// dropped, so a screen shown before the change cannot bind it.
    fn after_slot_change(
        &mut self,
        name: &str,
        before: LocalState,
        change: SlotChange,
    ) -> Result<SlotSaved, SlotFailure> {
        if !change.changed {
            return Ok(saved(change));
        }
        if let Err(e) = self.save() {
            self.opened.local = before;
            return Err(SlotFailure::LocalState {
                message: e.to_string(),
            });
        }
        self.pending.retain(|_, pending| {
            pending
                .binding()
                .is_none_or(|binding| binding.slot.as_deref() != Some(name))
        });
        Ok(saved(change))
    }
}

/// Keeps a slot's certificate and ticket mappings, which the shell cannot
/// set up yet, when the person changes its other methods.
fn with_kept_methods(local: &LocalState, name: &str, mut login: SlotLogin) -> SlotLogin {
    if let Some(slot) = local.login_slots.get(name) {
        let given: BTreeSet<LoginMethod> =
            login.methods.iter().map(MethodMapping::method).collect();
        login.methods.extend(
            slot.methods
                .iter()
                .filter(|m| {
                    matches!(
                        m,
                        MethodMapping::Certificate { .. } | MethodMapping::Kerberos { .. }
                    ) && !given.contains(&m.method())
                })
                .cloned(),
        );
    }
    login
}

// UniFFI passes strings by value.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl Logins {
    /// Every personal login slot that the workspace's access entries name,
    /// and every slot this person set up, with whether each is set up and
    /// its login (metadata only). By name. Worker-only.
    pub fn login_slots(&self) -> Vec<LoginSlotRow> {
        let state = self.lock();
        let named = leyline_core::named_login_slots(state.workspace.view.workspace());
        let local = &state.opened.local;
        let mut all: BTreeSet<String> = named.keys().cloned().collect();
        all.extend(local.login_slots.keys().cloned());
        let empty = leyline_core::NamedSlot::default();
        all.into_iter()
            .map(|name| {
                let uses = named.get(&name).unwrap_or(&empty);
                let slot = local.login_slots.get(&name);
                let status = match slot {
                    None => SlotStatus::NotSetUp,
                    Some(slot) => {
                        // Each resource uses its separate login, if it has
                        // one, in place of the slot: a method is missing
                        // when the login a resource uses lacks it there.
                        let missing: BTreeSet<LoginMethod> = uses
                            .methods_by_resource
                            .iter()
                            .flat_map(|(id, methods)| {
                                let login = slot.for_resource(id);
                                methods.iter().filter(move |m| login.method(**m).is_none())
                            })
                            .copied()
                            .collect();
                        let missing: Vec<SlotMethodKind> =
                            missing.into_iter().map(Into::into).collect();
                        if missing.is_empty() {
                            SlotStatus::SetUp
                        } else {
                            SlotStatus::MissingMethods { methods: missing }
                        }
                    }
                };
                let mut resources: Vec<SlotResource> = uses
                    .resources
                    .iter()
                    .filter_map(|id| state.slot_resource(id))
                    .collect();
                resources.sort_by_key(|r| r.name.text.to_lowercase());
                let separate_logins = slot.map_or_else(Vec::new, |slot| {
                    slot.resources
                        .iter()
                        .map(|(id, own)| SeparateLoginInfo {
                            resource: state.slot_resource(id),
                            resource_id: id.0.clone(),
                            login: login_info(&own.user, &own.methods, own.preferred),
                        })
                        .collect()
                });
                LoginSlotRow {
                    named_by_workspace: named.contains_key(&name),
                    resources,
                    shared_methods: uses.methods.iter().map(|m| (*m).into()).collect(),
                    emergency: uses.emergency,
                    status,
                    login: slot.map(|s| login_info(&s.user, &s.methods, s.preferred)),
                    separate_logins,
                    name,
                }
            })
            .collect()
    }

    /// A person set up slot `name` on this computer: its user name,
    /// methods and preferred method. Local state only, saved in the
    /// keychain at once. Its preferences for single resources, its `sudo`
    /// item, its resources' own logins, and its certificate and ticket
    /// mappings (which the shell cannot set up yet) are kept. What the slot
    /// no longer gives is dropped: confirmed uses, remembered choices and
    /// defaults (ADR 0004: a new mapping asks again). Emergency limits
    /// stay. Worker-only.
    ///
    /// # Errors
    ///
    /// See [`SlotFailure`]; nothing changed.
    pub fn set_login_slot(
        &self,
        name: String,
        login: SlotLoginValue,
    ) -> Result<SlotSaved, SlotFailure> {
        let login = login_of(login)?;
        let mut state = self.lock();
        let before = state.opened.local.clone();
        let login = with_kept_methods(&before, &name, login);
        let change = state
            .opened
            .local
            .set_login_slot(&name, login)
            .map_err(invalid)?;
        state.after_slot_change(&name, before, change)
    }

    /// A person removed slot `name` and its resources' own logins: saved at
    /// once; every confirmed use, remembered choice and default from it is
    /// dropped. Emergency limits and stops stay. Worker-only.
    ///
    /// # Errors
    ///
    /// See [`SlotFailure`]; nothing changed.
    pub fn remove_login_slot(&self, name: String) -> Result<SlotSaved, SlotFailure> {
        let mut state = self.lock();
        let before = state.opened.local.clone();
        let change = state.opened.local.remove_login_slot(&name);
        state.after_slot_change(&name, before, change)
    }

    /// A person gave the resource in `resource_file` its own login for slot
    /// `name`, which replaces the whole slot there (ADR 0004: "it can differ
    /// for one resource"). Saved at once. Worker-only.
    ///
    /// # Errors
    ///
    /// See [`SlotFailure`]; nothing changed.
    pub fn set_separate_login(
        &self,
        name: String,
        resource_file: String,
        login: SlotLoginValue,
    ) -> Result<SlotSaved, SlotFailure> {
        let login = login_of(login)?;
        let mut state = self.lock();
        let resource = state
            .resource_id(&resource_file)
            .ok_or(SlotFailure::UnknownResource)?;
        let before = state.opened.local.clone();
        let change = state
            .opened
            .local
            .set_separate_login(&name, &resource, login)
            .map_err(invalid)?;
        state.after_slot_change(&name, before, change)
    }

    /// A person removed a resource's own login for slot `name`: the slot is
    /// used there again. `resource` is the resource's file, or its id for a
    /// resource this workspace no longer has. Saved at once. Worker-only.
    ///
    /// # Errors
    ///
    /// See [`SlotFailure`]; nothing changed.
    pub fn remove_separate_login(
        &self,
        name: String,
        resource: String,
    ) -> Result<SlotSaved, SlotFailure> {
        let mut state = self.lock();
        let id = state.resource_id(&resource).unwrap_or(Id(resource));
        let before = state.opened.local.clone();
        let change = state.opened.local.remove_separate_login(&name, &id);
        state.after_slot_change(&name, before, change)
    }
}

/// The core's rules for a slot's login, without saving: `None`, or the
/// first rule it breaks. Main thread allowed.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn check_slot_login(name: String, login: SlotLoginValue) -> Option<SlotCheck> {
    if !leyline_core::slot_name_is_valid(&name) {
        return Some(SlotCheck::BadName);
    }
    match login_of(login) {
        Err(SlotFailure::Invalid { check }) => Some(check),
        Err(_) => Some(SlotCheck::BadItem),
        Ok(login) => login.check().err().map(Into::into),
    }
}
