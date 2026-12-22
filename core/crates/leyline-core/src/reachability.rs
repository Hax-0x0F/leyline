//! Reachability: whether something answers a TCP connection to an access
//! entry's address and port (ADR 0033, section 5).
//!
//! The check opens a connection and closes it when the handshake ends. It
//! sends no data and never logs in. **"Reachable" means that something
//! answered on that port, not that it is the right device**: identity is
//! checked only at Connect (ADR 0008).
//!
//! - Only an entry with a `direct` route, or none, is checked. Any other
//!   route is unknown with the reason, because a check that skips the route
//!   can reach another device with the same address. An `mcp` entry is never
//!   checked.
//! - At most [`MAX_AT_ONCE`] checks run at a time, each for at most
//!   [`TIME_LIMIT`], with no retry.
//! - **Results stay in memory** ([`Board`]). Nothing here writes them to a
//!   workspace, an event, a history or local state.
//! - A loopback address is never checked, as a web entry never opens one.
//! - The core has no async runtime and this adds no dependency: the checks
//!   run on plain threads.
//!
//! **The Local Network permission of macOS** (hypothesis, not tested on a
//! Mac: a connection from the app to an address on the local network is what
//! brings up the dialog). With [`LocalNetwork::AfterFirstConnect`] a target on
//! the local network ([`is_local_network`]) is not connected to, and is unknown
//! with a reason, so the first check cannot bring the dialog up before the
//! person's first Connect. The shell switches to [`LocalNetwork::Allowed`]
//! once a Connect to such an address has happened. A name is looked up first,
//! and the address it gives is what counts.

use std::collections::HashMap;
use std::fmt;
use std::io::{self, ErrorKind};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, TcpStream, ToSocketAddrs};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::mpsc;
use std::sync::{Mutex, PoisonError};
use std::thread;
use std::time::{Duration, Instant};

use crate::model::{Id, Protocol, RouteType};
use crate::resolve::{Resolved, ResolvedAccess};
use crate::web::{WebRefusal, WebScheme, web_target};

/// The most checks that run at one time.
pub const MAX_AT_ONCE: usize = 8;

/// How long one check may take, name lookup included.
pub const TIME_LIMIT: Duration = Duration::from_secs(3);

/// What a check found.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum State {
    /// Something answered.
    Reachable,
    /// Nothing answered.
    Unreachable,
    /// Not checked, or no result.
    Unknown,
}

/// Why a state is what it is. [`Reason::text`] is the English text; a shell
/// that translates uses the variant.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum Reason {
    /// The connection was accepted.
    Answered {
        /// The port.
        port: u16,
    },
    /// The host answered that the port is closed.
    Refused {
        /// The port.
        port: u16,
    },
    /// Nothing answered within the limit.
    NoAnswer {
        /// The limit, in seconds.
        seconds: u64,
    },
    /// There is no route to the host, or the network refused.
    NoRoute,
    /// The name has no address.
    NameNotFound,
    /// Another error from the system.
    Failed,
    /// The person turned the checks off for this workspace.
    ChecksOff,
    /// The entry's route is a jump route.
    BehindJumpHost,
    /// The entry's route is an external one (a VPN or similar).
    ExternalRoute,
    /// The entry's route is one of several that a person chooses.
    RouteChosenLater,
    /// The route cannot be read or is not known.
    RouteUnreadable,
    /// The entry has no address, no URL or one that cannot be used.
    NoAddress,
    /// The entry is a connector (`mcp`), not an address.
    Connector,
    /// A loopback address.
    Loopback,
    /// On the local network, before the first Connect (see the module text).
    UntilFirstConnect,
}

