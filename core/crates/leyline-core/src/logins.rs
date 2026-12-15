//! Choosing a login: auto, the picker and manual entry (ADR 0004).
//!
//! This module decides; it reads nothing and starts nothing. It sees shared
//! data through [`ResolvedResource`], the person's own state through
//! [`LocalState`], vaults and the agent through [`VaultView`] and
//! [`AgentView`], which give metadata only, and returns the next step: a
//! confirmation, the picker, unlocking, typing a password, a refusal, or one
//! attempt that is ready ([`ReadyAttempt`]). With the `vault` feature, a ready
//! attempt becomes a single-use permit for its exact target, and only that
//! permit can read a vault value.
//!
//! The rules, in the order they apply, are in `core/README.md` ("Logins").

#[cfg(feature = "vault")]
use std::collections::BTreeMap;
use std::collections::BTreeSet;
#[cfg(feature = "vault")]
use std::fmt;
#[cfg(feature = "vault")]
use std::time::Duration;
#[cfg(feature = "vault")]
use std::time::Instant;

use sha2::{Digest, Sha256};

use crate::binding::{
    Binding, Credential, Peer, Purpose, TargetIdentity, VaultItem, WorkspacePlace,
};
use crate::emergency::{EmergencyUse, Observed};
use crate::local::{AccessKey, EmergencyAccount, KeySlot, LocalLogin, LocalState, MethodMapping};
use crate::model::{Id, KeyRef, Login, LoginMethod, Protocol, SecretRef};
use crate::resolve::{Level, Resolved, ResolvedAccess, ResolvedResource};
use crate::vault::{AgentView, MetadataText, RefState, VaultId, VaultView};

/// One connection, as the caller numbers them. A typed password belongs to
/// one connection.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct ConnectionId(pub u64);

/// The login methods that this platform allows. Certificates and Kerberos
/// stay off until their tests pass (ADR 0004).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MethodsOn(BTreeSet<LoginMethod>);

impl MethodsOn {
    /// Exactly these methods.
    #[must_use]
    pub fn only(methods: &[LoginMethod]) -> MethodsOn {
        MethodsOn(methods.iter().copied().collect())
    }

    /// Whether `method` is allowed.
    #[must_use]
    pub fn allows(&self, method: LoginMethod) -> bool {
        self.0.contains(&method)
    }
}

impl Default for MethodsOn {
    fn default() -> Self {
        MethodsOn::only(&[LoginMethod::Password, LoginMethod::Key])
    }
}

/// Where the connection goes, as the route and identity checks found it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Target {
    /// The host name or address.
    pub address: String,
    /// The port the program will use.
    pub port: u16,
    /// The route, if one was checked.
    pub route: Option<Id>,
    /// The confirmed VPN peer, if any.
    pub peer: Option<Peer>,
    /// The confirmed identity, or that there is none to verify.
    pub identity: TargetIdentity,
}

/// Who asks for a login. Only a person confirms, picks or types; every
/// other caller can use only what a person already bound (ADR 0004,
/// ADR 0006). A login from the picker exists only inside a person's action,
/// so no other caller can carry one:
///
/// ```compile_fail
/// # use leyline_core::{Caller, Picked, UsableLogin};
/// let picked = Picked { login: UsableLogin::typed("root"), remember: false, emergency_confirmed: true };
/// let caller = Caller::Reconnect(picked);
/// ```
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Caller {
    /// A person's click.
    Person(PersonAction),
    /// An approved plan.
    Plan(ApprovedPlan),
    /// Reconnecting a session.
    Reconnect,
    /// A background read, such as the status strip.
    BackgroundRead,
    /// A connector.
    Connector,
    /// Delegated work.
    Delegation,
    /// Claude under a read grant.
    ReadGrant,
}

impl Caller {
    fn is_person(&self) -> bool {
        matches!(self, Caller::Person(_))
    }
}

/// What a person did.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PersonAction {
    /// Connect, letting auto choose.
    Connect,
    /// Try again after a rejected login.
    TryAgain,
    /// Open the picker on request (**Log in as…**), whatever auto would
    /// use: the way a person chooses an emergency login, or any other one
    /// (ADR 0004). Nothing is chosen or read yet.
    LogInAs,
    /// Use a login from the picker or typed by hand. Only a person can pick,
    /// so no other caller can carry a `Picked`.
    Pick(Box<Picked>),
}

/// A login that a person chose in the picker, or typed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Picked {
    /// The login.
    pub login: UsableLogin,
    /// Whether to remember it for this access entry.
    pub remember: bool,
    /// Whether the person confirmed the emergency screen for this
    /// connection.
    pub emergency_confirmed: bool,
}

/// A plan that a person approved. Only the core's own approval record makes
/// one, from the screen the person saw, so no shell can claim that a plan
/// showed the emergency account. Plans come in a later phase; until then
/// none can be made outside the core's tests.
///
/// ```compile_fail
/// let plan = leyline_core::ApprovedPlan { shows_emergency_account: true };
/// ```
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ApprovedPlan {
    shows_emergency_account: bool,
}

impl ApprovedPlan {
    #[cfg(test)]
    pub(crate) fn approved(shows_emergency_account: bool) -> ApprovedPlan {
        ApprovedPlan {
            shows_emergency_account,
        }
    }
}

/// One account and one method, after mapping: the glossary's login.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct UsableLogin {
    /// The user name.
    pub user: String,
    /// The one method.
    pub method: LoginMethod,
    /// What it uses. `None` only for a password that the person types.
    pub mapping: Option<MethodMapping>,
    /// The local slot it was mapped from, if any.
    pub slot: Option<String>,
    /// Where it came from.
    pub origin: LoginOrigin,
    /// The account's password for `sudo`, if the login has one. Never read
    /// for logging in.
    pub sudo: Option<VaultItem>,
}

impl UsableLogin {
    /// A password that the person types for `user`.
    #[must_use]
    pub fn typed(user: &str) -> UsableLogin {
        UsableLogin {
            user: user.to_owned(),
            method: LoginMethod::Password,
            mapping: None,
            slot: None,
            origin: LoginOrigin::Manual,
            sudo: None,
        }
    }

    /// A login from the picker or typed by hand, with what it uses.
    #[must_use]
    pub fn picked(user: &str, mapping: MethodMapping, origin: LoginOrigin) -> UsableLogin {
        UsableLogin {
            user: user.to_owned(),
            method: mapping.method(),
            mapping: Some(mapping),
            slot: None,
            origin,
            sudo: None,
        }
    }

    fn from_local(login: &LocalLogin, origin: LoginOrigin) -> UsableLogin {
        UsableLogin {
            user: login.user.clone(),
            method: login.mapping.method(),
            mapping: Some(login.mapping.clone()),
            slot: login.slot.clone(),
            origin,
            sudo: None,
        }
    }

    /// What a binding records as used, if anything is bound.
    fn credential(&self, address: &str) -> Option<Credential> {
        Some(match self.mapping.as_ref()? {
            MethodMapping::Password { item } => Credential::Vault { item: item.clone() },
            MethodMapping::Key { fingerprint } => Credential::Key {
                fingerprint: fingerprint.clone(),
            },
            MethodMapping::Certificate { identity } => Credential::Certificate(identity.clone()),
            MethodMapping::Kerberos { principal, cache } => Credential::Ticket {
                principal: principal.clone(),
                cache: cache.clone(),
                service: format!("host/{address}"),
            },
        })
    }
}

