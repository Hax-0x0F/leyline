//! Inherited values of access entries, from the synthetic fixtures
//! `inheritance` (every rule) and `inheritance-broken` (every reference that
//! does not resolve).

use std::path::PathBuf;

use leyline_core::model::{Id, KeyRef, Kind, Login, LoginMethod, Protocol, SecretRef};
use leyline_core::{
    Code, Level, Limits, LookupError, Reference, Resolved, ResolvedAccess, ResolvedResource,
    Unresolved, Workspace,
};

const SITE: &str = "spaces/site/space.yml";
const NORTH: &str = "spaces/site/locations/north.yml";
const EAST: &str = "spaces/site/locations/east.yml";
const LOCAL: &str = "dddddddd-0000-4000-8000-000000000021";
const VPN: &str = "dddddddd-0000-4000-8000-000000000022";
const OOB: &str = "dddddddd-0000-4000-8000-000000000023";

fn fixture(name: &str) -> Workspace {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures")
        .join(name);
    Workspace::open(&path, &Limits::default()).expect("open fixture")
}

fn resolve(workspace: &Workspace, query: &str) -> ResolvedResource {
    let id = workspace.find_resource(query).expect("find");
    workspace.resolve_resource(&id).expect("resolve")
}

fn entry<'a>(resource: &'a ResolvedResource, id: &str) -> &'a ResolvedAccess {
    resource
        .access
        .iter()
        .find(|a| a.id == id)
        .unwrap_or_else(|| panic!("no access entry {id}"))
}

/// Asserts that a value is set at `level` in `file`, and returns it.
#[track_caller]
fn set_at<'a, T: std::fmt::Debug>(resolved: &'a Resolved<T>, level: Level, file: &str) -> &'a T {
    match resolved {
        Resolved::Set { value, from } => {
            assert_eq!((from.level, from.file.as_str()), (level, file), "{value:?}");
            value
        }
        other => panic!("expected a value from {level} in {file}, got {other:?}"),
    }
}

#[track_caller]
fn route_at<'a>(
    resolved: &'a Resolved<Reference>,
    level: Level,
    file: &str,
    id: &str,
) -> &'a Reference {
    let route = set_at(resolved, level, file);
    assert_eq!(route.id.as_str(), id);
    route
}

fn id(text: &str) -> Id {
    Id(text.to_owned())
}

#[test]
fn the_fixture_is_valid() {
    let report = fixture("inheritance").check();
    assert!(report.problems.is_empty(), "{:#?}", report.problems);
}

#[test]
fn ssh_takes_the_nearest_value_of_each_field() {
    let workspace = fixture("inheritance");
    let north = resolve(&workspace, "north-server");
    assert!(north.complete());
    assert_eq!(north.file, "spaces/site/resources/north-server.yml");
    assert_eq!(north.space.name.as_deref(), Some("Site"));
    assert_eq!(north.space.problem, None);
    let location = north.location.as_ref().expect("location");
    assert_eq!(
        (
            location.name.as_deref(),
            location.file.as_deref(),
            location.problem
        ),
        (Some("North"), Some(NORTH), None)
    );

    let ssh = entry(&north, "ssh");
    // Each field comes from its own nearest level.
    assert_eq!(*set_at(&ssh.port, Level::Location, NORTH), 2202);
    assert_eq!(
        *set_at(&ssh.login, Level::Location, NORTH),
        Login::Shared {
            user: Some("deploy".to_owned()),
            secret: None,
            key: Some(KeyRef::Local {
                slot: "deploy-key".to_owned()
            }),
        }
    );
    let route = route_at(&ssh.route, Level::Space, SITE, LOCAL);
    assert_eq!(route.name.as_deref(), Some("Local network"));
    assert_eq!(route.file.as_deref(), Some("spaces/site/routes/local.yml"));
    assert_eq!(route.problem, None);
    assert_eq!(
        set_at(&ssh.host, Level::Resource, &north.file),
        "192.0.2.31"
    );

    // Each place points at the value in its file.
    let port = ssh.port.source().expect("place");
    assert_eq!(port.id.as_str(), "dddddddd-0000-4000-8000-000000000011");
    assert_eq!(port.pointer, "/defaults/ssh/port");
    assert_eq!(port.line, Some(7));
    let route = ssh.route.source().expect("place");
    assert_eq!(route.id.as_str(), "dddddddd-0000-4000-8000-000000000010");
    assert_eq!(
        (route.pointer.as_str(), route.line),
        ("/defaults/ssh/route", Some(8))
    );
    let host = ssh.host.source().expect("place");
    assert_eq!((host.pointer.as_str(), host.line), ("/address", Some(7)));
    assert_eq!(host.id, north.id);
}

