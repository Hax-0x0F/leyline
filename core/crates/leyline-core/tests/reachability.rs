//! Reachability (ADR 0033, section 5): the route rules, the limits, the off
//! switch and the real connection, which only ever goes to a listener on
//! 127.0.0.1 or to a closed port there. Addresses in workspaces are in the
//! documentation ranges, and the plan for them never connects.

use std::fs;
use std::net::TcpListener;
use std::path::Path;
use std::time::Duration;

use leyline_core::model::Id;
use leyline_core::{
    FolderSource, Limits, LocalNetwork, ReachabilityBoard, ReachabilityPlan, ReachabilityReason,
    ReachabilitySettings, ReachabilityState, ReachabilityTarget, Workspace,
    check_reachability_targets, probe_reachability, reachability_plan,
};
use tempfile::TempDir;

const SPACE: &str =
    "schema: leyline/v0\nkind: space\nid: dddddddd-0000-4000-8000-000000000002\nname: Lab\n";
const DIRECT: &str = "dddddddd-0000-4000-8000-0000000000a1";
const JUMP: &str = "dddddddd-0000-4000-8000-0000000000a2";
const EXTERNAL: &str = "dddddddd-0000-4000-8000-0000000000a3";
const ANY: &str = "dddddddd-0000-4000-8000-0000000000a4";
const HOST: &str = "dddddddd-0000-4000-8000-000000000010";

fn put(root: &Path, path: &str, text: &str) {
    let full = root.join(path);
    fs::create_dir_all(full.parent().expect("parent")).expect("mkdir");
    fs::write(full, text).expect("write");
}

fn route(id: &str, name: &str, rest: &str) -> String {
    format!("schema: leyline/v0\nkind: route\nid: {id}\nname: {name}\n{rest}")
}