/// Where a login came from.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LoginOrigin {
    /// The choice remembered for this access entry.
    Remembered,
    /// The suggestion in shared data, from this level.
    Suggestion(Level),
    /// The person's own default for this resource.
    ResourceDefault,
    /// The person's own default for the space.
    SpaceDefault,
    /// The picker.
    Picker,
    /// Typed by the person.
    Manual,
}

/// What comes next.
#[derive(Debug)]
pub enum Next {
    /// A person confirms this exact use once: the binding, and the first use
    /// on this target, in one click.
    Confirm {
        /// The login.
        login: UsableLogin,
        /// What is confirmed.
        binding: Binding,
        /// The account, as it can be shown.
        account: MetadataText,
    },
    /// A person confirms a connection with emergency access. On the first
    /// use the same screen shows the binding, and one click confirms both,
    /// so emergency access is asked once per connection (issue #5).
    ConfirmEmergency {
        /// The login.
        login: UsableLogin,
        /// What the screen shows.
        screen: EmergencyScreen,
        /// The binding to confirm with it, when this use is not bound yet.
        binding: Option<Binding>,
    },
    /// The vault must be unlocked first.
    Unlock {
        /// The vault.
        vault: VaultId,
    },
    /// The picker opens.
    Picker {
        /// Why.
        reason: PickerReason,
        /// A user name to fill in, if shared data gives one.
        prefill_user: Option<String>,
    },
    /// The person types the password for this connection.
    TypePassword {
        /// The user name.
        user: String,
        /// The connection.
        connection: ConnectionId,
    },
    /// Nothing is sent.
    Refused(RefusedReason),
    /// One attempt, with one user name and one method.
    Ready(ReadyAttempt),
}

/// What the emergency screen shows.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct EmergencyScreen {
    /// The target's address.
    pub target: String,
    /// The port the program will use, shown with the address on every
    /// use, as the binding shows it on the first.
    pub port: u16,
    /// The account.
    pub account: MetadataText,
    /// The access entry.
    pub access: String,
}

/// Why the picker opens.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PickerReason {
    /// The entry was stopped after a rejected login.
    Stopped,
    /// Nothing suggests a login, and there is no local default.
    NothingToUse,
    /// A level that could set the login cannot be read.
    SuggestionUnknown,
    /// This slot is not mapped on this computer.
    SlotNotMapped(String),
    /// Shared data or the person's preference names a method the slot does
    /// not have.
    MethodNotInSlot(LoginMethod),
    /// The slot has no method.
    SlotHasNoMethod,
    /// A shared login gives only a user name.
    UserOnly,
    /// Neither shared data nor the vault item gives a user name.
    NoUserName,
    /// The vault item's user name differs from the shared login's.
    ItemUserDiffers,
    /// The vault item is missing.
    ItemMissing,
    /// The vault item was deleted.
    ItemDeleted,
    /// More than one vault item has this id.
    ItemAmbiguous,
    /// No vault is mapped for the item's alias.
    VaultNotMapped,
    /// The vault cannot be reached.
    VaultUnavailable,
    /// A former emergency login waits to be chosen again.
    ChooseAgain,
    /// The method is off on this platform.
    MethodOff(LoginMethod),
    /// The access entry logs in with a password only (web and RDP), and the
    /// login's method is another one.
    PasswordOnly(LoginMethod),
    /// The key is not in the agent.
    KeyNotInAgent,
    /// A person asked for the picker (**Log in as…**).
    PersonAsked,
}

/// Why nothing is sent.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RefusedReason {
    /// `sudo` passwords stay off (ADR 0004, ADR 0006).
    SudoOff,
    /// A password goes into a web page only at an origin whose TLS
    /// identity the shell confirmed in the same flow: a certificate that
    /// the system trusts, or a key that the person confirmed (ADR 0004,
    /// "Web logins"). Plain HTTP has no identity, and ADR 0004 allows a
    /// password there only after route and peer checks, which are not
    /// built yet, so it is refused too.
    WebIdentityNotConfirmed,
    /// A password goes to an RDP server only when its TLS key was
    /// confirmed for this connection, address and port: the person
    /// confirmed it on first use, and the session checks that the server
    /// presents it before the password goes (ADR 0004: the binding names
    /// the target's identity).
    RdpIdentityNotConfirmed,
    /// Only a person's click fills a web login: never a plan, delegated
    /// work, a reconnect, a background read, a connector or Claude (ADR
    /// 0004, "Web logins": Claude cannot fill in or submit this login).
    WebOnlyForAPerson,
    /// Telnet is plain text: the person types any login at the device, and
    /// no login ever comes from a vault.
    PlainTextTypedOnly,
    /// VNC opens outside Leyline (the system's viewer), which sends no login.
    OpensOutsideLeyline,
    /// This access entry has no login (`mcp`).
    NoLogin,
    /// The resource has no access entry with this id.
    NoSuchAccess,
    /// The entry was stopped after a rejected login, and only a person can
    /// try again.
    Stopped,
    /// Emergency access is never used automatically.
    EmergencyNeverAutomatic,
    /// The program cannot take a password safely (`WinBox`).
    ProgramTakesNoPassword,
    /// A password goes to an SSH target only after its host key was
    /// confirmed in the same flow (decided on 2026-12-02).
    HostKeyNotConfirmed,
    /// The workspace's emergency marks were not remembered for this
    /// workspace and location before choosing.
    NotObserved,
    /// The next step needs a person, and the caller is not one.
    NeedsPerson(PersonStep),
}

/// A step that only a person can take.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PersonStep {
    /// Confirm a binding.
    Confirm,
    /// Confirm emergency access.
    ConfirmEmergency,
    /// Unlock a vault.
    Unlock(VaultId),
    /// Choose in the picker.
    Picker(PickerReason),
    /// Type a password.
    TypePassword,
}

/// One attempt that every check allowed. It cannot be copied, and it is
/// used up by recording its result or, with the `vault` feature, by turning
/// it into a permit.
#[derive(Debug)]
pub struct ReadyAttempt {
    login: UsableLogin,
    binding: Option<Binding>,
    access: AccessKey,
    connection: ConnectionId,
    address: String,
    port: u16,
    generation: u64,
    person: bool,
    remember: bool,
    emergency: bool,
    #[cfg_attr(
        not(feature = "vault"),
        expect(
            dead_code,
            reason = "only a permit, behind feature `vault`, uses the target"
        )
    )]
    target: [u8; 32],
}

impl ReadyAttempt {
    /// The login.
    #[must_use]
    pub fn login(&self) -> &UsableLogin {
        &self.login
    }

    /// The confirmed binding, or `None` for a typed password.
    #[must_use]
    pub fn binding(&self) -> Option<&Binding> {
        self.binding.as_ref()
    }

    /// The access entry.
    #[must_use]
    pub fn access(&self) -> &AccessKey {
        &self.access
    }