#[test]
fn values_on_the_entry_win_and_a_login_is_replaced_as_a_whole() {
    let workspace = fixture("inheritance");
    let north = resolve(&workspace, "north-server");
    let own = entry(&north, "ssh-own");
    let file = north.file.as_str();
    assert_eq!(*set_at(&own.port, Level::Access, file), 22);
    route_at(&own.route, Level::Access, file, OOB);
    assert_eq!(
        set_at(&own.host, Level::Access, file),
        "north-server.example.com"
    );
    // The location's login has a key. The entry's own login has none, and
    // gets none: logins are never merged.
    assert_eq!(
        *set_at(&own.login, Level::Access, file),
        Login::Shared {
            user: Some("root".to_owned()),
            secret: Some(SecretRef::Keepass {
                database: "site".to_owned(),
                entry: id("dddddddd-0000-4000-8000-0000000000f2"),
                field: None,
            }),
            key: None,
        }
    );
    let place = own.login.source().expect("place");
    assert_eq!(
        (place.pointer.as_str(), place.line),
        ("/access/1/login", Some(16))
    );
    assert_eq!(
        own.port.source().map(|p| p.pointer.as_str()),
        Some("/access/1/port")
    );
}

#[test]
fn emergency_access_never_inherits_a_login() {
    let workspace = fixture("inheritance");
    let north = resolve(&workspace, "north-server");
    let emergency = entry(&north, "ssh-emergency");
    assert!(emergency.emergency);
    assert_eq!(emergency.label.as_deref(), Some("Break glass"));
    assert_eq!(
        *set_at(&emergency.login, Level::Access, &north.file),
        Login::Shared {
            user: Some("break-glass".to_owned()),
            secret: Some(SecretRef::Vaultwarden {
                item: id("dddddddd-0000-4000-8000-0000000000f3"),
                field: None,
            }),
            key: None,
        }
    );
    // Port and route are still inherited.
    assert_eq!(*set_at(&emergency.port, Level::Location, NORTH), 2202);
    route_at(&emergency.route, Level::Space, SITE, LOCAL);

    let south = resolve(&workspace, "south-server");
    let rdp = entry(&south, "rdp-emergency");
    assert!(rdp.emergency);
    assert_eq!(
        *set_at(&rdp.login, Level::Access, &south.file),
        Login::Personal {
            slot: "emergency-rdp".to_owned(),
            method: None
        }
    );
    assert_eq!(*set_at(&rdp.port, Level::Space, SITE), 3390);
}

#[test]
fn rdp_and_winbox_use_only_their_own_defaults() {
    let workspace = fixture("inheritance");
    let north = resolve(&workspace, "north-server");
    let rdp = entry(&north, "rdp");
    // The location has `ssh` defaults only, so they do not apply to RDP.
    assert_eq!(*set_at(&rdp.port, Level::Space, SITE), 3390);
    assert!(matches!(
        set_at(&rdp.login, Level::Space, SITE),
        Login::Shared { user: Some(user), .. } if user == "rdp-admin"
    ));
    assert_eq!(rdp.route, Resolved::NotSet);

    let winbox = entry(&north, "winbox");
    route_at(&winbox.route, Level::Space, SITE, VPN);
    assert_eq!(winbox.port, Resolved::NotSet);
    assert_eq!(winbox.login, Resolved::NotSet);
    assert_eq!(
        set_at(&winbox.host, Level::Resource, &north.file),
        "192.0.2.31"
    );
}

