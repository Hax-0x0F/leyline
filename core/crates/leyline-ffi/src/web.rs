//! What the macOS shell needs to open a web access entry, version 1: the
//! core's [`leyline_core::web_target`], copied into plain data types.
//!
//! It only reads memory. It never connects: the shell's web view does
//! (ADR 0001). Routes and the rules for identity are provisional until
//! ADR 0008 is accepted; the core's module says how.

use crate::OpenWorkspace;
use crate::ssh::{AccessLookup, level, reference};
use crate::types::{Level, ReferenceInfo};

/// The scheme of a web access entry.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum WebScheme {
    /// HTTPS.
    Https,
    /// Plain HTTP.
    Http,
}

/// The values for one web tab of an access entry. Shared data chooses only
/// these.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct WebTarget {
    /// The resource's id.
    pub resource_id: String,
    /// The access entry's id.
    pub access_id: String,
    /// The scheme.
    pub scheme: WebScheme,
    /// The host in lower case; an IPv6 address has no brackets.
    pub host: String,
    /// The port, if the URL names one; otherwise the scheme's default.
    pub port: Option<u16>,
    /// The path with its query and fragment, starting with `/`.
    pub path: String,
    /// A user name that shared data suggests for HTTP authentication.
    pub suggested_user: Option<String>,
    /// Expected certificate keys (`sha256/…`). Compared, never trusted.
    pub expected_tls_spki: Vec<String>,
    /// Emergency access.
    pub emergency: bool,
}

/// Why an access entry cannot be opened in a web tab in version 1.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum WebRefusal {
    /// The resource file is not a resource of this workspace, has errors,
    /// has no id, or shares its id with another file.
    NoResource,
    /// The resource has no access entry with that id.
    NoAccess,
    /// The entry is not a `web` entry.
    NotWeb,
    /// The entry has no URL.
    UrlNotSet,
    /// The URL is not one that version 1 opens.
    UrlInvalid,
    /// The host is a loopback address.
    Loopback,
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

/// The result of [`OpenWorkspace::web_target`].
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum WebTargetOutcome {
    /// The entry can be opened.
    Ready {
        /// Its values.
        target: WebTarget,
    },
    /// It cannot.
    Refused {
        /// Why.
        reason: WebRefusal,
    },
}

/// Whether a host, as a web view reads it, reaches this computer
/// ([`leyline_core::host_is_loopback`]).
#[uniffi::export]
#[must_use]
#[allow(clippy::needless_pass_by_value)]
pub fn web_host_is_loopback(host: String) -> bool {
    leyline_core::host_is_loopback(&host)
}

fn refusal(value: leyline_core::WebRefusal) -> WebRefusal {
    match value {
        leyline_core::WebRefusal::NotWeb => WebRefusal::NotWeb,
        leyline_core::WebRefusal::UrlNotSet => WebRefusal::UrlNotSet,
        leyline_core::WebRefusal::UrlInvalid => WebRefusal::UrlInvalid,
        leyline_core::WebRefusal::Loopback => WebRefusal::Loopback,
        leyline_core::WebRefusal::RouteNeeded { route } => WebRefusal::RouteNeeded {
            route: reference(&route),
        },
        leyline_core::WebRefusal::RouteUnknown { level: l } => {
            WebRefusal::RouteUnknown { level: level(l) }
        }
    }
}

// UniFFI passes owned values across the boundary, so arguments are owned.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl OpenWorkspace {
    /// The values for a web tab of the access entry `access_id` of the
    /// resource in `file`, or why it cannot be opened in version 1. Reads
    /// memory only.
    #[must_use]
    pub fn web_target(&self, file: String, access_id: String) -> WebTargetOutcome {
        let refused = |reason| WebTargetOutcome::Refused { reason };
        let (resource_id, access) = match self.find_access(&file, &access_id) {
            Ok(found) => found,
            Err(AccessLookup::NoResource) => return refused(WebRefusal::NoResource),
            Err(AccessLookup::NoAccess) => return refused(WebRefusal::NoAccess),
        };
        match leyline_core::web_target(&access) {
            Ok(t) => WebTargetOutcome::Ready {
                target: WebTarget {
                    resource_id,
                    access_id: access.id.clone(),
                    scheme: match t.scheme {
                        leyline_core::WebScheme::Https => WebScheme::Https,
                        leyline_core::WebScheme::Http => WebScheme::Http,
                    },
                    host: t.host,
                    port: t.port,
                    path: t.path,
                    suggested_user: t.suggested_user,
                    expected_tls_spki: t.expected_tls_spki,
                    emergency: t.emergency,
                },
            },
            Err(reason) => refused(refusal(reason)),
        }
    }
}
