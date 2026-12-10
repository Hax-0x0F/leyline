//! What the shell gets to open an SSH access entry: on the macOS shell's
//! example workspace, where the lab's and the bastion's routes are direct
//! and the other entries' routes are refused, and on a small synthetic
//! workspace made when the test runs.

use std::fs;
use std::path::PathBuf;

use leyline_ffi::ssh::{
    SshLoginNote, SshRefusal, SshTargetOutcome, TerminalKind, VncTargetOutcome, ssh_user_is_valid,
};
use leyline_ffi::telnet::TelnetClient;
use leyline_ffi::types::Level;
use leyline_ffi::{default_limits, open_workspace};

fn example_path() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../../platform/macos/fixtures/example-workspace")
}

#[test]
fn example_entries() {
    let open = open_workspace(example_path().display().to_string(), default_limits()).unwrap();
    // The lab space's SSH route is direct: its entries are ready on first run.
    let SshTargetOutcome::Ready { target } = open.ssh_target(
        "spaces/lab/resources/server01.yml".to_owned(),
        "ssh".to_owned(),
    ) else {
        panic!("the lab's direct route connects");
    };
    assert_eq!(target.host, "192.0.2.20");
    assert_eq!(target.port, Some(2222));
    assert!(matches!(
        open.ssh_target(
            "spaces/office/resources/web01.yml".to_owned(),
            "site".to_owned()
        ),
        SshTargetOutcome::Refused {
            reason: SshRefusal::WrongProtocol | SshRefusal::RouteNeeded { .. }
        }
    ));
    assert_eq!(
        open.ssh_target(
            "spaces/lab/resources/server01.yml".to_owned(),
            "nope".to_owned()
        ),
        SshTargetOutcome::Refused {
            reason: SshRefusal::NoAccess
        }
    );
    assert_eq!(
        open.ssh_target("spaces/lab/notes/backups.md".to_owned(), "ssh".to_owned()),
        SshTargetOutcome::Refused {
            reason: SshRefusal::NoResource
        }
    );
}

/// A route of type `direct` has nothing to check yet, so the example's
/// bastion opens on first run (issue #78); the routes of its other entries
/// are still refused.
#[test]
fn example_direct_route_is_ready() {
    let open = open_workspace(example_path().display().to_string(), default_limits()).unwrap();
    let SshTargetOutcome::Ready { target } = open.ssh_target(
        "spaces/office/resources/bastion.yml".to_owned(),
        "ssh".to_owned(),
    ) else {
        panic!("the bastion's direct route connects");
    };
    assert_eq!(target.host, "bastion.example.com");
    for (file, route) in [
        (
            "spaces/lab/resources/vm01.yml",
            "eeeeeeee-0000-4000-8000-000000000016",
        ),
        (
            "spaces/office/resources/fw01.yml",
            "eeeeeeee-0000-4000-8000-000000000043",
        ),
        (
            "spaces/office/resources/web01.yml",
            "eeeeeeee-0000-4000-8000-000000000046",
        ),
    ] {
        let outcome = open.ssh_target(file.to_owned(), "ssh".to_owned());
        let SshTargetOutcome::Refused {
            reason: SshRefusal::RouteNeeded { route: got },
        } = outcome
        else {
            panic!("{file} needs its route: {outcome:?}");
        };
        assert_eq!(got.id, route, "{file}");
        assert_eq!(got.problem, None, "{file}");
    }
}

const WORKSPACE: &str =
    "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0000-4000-8000-0000000000a0\nname: W\n";
const SPACE: &str = "schema: leyline/v0\nkind: space\nid: eeeeeeee-0000-4000-8000-0000000000a1\nname: Bench\ndefaults:\n  ssh:\n    port: 2222\n    login: {account: shared, user: ops, key: {provider: ssh-agent, fingerprint: \"SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\"}}\n";
const RESOURCE: &str = "schema: leyline/v0\nkind: resource\nid: eeeeeeee-0000-4000-8000-0000000000a2\nname: box\ntype: device\naddress: 192.0.2.30\naccess:\n  - id: ssh\n    protocol: ssh\n    identity:\n      ssh: [\"SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB\"]\n  - id: rescue\n    protocol: ssh\n    emergency: true\n    port: 22\n    login: {account: personal, slot: rescue, method: password}\n  - id: files\n    protocol: sftp\n    login: {account: shared, user: backup}\n  - id: console\n    protocol: telnet\n    port: 2001\n  - id: screen\n    protocol: vnc\n    port: 5901\n";

