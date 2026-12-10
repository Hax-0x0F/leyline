//! What a shell needs to open an access entry in a terminal (`ssh`, `sftp`
//! or `telnet`), a `vnc` entry in the system's viewer, or an `rdp` entry in
//! its own tab, version 1.
//!
//! This module only reads: it turns a [`ResolvedAccess`] into the values that
//! a shell's adapter passes to the system's OpenSSH client (`ssh`, `sftp`),
//! to Leyline's own Telnet client ([`crate::telnet`]) or to the system's VNC
//! viewer, or says why it cannot be opened yet. The core starts no programs
//! and opens no connections (ADR 0001); that is the adapter's job.
//!
//! `sftp` follows exactly the rules of `ssh`: the same host key checks,
//! login methods and validation. `telnet` and `vnc` have no host identity to
//! check, and the person types every login: nothing is filled in.
//!
//! **Provisional** until ADR 0008 is accepted:
//!
//! - **Routes:** route checks are not built, so an entry whose route is not
//!   `direct`, or cannot be read, is refused ([`SshRefusal::RouteNeeded`])
//!   and never connected without its checks. An entry without a route, or
//!   with a `direct` route, which has nothing to check yet, connects
//!   directly ([`crate::Reference::is_direct_route`]).
//! - **Host identity:** the shell confirms the host key on first use and
//!   stops when it changes. An expected fingerprint in shared data is only
//!   compared, never trusted ([`SshTarget::expected_host_keys`]).
//!
//! No secret is read here, and vaults are not used yet: the person types the
//! password in the terminal or chooses a key in their agent. The suggested
//! user name and agent key only fill in the form that the person confirms.

use crate::model::{KeyRef, Login, LoginMethod, Protocol};
use crate::resolve::{Level, Reference, Resolved, ResolvedAccess};

/// Longest host name or address that is accepted: a DNS name has at most
/// 253 characters.
pub const MAX_SSH_HOST: usize = 253;

/// Longest user name that is accepted.
pub const MAX_SSH_USER: usize = 256;

/// Which program a terminal access entry opens.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TerminalKind {
    /// An interactive shell with the OpenSSH client.
    Ssh,
    /// The OpenSSH `sftp` client, with the rules of `Ssh`.
    Sftp,
    /// Leyline's own Telnet client. Plain text: a person agrees before each
    /// connection, and types every login.
    Telnet,
}

/// The values for one terminal connection to an access entry (`ssh`, `sftp`
/// or `telnet`), version 1.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SshTarget {
    /// The program to open.
    pub kind: TerminalKind,
    /// The host name or address, checked by [`ssh_host_is_valid`].
    pub host: String,
    /// The port, if a level sets one. `None` leaves the protocol's default
    /// (22, or 23 for Telnet), which the adapter uses; the core never fills
    /// one in.
    pub port: Option<u16>,
    /// The user name that shared data suggests, to fill in the form.
    pub suggested_user: Option<String>,
    /// The `ssh-agent` key fingerprint that shared data suggests, to
    /// preselect in the form.
    pub suggested_agent_key: Option<String>,
    /// The method that shared data names, if any.
    pub suggested_method: Option<LoginMethod>,
    /// What shared data says about the login, for the form to explain.
    pub login: SshLoginNote,
    /// Expected host key fingerprints from shared data. Compared, never
    /// trusted (ADR 0008). Always empty for Telnet.
    pub expected_host_keys: Vec<String>,
    /// Emergency access: a person confirms every connection, and nothing is
    /// remembered (ADR 0004).
    pub emergency: bool,
}

/// What shared data suggests for the login, so the form can say it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SshLoginNote {
    /// No level suggests a login.
    None,
    /// A level that could suggest one cannot be read: nothing is suggested,
    /// and the person chooses (ADR 0004).
    Unknown {
        /// The level that cannot be read.
        level: Level,
    },
    /// Each person's own account, through a local slot. Slots are not mapped
    /// yet, so the person types the user name.
    Personal {
        /// The slot's name.
        slot: String,
    },
    /// A shared account. `vault` is true when its secret is in a vault,
    /// which version 1 does not read: the person types the password.
    /// `local_key` is true when its key is each person's own (a `local`
    /// slot), which the person chooses in their agent.
    Shared {
        /// Whether the secret is a vault reference.
        vault: bool,
        /// Whether the key is a `local` slot.
        local_key: bool,
    },
}

