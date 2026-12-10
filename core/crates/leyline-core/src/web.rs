//! What a shell needs to open a web access entry, version 1.
//!
//! This module only reads: it turns a [`ResolvedAccess`] into the parts of
//! the entry's URL that a shell's web view loads, or says why it cannot be
//! opened yet. Shared data chooses only the scheme, host, port and path; the
//! shell chooses everything else (its store, trust and what it shows).
//!
//! **Provisional** until ADR 0008 is accepted:
//!
//! - **Routes:** route checks are not built, so an entry whose route is not
//!   `direct`, or cannot be read, is refused ([`WebRefusal::RouteNeeded`]).
//!   An entry without a route, or with a `direct` route, connects directly.
//! - **Identity:** the shell uses the system's trust, or a certificate key
//!   that the person confirmed on first use. An expected key in shared data
//!   is only compared, never trusted ([`WebTarget::expected_tls_spki`]).
//!
//! **Loopback** (ADR 0008, decided on 2026-12-02): the web engine does not send
//! loopback addresses through a store's route, so a resource whose own
//! address is a loopback address is refused here
//! ([`WebRefusal::Loopback`]). The shell's content rule blocks the same
//! addresses in every web tab, for what the page itself loads.

use std::net::{Ipv4Addr, Ipv6Addr};

use crate::model::{Login, Protocol};
use crate::resolve::{Level, Reference, Resolved, ResolvedAccess};

/// Longest URL that is accepted.
pub const MAX_WEB_URL: usize = 4096;

/// The scheme of a web access entry.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum WebScheme {
    /// HTTPS.
    Https,
    /// Plain HTTP: the shell warns before it loads (ADR 0004).
    Http,
}

/// The values for one web tab of an access entry, version 1.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct WebTarget {
    /// The scheme.
    pub scheme: WebScheme,
    /// The host, in lower case: a DNS name, an IPv4 address in dotted form,
    /// or an IPv6 address without brackets.
    pub host: String,
    /// The port, if the URL names one. `None` is the scheme's default.
    pub port: Option<u16>,
    /// The path with its query and fragment, starting with `/`.
    pub path: String,
    /// A user name that shared data suggests, to fill in the form for HTTP
    /// authentication that the person confirms.
    pub suggested_user: Option<String>,
    /// Expected keys of the TLS certificate (`sha256/…` of its SPKI), from
    /// shared data. Compared, never trusted (ADR 0008).
    pub expected_tls_spki: Vec<String>,
    /// Emergency access (ADR 0004).
    pub emergency: bool,
}

/// Why a web access entry cannot be opened in version 1.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum WebRefusal {
    /// The entry is not a `web` entry.
    NotWeb,
    /// The entry has no URL.
    UrlNotSet,
    /// The URL is not one that version 1 opens: not `http` or `https`, a
    /// user name or password in it, a host that is not a plain host name
    /// or address, port 0, or characters that are not allowed.
    UrlInvalid,
    /// The host is a loopback address, such as `127.0.0.1`, `::1` or
    /// `localhost` (ADR 0008).
    Loopback,
    /// The entry uses a route other than `direct`, or one that cannot be
    /// read, and route checks are not built yet (ADR 0008, proposed).
    /// Provisional.
    RouteNeeded {
        /// The route.
        route: Reference,
    },
    /// A level that could set the route cannot be read.
    RouteUnknown {
        /// The level that cannot be read.
        level: Level,
    },
}

/// The values for a web tab of `access`, or why it cannot be opened in
/// version 1. Reads memory only.
///
/// # Errors
///
/// See [`WebRefusal`].
pub fn web_target(access: &ResolvedAccess) -> Result<WebTarget, WebRefusal> {
    if access.protocol != Protocol::Web {
        return Err(WebRefusal::NotWeb);
    }
    match &access.route {
        // A `direct` route has nothing to check yet: as no route.
        Resolved::Set { value, .. } if value.is_direct_route() => {}
        Resolved::Set { value, .. } => {
            return Err(WebRefusal::RouteNeeded {
                route: value.clone(),
            });
        }
        Resolved::Unknown { level } => return Err(WebRefusal::RouteUnknown { level: *level }),
        Resolved::NotSet => {}
    }
    let Some(url) = &access.url else {
        return Err(WebRefusal::UrlNotSet);
    };
    let parsed = parse_url(url).ok_or(WebRefusal::UrlInvalid)?;
    if host_is_loopback(&parsed.host) {
        return Err(WebRefusal::Loopback);
    }
    let suggested_user = match &access.login {
        Resolved::Set {
            value: Login::Shared { user: Some(u), .. },
            ..
        } if user_is_plain(u) => Some(u.clone()),
        _ => None,
    };
    Ok(WebTarget {
        scheme: parsed.scheme,
        host: parsed.host,
        port: parsed.port,
        path: parsed.path,
        suggested_user,
        expected_tls_spki: access
            .identity
            .as_ref()
            .map_or_else(Vec::new, |i| i.tls_spki.clone()),
        emergency: access.emergency,
    })
}

