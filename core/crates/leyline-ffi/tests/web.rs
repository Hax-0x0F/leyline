//! What the shell gets to open a web access entry: on the macOS shell's
//! example workspace and on a small synthetic workspace made when the test
//! runs.

use std::fs;
use std::path::PathBuf;

use leyline_ffi::web::{WebRefusal, WebScheme, WebTargetOutcome, web_host_is_loopback};
use leyline_ffi::{default_limits, open_workspace};

fn example_path() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../../platform/macos/fixtures/example-workspace")
}

#[test]
fn example_entries() {
    let open = open_workspace(example_path().display().to_string(), default_limits()).unwrap();
    assert_eq!(
        open.web_target(
            "spaces/lab/resources/server01.yml".to_owned(),
            "ssh".to_owned()
        ),
        WebTargetOutcome::Refused {
            reason: WebRefusal::NotWeb
        }
    );
    assert_eq!(
        open.web_target(
            "spaces/lab/resources/server01.yml".to_owned(),
            "nope".to_owned()
        ),
        WebTargetOutcome::Refused {
            reason: WebRefusal::NoAccess
        }
    );
    assert_eq!(
        open.web_target("spaces/lab/notes/backups.md".to_owned(), "web".to_owned()),
        WebTargetOutcome::Refused {
            reason: WebRefusal::NoResource
        }
    );
}

const WORKSPACE: &str =
    "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0000-4000-8000-0000000000b0\nname: W\n";
const SPACE: &str =
    "schema: leyline/v0\nkind: space\nid: eeeeeeee-0000-4000-8000-0000000000b1\nname: Bench\n";
const RESOURCE: &str = "schema: leyline/v0\nkind: resource\nid: eeeeeeee-0000-4000-8000-0000000000b2\nname: panel\ntype: device\naddress: 192.0.2.40\naccess:\n  - id: web\n    protocol: web\n    url: https://Panel.example.com:8443/ui/?tab=1\n    login: {account: shared, user: admin}\n    identity:\n      tls_spki: [\"sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\"]\n  - id: plain\n    protocol: web\n    url: http://192.0.2.40\n  - id: local\n    protocol: web\n    url: http://127.0.0.1:8080/\n";

#[test]
fn direct_entries() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    fs::write(root.join("leyline.yml"), WORKSPACE).unwrap();
    fs::create_dir_all(root.join("spaces/bench/resources")).unwrap();
    fs::write(root.join("spaces/bench/space.yml"), SPACE).unwrap();
    fs::write(root.join("spaces/bench/resources/panel.yml"), RESOURCE).unwrap();
    let open = open_workspace(root.display().to_string(), default_limits()).unwrap();
    assert!(
        open.report().summary.problems.errors == 0,
        "{:?}",
        open.report()
    );
    let file = "spaces/bench/resources/panel.yml".to_owned();
    let WebTargetOutcome::Ready { target } = open.web_target(file.clone(), "web".to_owned()) else {
        panic!("ready");
    };
    assert_eq!(target.resource_id, "eeeeeeee-0000-4000-8000-0000000000b2");
    assert_eq!(target.scheme, WebScheme::Https);
    assert_eq!(target.host, "panel.example.com");
    assert_eq!(target.port, Some(8443));
    assert_eq!(target.path, "/ui/?tab=1");
    assert_eq!(target.suggested_user.as_deref(), Some("admin"));
    assert_eq!(target.expected_tls_spki.len(), 1);

    let WebTargetOutcome::Ready { target } = open.web_target(file.clone(), "plain".to_owned())
    else {
        panic!("ready");
    };
    assert_eq!(target.scheme, WebScheme::Http);
    assert_eq!(target.host, "192.0.2.40");
    assert_eq!(target.port, None);
    assert_eq!(target.path, "/");

    assert_eq!(
        open.web_target(file, "local".to_owned()),
        WebTargetOutcome::Refused {
            reason: WebRefusal::Loopback
        }
    );
}

#[test]
fn loopback_hosts() {
    assert!(web_host_is_loopback("localhost".to_owned()));
    assert!(web_host_is_loopback("::1".to_owned()));
    assert!(web_host_is_loopback("127.0.0.2".to_owned()));
    assert!(!web_host_is_loopback("192.0.2.1".to_owned()));
}
