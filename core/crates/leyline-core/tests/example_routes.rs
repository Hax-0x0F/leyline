//! What the routes of the macOS shell's bundled example allow before route
//! checks are built (ADR 0008, proposed; issue #78): an entry whose route is
//! `direct` opens as an entry without a route, and every other route is
//! refused. The example is what a new person opens on first run.

use std::path::PathBuf;

use leyline_core::model::{Object, Protocol, RouteType};
use leyline_core::{
    Limits, Resolved, ResolvedAccess, SshRefusal, WebRefusal, Workspace, rdp_target, ssh_target,
    vnc_target, web_target,
};

fn example() -> Workspace {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../../platform/macos/fixtures/example-workspace");
    Workspace::open(&path, &Limits::default()).expect("open the example")
}

fn entry(workspace: &Workspace, resource: &str, access: &str) -> ResolvedAccess {
    let id = workspace.find_resource(resource).expect("find");
    let resolved = workspace.resolve_resource(&id).expect("resolve");
    resolved
        .access
        .into_iter()
        .find(|a| a.id == access)
        .unwrap_or_else(|| panic!("no access entry {access} in {resource}"))
}

/// Whether the core refuses the entry for its route, by the function that
/// opens its protocol. `None` for protocols that no function opens.
fn refused_for_route(access: &ResolvedAccess) -> Option<bool> {
    let ssh = |r: SshRefusal| matches!(r, SshRefusal::RouteNeeded { .. });
    Some(match access.protocol {
        Protocol::Ssh | Protocol::Sftp | Protocol::Telnet => {
            ssh_target(access).err().is_some_and(ssh)
        }
        Protocol::Vnc => vnc_target(access).err().is_some_and(ssh),
        Protocol::Rdp => rdp_target(access).err().is_some_and(ssh),
        Protocol::Web => web_target(access)
            .err()
            .is_some_and(|r| matches!(r, WebRefusal::RouteNeeded { .. })),
        Protocol::Winbox | Protocol::Mcp => return None,
    })
}

#[test]
fn an_ssh_entry_with_a_direct_route_is_ready() {
    let workspace = example();
    let bastion = entry(&workspace, "bastion", "ssh");
    let Resolved::Set { value: route, .. } = &bastion.route else {
        panic!("the bastion's entry names a route: {:?}", bastion.route);
    };
    assert_eq!(route.route_type, Some(RouteType::Direct));
    let target = ssh_target(&bastion).expect("a direct route connects");
    assert_eq!(target.host, "bastion.example.com");
}

#[test]
fn entries_with_any_other_route_are_refused() {
    let workspace = example();
    for (resource, access, route_type) in [
        ("server01", "ssh", RouteType::Any),
        ("nas01", "panel", RouteType::Any),
        ("vm01", "ssh", RouteType::Jump),
        ("web01", "ssh", RouteType::Jump),
        ("fw01", "ssh", RouteType::External),
    ] {
        let a = entry(&workspace, resource, access);
        let Resolved::Set { value: route, .. } = &a.route else {
            panic!("{resource} {access} names a route: {:?}", a.route);
        };
        assert_eq!(route.route_type, Some(route_type), "{resource} {access}");
        assert_eq!(
            refused_for_route(&a),
            Some(true),
            "{resource} {access} must be refused for its route"
        );
    }
}

/// Every entry of the example agrees with the rule: refused for its route
/// exactly when it has a route that is not `direct`.
#[test]
fn every_example_entry_follows_the_rule() {
    let workspace = example();
    let mut direct = 0;
    for document in workspace.documents() {
        let Some(Object::Resource(resource)) = document.object() else {
            continue;
        };
        let resolved = workspace.resolve_resource(&resource.id).expect("resolve");
        for a in &resolved.access {
            let Some(refused) = refused_for_route(a) else {
                continue;
            };
            let needs_route = match &a.route {
                Resolved::Set { value, .. } => !value.is_direct_route(),
                Resolved::NotSet => false,
                Resolved::Unknown { .. } => panic!("{} {}: route unknown", resource.name, a.id),
            };
            assert_eq!(refused, needs_route, "{} {}", resource.name, a.id);
            if matches!(&a.route, Resolved::Set { value, .. } if value.is_direct_route()) {
                direct += 1;
            }
        }
    }
    assert!(direct > 0, "the example has an entry with a direct route");
}