#[test]
fn web_inherits_only_the_route() {
    let workspace = fixture("inheritance");
    let north = resolve(&workspace, "north-server");
    let panel = entry(&north, "panel");
    assert_eq!(panel.protocol, Protocol::Web);
    assert_eq!(
        panel.url.as_deref(),
        Some("https://north-server.example.com/")
    );
    route_at(&panel.route, Level::Location, NORTH, LOCAL);
    assert!(matches!(
        set_at(&panel.login, Level::Access, &north.file),
        Login::Shared { user: Some(user), secret: None, key: None } if user == "admin"
    ));
    // A web entry has a URL, never a host or a port of its own or inherited.
    assert_eq!(panel.host, Resolved::NotSet);
    assert_eq!(panel.port, Resolved::NotSet);
    assert_eq!(
        panel.route.source().map(|p| p.pointer.as_str()),
        Some("/defaults/web/route")
    );

    // A location without defaults: the space's web route.
    let south = resolve(&workspace, "south-server");
    let panel = entry(&south, "panel");
    route_at(&panel.route, Level::Space, SITE, VPN);
    // Space and location logins never reach a web entry.
    assert_eq!(panel.login, Resolved::NotSet);

    // A location with web defaults only.
    let east = resolve(&workspace, "east-server");
    route_at(&entry(&east, "panel").route, Level::Location, EAST, OOB);
}

#[test]
fn mcp_inherits_nothing() {
    let workspace = fixture("inheritance");
    let north = resolve(&workspace, "north-server");
    let mcp = entry(&north, "assistant");
    assert_eq!(mcp.connector.as_deref(), Some("site-inventory"));
    assert_eq!(
        (&mcp.port, &mcp.route, &mcp.login),
        (&Resolved::NotSet, &Resolved::NotSet, &Resolved::NotSet)
    );
    assert_eq!(
        set_at(&mcp.host, Level::Resource, &north.file),
        "192.0.2.31"
    );
}

#[test]
fn a_location_without_defaults_for_the_protocol_passes_to_the_space() {
    let workspace = fixture("inheritance");
    for name in ["south-server", "east-server"] {
        let resource = resolve(&workspace, name);
        assert!(
            resource
                .location
                .as_ref()
                .is_some_and(|l| l.problem.is_none())
        );
        let ssh = entry(&resource, "ssh");
        assert_eq!(*set_at(&ssh.port, Level::Space, SITE), 2201, "{name}");
        assert_eq!(
            *set_at(&ssh.login, Level::Space, SITE),
            Login::Personal {
                slot: "ops".to_owned(),
                method: None
            },
            "{name}"
        );
        route_at(&ssh.route, Level::Space, SITE, LOCAL);
        assert!(resource.complete());
    }
}

#[test]
fn a_resource_without_a_location_uses_the_space() {
    let workspace = fixture("inheritance");
    let lone = resolve(&workspace, "lone");
    assert_eq!(lone.location, None);
    let ssh = entry(&lone, "ssh");
    assert_eq!(
        set_at(&ssh.host, Level::Access, &lone.file),
        "lone.example.com"
    );
    assert_eq!(*set_at(&ssh.port, Level::Space, SITE), 2201);
    let rdp = entry(&lone, "rdp");
    assert_eq!(*set_at(&rdp.port, Level::Access, &lone.file), 3389);
    assert!(matches!(
        set_at(&rdp.login, Level::Space, SITE),
        Login::Shared { .. }
    ));
    // No host on the entry and no address on the resource.
    assert_eq!(entry(&lone, "winbox").host, Resolved::NotSet);
    assert!(lone.complete());
}