struct ParsedUrl {
    scheme: WebScheme,
    host: String,
    port: Option<u16>,
    path: String,
}

/// Characters that are never accepted anywhere in the URL: controls,
/// whitespace, and invisible formatting characters that could hide what is
/// opened.
fn bad_char(c: char) -> bool {
    c.is_control()
        || c.is_whitespace()
        || matches!(c, '\u{200B}'..='\u{200F}' | '\u{202A}'..='\u{202E}' | '\u{2060}'..='\u{2064}' | '\u{FEFF}' | '\\')
}

fn parse_url(url: &str) -> Option<ParsedUrl> {
    if url.len() > MAX_WEB_URL || url.chars().any(bad_char) {
        return None;
    }
    let (scheme, rest) = url.split_once("://")?;
    let scheme = match scheme.to_ascii_lowercase().as_str() {
        "https" => WebScheme::Https,
        "http" => WebScheme::Http,
        _ => return None,
    };
    let end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let (authority, tail) = rest.split_at(end);
    // No user name or password: the schema refuses `@`, and so does this.
    if authority.is_empty() || authority.contains('@') {
        return None;
    }
    let (host, port) = if let Some(inner) = authority.strip_prefix('[') {
        let (address, after) = inner.split_once(']')?;
        // Zone ids (`%en0`) are not opened in a web tab.
        let address: Ipv6Addr = address.parse().ok()?;
        let port = match after {
            "" => None,
            p => Some(parse_port(p.strip_prefix(':')?)?),
        };
        (address.to_string(), port)
    } else {
        let (host, port) = match authority.rsplit_once(':') {
            Some((h, p)) => (h, Some(parse_port(p)?)),
            None => (authority, None),
        };
        (normal_host(host)?, port)
    };
    let path = if tail.starts_with('/') {
        tail.to_owned()
    } else {
        format!("/{tail}")
    };
    Some(ParsedUrl {
        scheme,
        host,
        port,
        path,
    })
}

fn parse_port(text: &str) -> Option<u16> {
    if text.is_empty() || text.len() > 5 || !text.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    text.parse::<u16>().ok().filter(|p| *p != 0)
}

/// A host name or IPv4 address in the form a browser reads it: lower case,
/// and an address written as numbers (`127.1`, `0x7f.0.0.1`,
/// `2130706433`) turned into dotted form, as the URL standard does, so it
/// cannot hide a loopback address. Only ASCII letters, digits, `-`, `_` and
/// `.`: an international name must be written in its ASCII (`xn--`) form.
fn normal_host(host: &str) -> Option<String> {
    let host = host.to_ascii_lowercase();
    if host.is_empty()
        || host.len() > 253
        || host.starts_with(['.', '-'])
        || !host
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.'))
        || host.contains("..")
    {
        return None;
    }
    let trimmed = host.strip_suffix('.').unwrap_or(&host);
    if ends_in_number(trimmed) {
        return whatwg_ipv4(trimmed).map(|a| a.to_string());
    }
    Some(host)
}

/// Whether the last label is a number, which makes the URL standard read
/// the whole host as an IPv4 address.
fn ends_in_number(host: &str) -> bool {
    let last = host.rsplit('.').next().unwrap_or("");
    !last.is_empty()
        && (last.bytes().all(|b| b.is_ascii_digit())
            || last
                .strip_prefix("0x")
                .is_some_and(|h| h.bytes().all(|b| b.is_ascii_hexdigit())))
}

