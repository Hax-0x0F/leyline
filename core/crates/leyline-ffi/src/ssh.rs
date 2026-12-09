//! What the macOS shell needs to open an access entry in a terminal (`ssh`,
//! `sftp` or `telnet`), a `vnc` entry in the system's viewer or an `rdp`
//! entry in its own tab, version 1: the core's [`leyline_core::ssh_target`],
//! [`leyline_core::vnc_target`] and [`leyline_core::rdp_target`], copied
//! into plain data types.
//!
//! It only reads memory. It never connects, starts a program or reads a
//! secret: the shell's adapter starts the system's OpenSSH client
//! (ADR 0001). Routes and the rules for host identity are provisional until
//! ADR 0008 is accepted; the core's module says how.

use leyline_core::model::Id;
use leyline_core::{Expected, ObjectFile, model};

use crate::OpenWorkspace;
use crate::types::{Level, LoginMethod, ReferenceInfo, Unresolved};

/// Which program a terminal access entry opens.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum TerminalKind {
    /// An interactive shell with the OpenSSH client.
    Ssh,
    /// The OpenSSH `sftp` client, with the rules of `Ssh`.
    Sftp,
    /// Leyline's own Telnet client: plain text, a person agrees before each
    /// connection and types every login.
    Telnet,
}

/// The values for one terminal connection to an access entry.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SshTarget {
    /// The program to open.
    pub kind: TerminalKind,
    /// The resource's id.
    pub resource_id: String,
    /// The access entry's id.
    pub access_id: String,
    /// The host name or address, safe to give to OpenSSH as its destination.
    pub host: String,
    /// The port, if a level sets one; otherwise the protocol's default: 22,
    /// or 23 for Telnet.
    pub port: Option<u16>,
    /// A user name that shared data suggests, to fill in the form.
    pub suggested_user: Option<String>,
    /// An `ssh-agent` key fingerprint that shared data suggests.
    pub suggested_agent_key: Option<String>,
    /// The method that shared data names, if any.
    pub suggested_method: Option<LoginMethod>,
    /// What shared data says about the login.
    pub login: SshLoginNote,
    /// Expected host key fingerprints. Compared, never trusted. Empty for
    /// Telnet.
    pub expected_host_keys: Vec<String>,
    /// Emergency access: a person confirms every connection.
    pub emergency: bool,
}

/// The values for opening a `vnc` access entry in the system's viewer, for
/// a person only. No user name and no password go to the viewer.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct VncTarget {
    /// The resource's id.
    pub resource_id: String,
    /// The access entry's id.
    pub access_id: String,
    /// The host name or address.
    pub host: String,
    /// The port, if a level sets one; otherwise the viewer's default, 5900.
    pub port: Option<u16>,
    /// Emergency access: a person confirms every connection.
    pub emergency: bool,
}

/// The result of [`OpenWorkspace::vnc_target`].
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum VncTargetOutcome {
    /// The entry can be opened.
    Ready {
        /// Its values.
        target: VncTarget,
    },
    /// It cannot.
    Refused {
        /// Why.
        reason: SshRefusal,
    },
}

/// The values for opening an `rdp` access entry in the shell's RDP tab. The
/// login goes through `Logins`, whose rule for RDP passwords needs the
/// server's TLS key confirmed for the connection.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct RdpTarget {
    /// The resource's id.
    pub resource_id: String,
    /// The access entry's id.
    pub access_id: String,
    /// The host name or address.
    pub host: String,
    /// The port: the nearest level's, or 3389.
    pub port: u16,
    /// Expected TLS key hashes (`sha256/…`). Compared, never trusted.
    pub expected_keys: Vec<String>,
    /// Emergency access: a person confirms every connection.
    pub emergency: bool,
}

/// The result of [`OpenWorkspace::rdp_target`].
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum RdpTargetOutcome {
    /// The entry can be opened.
    Ready {
        /// Its values.
        target: RdpTarget,
    },
    /// It cannot.
    Refused {
        /// Why.
        reason: SshRefusal,
    },
}

/// What shared data suggests for the login.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum SshLoginNote {
    /// No level suggests a login.
    None,
    /// A level that could suggest one cannot be read.
    Unknown {
        /// The level that cannot be read.
        level: Level,
    },
    /// Each person's own account, through a local slot that is not mapped
    /// yet.
    Personal {
        /// The slot's name.
        slot: String,
    },
    /// A shared account.
    Shared {
        /// Its secret is a vault reference, which version 1 does not read.
        vault: bool,
        /// Its key is each person's own (a `local` slot).
        local_key: bool,
    },
}