#[test]
fn values_that_no_level_sets_are_not_set() {
    let workspace = fixture("inheritance");
    let bare = resolve(&workspace, "bare-host");
    assert_eq!(bare.space.name.as_deref(), Some("Bare"));
    let ssh = entry(&bare, "ssh");
    assert_eq!(
        (&ssh.port, &ssh.route, &ssh.login),
        (&Resolved::NotSet, &Resolved::NotSet, &Resolved::NotSet)
    );
    assert_eq!(
        set_at(&ssh.host, Level::Resource, &bare.file),
        "198.51.100.41"
    );
    assert!(bare.complete());

    let twin = workspace
        .resolve_resource(&id("dddddddd-0000-4000-8000-000000000035"))
        .expect("twin");
    assert_eq!(twin.access, []);
    assert!(twin.complete());
}

#[test]
fn resources_are_found_by_id_or_by_a_unique_name() {
    let workspace = fixture("inheritance");
    let by_name = workspace.find_resource("north-server").expect("name");
    assert_eq!(by_name.as_str(), "dddddddd-0000-4000-8000-000000000031");
    assert_eq!(
        workspace.find_resource("dddddddd-0000-4000-8000-000000000031"),
        Ok(by_name)
    );
    // Names match exactly.
    for query in ["North-Server", "north", " north-server", ""] {
        assert_eq!(
            workspace.find_resource(query),
            Err(LookupError::NotFound {
                query: query.to_owned()
            })
        );
    }
    // A name that two resources have.
    let Err(LookupError::Ambiguous { query, candidates }) = workspace.find_resource("twin") else {
        panic!("twin is ambiguous");
    };
    assert_eq!(query, "twin");
    let files: Vec<&str> = candidates.iter().map(|c| c.file.as_str()).collect();
    assert_eq!(
        files,
        [
            "spaces/bare/resources/twin.yml",
            "spaces/site/resources/twin.yml"
        ]
    );
    // The id of another kind of object.
    assert_eq!(
        workspace.find_resource(LOCAL),
        Err(LookupError::NotAResource {
            id: id(LOCAL),
            kind: Some(Kind::Route),
            file: "spaces/site/routes/local.yml".to_owned(),
        })
    );
    assert_eq!(
        workspace.resolve_resource(&id(NORTH)),
        Err(LookupError::NotFound {
            query: NORTH.to_owned()
        })
    );
    assert!(matches!(
        workspace.resolve_resource(&id("dddddddd-0000-4000-8000-000000000011")),
        Err(LookupError::NotAResource {
            kind: Some(Kind::Location),
            ..
        })
    ));
}

#[test]
fn a_resource_that_cannot_be_read_is_an_error() {
    let workspace = fixture("inheritance-broken");
    // The file has an id, so it is found, but it cannot be resolved.
    let found = workspace.find_resource("broken-resource").expect("id");
    assert_eq!(found.as_str(), "eeeeeeee-0000-4000-8000-000000000039");
    let unreadable = LookupError::Unreadable {
        file: "spaces/a/resources/broken-resource.yml".to_owned(),
    };
    assert_eq!(workspace.resolve_resource(&found), Err(unreadable.clone()));
    // A file without an id cannot even be found by its name.
    assert_eq!(
        workspace.find_resource("no-id"),
        Err(LookupError::Unreadable {
            file: "spaces/a/resources/no-id.yml".to_owned()
        })
    );
    let duplicate = LookupError::DuplicateId {
        id: id("eeeeeeee-0000-4000-8000-000000000040"),
        files: vec![
            "spaces/a/resources/dup-resource-1.yml".to_owned(),
            "spaces/a/resources/dup-resource-2.yml".to_owned(),
        ],
    };
    // By either name or by the id, the duplicate id is reported.
    for query in [
        "dup-resource-one",
        "dup-resource-two",
        "eeeeeeee-0000-4000-8000-000000000040",
    ] {
        let found = workspace.find_resource(query).expect("one id");
        assert_eq!(
            workspace.resolve_resource(&found),
            Err(duplicate.clone()),
            "{query}"
        );
    }
    for error in [unreadable, duplicate] {
        assert!(error.to_string().contains("leyline check"), "{error}");
    }
}