#[test]
fn a_direct_entry_is_ready() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    fs::write(root.join("leyline.yml"), WORKSPACE).unwrap();
    fs::create_dir_all(root.join("spaces/bench/resources")).unwrap();
    fs::write(root.join("spaces/bench/space.yml"), SPACE).unwrap();
    fs::write(root.join("spaces/bench/resources/box.yml"), RESOURCE).unwrap();
    let open = open_workspace(root.display().to_string(), default_limits()).unwrap();
    assert!(
        open.report().summary.problems.errors == 0,
        "{:?}",
        open.report()
    );
    let SshTargetOutcome::Ready { target } = open.ssh_target(
        "spaces/bench/resources/box.yml".to_owned(),
        "ssh".to_owned(),
    ) else {
        panic!("ready");
    };
    assert_eq!(target.resource_id, "eeeeeeee-0000-4000-8000-0000000000a2");
    assert_eq!(target.host, "192.0.2.30");
    assert_eq!(target.port, Some(2222));
    assert_eq!(target.suggested_user.as_deref(), Some("ops"));
    assert_eq!(
        target.suggested_agent_key.as_deref(),
        Some("SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
    );
    assert_eq!(
        target.login,
        SshLoginNote::Shared {
            vault: false,
            local_key: false
        }
    );
    assert_eq!(target.kind, TerminalKind::Ssh);
    assert_eq!(target.expected_host_keys.len(), 1);
    assert!(!target.emergency);

    let SshTargetOutcome::Ready { target } = open.ssh_target(
        "spaces/bench/resources/box.yml".to_owned(),
        "rescue".to_owned(),
    ) else {
        panic!("ready");
    };
    assert!(target.emergency);
    assert_eq!(target.port, Some(22));
    assert_eq!(target.suggested_user, None);
    assert_eq!(
        target.login,
        SshLoginNote::Personal {
            slot: "rescue".to_owned()
        }
    );
}

#[test]
fn a_direct_route_from_the_space_is_ready_and_other_routes_are_not() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    fs::write(root.join("leyline.yml"), WORKSPACE).unwrap();
    fs::create_dir_all(root.join("spaces/bench/resources")).unwrap();
    fs::create_dir_all(root.join("spaces/bench/routes")).unwrap();
    fs::write(
        root.join("spaces/bench/space.yml"),
        format!("{SPACE}    route: eeeeeeee-0000-4000-8000-0000000000a3\n"),
    )
    .unwrap();
    fs::write(
        root.join("spaces/bench/routes/lan.yml"),
        "schema: leyline/v0\nkind: route\nid: eeeeeeee-0000-4000-8000-0000000000a3\nname: LAN\ntype: direct\n",
    )
    .unwrap();
    fs::write(root.join("spaces/bench/resources/box.yml"), RESOURCE).unwrap();
    let open = open_workspace(root.display().to_string(), default_limits()).unwrap();
    assert!(
        open.report().summary.problems.errors == 0,
        "{:?}",
        open.report()
    );
    let file = || "spaces/bench/resources/box.yml".to_owned();
    let SshTargetOutcome::Ready { target } = open.ssh_target(file(), "ssh".to_owned()) else {
        panic!("a direct route from the space connects");
    };
    assert_eq!(target.host, "192.0.2.30");
    assert_eq!(target.port, Some(2222));

    // The same space with a jump route instead: refused, nothing guessed.
    fs::write(
        root.join("spaces/bench/routes/lan.yml"),
        "schema: leyline/v0\nkind: route\nid: eeeeeeee-0000-4000-8000-0000000000a3\nname: LAN\ntype: jump\njump: {resource: eeeeeeee-0000-4000-8000-0000000000a2, access: rescue}\n",
    )
    .unwrap();
    let open = open_workspace(root.display().to_string(), default_limits()).unwrap();
    assert!(matches!(
        open.ssh_target(file(), "ssh".to_owned()),
        SshTargetOutcome::Refused {
            reason: SshRefusal::RouteNeeded { .. }
        }
    ));
}