impl Reason {
    /// A short English text for the interface, such as "Port 22 refused".
    #[must_use]
    pub fn text(self) -> String {
        match self {
            Reason::Answered { port } => format!("Port {port} answered"),
            Reason::Refused { port } => format!("Port {port} refused"),
            Reason::NoAnswer { seconds } => format!("No answer in {seconds} s"),
            Reason::NoRoute => "No route to the host".to_owned(),
            Reason::NameNotFound => "Name not found".to_owned(),
            Reason::Failed => "The check failed".to_owned(),
            Reason::ChecksOff => "Checks off".to_owned(),
            Reason::BehindJumpHost => "Not checked: behind a jump host".to_owned(),
            Reason::ExternalRoute => "Not checked: external route".to_owned(),
            Reason::RouteChosenLater => "Not checked: the route is chosen at Connect".to_owned(),
            Reason::RouteUnreadable => "Not checked: the route cannot be read".to_owned(),
            Reason::NoAddress => "Not checked: no usable address".to_owned(),
            Reason::Connector => "Not checked: connector".to_owned(),
            Reason::Loopback => "Not checked: local address".to_owned(),
            Reason::UntilFirstConnect => "Not checked until the first Connect".to_owned(),
        }
    }
}

impl fmt::Display for Reason {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.text())
    }
}

/// A state and why.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct Reachability {
    /// What was found.
    pub state: State,
    /// Why.
    pub reason: Reason,
}

impl Reachability {
    const fn unknown(reason: Reason) -> Reachability {
        Reachability {
            state: State::Unknown,
            reason,
        }
    }
}

/// Where a check connects.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Target {
    /// A host name or an IP address, without brackets.
    pub host: String,
    /// The port.
    pub port: u16,
}

/// What to do for one access entry.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Plan {
    /// Connect to the target.
    Check(Target),
    /// Do not; the entry is unknown for this reason.
    Skip(Reason),
}

/// The port of a protocol when no level sets one. `WinBox`: 8291, from the
/// `MikroTik` manual (`management-tools/winbox.md`, no date; manual 7.26).
fn default_port(protocol: Protocol) -> Option<u16> {
    match protocol {
        Protocol::Ssh | Protocol::Sftp => Some(22),
        Protocol::Telnet => Some(23),
        Protocol::Rdp => Some(3389),
        Protocol::Vnc => Some(5900),
        Protocol::Winbox => Some(8291),
        Protocol::Web | Protocol::Mcp => None,
    }
}

fn is_loopback_host(host: &str) -> bool {
    let host = host.trim_end_matches('.').to_ascii_lowercase();
    host == "localhost"
        || host.ends_with(".localhost")
        || host.parse::<IpAddr>().is_ok_and(is_this_computer)
}

/// Whether a connection to `ip` reaches this computer: loopback, and the
/// unspecified address, each also in its IPv4-mapped form.
fn is_this_computer(ip: IpAddr) -> bool {
    let ip = ip.to_canonical();
    ip.is_loopback() || ip.is_unspecified()
}

/// What to do for an access entry, from the rules of ADR 0033 section 5.
/// Reads memory only.
#[must_use]
pub fn plan(access: &ResolvedAccess) -> Plan {
    if access.protocol == Protocol::Mcp {
        return Plan::Skip(Reason::Connector);
    }
    match &access.route {
        Resolved::NotSet => {}
        Resolved::Unknown { .. } => return Plan::Skip(Reason::RouteUnreadable),
        Resolved::Set { value, .. } => {
            if value.problem.is_some() {
                return Plan::Skip(Reason::RouteUnreadable);
            }
            match value.route_type {
                Some(RouteType::Direct) => {}
                Some(RouteType::Jump) => return Plan::Skip(Reason::BehindJumpHost),
                Some(RouteType::External) => return Plan::Skip(Reason::ExternalRoute),
                Some(RouteType::Any) => return Plan::Skip(Reason::RouteChosenLater),
                None => return Plan::Skip(Reason::RouteUnreadable),
            }
        }
    }
    let (host, port) = if access.protocol == Protocol::Web {
        match web_target(access) {
            Ok(web) => {
                let port = web.port.unwrap_or(match web.scheme {
                    WebScheme::Https => 443,
                    WebScheme::Http => 80,
                });
                (web.host, port)
            }
            Err(WebRefusal::Loopback) => return Plan::Skip(Reason::Loopback),
            Err(_) => return Plan::Skip(Reason::NoAddress),
        }
    } else {
        let Some(host) = access.host.value() else {
            return Plan::Skip(if access.host.is_unknown() {
                Reason::RouteUnreadable
            } else {
                Reason::NoAddress
            });
        };
        let port = match &access.port {
            Resolved::Set { value, .. } => Some(*value),
            Resolved::NotSet => default_port(access.protocol),
            Resolved::Unknown { .. } => return Plan::Skip(Reason::RouteUnreadable),
        };
        let Some(port) = port else {
            return Plan::Skip(Reason::NoAddress);
        };
        (host.clone(), port)
    };
    if host.is_empty() || port == 0 {
        return Plan::Skip(Reason::NoAddress);
    }
    if is_loopback_host(&host) {
        return Plan::Skip(Reason::Loopback);
    }
    Plan::Check(Target { host, port })
}