    /// The connection.
    #[must_use]
    pub fn connection(&self) -> ConnectionId {
        self.connection
    }

    /// The generation of the workspace load it was chosen in.
    #[must_use]
    pub fn generation(&self) -> u64 {
        self.generation
    }

    /// Whether it is emergency access.
    #[must_use]
    pub fn emergency(&self) -> bool {
        self.emergency
    }
}

/// The server's answer to one attempt.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AttemptResult {
    /// The login worked.
    Accepted,
    /// The server rejected it.
    Rejected,
    /// It is not known, for example the connection dropped. Treated as
    /// rejected: auto stops.
    Unknown,
}

/// One request for the next step.
#[derive(Clone, Debug)]
pub struct Request<'a> {
    /// The resource, with inherited values.
    pub resource: &'a ResolvedResource,
    /// The access entry's id.
    pub access: &'a str,
    /// Where the connection goes.
    pub target: &'a Target,
    /// The workspace as this computer opened it.
    pub place: &'a WorkspacePlace,
    /// Proof that this computer remembered the workspace's emergency marks
    /// before choosing (`crate::open_for_logins`).
    pub observed: &'a Observed,
    /// Who asks.
    pub caller: Caller,
    /// Logging in, or `sudo`.
    pub purpose: Purpose,
    /// The connection.
    pub connection: ConnectionId,
}

/// Chooses logins. It keeps the permits it issued and the passwords that
/// people typed, nothing else; local state is passed in.
#[derive(Debug, Default)]
pub struct LoginChooser {
    methods: MethodsOn,
    #[cfg(feature = "vault")]
    issuer: leyline_sealed::PermitIssuer,
    #[cfg(feature = "vault")]
    typed: std::sync::Arc<std::sync::Mutex<TypedPasswords>>,
}

impl LoginChooser {
    /// A chooser that allows `methods`.
    #[must_use]
    pub fn new(methods: MethodsOn) -> LoginChooser {
        LoginChooser {
            methods,
            #[cfg(feature = "vault")]
            issuer: leyline_sealed::PermitIssuer::new(),
            #[cfg(feature = "vault")]
            typed: std::sync::Arc::default(),
        }
    }

    /// The next step for `request`.
    #[must_use]
    pub fn next(
        &self,
        local: &LocalState,
        request: &Request<'_>,
        vaults: &dyn VaultView,
        agent: &dyn AgentView,
    ) -> Next {
        let step = self.decide(local, request, vaults, agent);
        if request.caller.is_person() {
            return step;
        }
        // Every caller but a person can only use what a person bound.
        let needs = match step {
            Next::Ready(_) | Next::Refused(_) => return step,
            Next::Confirm { .. } => PersonStep::Confirm,
            Next::ConfirmEmergency { .. } => PersonStep::ConfirmEmergency,
            Next::Unlock { vault } => PersonStep::Unlock(vault),
            Next::Picker { reason, .. } => PersonStep::Picker(reason),
            Next::TypePassword { .. } => PersonStep::TypePassword,
        };
        Next::Refused(RefusedReason::NeedsPerson(needs))
    }