#[test]
fn a_location_that_does_not_resolve_makes_inherited_values_unknown() {
    let workspace = fixture("inheritance-broken");
    for (name, problem) in [
        ("missing-location", Unresolved::NotFound),
        ("location-in-b", Unresolved::OutsideSpace),
        ("location-is-route", Unresolved::WrongKind),
        ("bad-location", Unresolved::FileHasErrors),
        ("dup-location", Unresolved::DuplicateId),
    ] {
        let resource = resolve(&workspace, name);
        let location = resource.location.as_ref().expect("location");
        assert_eq!(location.problem, Some(problem), "{name}");
        assert!(!resource.complete(), "{name}");
        // The space sets a port, but the location might set another one,
        // so the port is unknown rather than taken from the space.
        let ssh = entry(&resource, "ssh");
        for value in [
            ssh.port.is_unknown(),
            ssh.route.is_unknown(),
            ssh.login.is_unknown(),
        ] {
            assert!(value, "{name}: {ssh:?}");
        }
        assert_eq!(
            ssh.port,
            Resolved::Unknown {
                level: Level::Location
            }
        );
        assert!(!ssh.complete());
    }
    // What the location names, as far as it is known.
    let in_b = resolve(&workspace, "location-in-b");
    let location = in_b.location.expect("location");
    assert_eq!(location.name.as_deref(), Some("B place"));
    assert_eq!(
        location.file.as_deref(),
        Some("spaces/b/locations/b-place.yml")
    );
    let missing = resolve(&workspace, "missing-location");
    let location = missing.location.as_ref().expect("location");
    assert_eq!((&location.name, &location.file), (&None, &None));
    // Values on the entry itself are still known.
    let own = entry(&missing, "ssh-own");
    assert!(own.complete());
    assert_eq!(*set_at(&own.port, Level::Access, &missing.file), 22);
}

#[test]
fn a_route_that_does_not_resolve_is_shown_with_its_problem() {
    let workspace = fixture("inheritance-broken");
    let space = "spaces/a/space.yml";
    let resource = resolve(&workspace, "route-missing");
    let ssh = entry(&resource, "ssh");
    let route = route_at(
        &ssh.route,
        Level::Space,
        space,
        "eeeeeeee-0000-4000-8000-000000000099",
    );
    assert_eq!(
        (route.problem, &route.name, &route.file),
        (Some(Unresolved::NotFound), &None, &None)
    );
    // The nearest value is kept. A broken route is never replaced by a
    // value from farther away.
    assert_eq!(*set_at(&ssh.port, Level::Space, space), 2200);
    assert!(!ssh.complete());
    let panel = entry(&resource, "panel");
    let route = route_at(
        &panel.route,
        Level::Space,
        space,
        "eeeeeeee-0000-4000-8000-000000000024",
    );
    assert_eq!(route.problem, Some(Unresolved::FileHasErrors));
    assert_eq!(route.name.as_deref(), Some("Broken route"));
    // The space has no RDP defaults: nothing is set, and that is complete.
    assert!(entry(&resource, "rdp").complete());
    assert!(!resource.complete());

    let elsewhere = resolve(&workspace, "route-elsewhere");
    let problem = |access: &str| {
        entry(&elsewhere, access)
            .route
            .value()
            .and_then(|r| r.problem)
    };
    assert_eq!(problem("ssh-b"), Some(Unresolved::OutsideSpace));
    assert_eq!(problem("ssh-location"), Some(Unresolved::WrongKind));
}