/// Why an access entry cannot be opened in version 1, by [`ssh_target`] or
/// [`vnc_target`].
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SshRefusal {
    /// The entry's protocol is not one that the function opens.
    WrongProtocol,
    /// No level sets a host, and the resource has no address.
    HostNotSet,
    /// A level that could set the host cannot be read.
    HostUnknown {
        /// The level that cannot be read.
        level: Level,
    },
    /// The host is not a plain host name or address.
    HostInvalid,
    /// A level that could set the port cannot be read.
    PortUnknown {
        /// The level that cannot be read.
        level: Level,
    },
    /// Port 0 is not a port.
    PortInvalid,
    /// The entry uses a route other than `direct`, or one that cannot be
    /// read, and route checks are not built yet (ADR 0008, proposed).
    /// Provisional.
    RouteNeeded {
        /// The route.
        route: Reference,
    },
    /// A level that could set the route cannot be read, so whether it needs
    /// one is not known.
    RouteUnknown {
        /// The level that cannot be read.
        level: Level,
    },
}

/// The values for a terminal connection to `access` (`ssh`, `sftp` or
/// `telnet`), or why it cannot be opened in version 1. Reads memory only.
///
/// # Errors
///
/// See [`SshRefusal`].
pub fn ssh_target(access: &ResolvedAccess) -> Result<SshTarget, SshRefusal> {
    let kind = match access.protocol {
        Protocol::Ssh => TerminalKind::Ssh,
        Protocol::Sftp => TerminalKind::Sftp,
        Protocol::Telnet => TerminalKind::Telnet,
        _ => return Err(SshRefusal::WrongProtocol),
    };
    let (host, port) = direct_address(access)?;
    let (suggested_user, suggested_agent_key, suggested_method, login) = match &access.login {
        Resolved::NotSet => (None, None, None, SshLoginNote::None),
        Resolved::Unknown { level } => (None, None, None, SshLoginNote::Unknown { level: *level }),
        Resolved::Set { value, .. } => match value {
            Login::Personal { slot, method } => (
                None,
                None,
                *method,
                SshLoginNote::Personal { slot: slot.clone() },
            ),
            Login::Shared { user, secret, key } => {
                let agent = match key {
                    Some(KeyRef::SshAgent { fingerprint }) => Some(fingerprint.clone()),
                    _ => None,
                };
                (
                    user.clone().filter(|u| ssh_user_is_valid(u)),
                    agent,
                    None,
                    SshLoginNote::Shared {
                        vault: secret.is_some(),
                        local_key: matches!(key, Some(KeyRef::Local { .. })),
                    },
                )
            }
        },
    };
    let expected_host_keys = match kind {
        TerminalKind::Telnet => Vec::new(),
        TerminalKind::Ssh | TerminalKind::Sftp => access
            .identity
            .as_ref()
            .map_or_else(Vec::new, |i| i.ssh.clone()),
    };
    Ok(SshTarget {
        kind,
        host,
        port,
        suggested_user,
        suggested_agent_key,
        suggested_method,
        login,
        expected_host_keys,
        emergency: access.emergency,
    })
}

/// The values for opening a `vnc` access entry in the system's viewer,
/// version 1: for a person only, outside Leyline. No user name and no
/// password go to the viewer.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VncTarget {
    /// The host name or address, checked by [`ssh_host_is_valid`].
    pub host: String,
    /// The port, if a level sets one. `None` leaves the viewer's default
    /// (5900).
    pub port: Option<u16>,
    /// Emergency access: a person confirms every connection.
    pub emergency: bool,
}

/// The values for opening a `vnc` access entry, or why it cannot be opened
/// in version 1. Reads memory only.
///
/// # Errors
///
/// See [`SshRefusal`].
pub fn vnc_target(access: &ResolvedAccess) -> Result<VncTarget, SshRefusal> {
    if access.protocol != Protocol::Vnc {
        return Err(SshRefusal::WrongProtocol);
    }
    let (host, port) = direct_address(access)?;
    Ok(VncTarget {
        host,
        port,
        emergency: access.emergency,
    })
}