    #[expect(
        clippy::too_many_lines,
        reason = "the rules read in one place, in the order core/README.md lists them"
    )]
    fn decide(
        &self,
        local: &LocalState,
        request: &Request<'_>,
        vaults: &dyn VaultView,
        agent: &dyn AgentView,
    ) -> Next {
        let Request {
            resource,
            access: access_id,
            target,
            place,
            observed,
            ref caller,
            purpose,
            connection,
        } = *request;
        let person = caller.is_person();

        // The emergency marks of this workspace must be remembered first.
        if !observed.covers(place) {
            return Next::Refused(RefusedReason::NotObserved);
        }

        // 0. `sudo` passwords stay off.
        if purpose == Purpose::Sudo {
            return Next::Refused(RefusedReason::SudoOff);
        }
        let Some(access) = resource.access.iter().find(|a| a.id == *access_id) else {
            return Next::Refused(RefusedReason::NoSuchAccess);
        };
        // 1. `mcp` has no login; Telnet is typed by the person, and VNC
        // opens outside. SFTP runs over SSH and follows SSH's rules. Web
        // logins follow the rules below, with their own for identity (8b).
        match access.protocol {
            Protocol::Telnet => return Next::Refused(RefusedReason::PlainTextTypedOnly),
            Protocol::Vnc => return Next::Refused(RefusedReason::OpensOutsideLeyline),
            Protocol::Mcp => return Next::Refused(RefusedReason::NoLogin),
            Protocol::Ssh | Protocol::Sftp | Protocol::Web | Protocol::Rdp | Protocol::Winbox => {}
        }
        if access.protocol == Protocol::Web && !person {
            return Next::Refused(RefusedReason::WebOnlyForAPerson);
        }
        let key = AccessKey {
            resource: resource.id.clone(),
            access: access.id.clone(),
        };
        let picked = match caller {
            Caller::Person(PersonAction::Pick(picked)) => Some(picked),
            _ => None,
        };

        // 1a. A person asked for the picker: it opens, also for a stopped
        // or an emergency entry. Only what the person then chooses goes
        // through the rules below.
        if matches!(caller, Caller::Person(PersonAction::LogInAs)) {
            return picker(PickerReason::PersonAsked, None);
        }

        // 2. Stopped after a rejected login.
        if local.is_stopped(&key) {
            match caller {
                Caller::Person(PersonAction::Connect) => {
                    return picker(PickerReason::Stopped, None);
                }
                Caller::Person(_) => {}
                _ => return Next::Refused(RefusedReason::Stopped),
            }
        }

        // 3. An entry marked emergency, now or before, is never automatic.
        let marked = access.emergency || local.emergency.entries.contains(&key);
        if marked && picked.is_none() {
            let plan_shows = matches!(caller, Caller::Plan(plan) if plan.shows_emergency_account);
            if !plan_shows {
                return Next::Refused(RefusedReason::EmergencyNeverAutomatic);
            }
        }

        // 4 and 5. The first login that exists, and never the next one.
        let login = match picked {
            Some(picked) => picked.login.clone(),
            None => match LoginChooser::candidate(local, resource, access, &key, vaults, person) {
                Ok(login) => login,
                Err(step) => return *step,
            },
        };

        // 6. A former emergency login waits until a person chooses it again.
        // A vault entry that is an emergency account's secret on this
        // resource is listed apart in the picker
        // (`EmergencyRecord::names_item`), so choosing it there takes the
        // emergency path here too: the shell's choice cannot make it an
        // ordinary login. On another resource it is an ordinary login (ADR
        // 0004 recognises an account on its resource only).
        let account_marked = is_emergency_account(local, &resource.id, &login)
            || picked_emergency_item(local, &resource.id, &login);
        if picked.is_none() && is_waiting_for_rechoice(local, &resource.id, &login) {
            return picker(PickerReason::ChooseAgain, None);
        }

        // 7. The method must be on.
        if !self.methods.allows(login.method) {
            return picker(PickerReason::MethodOff(login.method), None);
        }

        // 7a. A web page and an RDP server take only a user name and a
        // password: a key, certificate or ticket cannot be used there.
        if password_only(access.protocol) && login.method != LoginMethod::Password {
            return picker(PickerReason::PasswordOnly(login.method), None);
        }

        // 8. `WinBox` gets no password, whichever way it was chosen.
        if access.protocol == Protocol::Winbox && login.method == LoginMethod::Password {
            return Next::Refused(RefusedReason::ProgramTakesNoPassword);
        }

        // 8a. An SSH (or SFTP) password goes only to a target whose host
        // key was confirmed in this flow (decided on 2026-12-02). Nothing is
        // read.
        if over_ssh(access.protocol)
            && login.method == LoginMethod::Password
            && !matches!(target.identity, TargetIdentity::SshHostKey { .. })
        {
            return Next::Refused(RefusedReason::HostKeyNotConfirmed);
        }

        // 8b. A web password goes only to an origin whose TLS identity was
        // confirmed in this flow; the binding then names it (protocol,
        // address, port and the key, which only HTTPS has). Plain HTTP
        // reports no identity and is refused: ADR 0004 allows it only
        // after route and peer checks, which are not built yet. Nothing is
        // read.
        if access.protocol == Protocol::Web
            && !matches!(target.identity, TargetIdentity::TlsSpki { .. })
        {
            return Next::Refused(RefusedReason::WebIdentityNotConfirmed);
        }

        // 8c. An RDP password goes only to a server whose TLS key was
        // confirmed for this connection; the binding then names that key.
        // The shell's session checks the key again in every attempt before
        // the core writes the password. Nothing is read.
        if access.protocol == Protocol::Rdp
            && login.method == LoginMethod::Password
            && !matches!(target.identity, TargetIdentity::TlsSpki { .. })
        {
            return Next::Refused(RefusedReason::RdpIdentityNotConfirmed);
        }

        // 9. Emergency access, by the entry or by the account. Every caller
        // but a person's pick or a plan that shows the account is refused
        // here; a pick not yet confirmed is asked after rule 10, as the last
        // step before the attempt, so that nothing between the screen and
        // the attempt calls again without the confirmation (issue #5).
        let emergency = marked || account_marked;
        let mut ask_emergency = false;
        if emergency {
            match caller {
                Caller::Person(PersonAction::Pick(p)) if p.emergency_confirmed => {}
                Caller::Person(PersonAction::Pick(_)) => ask_emergency = true,
                Caller::Plan(plan) if plan.shows_emergency_account => {}
                _ => return Next::Refused(RefusedReason::EmergencyNeverAutomatic),
            }
        }

        // A remembered or picked slot must still be mapped.
        if let Some(slot) = &login.slot
            && !local.login_slots.contains_key(slot)
            && !local.key_slots.contains_key(slot)
        {
            return picker(PickerReason::SlotNotMapped(slot.clone()), None);
        }

        // 10. What it uses must be there now.
        match &login.mapping {
            Some(MethodMapping::Key { fingerprint }) => {
                if !agent.has_key(fingerprint) {
                    return picker(PickerReason::KeyNotInAgent, None);
                }
            }
            Some(MethodMapping::Password { item }) => {
                let item_user = match item_ready(vaults, item) {
                    Ok(user) => user,
                    Err(step) => return *step,
                };
                // A vault item chosen in the picker is used only with its
                // own user name: never one account's name with another
                // item's password (decided on 2026-12-02). Manual entry is
                // for anything else.
                let chosen_item = login.origin == LoginOrigin::Picker
                    || (login.origin == LoginOrigin::Remembered && login.slot.is_none());
                if chosen_item && item_user.as_deref() != Some(login.user.as_str()) {
                    let reason = if item_user.is_none() {
                        PickerReason::NoUserName
                    } else {
                        PickerReason::ItemUserDiffers
                    };
                    return picker(reason, None);
                }
            }
            Some(MethodMapping::Certificate { .. } | MethodMapping::Kerberos { .. }) => {}
            None => {
                if !self.has_typed(connection, &login.user) {
                    return Next::TypePassword {
                        user: login.user.clone(),
                        connection,
                    };
                }
            }
        }

        // 11. The exact use must be confirmed. A typed password is not bound.
        let binding = login.credential(&target.address).map(|credential| Binding {
            workspace: (*place).clone(),
            resource: resource.id.clone(),
            access: access.id.clone(),
            protocol: access.protocol,
            address: target.address.clone(),
            port: target.port,
            route: target.route.clone(),
            peer: target.peer.clone(),
            identity: target.identity.clone(),
            account: login.user.clone(),
            method: login.method,
            credential,
            slot: login.slot.clone(),
            purpose,
            emergency,
        });
        let unbound = binding.as_ref().filter(|b| !local.is_bound(b));
        // 9, asked. One screen shows the emergency access and, on its first
        // use, the binding, which the same click confirms.
        if ask_emergency {
            return Next::ConfirmEmergency {
                screen: EmergencyScreen {
                    target: target.address.clone(),
                    port: target.port,
                    account: MetadataText::new(&login.user),
                    access: access.id.clone(),
                },
                binding: unbound.cloned(),
                login,
            };
        }
        if let Some(binding) = unbound {
            return Next::Confirm {
                account: MetadataText::new(&login.user),
                binding: binding.clone(),
                login,
            };
        }

        // 13. One attempt.
        let target_digest = match &binding {
            Some(binding) => binding.digest().bytes(),
            None => typed_target(place, &key, target, &login.user, purpose, connection),
        };
        Next::Ready(ReadyAttempt {
            address: target.address.clone(),
            port: target.port,
            generation: observed.generation(),
            remember: picked.is_some_and(|p| p.remember),
            login,
            binding,
            access: key,
            connection,
            person,
            emergency,
            target: target_digest,
        })
    }

    /// Rule 4: the remembered choice, then the suggestion, then for SSH the
    /// person's local default. The first that exists is used or stops auto.
    fn candidate(
        local: &LocalState,
        resource: &ResolvedResource,
        access: &ResolvedAccess,
        key: &AccessKey,
        vaults: &dyn VaultView,
        person: bool,
    ) -> Result<UsableLogin, Box<Next>> {
        if let Some(choice) = local.choices.get(key) {
            return Ok(UsableLogin::from_local(choice, LoginOrigin::Remembered));
        }
        match &access.login {
            Resolved::Set { value, from } => {
                suggestion(value, from.level, local, resource, access.protocol, vaults)
            }
            Resolved::Unknown { .. } => {
                Err(Box::new(picker(PickerReason::SuggestionUnknown, None)))
            }
            Resolved::NotSet => {
                // Local defaults are for SSH (and SFTP over it), and only for
                // a person.
                if !over_ssh(access.protocol) || !person {
                    return Err(Box::new(picker(PickerReason::NothingToUse, None)));
                }
                if let Some(default) = local.resource_defaults.get(&resource.id) {
                    return Ok(UsableLogin::from_local(
                        default,
                        LoginOrigin::ResourceDefault,
                    ));
                }
                let space_default = resource
                    .space
                    .id
                    .as_ref()
                    .and_then(|space| local.space_defaults.get(space));
                match space_default {
                    Some(default) => {
                        Ok(UsableLogin::from_local(default, LoginOrigin::SpaceDefault))
                    }
                    None => Err(Box::new(picker(PickerReason::NothingToUse, None))),
                }
            }
        }
    }

    /// Records what the server said, and uses the attempt up. A rejection
    /// stops the entry for every caller until a person acts; an accepted
    /// picked login is remembered if the person asked, and never for
    /// emergency access.
    ///
    /// Returns the record of a use of emergency access that worked, for the
    /// local log, with the reminder to change the password.
    pub fn record(
        &self,
        local: &mut LocalState,
        attempt: ReadyAttempt,
        result: AttemptResult,
    ) -> Option<EmergencyUse> {
        if result != AttemptResult::Accepted {
            local.stop(attempt.access);
            return None;
        }
        local.clear_stop(&attempt.access);
        let login = &attempt.login;
        if attempt.person && matches!(login.origin, LoginOrigin::Picker | LoginOrigin::Manual) {
            let resource = attempt.access.resource.clone();
            local
                .emergency
                .needs_rechoice
                .retain(|account| !account_matches(account, &resource, login));
            if attempt.remember
                && !attempt.emergency
                && let Some(mapping) = &login.mapping
            {
                local.remember(
                    attempt.access.clone(),
                    LocalLogin {
                        user: login.user.clone(),
                        mapping: mapping.clone(),
                        slot: login.slot.clone(),
                    },
                );
            }
        }
        attempt.emergency.then(|| EmergencyUse {
            access: attempt.access.clone(),
            account: attempt.login.user.clone(),
            address: attempt.address.clone(),
            port: attempt.port,
            method: attempt.login.method,
        })
    }

    /// Whether a password was typed for `user` on `connection`. Asking
    /// counts as using it, so its idle time starts again.
    #[cfg(feature = "vault")]
    fn has_typed(&self, connection: ConnectionId, user: &str) -> bool {
        typed_lock(&self.typed).touch(connection, user, Instant::now())
    }

    #[cfg(not(feature = "vault"))]
    #[allow(clippy::unused_self)]
    fn has_typed(&self, _: ConnectionId, _: &str) -> bool {
        false
    }
}