#[test]
fn an_unreadable_space_makes_the_route_unknown() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    fs::write(root.join("leyline.yml"), WORKSPACE).unwrap();
    fs::create_dir_all(root.join("spaces/bench/resources")).unwrap();
    // A space file with an error: its defaults cannot be read.
    fs::write(
        root.join("spaces/bench/space.yml"),
        "schema: leyline/v0\nkind: space\nname: Bench\nunknown_field: 1\n",
    )
    .unwrap();
    fs::write(root.join("spaces/bench/resources/box.yml"), RESOURCE).unwrap();
    let open = open_workspace(root.display().to_string(), default_limits()).unwrap();
    assert_eq!(
        open.ssh_target(
            "spaces/bench/resources/box.yml".to_owned(),
            "ssh".to_owned()
        ),
        SshTargetOutcome::Refused {
            reason: SshRefusal::RouteUnknown {
                level: Level::Space
            }
        }
    );
}

#[test]
fn user_names() {
    assert!(ssh_user_is_valid("ops".to_owned()));
    assert!(!ssh_user_is_valid("-oProxyCommand=x".to_owned()));
    assert!(!ssh_user_is_valid(String::new()));
}

#[test]
fn sftp_telnet_and_vnc_entries() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    fs::write(root.join("leyline.yml"), WORKSPACE).unwrap();
    fs::create_dir_all(root.join("spaces/bench/resources")).unwrap();
    fs::write(root.join("spaces/bench/space.yml"), SPACE).unwrap();
    fs::write(root.join("spaces/bench/resources/box.yml"), RESOURCE).unwrap();
    let open = open_workspace(root.display().to_string(), default_limits()).unwrap();
    let file = || "spaces/bench/resources/box.yml".to_owned();
    let SshTargetOutcome::Ready { target } = open.ssh_target(file(), "files".to_owned()) else {
        panic!("sftp is ready");
    };
    assert_eq!(target.kind, TerminalKind::Sftp);
    // The ssh defaults are not inherited: only the route would be.
    assert_eq!(target.port, None);
    assert_eq!(target.suggested_user.as_deref(), Some("backup"));
    let SshTargetOutcome::Ready { target } = open.ssh_target(file(), "console".to_owned()) else {
        panic!("telnet is ready");
    };
    assert_eq!(target.kind, TerminalKind::Telnet);
    assert_eq!(target.port, Some(2001));
    assert_eq!(target.expected_host_keys, Vec::<String>::new());
    assert_eq!(
        open.ssh_target(file(), "screen".to_owned()),
        SshTargetOutcome::Refused {
            reason: SshRefusal::WrongProtocol
        }
    );
    let VncTargetOutcome::Ready { target } = open.vnc_target(file(), "screen".to_owned()) else {
        panic!("vnc is ready");
    };
    assert_eq!(target.host, "192.0.2.30");
    assert_eq!(target.port, Some(5901));
    assert_eq!(
        open.vnc_target(file(), "ssh".to_owned()),
        VncTargetOutcome::Refused {
            reason: SshRefusal::WrongProtocol
        }
    );
}

#[test]
fn telnet_client_through_the_adapter() {
    let client = TelnetClient::new(80, 24, "xterm-256color".to_owned());
    assert_eq!(client.start().len(), 12);
    let r = client.receive(vec![255, 251, 1, b'o', b'k']);
    assert_eq!(r.data, b"ok");
    assert!(client.server_echoes());
    let s = client.send(vec![b'a', 255]);
    assert_eq!(s.wire, vec![b'a', 255, 255]);
    assert_eq!(s.echo, Vec::<u8>::new());
}