/// The URL standard's IPv4 parser: one to four parts, each decimal, octal
/// (leading `0`) or hexadecimal (`0x`), the last one filling the rest.
fn whatwg_ipv4(host: &str) -> Option<Ipv4Addr> {
    let parts: Vec<&str> = host.split('.').collect();
    if parts.is_empty() || parts.len() > 4 {
        return None;
    }
    let mut numbers = Vec::with_capacity(parts.len());
    for part in &parts {
        let value = if let Some(hex) = part.strip_prefix("0x") {
            if hex.is_empty() {
                0
            } else {
                u64::from_str_radix(hex, 16).ok()?
            }
        } else if part.len() > 1 && part.starts_with('0') {
            u64::from_str_radix(&part[1..], 8).ok()?
        } else {
            part.parse::<u64>().ok()?
        };
        numbers.push(value);
    }
    let last = numbers.pop()?;
    if numbers.iter().any(|n| *n > 255) {
        return None;
    }
    let shift = 8 * (4 - u32::try_from(numbers.len()).ok()?);
    if last >= 1u64 << shift {
        return None;
    }
    let mut address = last;
    for (i, n) in numbers.iter().enumerate() {
        address += n << (8 * (3 - i));
    }
    Some(Ipv4Addr::from(u32::try_from(address).ok()?))
}

/// Whether `host`, as [`web_target`] gives it, reaches this computer:
/// `localhost` and its subdomains, `127.0.0.0/8`, `0.0.0.0/8` (which
/// reaches this computer on macOS), `::1`, `::` and IPv4 forms of these in
/// IPv6.
#[must_use]
pub fn host_is_loopback(host: &str) -> bool {
    let host = host.trim_end_matches('.').to_ascii_lowercase();
    if host == "localhost" || host.ends_with(".localhost") {
        return true;
    }
    let v4 = |a: Ipv4Addr| a.is_loopback() || a.octets()[0] == 0;
    if let Ok(a) = host.parse::<Ipv4Addr>() {
        return v4(a);
    }
    if let Ok(a) = host
        .trim_start_matches('[')
        .trim_end_matches(']')
        .parse::<Ipv6Addr>()
    {
        return a.is_loopback()
            || a.is_unspecified()
            || a.to_ipv4_mapped().is_some_and(v4)
            || a.to_ipv4().is_some_and(|m| m.is_loopback());
    }
    false
}