/// SSH, and SFTP, which runs over SSH and follows its rules exactly.
fn over_ssh(protocol: Protocol) -> bool {
    matches!(protocol, Protocol::Ssh | Protocol::Sftp)
}

/// Web and RDP, which log in with a user name and a password only.
fn password_only(protocol: Protocol) -> bool {
    matches!(protocol, Protocol::Web | Protocol::Rdp)
}

fn picker(reason: PickerReason, prefill_user: Option<String>) -> Next {
    Next::Picker {
        reason,
        prefill_user,
    }
}

/// Rule 5: one suggestion from shared data as one login, never combined with
/// anything else.
fn suggestion(
    login: &Login,
    level: Level,
    local: &LocalState,
    resource: &ResolvedResource,
    protocol: Protocol,
    vaults: &dyn VaultView,
) -> Result<UsableLogin, Box<Next>> {
    let origin = LoginOrigin::Suggestion(level);
    let resource = &resource.id;
    match login {
        Login::Personal { slot, method } => {
            let Some(mapped) = local.login_slots.get(slot) else {
                return Err(Box::new(picker(
                    PickerReason::SlotNotMapped(slot.clone()),
                    None,
                )));
            };
            // The resource's own login for this slot replaces the whole
            // slot there; otherwise the slot, with its preference for this
            // resource.
            let mapped = mapped.for_resource(resource);
            let has = |m: LoginMethod| mapped.method(m).is_some();
            // A method in shared data is for SSH (ADR 0004). Web and RDP
            // take a password only, so there the slot gives its password
            // whatever its preferred method is: the slot's own key,
            // certificate or ticket could never be used, and its password is
            // part of the same login, so nothing is combined (ADR 0028).
            let for_protocol = password_only(protocol).then_some(LoginMethod::Password);
            let chosen = method
                .or(for_protocol)
                .or(mapped.preferred)
                .or_else(|| has(LoginMethod::Key).then_some(LoginMethod::Key))
                .or_else(|| has(LoginMethod::Password).then_some(LoginMethod::Password));
            let Some(chosen) = chosen else {
                return Err(Box::new(picker(PickerReason::SlotHasNoMethod, None)));
            };
            let Some(mapping) = mapped.method(chosen) else {
                return Err(Box::new(picker(
                    PickerReason::MethodNotInSlot(chosen),
                    None,
                )));
            };
            Ok(UsableLogin {
                user: mapped.user.to_owned(),
                method: chosen,
                mapping: Some(mapping.clone()),
                slot: Some(slot.clone()),
                origin,
                sudo: mapped.sudo.cloned(),
            })
        }
        Login::Shared { user, secret, key } => {
            let sudo = match secret {
                Some(secret) => Some(vault_item(secret, local)?),
                None => None,
            };
            if let Some(key) = key {
                return shared_key(user.as_deref(), key, sudo, local, origin);
            }
            let Some(item) = sudo else {
                // Decided on 2026-12-02: a user name alone is never completed
                // with the person's own key or password.
                return Err(Box::new(picker(PickerReason::UserOnly, user.clone())));
            };
            let item_user = item_ready(vaults, &item)?;
            let user = match (user, item_user) {
                (None, None) => return Err(Box::new(picker(PickerReason::NoUserName, None))),
                (None, Some(item_user)) => item_user,
                (Some(user), None) => user.clone(),
                (Some(user), Some(item_user)) => {
                    // Decided on 2026-12-02: compared exactly. A different
                    // user name means the secret may be another account's.
                    if *user != item_user {
                        return Err(Box::new(picker(
                            PickerReason::ItemUserDiffers,
                            Some(user.clone()),
                        )));
                    }
                    item_user
                }
            };
            let slot = match secret {
                Some(SecretRef::Local { slot }) => Some(slot.clone()),
                _ => None,
            };
            Ok(UsableLogin {
                user,
                method: LoginMethod::Password,
                mapping: Some(MethodMapping::Password { item: item.clone() }),
                slot,
                origin,
                sudo: Some(item),
            })
        }
    }
}

/// A shared login with a key: the key, never the secret, which is kept for
/// `sudo` and not read. A key needs a user name (schema v0).
fn shared_key(
    user: Option<&str>,
    key: &KeyRef,
    sudo: Option<VaultItem>,
    local: &LocalState,
    origin: LoginOrigin,
) -> Result<UsableLogin, Box<Next>> {
    let (mapping, slot) = match key {
        KeyRef::SshAgent { fingerprint } => (
            MethodMapping::Key {
                fingerprint: fingerprint.clone(),
            },
            None,
        ),
        KeyRef::Local { slot } => match local.key_slots.get(slot) {
            Some(KeySlot::Key { fingerprint }) => (
                MethodMapping::Key {
                    fingerprint: fingerprint.clone(),
                },
                Some(slot.clone()),
            ),
            Some(KeySlot::Certificate { identity }) => (
                MethodMapping::Certificate {
                    identity: identity.clone(),
                },
                Some(slot.clone()),
            ),
            None => {
                return Err(Box::new(picker(
                    PickerReason::SlotNotMapped(slot.clone()),
                    None,
                )));
            }
        },
    };
    Ok(UsableLogin {
        user: user.unwrap_or_default().to_owned(),
        method: mapping.method(),
        mapping: Some(mapping),
        slot,
        origin,
        sudo,
    })
}