/// Whether an address is on a local network, where macOS asks for the Local
/// Network permission (hypothesis): private IPv4 ranges, link-local, IPv6
/// unique local and link-local, and multicast.
#[must_use]
pub fn is_local_network(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => is_local_v4(v4),
        IpAddr::V6(v6) => {
            if let Some(v4) = v6.to_ipv4_mapped() {
                return is_local_v4(v4);
            }
            is_local_v6(v6)
        }
    }
}

fn is_local_v4(ip: Ipv4Addr) -> bool {
    let [a, b, ..] = ip.octets();
    ip.is_private()
        || ip.is_link_local()
        || ip.is_multicast()
        || (a == 100 && (64..128).contains(&b))
}

fn is_local_v6(ip: Ipv6Addr) -> bool {
    let first = ip.segments()[0];
    (first & 0xfe00) == 0xfc00 || (first & 0xffc0) == 0xfe80 || ip.is_multicast()
}

/// Whether a name is looked up on the local network: `.local`, which mDNS
/// answers.
fn is_local_name(host: &str) -> bool {
    let host = host.trim_end_matches('.').to_ascii_lowercase();
    host.rsplit_once('.')
        .is_some_and(|(_, last)| last == "local")
}

/// Whether a check may connect to a local network address.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LocalNetwork {
    /// Yes: a Connect to the local network has happened.
    Allowed,
    /// Not before the person's first Connect: such a target is unknown.
    AfterFirstConnect,
}

/// The result of one connection to `target`, within `limit`.
#[must_use]
pub fn probe(target: &Target, limit: Duration, local: LocalNetwork) -> Reachability {
    let started = Instant::now();
    let port = target.port;
    let seconds = limit.as_secs();
    let no_answer = Reachability {
        state: State::Unreachable,
        reason: Reason::NoAnswer { seconds },
    };
    if local == LocalNetwork::AfterFirstConnect && is_local_name(&target.host) {
        return Reachability::unknown(Reason::UntilFirstConnect);
    }
    let named = target.host.parse::<IpAddr>().is_err();
    let mut addrs = match resolve(&target.host, port, limit) {
        Ok(addrs) => addrs,
        Err(Lookup::TimedOut) => return no_answer,
        Err(Lookup::NotFound) => {
            return Reachability {
                state: State::Unreachable,
                reason: Reason::NameNotFound,
            };
        }
    };
    // A name that resolves to this computer: the plan sees only spellings.
    if named {
        addrs.retain(|a| !is_this_computer(a.ip()));
        if addrs.is_empty() {
            return Reachability::unknown(Reason::Loopback);
        }
    }
    if local == LocalNetwork::AfterFirstConnect && addrs.iter().any(|a| is_local_network(a.ip())) {
        return Reachability::unknown(Reason::UntilFirstConnect);
    }
    let mut last = Reason::NoAnswer { seconds };
    for addr in addrs {
        let Some(left) = limit
            .checked_sub(started.elapsed())
            .filter(|d| !d.is_zero())
        else {
            return no_answer;
        };
        match TcpStream::connect_timeout(&addr, left) {
            // Dropping the stream closes it. No byte was sent.
            Ok(stream) => {
                drop(stream);
                return Reachability {
                    state: State::Reachable,
                    reason: Reason::Answered { port },
                };
            }
            Err(error) => last = reason_of(&error, port, seconds),
        }
    }
    Reachability {
        state: State::Unreachable,
        reason: last,
    }
}