/// The default port of RDP.
pub const RDP_DEFAULT_PORT: u16 = 3389;

/// The values for opening an `rdp` access entry in the shell's RDP tab,
/// version 1. The suggested login is not here: the login goes through
/// [`crate::LoginChooser`], with its rule for the server's identity.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RdpTarget {
    /// The host name or address, checked by [`ssh_host_is_valid`].
    pub host: String,
    /// The port: the nearest level's, or [`RDP_DEFAULT_PORT`].
    pub port: u16,
    /// Expected TLS key hashes (`tls_spki`, `sha256/…`). Compared on every
    /// connection, never trusted by themselves.
    pub expected_keys: Vec<String>,
    /// Emergency access: a person confirms every connection.
    pub emergency: bool,
}

/// The values for opening an `rdp` access entry, or why it cannot be opened
/// in version 1: the rules of [`ssh_target`] for the route, host and port.
/// Reads memory only.
///
/// # Errors
///
/// See [`SshRefusal`].
pub fn rdp_target(access: &ResolvedAccess) -> Result<RdpTarget, SshRefusal> {
    if access.protocol != Protocol::Rdp {
        return Err(SshRefusal::WrongProtocol);
    }
    let (host, port) = direct_address(access)?;
    Ok(RdpTarget {
        host,
        port: port.unwrap_or(RDP_DEFAULT_PORT),
        expected_keys: access
            .identity
            .as_ref()
            .map_or_else(Vec::new, |i| i.tls_spki.clone()),
        emergency: access.emergency,
    })
}

/// The host and port of an entry that connects directly: a route other than
/// `direct`, or one that cannot be known, is refused first (provisional,
/// ADR 0008).
fn direct_address(access: &ResolvedAccess) -> Result<(String, Option<u16>), SshRefusal> {
    // Routes first: an unknown or needed route stops everything else. A
    // `direct` route has nothing to check yet, so it connects as no route.
    match &access.route {
        Resolved::Set { value, .. } if value.is_direct_route() => {}
        Resolved::Set { value, .. } => {
            return Err(SshRefusal::RouteNeeded {
                route: value.clone(),
            });
        }
        Resolved::Unknown { level } => return Err(SshRefusal::RouteUnknown { level: *level }),
        Resolved::NotSet => {}
    }
    let host = match &access.host {
        Resolved::Set { value, .. } => value.clone(),
        Resolved::NotSet => return Err(SshRefusal::HostNotSet),
        Resolved::Unknown { level } => return Err(SshRefusal::HostUnknown { level: *level }),
    };
    if !ssh_host_is_valid(&host) {
        return Err(SshRefusal::HostInvalid);
    }
    let port = match &access.port {
        Resolved::Set { value: 0, .. } => return Err(SshRefusal::PortInvalid),
        Resolved::Set { value, .. } => Some(*value),
        Resolved::NotSet => None,
        Resolved::Unknown { level } => return Err(SshRefusal::PortUnknown { level: *level }),
    };
    Ok((host, port))
}

/// Whether `host` is a plain host name or address that the OpenSSH client
/// can only read as its destination: letters, digits and `.:%_-`, not
/// starting with `-` (so it is never an option), as the schema's `host`.
#[must_use]
pub fn ssh_host_is_valid(host: &str) -> bool {
    let mut chars = host.chars();
    let Some(first) = chars.next() else {
        return false;
    };
    host.len() <= MAX_SSH_HOST
        && first.is_ascii_alphanumeric()
        && chars.all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | ':' | '%' | '_' | '-'))
}