const ACCESS: &str = "\
address: 192.0.2.10
access:
  - {id: ssh, protocol: ssh}
  - {id: ssh-port, protocol: ssh, port: 2222}
  - {id: sftp, protocol: sftp}
  - {id: rdp, protocol: rdp}
  - {id: telnet, protocol: telnet}
  - {id: vnc, protocol: vnc}
  - {id: winbox, protocol: winbox}
  - {id: direct, protocol: ssh, route: dddddddd-0000-4000-8000-0000000000a1}
  - {id: jump, protocol: ssh, route: dddddddd-0000-4000-8000-0000000000a2}
  - {id: external, protocol: ssh, route: dddddddd-0000-4000-8000-0000000000a3}
  - {id: any, protocol: ssh, route: dddddddd-0000-4000-8000-0000000000a4}
  - {id: gone, protocol: ssh, route: dddddddd-0000-4000-8000-0000000000ee}
  - {id: https, protocol: web, url: \"https://panel.example.com/\"}
  - {id: https-port, protocol: web, url: \"https://panel.example.com:8443/x\"}
  - {id: http, protocol: web, url: \"http://panel.example.com/\"}
  - {id: web-jump, protocol: web, url: \"https://panel.example.com/\", route: dddddddd-0000-4000-8000-0000000000a2}
  - {id: web-local, protocol: web, url: \"https://localhost:8443/\"}
  - {id: mcp, protocol: mcp, connector: example}
  - {id: loop, protocol: ssh, host: 127.0.0.1}
  - {id: named, protocol: ssh, host: nas.example.com}
";

fn workspace() -> (TempDir, Workspace) {
    let dir = tempfile::tempdir().expect("temp dir");
    let root = dir.path();
    put(
        root,
        "leyline.yml",
        "schema: leyline/v0\nkind: workspace\nid: dddddddd-0000-4000-8000-000000000001\nname: Reach\n",
    );
    put(root, "spaces/lab/space.yml", SPACE);
    put(
        root,
        "spaces/lab/routes/direct.yml",
        &route(DIRECT, "Direct", "type: direct\n"),
    );
    put(
        root,
        "spaces/lab/routes/jump.yml",
        &route(
            JUMP,
            "Jump",
            &format!("type: jump\njump: {{resource: {HOST}, access: ssh}}\n"),
        ),
    );
    put(
        root,
        "spaces/lab/routes/external.yml",
        &route(EXTERNAL, "VPN", "type: external\nprofile: lab-vpn\n"),
    );
    put(
        root,
        "spaces/lab/routes/any.yml",
        &route(
            ANY,
            "Any",
            &format!("type: any\noptions:\n  - {DIRECT}\n  - {EXTERNAL}\n"),
        ),
    );
    put(
        root,
        "spaces/lab/resources/host.yml",
        &format!(
            "schema: leyline/v0\nkind: resource\nid: {HOST}\nname: host\ntype: device\n{ACCESS}"
        ),
    );
    let folder = FolderSource::open(root).expect("open");
    let workspace = Workspace::read(&folder, &Limits::default());
    (dir, workspace)
}

fn plans(workspace: &Workspace) -> Vec<(String, ReachabilityPlan)> {
    let resolved = workspace
        .resolve_resource(&Id(HOST.to_owned()))
        .expect("resolve");
    resolved
        .access
        .iter()
        .map(|a| (a.id.clone(), reachability_plan(a)))
        .collect()
}

fn plan_of(plans: &[(String, ReachabilityPlan)], id: &str) -> ReachabilityPlan {
    plans
        .iter()
        .find(|(i, _)| i == id)
        .unwrap_or_else(|| panic!("no {id}"))
        .1
        .clone()
}

fn check(host: &str, port: u16) -> ReachabilityPlan {
    ReachabilityPlan::Check(ReachabilityTarget {
        host: host.to_owned(),
        port,
    })
}

fn skip(reason: ReachabilityReason) -> ReachabilityPlan {
    ReachabilityPlan::Skip(reason)
}

#[test]
fn a_direct_route_or_none_is_checked_at_the_entrys_address_and_port() {
    let (_dir, workspace) = workspace();
    let p = plans(&workspace);
    // No route: the protocol's default port, or the entry's own.
    assert_eq!(plan_of(&p, "ssh"), check("192.0.2.10", 22));
    assert_eq!(plan_of(&p, "ssh-port"), check("192.0.2.10", 2222));
    assert_eq!(plan_of(&p, "sftp"), check("192.0.2.10", 22));
    assert_eq!(plan_of(&p, "rdp"), check("192.0.2.10", 3389));
    assert_eq!(plan_of(&p, "telnet"), check("192.0.2.10", 23));
    assert_eq!(plan_of(&p, "vnc"), check("192.0.2.10", 5900));
    assert_eq!(plan_of(&p, "winbox"), check("192.0.2.10", 8291));
    assert_eq!(plan_of(&p, "direct"), check("192.0.2.10", 22));
    assert_eq!(plan_of(&p, "named"), check("nas.example.com", 22));
    // A web entry: the URL's host and port, else the scheme's.
    assert_eq!(plan_of(&p, "https"), check("panel.example.com", 443));
    assert_eq!(plan_of(&p, "https-port"), check("panel.example.com", 8443));
    assert_eq!(plan_of(&p, "http"), check("panel.example.com", 80));
}

#[test]
fn any_other_route_is_unknown_with_its_reason() {
    let (_dir, workspace) = workspace();
    let p = plans(&workspace);
    assert_eq!(
        plan_of(&p, "jump"),
        skip(ReachabilityReason::BehindJumpHost)
    );
    assert_eq!(
        plan_of(&p, "web-jump"),
        skip(ReachabilityReason::BehindJumpHost)
    );
    assert_eq!(
        plan_of(&p, "external"),
        skip(ReachabilityReason::ExternalRoute)
    );
    assert_eq!(
        plan_of(&p, "any"),
        skip(ReachabilityReason::RouteChosenLater)
    );
    assert_eq!(
        plan_of(&p, "gone"),
        skip(ReachabilityReason::RouteUnreadable)
    );
    assert_eq!(
        ReachabilityReason::BehindJumpHost.text(),
        "Not checked: behind a jump host"
    );
}

#[test]
fn an_mcp_entry_and_a_loopback_address_are_never_checked() {
    let (_dir, workspace) = workspace();
    let p = plans(&workspace);
    assert_eq!(plan_of(&p, "mcp"), skip(ReachabilityReason::Connector));
    assert_eq!(plan_of(&p, "loop"), skip(ReachabilityReason::Loopback));
    assert_eq!(plan_of(&p, "web-local"), skip(ReachabilityReason::Loopback));
}

fn target(port: u16) -> ReachabilityTarget {
    ReachabilityTarget {
        host: "127.0.0.1".to_owned(),
        port,
    }
}

#[test]
fn a_listener_is_reachable_and_a_closed_port_is_refused() {
    let listener = TcpListener::bind("127.0.0.1:0").expect("bind");
    let open = listener.local_addr().expect("addr").port();
    let closed = {
        let spare = TcpListener::bind("127.0.0.1:0").expect("bind");
        spare.local_addr().expect("addr").port()
    };
    let results = check_reachability_targets(
        &[target(open), target(closed)],
        8,
        Duration::from_secs(3),
        LocalNetwork::Allowed,
    );
    assert_eq!(results[0].state, ReachabilityState::Reachable);
    assert_eq!(
        results[0].reason,
        ReachabilityReason::Answered { port: open }
    );
    assert_eq!(results[1].state, ReachabilityState::Unreachable);
    assert_eq!(
        results[1].reason,
        ReachabilityReason::Refused { port: closed }
    );
    assert_eq!(results[1].reason.text(), format!("Port {closed} refused"));
}

#[test]
fn a_check_sends_no_data() {
    use std::io::Read;
    use std::time::Instant;
    let listener = TcpListener::bind("127.0.0.1:0").expect("bind");
    let port = listener.local_addr().expect("addr").port();
    let accepted = std::thread::spawn(move || {
        let (mut stream, _) = listener.accept().expect("accept");
        let mut rest = Vec::new();
        // Ends at the check's close; anything it sent would be in `rest`.
        stream
            .set_read_timeout(Some(Duration::from_secs(3)))
            .expect("timeout");
        stream.read_to_end(&mut rest).map(|_| rest)
    });
    let started = Instant::now();
    let result = probe_reachability(&target(port), Duration::from_secs(3), LocalNetwork::Allowed);
    assert_eq!(result.state, ReachabilityState::Reachable);
    let rest = accepted
        .join()
        .expect("thread")
        .expect("the check closed the connection");
    assert!(rest.is_empty(), "sent {} bytes", rest.len());
    assert!(started.elapsed() < Duration::from_secs(3));
}

#[test]
fn the_time_limit_is_kept_before_connecting() {
    let listener = TcpListener::bind("127.0.0.1:0").expect("bind");
    let port = listener.local_addr().expect("addr").port();
    // No time left: no connection is tried, and the reason names the limit.
    let result = probe_reachability(&target(port), Duration::ZERO, LocalNetwork::Allowed);
    assert_eq!(result.state, ReachabilityState::Unreachable);
    assert_eq!(result.reason, ReachabilityReason::NoAnswer { seconds: 0 });
    assert_eq!(
        ReachabilityReason::NoAnswer { seconds: 3 }.text(),
        "No answer in 3 s"
    );
}

#[test]
fn a_name_that_does_not_resolve_is_unreachable() {
    let result = probe_reachability(
        &ReachabilityTarget {
            host: "no-such-host.invalid".to_owned(),
            port: 22,
        },
        Duration::from_secs(3),
        LocalNetwork::Allowed,
    );
    assert_eq!(result.state, ReachabilityState::Unreachable);
}

#[test]
fn before_the_first_connect_a_local_network_target_is_not_connected_to() {
    // Private addresses, built from numbers.
    let private = [format!("{}.0.0.1", 10), format!("{}.168.1.20", 192)];
    let hosts = private
        .iter()
        .map(String::as_str)
        .chain(["fd00::5", "printer.local"]);
    for host in hosts {
        let result = probe_reachability(
            &ReachabilityTarget {
                host: host.to_owned(),
                port: 22,
            },
            Duration::from_secs(3),
            LocalNetwork::AfterFirstConnect,
        );
        assert_eq!(result.state, ReachabilityState::Unknown, "{host}");
        assert_eq!(
            result.reason,
            ReachabilityReason::UntilFirstConnect,
            "{host}"
        );
    }
}

#[test]
fn the_off_switch_checks_nothing_and_clears_the_results() {
    let (_dir, workspace) = workspace();
    let board = ReachabilityBoard::new();
    let host = Id(HOST.to_owned());
    // Off: no entry is planned or connected to, whatever its address.
    let off = ReachabilitySettings {
        on: false,
        local: LocalNetwork::AfterFirstConnect,
    };
    board.put([(
        leyline_core::ReachabilityKey {
            resource: host.clone(),
            access: "ssh".to_owned(),
        },
        probe_reachability(&target(1), Duration::ZERO, LocalNetwork::Allowed),
    )]);
    assert_eq!(board.len(), 1);
    let results = board.check_resources(&workspace, &[host], off);
    assert_eq!(results.len(), 20);
    for (_, result) in &results {
        assert_eq!(result.state, ReachabilityState::Unknown);
        assert_eq!(result.reason, ReachabilityReason::ChecksOff);
    }
    assert_eq!(ReachabilityReason::ChecksOff.text(), "Checks off");
    assert!(
        board.is_empty(),
        "results of a switched-off workspace are dropped"
    );
}

#[test]
fn a_name_that_resolves_to_this_computer_is_not_connected_to() {
    let listener = TcpListener::bind("127.0.0.1:0").expect("bind");
    let port = listener.local_addr().expect("addr").port();
    // `localhost` stands for any name that resolves to this computer: the
    // plan refuses that one by its spelling, and this is the step after.
    let result = probe_reachability(
        &ReachabilityTarget {
            host: "localhost".to_owned(),
            port,
        },
        Duration::from_secs(3),
        LocalNetwork::Allowed,
    );
    assert_eq!(result.state, ReachabilityState::Unknown);
    assert_eq!(result.reason, ReachabilityReason::Loopback);
    listener.set_nonblocking(true).expect("nonblocking");
    assert!(listener.accept().is_err(), "the check connected");
}