fn reason_of(error: &io::Error, port: u16, seconds: u64) -> Reason {
    match error.kind() {
        ErrorKind::ConnectionRefused => Reason::Refused { port },
        ErrorKind::TimedOut | ErrorKind::WouldBlock => Reason::NoAnswer { seconds },
        _ => match error.raw_os_error() {
            // ENETUNREACH, EHOSTUNREACH (Linux and macOS values).
            Some(101 | 113 | 51 | 65) => Reason::NoRoute,
            _ => Reason::Failed,
        },
    }
}

enum Lookup {
    TimedOut,
    NotFound,
}

/// The addresses of `host`. An IP address is not looked up. A name is looked
/// up on a helper thread, so that a slow resolver cannot hold a check past
/// its limit; the thread ends when the resolver does.
fn resolve(host: &str, port: u16, limit: Duration) -> Result<Vec<SocketAddr>, Lookup> {
    if let Ok(ip) = host.parse::<IpAddr>() {
        return Ok(vec![SocketAddr::new(ip, port)]);
    }
    let (send, receive) = mpsc::channel();
    let name = host.to_owned();
    thread::spawn(move || {
        let found = (name.as_str(), port)
            .to_socket_addrs()
            .map(Iterator::collect::<Vec<_>>);
        // The receiver may be gone after the limit.
        let _ = send.send(found);
    });
    match receive.recv_timeout(limit) {
        Ok(Ok(addrs)) if !addrs.is_empty() => Ok(addrs),
        Ok(_) => Err(Lookup::NotFound),
        Err(_) => Err(Lookup::TimedOut),
    }
}

/// Runs `work` for each index below `count`, on at most `at_once` threads
/// (never more than [`MAX_AT_ONCE`]), and returns the results in order.
fn run_limited<T: Send>(count: usize, at_once: usize, work: impl Fn(usize) -> T + Sync) -> Vec<T> {
    let workers = at_once.clamp(1, MAX_AT_ONCE).min(count);
    let next = AtomicUsize::new(0);
    let results: Mutex<Vec<Option<T>>> = Mutex::new((0..count).map(|_| None).collect());
    thread::scope(|scope| {
        for _ in 0..workers {
            scope.spawn(|| {
                loop {
                    let index = next.fetch_add(1, Ordering::Relaxed);
                    if index >= count {
                        break;
                    }
                    let result = work(index);
                    let mut all = results.lock().unwrap_or_else(PoisonError::into_inner);
                    all[index] = Some(result);
                }
            });
        }
    });
    results
        .into_inner()
        .unwrap_or_else(PoisonError::into_inner)
        .into_iter()
        .flatten()
        .collect()
}

/// Checks `targets`, at most `at_once` at a time (never more than
/// [`MAX_AT_ONCE`]), each within `limit`, and returns the results in the
/// order of `targets`. Blocks until all are done: call it off the main
/// thread.
#[must_use]
pub fn check_targets(
    targets: &[Target],
    at_once: usize,
    limit: Duration,
    local: LocalNetwork,
) -> Vec<Reachability> {
    run_limited(targets.len(), at_once, |i| probe(&targets[i], limit, local))
}

/// One access entry of one resource.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct EntryKey {
    /// The resource.
    pub resource: Id,
    /// The access entry's id.
    pub access: String,
}

/// The result for one resource, from the results of its access entries: it
/// is reachable if any entry answered, unreachable if some were checked and
/// none answered, and unknown otherwise.
#[must_use]
pub fn reachability_summary(entries: &[Reachability]) -> Reachability {
    if let Some(found) = entries.iter().find(|r| r.state == State::Reachable) {
        return *found;
    }
    if let Some(found) = entries.iter().find(|r| r.state == State::Unreachable) {
        return *found;
    }
    entries
        .first()
        .copied()
        .unwrap_or(Reachability::unknown(Reason::NoAddress))
}