/// A user name to suggest: printable, not too long.
fn user_is_plain(user: &str) -> bool {
    !user.is_empty() && user.len() <= 256 && !user.chars().any(bad_char)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{Id, Identity, RouteType};
    use crate::resolve::Place;
    use crate::resolve::Unresolved;

    fn access(url: &str) -> ResolvedAccess {
        ResolvedAccess {
            id: "web".to_owned(),
            label: None,
            protocol: Protocol::Web,
            emergency: false,
            host: Resolved::NotSet,
            port: Resolved::NotSet,
            route: Resolved::NotSet,
            login: Resolved::NotSet,
            url: Some(url.to_owned()),
            connector: None,
            identity: None,
        }
    }

    fn place() -> Place {
        Place {
            level: Level::Space,
            id: Id("s".to_owned()),
            file: "spaces/s/space.yml".to_owned(),
            pointer: "/x".to_owned(),
            line: None,
        }
    }

    #[test]
    fn parts_of_a_url() {
        let t =
            web_target(&access("https://Panel.Example.com:8443/admin/?a=1#top")).expect("opens");
        assert_eq!(t.scheme, WebScheme::Https);
        assert_eq!(t.host, "panel.example.com");
        assert_eq!(t.port, Some(8443));
        assert_eq!(t.path, "/admin/?a=1#top");
        let t = web_target(&access("http://192.0.2.10")).expect("opens");
        assert_eq!(t.scheme, WebScheme::Http);
        assert_eq!(t.port, None);
        assert_eq!(t.path, "/");
        let t = web_target(&access("https://[2001:DB8::10]:444?x")).expect("opens");
        assert_eq!(t.host, "2001:db8::10");
        assert_eq!(t.port, Some(444));
        assert_eq!(t.path, "/?x");
    }

    #[test]
    fn urls_that_are_refused() {
        for bad in [
            "ftp://example.com/",
            "https://",
            "https://user:pw@example.com/",
            "https://user@example.com/",
            "https://example.com:0/",
            "https://example.com:65536/",
            "https://example.com:/",
            "https://exa mple.com/",
            "https://example.com/a b",
            "https://example.com/\u{202E}x",
            "https://-x.example.com/",
            "https://.example.com/",
            "https://zażółć.example.com/",
            "https://[fe80::1%en0]/",
            "https://[2001:db8::1/",
            "https://example.com\\@evil.example/",
            "https://256.1.1.1/",
            "https://1.2.3.4.5/",
            "example.com",
        ] {
            assert_eq!(
                web_target(&access(bad)),
                Err(WebRefusal::UrlInvalid),
                "{bad:?}"
            );
        }
    }

    #[test]
    fn loopback_in_every_form_is_refused() {
        for bad in [
            "http://127.0.0.1/",
            "http://127.1/",
            "http://127.0.0.1.:8080/",
            "http://2130706433/",
            "http://0x7f.0.0.1/",
            "http://0177.0.0.1/",
            "http://0.0.0.0/",
            "http://0/",
            "http://localhost/",
            "http://LOCALHOST.:80/",
            "http://panel.localhost/",
            "http://[::1]/",
            "http://[0:0:0:0:0:0:0:1]/",
            "http://[::]/",
            "http://[::ffff:127.0.0.1]/",
            "http://[::ffff:7f00:1]/",
        ] {
            assert_eq!(
                web_target(&access(bad)),
                Err(WebRefusal::Loopback),
                "{bad:?}"
            );
        }
        for ok in [
            "http://192.0.2.1/",
            "http://localhost.example.com/",
            "http://[2001:db8::1]/",
            "http://192.0.2.127/",
        ] {
            assert!(web_target(&access(ok)).is_ok(), "{ok:?}");
        }
    }

    #[test]
    fn a_route_is_refused_first() {
        let mut a = access("https://panel.example.com/");
        a.route = Resolved::Unknown {
            level: Level::Location,
        };
        assert_eq!(
            web_target(&a),
            Err(WebRefusal::RouteUnknown {
                level: Level::Location
            })
        );
        let route = |route_type, problem| Resolved::Set {
            value: Reference {
                id: Id("eeeeeeee-0000-4000-8000-000000000014".to_owned()),
                name: None,
                file: None,
                problem,
                route_type,
            },
            from: place(),
        };
        for route_type in [
            Some(RouteType::Jump),
            Some(RouteType::External),
            Some(RouteType::Any),
            None,
        ] {
            a.route = route(route_type, None);
            assert!(
                matches!(web_target(&a), Err(WebRefusal::RouteNeeded { .. })),
                "{route_type:?}"
            );
        }
        a.route = route(Some(RouteType::Direct), Some(Unresolved::NotFound));
        assert!(matches!(
            web_target(&a),
            Err(WebRefusal::RouteNeeded { .. })
        ));
        // A direct route has nothing to check yet: as no route.
        a.route = route(Some(RouteType::Direct), None);
        let mut plain = access("https://panel.example.com/");
        plain.route = Resolved::NotSet;
        assert_eq!(web_target(&a), web_target(&plain));
        assert!(web_target(&a).is_ok());
    }

    #[test]
    fn other_protocols_and_no_url() {
        let mut a = access("https://panel.example.com/");
        a.protocol = Protocol::Ssh;
        assert_eq!(web_target(&a), Err(WebRefusal::NotWeb));
        let mut a = access("https://panel.example.com/");
        a.url = None;
        assert_eq!(web_target(&a), Err(WebRefusal::UrlNotSet));
    }

    #[test]
    fn expected_keys_and_suggested_user() {
        let mut a = access("https://panel.example.com/");
        a.identity = Some(Identity {
            ssh: vec![],
            tls_spki: vec!["sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=".to_owned()],
        });
        a.login = Resolved::Set {
            value: Login::Shared {
                user: Some("admin".to_owned()),
                secret: None,
                key: None,
            },
            from: place(),
        };
        a.emergency = true;
        let t = web_target(&a).expect("opens");
        assert_eq!(t.expected_tls_spki.len(), 1);
        assert_eq!(t.suggested_user.as_deref(), Some("admin"));
        assert!(t.emergency);
    }

    #[test]
    fn whatwg_ipv4_forms() {
        assert_eq!(whatwg_ipv4("192.0.2.1"), Some(Ipv4Addr::new(192, 0, 2, 1)));
        assert_eq!(whatwg_ipv4("192.0.513"), Some(Ipv4Addr::new(192, 0, 2, 1)));
        assert_eq!(whatwg_ipv4("0xc0.0.2.1"), Some(Ipv4Addr::new(192, 0, 2, 1)));
        assert_eq!(whatwg_ipv4("4294967296"), None);
        assert_eq!(whatwg_ipv4("1.256.1.1"), None);
    }
}
