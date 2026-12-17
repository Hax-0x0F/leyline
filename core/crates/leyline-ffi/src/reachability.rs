//! Reachability checks for the shell (ADR 0033, section 5).
//!
//! **Reachability** is checked by the core, never by the shell: a TCP
//! connection to an access entry's address and port, closed after the
//! handshake, with no data and no login. Results stay in memory in
//! [`ReachabilityChecker`]; nothing here writes them anywhere. The per-
//! workspace off switch is local state, kept in [`crate::logins::Logins`]
//! (`reachability_checks_on`); the shell passes its value to each call.
//! `check` blocks for up to a few seconds: call it off the main thread.

use std::sync::Arc;

use leyline_core::model::Id;
use leyline_core::{
    LocalNetwork, Reachability, ReachabilityBoard, ReachabilityKey, ReachabilityReason,
    ReachabilitySettings, ReachabilityState, reachability_summary,
};

use crate::OpenWorkspace;

/// What a check found.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ReachabilityMark {
    /// Something answered: a filled green circle.
    Reachable,
    /// Nothing answered: a filled red circle with a cross.
    Unreachable,
    /// Not checked, or no result: a hollow circle.
    Unknown,
}

/// Why, as a value that a shell can translate. `text` in
/// [`ReachabilityResult`] is the English text.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs)]
pub enum ReachabilityWhy {
    Answered { port: u16 },
    Refused { port: u16 },
    NoAnswer { seconds: u64 },
    NoRoute,
    NameNotFound,
    Failed,
    ChecksOff,
    BehindJumpHost,
    ExternalRoute,
    RouteChosenLater,
    RouteUnreadable,
    NoAddress,
    Connector,
    Loopback,
    UntilFirstConnect,
}

/// A state and its reason.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ReachabilityResult {
    /// What was found.
    pub mark: ReachabilityMark,
    /// Why.
    pub why: ReachabilityWhy,
    /// The reason in English, such as "Port 22 refused", "No answer in 3 s"
    /// or "Checks off".
    pub text: String,
}

/// The result for one access entry.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct EntryReachability {
    /// The access entry's id.
    pub access: String,
    /// The result.
    pub result: ReachabilityResult,
}

/// The results for one resource.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ResourceReachability {
    /// The resource's id.
    pub resource: String,
    /// The mark for the resource: reachable if any entry answered,
    /// unreachable if some were checked and none answered, else unknown.
    pub summary: ReachabilityResult,
    /// The entries, in the order of the file.
    pub entries: Vec<EntryReachability>,
}

/// Whether a check may connect to the local network.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum LocalNetworkPolicy {
    /// Yes: the person's first Connect to the local network has happened.
    Allowed,
    /// Not yet: a target on the local network is unknown ("Not checked until
    /// the first Connect"), so that the check never brings up macOS's Local
    /// Network permission dialog before that Connect. A name is looked up
    /// first and the address it gives counts.
    AfterFirstConnect,
}

fn why(reason: ReachabilityReason) -> ReachabilityWhy {
    match reason {
        ReachabilityReason::Answered { port } => ReachabilityWhy::Answered { port },
        ReachabilityReason::Refused { port } => ReachabilityWhy::Refused { port },
        ReachabilityReason::NoAnswer { seconds } => ReachabilityWhy::NoAnswer { seconds },
        ReachabilityReason::NoRoute => ReachabilityWhy::NoRoute,
        ReachabilityReason::NameNotFound => ReachabilityWhy::NameNotFound,
        ReachabilityReason::ChecksOff => ReachabilityWhy::ChecksOff,
        ReachabilityReason::BehindJumpHost => ReachabilityWhy::BehindJumpHost,
        ReachabilityReason::ExternalRoute => ReachabilityWhy::ExternalRoute,
        ReachabilityReason::RouteChosenLater => ReachabilityWhy::RouteChosenLater,
        ReachabilityReason::RouteUnreadable => ReachabilityWhy::RouteUnreadable,
        ReachabilityReason::NoAddress => ReachabilityWhy::NoAddress,
        ReachabilityReason::Connector => ReachabilityWhy::Connector,
        ReachabilityReason::Loopback => ReachabilityWhy::Loopback,
        ReachabilityReason::UntilFirstConnect => ReachabilityWhy::UntilFirstConnect,
        // The core's reasons are not exhaustive for other crates.
        _ => ReachabilityWhy::Failed,
    }
}