/// A secret reference as a vault item, mapping a `local` slot.
fn vault_item(secret: &SecretRef, local: &LocalState) -> Result<VaultItem, Box<Next>> {
    match secret {
        SecretRef::Local { slot } => local
            .secret_slots
            .get(slot)
            .cloned()
            .ok_or_else(|| Box::new(picker(PickerReason::SlotNotMapped(slot.clone()), None))),
        other => VaultItem::new(other.clone())
            .map_err(|_| Box::new(picker(PickerReason::NothingToUse, None))),
    }
}

/// Whether a vault item can be read now; its user name if so.
fn item_ready(vaults: &dyn VaultView, item: &VaultItem) -> Result<Option<String>, Box<Next>> {
    match vaults.state(item) {
        RefState::Ok { user } => Ok(user),
        RefState::Locked => Err(Box::new(Next::Unlock {
            vault: VaultId::of(item),
        })),
        RefState::Missing => Err(Box::new(picker(PickerReason::ItemMissing, None))),
        RefState::Deleted => Err(Box::new(picker(PickerReason::ItemDeleted, None))),
        RefState::Ambiguous => Err(Box::new(picker(PickerReason::ItemAmbiguous, None))),
        RefState::NotMapped => Err(Box::new(picker(PickerReason::VaultNotMapped, None))),
        RefState::Unavailable => Err(Box::new(picker(PickerReason::VaultUnavailable, None))),
    }
}

/// Whether `account` is `login` on `resource`: the same user name, and the
/// same credential or the same slot (decided on 2026-12-02: either keeps
/// the limits). An account recorded without a user name (a shared login
/// that takes the vault item's) is recognised by its credential or slot.
fn account_matches(account: &EmergencyAccount, resource: &Id, login: &UsableLogin) -> bool {
    if account.resource != *resource || (!account.user.is_empty() && account.user != login.user) {
        return false;
    }
    let same_credential = account.credential.is_some()
        && account.credential == login.mapping.as_ref().map(recognised);
    let same_slot = account.slot.is_some() && account.slot == login.slot;
    same_credential || same_slot
}

/// What recognises an account's secret, key, certificate or ticket. A
/// ticket is recognised by its principal and cache; its service follows
/// the address, so it is left empty.
pub(crate) fn recognised(mapping: &MethodMapping) -> Credential {
    match mapping {
        MethodMapping::Password { item } => Credential::Vault { item: item.clone() },
        MethodMapping::Key { fingerprint } => Credential::Key {
            fingerprint: fingerprint.clone(),
        },
        MethodMapping::Certificate { identity } => Credential::Certificate(identity.clone()),
        MethodMapping::Kerberos { principal, cache } => Credential::Ticket {
            principal: principal.clone(),
            cache: cache.clone(),
            service: String::new(),
        },
    }
}

fn is_emergency_account(local: &LocalState, resource: &Id, login: &UsableLogin) -> bool {
    local
        .emergency
        .accounts
        .iter()
        .any(|account| account_matches(account, resource, login))
}

/// A vault entry chosen in the picker that is the secret of an emergency
/// account on this resource: the picker lists it apart.
fn picked_emergency_item(local: &LocalState, resource: &Id, login: &UsableLogin) -> bool {
    login.origin == LoginOrigin::Picker
        && matches!(&login.mapping, Some(MethodMapping::Password { item }) if local.emergency.names_item(resource, item))
}

fn is_waiting_for_rechoice(local: &LocalState, resource: &Id, login: &UsableLogin) -> bool {
    local
        .emergency
        .needs_rechoice
        .iter()
        .any(|account| account_matches(account, resource, login))
}

/// The target of a typed password: its connection and everything about
/// where it goes, since nothing is bound.
fn typed_target(
    place: &WorkspacePlace,
    key: &AccessKey,
    target: &Target,
    user: &str,
    purpose: Purpose,
    connection: ConnectionId,
) -> [u8; 32] {
    let mut hash = Sha256::new();
    hash.update(b"leyline.typed/1\0");
    for part in [
        place.id.as_str(),
        place.location.as_str(),
        key.resource.as_str(),
        key.access.as_str(),
        target.address.as_str(),
        user,
    ] {
        hash.update((part.len() as u64).to_be_bytes());
        hash.update(part.as_bytes());
    }
    hash.update(target.port.to_be_bytes());
    hash.update([purpose as u8]);
    hash.update(connection.0.to_be_bytes());
    hash.finalize().into()
}

/// Passwords that people typed, in memory only, each for one connection and
/// account. Cleared on disconnect, on lock, and after the automatic lock
/// time (the same 1 to 240 minute setting as the vaults) without use.
#[cfg(feature = "vault")]
pub struct TypedPasswords {
    entries: BTreeMap<ConnectionId, Typed>,
    idle: Duration,
}

#[cfg(feature = "vault")]
impl Default for TypedPasswords {
    fn default() -> Self {
        TypedPasswords {
            entries: BTreeMap::new(),
            idle: crate::vault::AutoLockIdle::default().duration(),
        }
    }
}

#[cfg(feature = "vault")]
struct Typed {
    user: String,
    value: leyline_sealed::Sealed,
    last_use: Instant,
}

#[cfg(feature = "vault")]
impl fmt::Debug for TypedPasswords {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("TypedPasswords")
            .field("connections", &self.entries.keys().collect::<Vec<_>>())
            .field("idle", &self.idle)
            .finish_non_exhaustive()
    }
}

#[cfg(feature = "vault")]
impl TypedPasswords {
    /// Whether `user`'s password for `connection` is here, and if so, marks
    /// it used at `now`. An expired one is cleared first.
    fn touch(&mut self, connection: ConnectionId, user: &str, now: Instant) -> bool {
        self.expire(now);
        match self.entries.get_mut(&connection) {
            Some(t) if t.user == user => {
                t.last_use = t.last_use.max(now);
                true
            }
            _ => false,
        }
    }

    fn expire(&mut self, now: Instant) {
        let idle = self.idle;
        self.entries
            .retain(|_, t| now.saturating_duration_since(t.last_use) < idle);
    }
}

#[cfg(feature = "vault")]
fn typed_lock(
    typed: &std::sync::Mutex<TypedPasswords>,
) -> std::sync::MutexGuard<'_, TypedPasswords> {
    // Every change is a single insert, remove or clear.
    typed
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// A handle to a chooser's typed passwords, so they can be cleared from
/// another thread while the chooser is busy: a lock never waits for a
/// login being chosen. Its lock is only held for a moment.
#[cfg(feature = "vault")]
#[derive(Clone, Debug)]
pub struct TypedPasswordsHandle(std::sync::Arc<std::sync::Mutex<TypedPasswords>>);

#[cfg(feature = "vault")]
impl TypedPasswordsHandle {
    /// Clears every typed password, when Leyline locks.
    pub fn clear(&self) {
        typed_lock(&self.0).entries.clear();
    }

    /// Clears typed passwords not used for the automatic lock time.
    pub fn expire(&self, now: Instant) {
        typed_lock(&self.0).expire(now);
    }