/// Why an access entry cannot be opened in version 1, in a terminal or in
/// the VNC viewer.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum SshRefusal {
    /// The resource file is not a resource of this workspace, has errors,
    /// has no id, or shares its id with another file.
    NoResource,
    /// The resource has no access entry with that id.
    NoAccess,
    /// The entry's protocol is not one that the call opens.
    WrongProtocol,
    /// No host is set and the resource has no address.
    HostNotSet,
    /// A level that could set the host cannot be read.
    HostUnknown {
        /// The level.
        level: Level,
    },
    /// The host is not a plain host name or address.
    HostInvalid,
    /// A level that could set the port cannot be read.
    PortUnknown {
        /// The level.
        level: Level,
    },
    /// Port 0.
    PortInvalid,
    /// The entry uses a route, and route checks are not built yet.
    RouteNeeded {
        /// The route.
        route: ReferenceInfo,
    },
    /// A level that could set the route cannot be read.
    RouteUnknown {
        /// The level.
        level: Level,
    },
}

/// The result of [`OpenWorkspace::ssh_target`].
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum SshTargetOutcome {
    /// The entry can be opened.
    Ready {
        /// Its values.
        target: SshTarget,
    },
    /// It cannot.
    Refused {
        /// Why.
        reason: SshRefusal,
    },
}

/// Whether a user name can be given to OpenSSH as it is
/// ([`leyline_core::ssh_user_is_valid`]).
#[uniffi::export]
#[must_use]
#[allow(clippy::needless_pass_by_value)]
pub fn ssh_user_is_valid(user: String) -> bool {
    leyline_core::ssh_user_is_valid(&user)
}

pub(crate) fn level(value: leyline_core::Level) -> Level {
    match value {
        leyline_core::Level::Access => Level::Access,
        leyline_core::Level::Resource => Level::Resource,
        leyline_core::Level::Location => Level::Location,
        leyline_core::Level::Space => Level::Space,
    }
}

fn method(value: model::LoginMethod) -> LoginMethod {
    match value {
        model::LoginMethod::Password => LoginMethod::Password,
        model::LoginMethod::Key => LoginMethod::Key,
        model::LoginMethod::Certificate => LoginMethod::Certificate,
        model::LoginMethod::Kerberos => LoginMethod::Kerberos,
    }
}

pub(crate) fn reference(value: &leyline_core::Reference) -> ReferenceInfo {
    ReferenceInfo {
        id: value.id.to_string(),
        name: value.name.clone(),
        file: value.file.clone(),
        problem: value.problem.map(|p| match p {
            leyline_core::Unresolved::NotFound => Unresolved::NotFound,
            leyline_core::Unresolved::DuplicateId => Unresolved::DuplicateId,
            leyline_core::Unresolved::WrongKind => Unresolved::WrongKind,
            leyline_core::Unresolved::OutsideSpace => Unresolved::OutsideSpace,
            leyline_core::Unresolved::FileHasErrors => Unresolved::FileHasErrors,
            leyline_core::Unresolved::FileMissing => Unresolved::FileMissing,
        }),
    }
}

fn refusal(value: leyline_core::SshRefusal) -> SshRefusal {
    match value {
        leyline_core::SshRefusal::WrongProtocol => SshRefusal::WrongProtocol,
        leyline_core::SshRefusal::HostNotSet => SshRefusal::HostNotSet,
        leyline_core::SshRefusal::HostUnknown { level: l } => {
            SshRefusal::HostUnknown { level: level(l) }
        }
        leyline_core::SshRefusal::HostInvalid => SshRefusal::HostInvalid,
        leyline_core::SshRefusal::PortUnknown { level: l } => {
            SshRefusal::PortUnknown { level: level(l) }
        }
        leyline_core::SshRefusal::PortInvalid => SshRefusal::PortInvalid,
        leyline_core::SshRefusal::RouteNeeded { route } => SshRefusal::RouteNeeded {
            route: reference(&route),
        },
        leyline_core::SshRefusal::RouteUnknown { level: l } => {
            SshRefusal::RouteUnknown { level: level(l) }
        }
    }
}

fn note(value: leyline_core::SshLoginNote) -> SshLoginNote {
    match value {
        leyline_core::SshLoginNote::None => SshLoginNote::None,
        leyline_core::SshLoginNote::Unknown { level: l } => {
            SshLoginNote::Unknown { level: level(l) }
        }
        leyline_core::SshLoginNote::Personal { slot } => SshLoginNote::Personal { slot },
        leyline_core::SshLoginNote::Shared { vault, local_key } => {
            SshLoginNote::Shared { vault, local_key }
        }
    }
}

/// Why an access entry could not be found.
pub(crate) enum AccessLookup {
    /// See [`SshRefusal::NoResource`].
    NoResource,
    /// See [`SshRefusal::NoAccess`].
    NoAccess,
}