#[test]
fn a_space_that_cannot_be_read_makes_inherited_values_unknown() {
    let workspace = fixture("inheritance-broken");
    let resource = resolve(&workspace, "no-space-file");
    assert_eq!(resource.space.folder, "c");
    assert_eq!(resource.space.file, "spaces/c/space.yml");
    assert_eq!(resource.space.problem, Some(Unresolved::FileMissing));
    assert_eq!((&resource.space.id, &resource.space.name), (&None, &None));
    let ssh = entry(&resource, "ssh");
    for unknown in [
        ssh.port.is_unknown(),
        ssh.route.is_unknown(),
        ssh.login.is_unknown(),
    ] {
        assert!(unknown, "{ssh:?}");
    }
    assert_eq!(
        ssh.port,
        Resolved::Unknown {
            level: Level::Space
        }
    );
    assert!(entry(&resource, "panel").route.is_unknown());
    assert_eq!(entry(&resource, "panel").login, Resolved::NotSet);
    // MCP inherits nothing, so nothing of it is unknown.
    let mcp = entry(&resource, "assistant");
    assert_eq!(
        (&mcp.port, &mcp.route, &mcp.login),
        (&Resolved::NotSet, &Resolved::NotSet, &Resolved::NotSet)
    );
    assert!(mcp.complete());
    assert!(!resource.complete());

    // A value that the location sets is known even when the space is not:
    // the space is farther away.
    let located = resolve(&workspace, "located-without-space-file");
    let ssh = entry(&located, "ssh");
    assert_eq!(
        *set_at(&ssh.port, Level::Location, "spaces/c/locations/c-place.yml"),
        2222
    );
    assert_eq!(
        ssh.login,
        Resolved::Unknown {
            level: Level::Space
        }
    );

    let resource = resolve(&workspace, "space-has-errors");
    assert_eq!(resource.space.problem, Some(Unresolved::FileHasErrors));
    assert_eq!(resource.space.name.as_deref(), Some("Space D"));
    assert_eq!(
        resource.space.id,
        Some(id("eeeeeeee-0000-4000-8000-000000000140"))
    );
    assert!(entry(&resource, "ssh").route.is_unknown());
}

#[test]
fn the_kerberos_check_uses_inherited_logins() {
    let workspace = fixture("inheritance-broken");
    let resource = resolve(&workspace, "kerberos-inherited");
    let ssh = entry(&resource, "ssh");
    assert!(matches!(
        set_at(
            &ssh.login,
            Level::Location,
            "spaces/a/locations/kerberos.yml"
        ),
        Login::Personal {
            method: Some(LoginMethod::Kerberos),
            ..
        }
    ));
    let report = workspace.check();
    let kerberos: Vec<_> = report
        .problems
        .iter()
        .filter(|p| p.code == Code::KerberosNeedsHostName)
        .collect();
    assert_eq!(kerberos.len(), 1, "{kerberos:#?}");
    assert_eq!(
        kerberos[0].file.as_deref(),
        Some("spaces/a/resources/kerberos-inherited.yml")
    );
    assert!(kerberos[0].message.contains("location defaults"));
}

/// A location that does not exist sets nothing, so `check` still finds the
/// problems of inherited values behind it, as it did before the resolver.
/// A location whose file has errors might set values, so they stay unknown,
/// and `check` does not guess.
#[test]
fn check_looks_past_a_location_that_does_not_exist() {
    let workspace = fixture("inheritance-check");
    let report = workspace.check();
    let found: Vec<(&str, Code)> = report
        .problems
        .iter()
        .map(|p| (p.file.as_deref().unwrap_or_default(), p.code))
        .collect();
    assert_eq!(
        found,
        [
            ("spaces/e/locations/bad.yml", Code::UnknownField),
            ("spaces/e/resources/jump-host.yml", Code::MissingReference),
            (
                "spaces/e/resources/jump-host.yml",
                Code::KerberosNeedsHostName
            ),
            ("spaces/e/routes/jump.yml", Code::RouteCycle),
        ],
        "{:#?}",
        report.problems
    );
    let kerberos = &report.problems[2];
    assert!(kerberos.message.contains("space defaults"), "{kerberos:?}");

    // `show` does not guess: both locations leave the values unknown.
    for name in ["jump-host", "behind-bad-location"] {
        let resource = resolve(&workspace, name);
        let ssh = entry(&resource, "ssh");
        let unknown = Resolved::Unknown {
            level: Level::Location,
        };
        assert_eq!(ssh.port, unknown, "{name}");
        assert!(ssh.route.is_unknown() && ssh.login.is_unknown(), "{name}");
    }
    let problem = |name: &str| resolve(&workspace, name).location.and_then(|l| l.problem);
    assert_eq!(problem("jump-host"), Some(Unresolved::NotFound));
    assert_eq!(
        problem("behind-bad-location"),
        Some(Unresolved::FileHasErrors)
    );
}