    /// Changes the automatic lock time; it counts from each password's
    /// last use.
    pub fn set_idle(&self, idle: crate::vault::AutoLockIdle) {
        typed_lock(&self.0).idle = idle.duration();
    }

    /// How many connections have a typed password.
    #[must_use]
    pub fn len(&self) -> usize {
        typed_lock(&self.0).entries.len()
    }

    /// Whether no connection has a typed password.
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }
}

#[cfg(feature = "vault")]
impl LoginChooser {
    /// A handle to the typed passwords, for clearing them from another
    /// thread.
    #[must_use]
    pub fn typed_passwords(&self) -> TypedPasswordsHandle {
        TypedPasswordsHandle(std::sync::Arc::clone(&self.typed))
    }

    /// Keeps a password that a person typed for `user` on `connection`.
    pub fn type_password(
        &mut self,
        connection: ConnectionId,
        user: &str,
        value: leyline_sealed::Sealed,
        now: Instant,
    ) {
        typed_lock(&self.typed).entries.insert(
            connection,
            Typed {
                user: user.to_owned(),
                value,
                last_use: now,
            },
        );
    }

    /// Clears the typed password of a connection that ended.
    pub fn disconnect(&mut self, connection: ConnectionId) {
        typed_lock(&self.typed).entries.remove(&connection);
    }

    /// Clears every typed password, when Leyline locks.
    pub fn lock_all(&mut self) {
        self.typed_passwords().clear();
    }

    /// Clears typed passwords not used for the automatic lock time.
    pub fn expire(&mut self, now: Instant) {
        self.typed_passwords().expire(now);
    }

    /// Changes the automatic lock time of typed passwords: the same setting
    /// as the vaults' (decided on 2026-12-02).
    pub fn set_typed_idle(&mut self, idle: crate::vault::AutoLockIdle) {
        self.typed_passwords().set_idle(idle);
    }

    /// Turns a ready attempt into a single-use permit for its exact target
    /// and the generation of the workspace it was chosen in, and a ticket to
    /// record its result.
    pub fn issue(&mut self, attempt: ReadyAttempt) -> (leyline_sealed::Permit, AttemptTicket) {
        let generation = attempt.generation;
        let target = permit_target(&attempt.target, generation);
        let permit = self.issuer.issue(target);
        let ticket = AttemptTicket {
            permit: permit.id(),
            generation,
            attempt,
        };
        (permit, ticket)
    }

    /// Reads the vault value of a ticket's login with its permit, if the
    /// workspace is still in the state the permit was issued for and the
    /// binding is still confirmed. A stale permit is withdrawn.
    ///
    /// # Errors
    ///
    /// [`crate::VaultError::Stale`] for a stale permit or one of another
    /// ticket, and the vault's own errors.
    pub fn read(
        &mut self,
        vault: &mut dyn crate::vault::Vault,
        local: &LocalState,
        permit: leyline_sealed::Permit,
        ticket: &AttemptTicket,
        generation: u64,
    ) -> Result<leyline_sealed::Delivery, crate::vault::VaultError> {
        let fresh = permit.id() == ticket.permit
            && generation == ticket.generation
            && ticket
                .attempt
                .binding
                .as_ref()
                .is_some_and(|b| local.is_bound(b));
        let item = match &ticket.attempt.login.mapping {
            Some(MethodMapping::Password { item }) if fresh => item.clone(),
            _ => {
                self.issuer.withdraw(permit);
                return Err(crate::vault::VaultError::Stale);
            }
        };
        vault.read(permit, &item)
    }

    /// Seals the typed password of a ticket's connection under its permit,
    /// if the workspace is still in the generation the ticket was issued
    /// in, as [`LoginChooser::read`] requires for a vault value. It is taken
    /// out: a second attempt needs it typed again.
    ///
    /// # Errors
    ///
    /// [`crate::VaultError::Stale`] for a permit of another ticket, a vault
    /// login or another generation, and [`crate::VaultError::Unavailable`]
    /// when no password is kept for this connection and account: it was
    /// never typed, the connection ended, Leyline locked, or it expired.
    /// The permit is withdrawn; the password stays where it was.
    pub fn typed_delivery(
        &mut self,
        permit: leyline_sealed::Permit,
        ticket: &AttemptTicket,
        generation: u64,
        now: Instant,
    ) -> Result<leyline_sealed::Delivery, crate::vault::VaultError> {
        let mut typed = typed_lock(&self.typed);
        typed.expire(now);
        let error = if !typed_ticket(&permit, ticket, generation) {
            crate::vault::VaultError::Stale
        } else if typed
            .entries
            .get(&ticket.attempt.connection)
            .is_some_and(|t| t.user == ticket.attempt.login.user)
            && let Some(t) = typed.entries.remove(&ticket.attempt.connection)
        {
            return Ok(leyline_sealed::Delivery::seal(permit, t.value));
        } else {
            crate::vault::VaultError::Unavailable
        };
        drop(typed);
        self.issuer.withdraw(permit);
        Err(error)
    }

    /// Seals a copy of the typed password of a ticket's connection under
    /// its permit, and keeps the password, so that later deliveries of the
    /// same ticket can use it again ([`LoginChooser::typed_again`]). This is
    /// for an RDP session, whose reconnection uses the password typed for
    /// it without a new prompt, as the Windows client does (decided on
    /// 2026-12-09). The password stays for its connection and account only,
    /// and `disconnect`, `lock_all` and `expire` clear it as any typed
    /// password; each delivery counts as a use for `expire`. The workspace
    /// must be in the generation the ticket was issued in.
    ///
    /// # Errors
    ///
    /// As [`LoginChooser::typed_delivery`]; the permit is withdrawn.
    pub fn typed_copy(
        &mut self,
        permit: leyline_sealed::Permit,
        ticket: &AttemptTicket,
        generation: u64,
        now: Instant,
    ) -> Result<leyline_sealed::Delivery, crate::vault::VaultError> {
        let mut typed = typed_lock(&self.typed);
        typed.expire(now);
        let error = if !typed_ticket(&permit, ticket, generation) {
            crate::vault::VaultError::Stale
        } else if let Some(t) = typed
            .entries
            .get_mut(&ticket.attempt.connection)
            .filter(|t| t.user == ticket.attempt.login.user)
        {
            t.last_use = t.last_use.max(now);
            return Ok(leyline_sealed::Delivery::seal_copy(permit, &t.value));
        } else {
            crate::vault::VaultError::Unavailable
        };
        drop(typed);
        self.issuer.withdraw(permit);
        Err(error)
    }