/// The results of the checks, **in memory only**: never written to a
/// workspace, an event, a history or local state, and gone when the program
/// ends. A newer result replaces the older one.
#[derive(Debug, Default)]
pub struct Board {
    results: Mutex<HashMap<EntryKey, Reachability>>,
}

impl Board {
    /// An empty board.
    #[must_use]
    pub fn new() -> Board {
        Board::default()
    }

    /// The last result for an entry.
    #[must_use]
    pub fn get(&self, key: &EntryKey) -> Option<Reachability> {
        self.lock().get(key).copied()
    }

    /// Replaces the results of these entries.
    pub fn put(&self, results: impl IntoIterator<Item = (EntryKey, Reachability)>) {
        self.lock().extend(results);
    }

    /// Forgets every result.
    pub fn clear(&self) {
        self.lock().clear();
    }

    /// The number of results kept.
    #[must_use]
    pub fn len(&self) -> usize {
        self.lock().len()
    }

    /// Whether no result is kept.
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.lock().is_empty()
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<EntryKey, Reachability>> {
        self.results.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// Which entries to check, and how.
#[derive(Clone, Copy, Debug)]
pub struct Settings {
    /// Whether the person has the checks on for this workspace. Off: every
    /// entry is unknown with [`Reason::ChecksOff`], nothing connects, and the
    /// board is cleared.
    pub on: bool,
    /// See [`LocalNetwork`].
    pub local: LocalNetwork,
}

impl Board {
    /// Checks every access entry of `resources` of `workspace`, stores the
    /// results and returns them by entry, in the order of the resources and
    /// of their entries. A resource that cannot be resolved gives no entries.
    /// Blocks: call it off the main thread.
    #[must_use]
    pub fn check_resources(
        &self,
        workspace: &crate::Workspace,
        resources: &[Id],
        settings: Settings,
    ) -> Vec<(EntryKey, Reachability)> {
        self.check_with(workspace, resources, settings, MAX_AT_ONCE, TIME_LIMIT)
    }

    /// [`Board::check_resources`] with other limits, for tests.
    #[must_use]
    pub fn check_with(
        &self,
        workspace: &crate::Workspace,
        resources: &[Id],
        settings: Settings,
        at_once: usize,
        limit: Duration,
    ) -> Vec<(EntryKey, Reachability)> {
        let mut keys = Vec::new();
        let mut plans = Vec::new();
        for id in resources {
            let Ok(resolved) = workspace.resolve_resource(id) else {
                continue;
            };
            for access in &resolved.access {
                keys.push(EntryKey {
                    resource: id.clone(),
                    access: access.id.clone(),
                });
                plans.push(plan(access));
            }
        }
        if !settings.on {
            self.clear();
            return keys
                .into_iter()
                .map(|k| (k, Reachability::unknown(Reason::ChecksOff)))
                .collect();
        }
        let targets: Vec<Target> = plans
            .iter()
            .filter_map(|p| match p {
                Plan::Check(t) => Some(t.clone()),
                Plan::Skip(_) => None,
            })
            .collect();
        let mut done = check_targets(&targets, at_once, limit, settings.local).into_iter();
        let results: Vec<(EntryKey, Reachability)> = keys
            .into_iter()
            .zip(plans)
            .map(|(key, plan)| {
                let result = match plan {
                    Plan::Check(_) => done.next().unwrap_or(Reachability::unknown(Reason::Failed)),
                    Plan::Skip(reason) => Reachability::unknown(reason),
                };
                (key, result)
            })
            .collect();
        self.put(results.iter().cloned());
        results
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::AtomicUsize;

    use super::*;

    #[test]
    fn the_limits_are_those_of_the_adr() {
        assert_eq!(MAX_AT_ONCE, 8);
        assert_eq!(TIME_LIMIT, Duration::from_secs(3));
    }

    #[test]
    fn no_more_than_eight_run_at_a_time_however_many_are_asked_for() {
        for asked in [1, 3, 8, 50] {
            let running = AtomicUsize::new(0);
            let peak = AtomicUsize::new(0);
            let out = run_limited(40, asked, |i| {
                let now = running.fetch_add(1, Ordering::SeqCst) + 1;
                peak.fetch_max(now, Ordering::SeqCst);
                thread::sleep(Duration::from_millis(5));
                running.fetch_sub(1, Ordering::SeqCst);
                i
            });
            assert_eq!(out, (0..40).collect::<Vec<_>>(), "results keep their order");
            let most = peak.load(Ordering::SeqCst);
            assert!(most <= asked.min(8), "asked {asked}: {most} at once");
            if asked >= 3 {
                assert!(most >= 2, "asked {asked}: it did not run in parallel");
            }
        }
    }

    #[test]
    fn local_network_addresses() {
        // Built from numbers: the private ranges are what is tested.
        let v4 = |a, b, c, d| IpAddr::V4(Ipv4Addr::new(a, b, c, d));
        for ip in [
            v4(10, 0, 0, 1),
            v4(172, 16, 5, 4),
            v4(172, 31, 255, 255),
            v4(192, 168, 1, 1),
            v4(169, 254, 1, 1),
            v4(100, 64, 0, 1),
            v4(224, 0, 0, 251),
            IpAddr::V6(Ipv4Addr::new(192, 168, 1, 1).to_ipv6_mapped()),
        ] {
            assert!(is_local_network(ip), "{ip}");
        }
        for text in ["fd00::1", "fe80::1", "ff02::fb"] {
            assert!(is_local_network(text.parse().expect("ip")), "{text}");
        }
        for ip in [
            v4(192, 0, 2, 1),
            v4(198, 51, 100, 7),
            v4(203, 0, 113, 9),
            v4(8, 8, 8, 8),
            v4(172, 32, 0, 1),
            v4(100, 128, 0, 1),
        ] {
            assert!(!is_local_network(ip), "{ip}");
        }
        for text in ["2001:db8::1", "::1"] {
            assert!(!is_local_network(text.parse().expect("ip")), "{text}");
        }
        assert!(is_local_name("nas.local"));
        assert!(is_local_name("NAS.LOCAL."));
        assert!(!is_local_name("nas.example.com"));
    }

    #[test]
    fn every_spelling_of_this_computer_is_loopback() {
        for host in ["::1", "0.0.0.0", "::", "::ffff:127.0.0.1", "Localhost."] {
            assert!(is_loopback_host(host), "{host}");
        }
        assert!(!is_loopback_host("192.0.2.1"));
        assert!(!is_loopback_host("::ffff:192.0.2.1"));
    }

    #[test]
    fn errors_map_to_reasons() {
        let refused = io::Error::from(ErrorKind::ConnectionRefused);
        assert_eq!(reason_of(&refused, 22, 3), Reason::Refused { port: 22 });
        assert_eq!(reason_of(&refused, 22, 3).text(), "Port 22 refused");
        let timed = io::Error::from(ErrorKind::TimedOut);
        assert_eq!(reason_of(&timed, 22, 3).text(), "No answer in 3 s");
        assert_eq!(
            reason_of(&io::Error::from_raw_os_error(65), 22, 3),
            Reason::NoRoute
        );
        assert_eq!(
            reason_of(&io::Error::from(ErrorKind::PermissionDenied), 22, 3),
            Reason::Failed
        );
    }

    #[test]
    fn the_summary_prefers_an_answer_then_a_failed_check() {
        let up = Reachability {
            state: State::Reachable,
            reason: Reason::Answered { port: 22 },
        };
        let down = Reachability {
            state: State::Unreachable,
            reason: Reason::Refused { port: 443 },
        };
        let unknown = Reachability::unknown(Reason::BehindJumpHost);
        assert_eq!(reachability_summary(&[unknown, down, up]), up);
        assert_eq!(reachability_summary(&[unknown, down]), down);
        assert_eq!(reachability_summary(&[unknown]), unknown);
        assert_eq!(reachability_summary(&[]).state, State::Unknown);
    }
}