fn result(found: Reachability) -> ReachabilityResult {
    ReachabilityResult {
        mark: match found.state {
            ReachabilityState::Reachable => ReachabilityMark::Reachable,
            ReachabilityState::Unreachable => ReachabilityMark::Unreachable,
            ReachabilityState::Unknown => ReachabilityMark::Unknown,
        },
        why: why(found.reason),
        text: found.reason.text(),
    }
}

fn off() -> Reachability {
    Reachability {
        state: ReachabilityState::Unknown,
        reason: ReachabilityReason::ChecksOff,
    }
}

/// Checks a workspace's resources and keeps the last results in memory.
#[derive(uniffi::Object)]
pub struct ReachabilityChecker {
    workspace: Arc<OpenWorkspace>,
    board: ReachabilityBoard,
}

#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl ReachabilityChecker {
    /// A checker for `workspace`, with no results.
    #[uniffi::constructor]
    pub fn new(workspace: Arc<OpenWorkspace>) -> Arc<ReachabilityChecker> {
        Arc::new(ReachabilityChecker {
            workspace,
            board: ReachabilityBoard::new(),
        })
    }

    /// Checks every access entry of the resources with these ids now and
    /// returns the results, in the order of `resources`. The shell calls it
    /// when a workspace opens (the resources the sidebar shows), when a
    /// resource is selected, and every 2 minutes for the resources shown.
    /// `checks_on` is the per-workspace setting; off, nothing connects, every
    /// result is "Checks off" and kept results are dropped. At most 8
    /// connections run at a time, each for at most 3 seconds, with no
    /// retry. An id that is not a resource gives no result. **Blocks:
    /// worker-only.**
    pub fn check(
        &self,
        resources: Vec<String>,
        checks_on: bool,
        local: LocalNetworkPolicy,
    ) -> Vec<ResourceReachability> {
        let ids: Vec<Id> = resources.into_iter().map(Id).collect();
        let settings = ReachabilitySettings {
            on: checks_on,
            local: match local {
                LocalNetworkPolicy::Allowed => LocalNetwork::Allowed,
                LocalNetworkPolicy::AfterFirstConnect => LocalNetwork::AfterFirstConnect,
            },
        };
        let found = self
            .board
            .check_resources(self.workspace.view.workspace(), &ids, settings);
        group(&ids, &found)
    }

    /// The last results of these resources, without checking: entries that
    /// were not checked are missing, and with `checks_on` false every entry
    /// is "Checks off". Reads memory only.
    pub fn last(&self, resources: Vec<String>, checks_on: bool) -> Vec<ResourceReachability> {
        let ids: Vec<Id> = resources.into_iter().map(Id).collect();
        let mut found = Vec::new();
        for id in &ids {
            let Ok(resolved) = self.workspace.view.workspace().resolve_resource(id) else {
                continue;
            };
            for access in &resolved.access {
                let key = ReachabilityKey {
                    resource: id.clone(),
                    access: access.id.clone(),
                };
                let value = if checks_on {
                    self.board.get(&key)
                } else {
                    Some(off())
                };
                if let Some(value) = value {
                    found.push((key, value));
                }
            }
        }
        group(&ids, &found)
    }

    /// Forgets every result.
    pub fn forget(&self) {
        self.board.clear();
    }
}

fn group(ids: &[Id], found: &[(ReachabilityKey, Reachability)]) -> Vec<ResourceReachability> {
    let mut out = Vec::new();
    for id in ids {
        let entries: Vec<(&str, Reachability)> = found
            .iter()
            .filter(|(k, _)| &k.resource == id)
            .map(|(k, r)| (k.access.as_str(), *r))
            .collect();
        if entries.is_empty() {
            continue;
        }
        let all: Vec<Reachability> = entries.iter().map(|(_, r)| *r).collect();
        out.push(ResourceReachability {
            resource: id.to_string(),
            summary: result(reachability_summary(&all)),
            entries: entries
                .into_iter()
                .map(|(access, r)| EntryReachability {
                    access: access.to_owned(),
                    result: result(r),
                })
                .collect(),
        });
    }
    out
}