impl OpenWorkspace {
    /// The resource's id and its access entry `access_id`, after
    /// inheritance, for the resource in `file`.
    pub(crate) fn find_access(
        &self,
        file: &str,
        access_id: &str,
    ) -> Result<(String, leyline_core::ResolvedAccess), AccessLookup> {
        let workspace = self.view.workspace();
        let Some(document) = workspace.document(file) else {
            return Err(AccessLookup::NoResource);
        };
        if document.expected != Expected::Object(model::Kind::Resource) {
            return Err(AccessLookup::NoResource);
        }
        let Some(id) = document.object_file().and_then(ObjectFile::id) else {
            return Err(AccessLookup::NoResource);
        };
        let Ok(resolved) = workspace.resolve_resource(&Id(id.to_owned())) else {
            return Err(AccessLookup::NoResource);
        };
        // The id must lead back to this file.
        if resolved.file != file {
            return Err(AccessLookup::NoResource);
        }
        let Some(access) = resolved.access.iter().find(|a| a.id == access_id) else {
            return Err(AccessLookup::NoAccess);
        };
        Ok((resolved.id.to_string(), access.clone()))
    }

    fn ssh_outcome(&self, file: &str, access_id: &str) -> SshTargetOutcome {
        let refused = |reason| SshTargetOutcome::Refused { reason };
        let (resource_id, access) = match self.find_access(file, access_id) {
            Ok(found) => found,
            Err(AccessLookup::NoResource) => return refused(SshRefusal::NoResource),
            Err(AccessLookup::NoAccess) => return refused(SshRefusal::NoAccess),
        };
        match leyline_core::ssh_target(&access) {
            Ok(t) => SshTargetOutcome::Ready {
                target: SshTarget {
                    kind: match t.kind {
                        leyline_core::TerminalKind::Ssh => TerminalKind::Ssh,
                        leyline_core::TerminalKind::Sftp => TerminalKind::Sftp,
                        leyline_core::TerminalKind::Telnet => TerminalKind::Telnet,
                    },
                    resource_id,
                    access_id: access.id.clone(),
                    host: t.host,
                    port: t.port,
                    suggested_user: t.suggested_user,
                    suggested_agent_key: t.suggested_agent_key,
                    suggested_method: t.suggested_method.map(method),
                    login: note(t.login),
                    expected_host_keys: t.expected_host_keys,
                    emergency: t.emergency,
                },
            },
            Err(reason) => refused(refusal(reason)),
        }
    }

    fn rdp_outcome(&self, file: &str, access_id: &str) -> RdpTargetOutcome {
        let refused = |reason| RdpTargetOutcome::Refused { reason };
        let (resource_id, access) = match self.find_access(file, access_id) {
            Ok(found) => found,
            Err(AccessLookup::NoResource) => return refused(SshRefusal::NoResource),
            Err(AccessLookup::NoAccess) => return refused(SshRefusal::NoAccess),
        };
        match leyline_core::rdp_target(&access) {
            Ok(t) => RdpTargetOutcome::Ready {
                target: RdpTarget {
                    resource_id,
                    access_id: access.id.clone(),
                    host: t.host,
                    port: t.port,
                    expected_keys: t.expected_keys,
                    emergency: t.emergency,
                },
            },
            Err(reason) => refused(refusal(reason)),
        }
    }

    fn vnc_outcome(&self, file: &str, access_id: &str) -> VncTargetOutcome {
        let refused = |reason| VncTargetOutcome::Refused { reason };
        let (resource_id, access) = match self.find_access(file, access_id) {
            Ok(found) => found,
            Err(AccessLookup::NoResource) => return refused(SshRefusal::NoResource),
            Err(AccessLookup::NoAccess) => return refused(SshRefusal::NoAccess),
        };
        match leyline_core::vnc_target(&access) {
            Ok(t) => VncTargetOutcome::Ready {
                target: VncTarget {
                    resource_id,
                    access_id: access.id.clone(),
                    host: t.host,
                    port: t.port,
                    emergency: t.emergency,
                },
            },
            Err(reason) => refused(refusal(reason)),
        }
    }
}

// UniFFI passes owned values across the boundary, so arguments are owned.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl OpenWorkspace {
    /// The values for a terminal connection (`ssh`, `sftp` or `telnet`) to
    /// the access entry `access_id` of the resource in `file`, or why it
    /// cannot be opened in version 1. Reads memory only.
    #[must_use]
    pub fn ssh_target(&self, file: String, access_id: String) -> SshTargetOutcome {
        self.ssh_outcome(&file, &access_id)
    }

    /// The values for opening the `vnc` access entry `access_id` of the
    /// resource in `file` in the system's viewer, or why it cannot be opened
    /// in version 1. Reads memory only.
    #[must_use]
    pub fn vnc_target(&self, file: String, access_id: String) -> VncTargetOutcome {
        self.vnc_outcome(&file, &access_id)
    }

    /// The values for opening the `rdp` access entry `access_id` of the
    /// resource in `file` in the shell's RDP tab, or why it cannot be opened
    /// in version 1: the route, host and port rules of `ssh_target`, and
    /// 3389 when no level sets a port. Reads memory only.
    #[must_use]
    pub fn rdp_target(&self, file: String, access_id: String) -> RdpTargetOutcome {
        self.rdp_outcome(&file, &access_id)
    }
}
