//! What the shell gets to open an SSH access entry: on the macOS shell's
//! example workspace, where every SSH entry needs a route, and on a small
//! synthetic workspace made when the test runs.

use std::fs;
use std::path::PathBuf;

use leyline_ffi::ssh::{SshLoginNote, SshRefusal, SshTargetOutcome, ssh_user_is_valid};
use leyline_ffi::types::Level;
use leyline_ffi::{default_limits, open_workspace};

fn example_path() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../../platform/macos/fixtures/example-workspace")
}

#[test]
fn example_entries_need_routes() {
    let open = open_workspace(example_path().display().to_string(), default_limits()).unwrap();
    let outcome = open.ssh_target(
        "spaces/lab/resources/server01.yml".to_owned(),
        "ssh".to_owned(),
    );
    let SshTargetOutcome::Refused {
        reason: SshRefusal::RouteNeeded { route },
    } = outcome
    else {
        panic!("a route is needed: {outcome:?}");
    };
    assert_eq!(route.id, "eeeeeeee-0000-4000-8000-000000000014");
    assert!(matches!(
        open.ssh_target(
            "spaces/office/resources/web01.yml".to_owned(),
            "site".to_owned()
        ),
        SshTargetOutcome::Refused {
            reason: SshRefusal::NotSsh | SshRefusal::RouteNeeded { .. }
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

const WORKSPACE: &str =
    "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0000-4000-8000-0000000000a0\nname: W\n";
const SPACE: &str = "schema: leyline/v0\nkind: space\nid: eeeeeeee-0000-4000-8000-0000000000a1\nname: Bench\ndefaults:\n  ssh:\n    port: 2222\n    login: {account: shared, user: ops, key: {provider: ssh-agent, fingerprint: \"SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\"}}\n";
const RESOURCE: &str = "schema: leyline/v0\nkind: resource\nid: eeeeeeee-0000-4000-8000-0000000000a2\nname: box\ntype: device\naddress: 192.0.2.30\naccess:\n  - id: ssh\n    protocol: ssh\n    identity:\n      ssh: [\"SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB\"]\n  - id: rescue\n    protocol: ssh\n    emergency: true\n    port: 22\n    login: {account: personal, slot: rescue, method: password}\n";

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