    /// A further delivery of a ticket's typed password, kept by
    /// [`LoginChooser::typed_copy`], for an RDP session's reconnection.
    /// `receipt` is the earlier delivery's, which must be this ticket's and
    /// delivered, and the workspace must be in the generation the ticket was
    /// issued in, as [`LoginChooser::read_again`] requires. The copy goes
    /// under a new single-use permit for the same target; the earlier
    /// receipt is settled and the ticket moved to the new permit only when
    /// the password is still there, so the result is recorded once, with
    /// the last receipt.
    ///
    /// # Errors
    ///
    /// The earlier receipt, unchanged, with why: [`VaultError::Stale`] for
    /// a receipt of another permit, one not delivered, a vault login or
    /// another generation (the workspace was loaded again);
    /// [`VaultError::Unavailable`] for a password no longer kept: the
    /// connection ended, Leyline locked, or it expired.
    ///
    /// [`VaultError::Stale`]: crate::vault::VaultError::Stale
    /// [`VaultError::Unavailable`]: crate::vault::VaultError::Unavailable
    pub fn typed_again(
        &mut self,
        ticket: &mut AttemptTicket,
        receipt: leyline_sealed::Receipt,
        generation: u64,
        now: Instant,
    ) -> Result<leyline_sealed::Delivery, (leyline_sealed::Receipt, crate::vault::VaultError)> {
        let fresh = receipt.permit() == ticket.permit
            && receipt.outcome() == leyline_sealed::Outcome::Delivered
            && generation == ticket.generation
            && ticket.attempt.login.mapping.is_none();
        if !fresh {
            return Err((receipt, crate::vault::VaultError::Stale));
        }
        let mut typed = typed_lock(&self.typed);
        typed.expire(now);
        let Some(kept) = typed
            .entries
            .get_mut(&ticket.attempt.connection)
            .filter(|t| t.user == ticket.attempt.login.user)
        else {
            return Err((receipt, crate::vault::VaultError::Unavailable));
        };
        kept.last_use = kept.last_use.max(now);
        let permit = self.issuer.issue(ticket.target());
        let id = permit.id();
        let delivery = leyline_sealed::Delivery::seal_copy(permit, &kept.value);
        drop(typed);
        // Checked above: this ticket's, delivered.
        let _ = self.issuer.settle(receipt);
        ticket.permit = id;
        Ok(delivery)
    }

    /// Reads the vault value of a ticket's login again, for a further
    /// delivery of the same attempt, as an RDP session's reconnection
    /// needs. `receipt` is the earlier delivery's, which must be this
    /// ticket's and delivered. Every check of [`LoginChooser::read`]
    /// applies, under a new single-use permit for the same target; only
    /// when the vault gives the value is the earlier receipt settled and
    /// the ticket moved to the new permit, so the result is recorded once,
    /// with the last receipt. A typed password has no vault item, so it is
    /// refused here; it goes again through [`LoginChooser::typed_again`].
    ///
    /// # Errors
    ///
    /// The earlier receipt, unchanged, with [`crate::VaultError::Stale`] for
    /// a receipt of another permit, one not delivered, a typed password, a
    /// stale ticket, or the vault's own error.
    pub fn read_again(
        &mut self,
        vault: &mut dyn crate::vault::Vault,
        local: &LocalState,
        ticket: &mut AttemptTicket,
        receipt: leyline_sealed::Receipt,
        generation: u64,
    ) -> Result<leyline_sealed::Delivery, (leyline_sealed::Receipt, crate::vault::VaultError)> {
        let fresh = receipt.permit() == ticket.permit
            && receipt.outcome() == leyline_sealed::Outcome::Delivered
            && generation == ticket.generation
            && ticket
                .attempt
                .binding
                .as_ref()
                .is_some_and(|b| local.is_bound(b));
        let item = match &ticket.attempt.login.mapping {
            Some(MethodMapping::Password { item }) if fresh => item.clone(),
            _ => return Err((receipt, crate::vault::VaultError::Stale)),
        };
        let permit = self.issuer.issue(ticket.target());
        let id = permit.id();
        match vault.read(permit, &item) {
            Ok(delivery) => {
                // Checked above: this ticket's, delivered.
                let _ = self.issuer.settle(receipt);
                ticket.permit = id;
                Ok(delivery)
            }
            Err(e) => Err((receipt, e)),
        }
    }

    /// Records the result of a delivered attempt. A delivery that did not
    /// reach its target counts as rejected.
    ///
    /// # Errors
    ///
    /// The receipt, unchanged, if it is not this ticket's.
    pub fn record_delivery(
        &mut self,
        local: &mut LocalState,
        ticket: AttemptTicket,
        receipt: leyline_sealed::Receipt,
        result: AttemptResult,
    ) -> Result<Option<EmergencyUse>, leyline_sealed::Receipt> {
        if receipt.permit() != ticket.permit {
            return Err(receipt);
        }
        let settled = self.issuer.settle(receipt)?;
        let result = if settled.outcome == leyline_sealed::Outcome::Delivered {
            result
        } else {
            AttemptResult::Rejected
        };
        Ok(self.record(local, ticket.attempt, result))
    }

    /// Records the result of an attempt that sends no value from Leyline,
    /// such as a key in the agent, and withdraws its permit. A login whose
    /// value comes from a vault or was typed must go through a delivery.
    ///
    /// # Errors
    ///
    /// The permit, unchanged, if it is not this ticket's or the login has a
    /// value to deliver.
    pub fn record_without_value(
        &mut self,
        local: &mut LocalState,
        permit: leyline_sealed::Permit,
        ticket: AttemptTicket,
        result: AttemptResult,
    ) -> Result<Option<EmergencyUse>, leyline_sealed::Permit> {
        let sends_value = matches!(
            ticket.attempt.login.mapping,
            None | Some(MethodMapping::Password { .. })
        );
        if permit.id() != ticket.permit || sends_value {
            return Err(permit);
        }
        self.issuer.withdraw(permit);
        Ok(self.record(local, ticket.attempt, result))
    }

    /// Permits issued and not yet settled or withdrawn.
    #[must_use]
    pub fn outstanding(&self) -> usize {
        self.issuer.outstanding()
    }
}

/// A permit's target: the binding (or typed target) and the workspace's
/// generation, so a permit never matches after the workspace changed.
#[cfg(feature = "vault")]
pub(crate) fn permit_target(target: &[u8; 32], generation: u64) -> leyline_sealed::TargetId {
    let mut hash = Sha256::new();
    hash.update(b"leyline.target/1\0");
    hash.update(target);
    hash.update(generation.to_be_bytes());
    leyline_sealed::TargetId::from_digest(hash.finalize().into())
}

/// Whether `permit` is `ticket`'s, for a typed password, in the
/// generation the ticket was issued in: a reload of the workspace after
/// the attempt was chosen sends nothing, as for a vault value.
#[cfg(feature = "vault")]
fn typed_ticket(permit: &leyline_sealed::Permit, ticket: &AttemptTicket, generation: u64) -> bool {
    permit.id() == ticket.permit
        && generation == ticket.generation
        && ticket.attempt.login.mapping.is_none()
}

/// The record of an issued permit, used up by recording its result.
#[cfg(feature = "vault")]
#[derive(Debug)]
pub struct AttemptTicket {
    permit: leyline_sealed::PermitId,
    generation: u64,
    attempt: ReadyAttempt,
}

#[cfg(feature = "vault")]
impl AttemptTicket {
    /// The attempt.
    #[must_use]
    pub fn attempt(&self) -> &ReadyAttempt {
        &self.attempt
    }

    /// The target that a sink for this attempt must name.
    #[must_use]
    pub fn target(&self) -> leyline_sealed::TargetId {
        permit_target(&self.attempt.target, self.generation)
    }
}

mod reload;

#[cfg(test)]
mod tests;