/// Whether a user name that a person typed, or shared data suggests, can be
/// given to the OpenSSH client as it is: not empty, not starting with `-`,
/// and without whitespace, control characters, `%` (which OpenSSH can
/// expand) or the shell characters that OpenSSH refuses in a user name on
/// its command line.
#[must_use]
pub fn ssh_user_is_valid(user: &str) -> bool {
    !user.is_empty()
        && user.len() <= MAX_SSH_USER
        && !user.starts_with('-')
        && !user.chars().any(|c| {
            c.is_whitespace()
                || c.is_control()
                || matches!(
                    c,
                    '%' | '\''
                        | '"'
                        | '`'
                        | '$'
                        | ';'
                        | '&'
                        | '|'
                        | '<'
                        | '>'
                        | '('
                        | ')'
                        | '{'
                        | '}'
                        | '*'
                        | '?'
                        | '!'
                        | '~'
                        | '['
                        | ']'
                        | '#'
                )
                // Invisible formatting characters could hide what is sent.
                || matches!(c, '\u{200B}'..='\u{200F}' | '\u{202A}'..='\u{202E}' | '\u{2060}'..='\u{2064}' | '\u{FEFF}')
        })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{Id, Identity, RouteType, SecretRef};
    use crate::resolve::Place;
    use crate::resolve::Unresolved;

    fn place(level: Level) -> Place {
        Place {
            level,
            id: Id("r".to_owned()),
            file: "spaces/s/resources/r.yml".to_owned(),
            pointer: "/x".to_owned(),
            line: None,
        }
    }

    fn access() -> ResolvedAccess {
        ResolvedAccess {
            id: "ssh".to_owned(),
            label: None,
            protocol: Protocol::Ssh,
            emergency: false,
            host: Resolved::Set {
                value: "192.0.2.10".to_owned(),
                from: place(Level::Resource),
            },
            port: Resolved::NotSet,
            route: Resolved::NotSet,
            login: Resolved::NotSet,
            url: None,
            connector: None,
            identity: None,
        }
    }

    #[test]
    fn a_direct_entry_opens() {
        let t = ssh_target(&access()).expect("opens");
        assert_eq!(t.host, "192.0.2.10");
        assert_eq!(t.port, None);
        assert_eq!(t.login, SshLoginNote::None);
        assert!(!t.emergency);
    }

    fn route(route_type: Option<RouteType>, problem: Option<Unresolved>) -> Resolved<Reference> {
        Resolved::Set {
            value: Reference {
                id: Id("eeeeeeee-0000-4000-8000-000000000014".to_owned()),
                name: Some("VPN".to_owned()),
                file: None,
                problem,
                route_type,
            },
            from: place(Level::Space),
        }
    }

    #[test]
    fn a_route_is_refused_before_anything_else() {
        let mut a = access();
        a.host = Resolved::NotSet;
        for route_type in [
            Some(RouteType::Jump),
            Some(RouteType::External),
            Some(RouteType::Any),
            None,
        ] {
            a.route = route(route_type, None);
            assert!(
                matches!(ssh_target(&a), Err(SshRefusal::RouteNeeded { .. })),
                "{route_type:?}"
            );
        }
        // A direct route that cannot be read is not known to be direct.
        a.route = route(Some(RouteType::Direct), Some(Unresolved::FileHasErrors));
        assert!(matches!(
            ssh_target(&a),
            Err(SshRefusal::RouteNeeded { .. })
        ));
        a.route = Resolved::Unknown {
            level: Level::Location,
        };
        assert_eq!(
            ssh_target(&a),
            Err(SshRefusal::RouteUnknown {
                level: Level::Location
            })
        );
    }

    #[test]
    fn a_direct_route_connects_as_no_route() {
        let mut a = access();
        let plain = ssh_target(&a).unwrap();
        a.route = route(Some(RouteType::Direct), None);
        assert_eq!(ssh_target(&a), Ok(plain));
        a.protocol = Protocol::Rdp;
        assert!(rdp_target(&a).is_ok());
        a.protocol = Protocol::Vnc;
        assert!(vnc_target(&a).is_ok());
        // The rest of the entry is still checked.
        a.protocol = Protocol::Ssh;
        a.host = Resolved::NotSet;
        assert_eq!(ssh_target(&a), Err(SshRefusal::HostNotSet));
    }

    #[test]
    fn host_and_port_problems_are_refused() {
        let mut a = access();
        a.host = Resolved::NotSet;
        assert_eq!(ssh_target(&a), Err(SshRefusal::HostNotSet));
        a.host = Resolved::Unknown {
            level: Level::Space,
        };
        assert_eq!(
            ssh_target(&a),
            Err(SshRefusal::HostUnknown {
                level: Level::Space
            })
        );
        a.host = Resolved::Set {
            value: "-oProxyCommand=x".to_owned(),
            from: place(Level::Access),
        };
        assert_eq!(ssh_target(&a), Err(SshRefusal::HostInvalid));
        let mut a = access();
        a.port = Resolved::Set {
            value: 0,
            from: place(Level::Access),
        };
        assert_eq!(ssh_target(&a), Err(SshRefusal::PortInvalid));
        a.port = Resolved::Unknown {
            level: Level::Location,
        };
        assert_eq!(
            ssh_target(&a),
            Err(SshRefusal::PortUnknown {
                level: Level::Location
            })
        );
        a.port = Resolved::Set {
            value: 2222,
            from: place(Level::Space),
        };
        assert_eq!(ssh_target(&a).expect("opens").port, Some(2222));
    }

    #[test]
    fn other_protocols_are_refused() {
        let mut a = access();
        for protocol in [
            Protocol::Web,
            Protocol::Rdp,
            Protocol::Vnc,
            Protocol::Winbox,
            Protocol::Mcp,
        ] {
            a.protocol = protocol;
            assert_eq!(ssh_target(&a), Err(SshRefusal::WrongProtocol), "{protocol}");
        }
        for protocol in [
            Protocol::Ssh,
            Protocol::Sftp,
            Protocol::Telnet,
            Protocol::Web,
        ] {
            a.protocol = protocol;
            assert_eq!(vnc_target(&a), Err(SshRefusal::WrongProtocol), "{protocol}");
        }
    }

    #[test]
    fn sftp_has_the_rules_of_ssh() {
        let mut a = access();
        a.protocol = Protocol::Sftp;
        a.identity = Some(Identity {
            ssh: vec!["SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB".to_owned()],
            tls_spki: vec![],
        });
        let t = ssh_target(&a).expect("opens");
        assert_eq!(t.kind, TerminalKind::Sftp);
        assert_eq!(t.expected_host_keys.len(), 1);
        a.host = Resolved::Set {
            value: "-oProxyCommand=x".to_owned(),
            from: place(Level::Access),
        };
        assert_eq!(ssh_target(&a), Err(SshRefusal::HostInvalid));
    }

    #[test]
    fn telnet_has_no_host_identity_and_keeps_its_default_port() {
        let mut a = access();
        a.protocol = Protocol::Telnet;
        a.identity = Some(Identity {
            ssh: vec!["SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB".to_owned()],
            tls_spki: vec![],
        });
        let t = ssh_target(&a).expect("opens");
        assert_eq!(t.kind, TerminalKind::Telnet);
        assert_eq!(t.port, None);
        assert_eq!(t.expected_host_keys, Vec::<String>::new());
        a.route = Resolved::Unknown {
            level: Level::Space,
        };
        assert_eq!(
            ssh_target(&a),
            Err(SshRefusal::RouteUnknown {
                level: Level::Space
            })
        );
    }

    #[test]
    fn vnc_gives_only_host_and_port() {
        let mut a = access();
        a.protocol = Protocol::Vnc;
        a.port = Resolved::Set {
            value: 5901,
            from: place(Level::Access),
        };
        let t = vnc_target(&a).expect("opens");
        assert_eq!(t.host, "192.0.2.10");
        assert_eq!(t.port, Some(5901));
        a.host = Resolved::Set {
            value: "user@host".to_owned(),
            from: place(Level::Access),
        };
        assert_eq!(vnc_target(&a), Err(SshRefusal::HostInvalid));
        a.host = Resolved::NotSet;
        assert_eq!(vnc_target(&a), Err(SshRefusal::HostNotSet));
    }

    #[test]
    fn rdp_has_the_address_rules_of_ssh_and_its_own_default_port() {
        let mut a = access();
        a.protocol = Protocol::Rdp;
        let t = rdp_target(&a).expect("opens");
        assert_eq!(t.host, "192.0.2.10");
        assert_eq!(t.port, RDP_DEFAULT_PORT);
        assert_eq!(t.expected_keys, Vec::<String>::new());
        a.port = Resolved::Set {
            value: 0,
            from: place(Level::Access),
        };
        assert_eq!(rdp_target(&a), Err(SshRefusal::PortInvalid));
        a.port = Resolved::Set {
            value: 3390,
            from: place(Level::Access),
        };
        a.identity = Some(crate::model::Identity {
            ssh: vec!["SHA256:x".to_owned()],
            tls_spki: vec!["sha256/AAAA".to_owned()],
        });
        let t = rdp_target(&a).expect("opens");
        assert_eq!(t.port, 3390);
        assert_eq!(t.expected_keys, vec!["sha256/AAAA".to_owned()]);
        a.host = Resolved::Set {
            value: "-oProxyCommand".to_owned(),
            from: place(Level::Access),
        };
        assert_eq!(rdp_target(&a), Err(SshRefusal::HostInvalid));
        a.protocol = Protocol::Ssh;
        assert_eq!(rdp_target(&a), Err(SshRefusal::WrongProtocol));
    }

    #[test]
    fn a_shared_login_fills_in_the_form_only() {
        let mut a = access();
        a.login = Resolved::Set {
            value: Login::Shared {
                user: Some("deploy".to_owned()),
                secret: Some(SecretRef::Local {
                    slot: "s".to_owned(),
                }),
                key: Some(KeyRef::SshAgent {
                    fingerprint: "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA".to_owned(),
                }),
            },
            from: place(Level::Location),
        };
        a.identity = Some(Identity {
            ssh: vec!["SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB".to_owned()],
            tls_spki: vec![],
        });
        a.emergency = true;
        let t = ssh_target(&a).expect("opens");
        assert_eq!(t.suggested_user.as_deref(), Some("deploy"));
        assert_eq!(
            t.suggested_agent_key.as_deref(),
            Some("SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
        );
        assert_eq!(
            t.login,
            SshLoginNote::Shared {
                vault: true,
                local_key: false
            }
        );
        assert_eq!(t.expected_host_keys.len(), 1);
        assert!(t.emergency);
    }

    #[test]
    fn an_unsafe_suggested_user_is_not_filled_in() {
        let mut a = access();
        a.login = Resolved::Set {
            value: Login::Shared {
                user: Some("-oProxyCommand=x".to_owned()),
                secret: None,
                key: None,
            },
            from: place(Level::Access),
        };
        assert_eq!(ssh_target(&a).expect("opens").suggested_user, None);
    }

    #[test]
    fn personal_and_unknown_logins_suggest_no_user() {
        let mut a = access();
        a.login = Resolved::Set {
            value: Login::Personal {
                slot: "admin".to_owned(),
                method: Some(LoginMethod::Key),
            },
            from: place(Level::Space),
        };
        let t = ssh_target(&a).expect("opens");
        assert_eq!(t.suggested_user, None);
        assert_eq!(t.suggested_method, Some(LoginMethod::Key));
        assert_eq!(
            t.login,
            SshLoginNote::Personal {
                slot: "admin".to_owned()
            }
        );
        a.login = Resolved::Unknown {
            level: Level::Space,
        };
        assert_eq!(
            ssh_target(&a).expect("opens").login,
            SshLoginNote::Unknown {
                level: Level::Space
            }
        );
    }

    #[test]
    fn hosts() {
        for ok in [
            "192.0.2.10",
            "host.example.com",
            "2001:db8::10",
            "fe80::1%en0",
            "a",
        ] {
            assert!(ssh_host_is_valid(ok), "{ok}");
        }
        for bad in [
            "",
            "-oProxyCommand=x",
            "user@host",
            "host name",
            "[2001:db8::1]",
            "host\n",
            ".host",
            &"a".repeat(MAX_SSH_HOST + 1),
        ] {
            assert!(!ssh_host_is_valid(bad), "{bad:?}");
        }
    }

    #[test]
    fn users() {
        for ok in ["root", "ops", "user@example.com", "DOMAIN\\user", "zażółć"] {
            assert!(ssh_user_is_valid(ok), "{ok}");
        }
        for bad in [
            "",
            "-l",
            "a b",
            "a\tb",
            "a\u{0}",
            "%u",
            "a;b",
            "$(x)",
            "`x`",
            "a\u{202E}b",
            "a'b",
            &"a".repeat(MAX_SSH_USER + 1),
        ] {
            assert!(!ssh_user_is_valid(bad), "{bad:?}");
        }
    }
}
