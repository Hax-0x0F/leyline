//! Web logins through the FFI (ADR 0004, "Web logins"): a password goes
//! only to an origin whose TLS key the shell confirmed for the connection,
//! only into the shell's fill sink, once per connection; a page that
//! refuses at the last moment records nothing. Typed passwords stand in for
//! vault ones, which reach the same delivery (vault helpers are tested in
//! their own crates).

use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use leyline_ffi::logins::{
    HandFailure, HelperPaths, KeychainError, KeychainStore, LoginResult, LoginStep, Logins,
    TargetCheck, VaultMappingValue, WebFillSink, open_logins,
};
use leyline_ffi::{default_limits, open_workspace};

const WEB: &str = "spaces/lab/resources/srv-web.yml";
const HOST: &str = "srv-web.example.com";
const KEY: &str = "sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
const TYPED: &[u8] = b"typed-synthetic-not-a-secret";

#[derive(Default)]
struct Memory(Mutex<BTreeMap<String, Vec<u8>>>);

impl KeychainStore for Memory {
    fn load(&self, _service: String, account: String) -> Result<Option<Vec<u8>>, KeychainError> {
        Ok(self.0.lock().expect("lock").get(&account).cloned())
    }

    fn save(
        &self,
        _service: String,
        account: String,
        _label: String,
        bytes: Vec<u8>,
    ) -> Result<(), KeychainError> {
        self.0.lock().expect("lock").insert(account, bytes);
        Ok(())
    }
}

/// The shell's fill: keeps what it got, for the test, and answers `filled`.
struct Page {
    got: Mutex<Vec<Vec<u8>>>,
    filled: bool,
}

impl Page {
    fn new(filled: bool) -> Arc<Page> {
        Arc::new(Page {
            got: Mutex::new(Vec::new()),
            filled,
        })
    }

    fn got(&self) -> Vec<Vec<u8>> {
        self.got.lock().expect("lock").clone()
    }
}

impl WebFillSink for Page {
    fn fill(&self, password: Vec<u8>) -> bool {
        self.got.lock().expect("lock").push(password);
        self.filled
    }
}

fn logins() -> Arc<Logins> {
    let fixture =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../leyline-core/tests/fixtures/logins");
    let workspace =
        open_workspace(fixture.to_string_lossy().into_owned(), default_limits()).expect("open");
    let paths = HelperPaths {
        vault_helper: "/synthetic/no-such-helper".to_owned(),
        bw_program: None,
        bw_data: "/synthetic/bw".to_owned(),
    };
    open_logins(
        workspace,
        "/synthetic/workspaces/logins".to_owned(),
        Arc::new(Memory::default()),
        paths,
        15,
    )
    .expect("logins")
}

fn origin(port: u16) -> TargetCheck {
    TargetCheck {
        address: HOST.to_owned(),
        port,
        agent_keys: Vec::new(),
    }
}

/// A person typed `ops` and a password for `connection` in the picker.
fn typed(logins: &Logins, connection: u64) -> LoginStep {
    logins.manual_login(
        WEB.to_owned(),
        "portal".to_owned(),
        connection,
        origin(8443),
        "ops".to_owned(),
        TYPED.to_vec(),
    )
}

fn ready_token(step: &LoginStep) -> u64 {
    match step {
        LoginStep::Ready { token, attempt } => {
            assert!(attempt.delivers_password);
            assert_eq!(attempt.user, "ops");
            *token
        }
        other => panic!("expected a ready attempt, got {other:?}"),
    }
}

fn refused(code: &str) -> LoginStep {
    LoginStep::Refused {
        reason: code.to_owned(),
    }
}

#[test]
fn no_password_without_a_confirmed_tls_key() {
    let logins = logins();
    // Plain HTTP and an unconfirmed HTTPS origin report no key.
    let plain = logins.manual_login(
        WEB.to_owned(),
        "plain".to_owned(),
        1,
        origin(80),
        "ops".to_owned(),
        TYPED.to_vec(),
    );
    assert_eq!(plain, refused("web-identity-not-confirmed"));
    assert_eq!(typed(&logins, 1), refused("web-identity-not-confirmed"));
    // A key confirmed for another port or connection does not count.
    logins.tls_identity_confirmed(1, HOST.to_owned(), 443, KEY.to_owned());
    logins.tls_identity_confirmed(2, HOST.to_owned(), 8443, KEY.to_owned());
    assert_eq!(typed(&logins, 1), refused("web-identity-not-confirmed"));
    // An SSH host key is not a web identity.
    logins.host_key_confirmed(3, HOST.to_owned(), 8443, "SHA256:host".to_owned());
    assert_eq!(typed(&logins, 3), refused("web-identity-not-confirmed"));
}

#[test]
fn a_password_goes_once_into_the_fill_and_then_the_picker_opens() {
    let logins = logins();
    logins.tls_identity_confirmed(1, HOST.to_owned(), 8443, KEY.to_owned());
    let token = ready_token(&typed(&logins, 1));
    // Never to the askpass helper.
    assert_eq!(logins.hand_password(token), Err(HandFailure::UnknownToken));
    let page = Page::new(true);
    logins.fill_web(token, page.clone()).expect("filled");
    assert_eq!(page.got(), vec![TYPED.to_vec()]);
    // Used up.
    assert_eq!(
        logins.fill_web(token, page.clone()),
        Err(HandFailure::UnknownToken)
    );
    // Once per connection: auto and Try Again open the picker.
    for step in [
        logins.connect(WEB.to_owned(), "portal".to_owned(), 1, origin(8443)),
        logins.try_again(WEB.to_owned(), "portal".to_owned(), 1, origin(8443)),
    ] {
        assert_eq!(
            step,
            LoginStep::Picker {
                reason: "already-filled".to_owned(),
                prefill_user: None,
                slot: None,
            }
        );
    }
    let record = logins
        .finish_attempt(token, LoginResult::Accepted)
        .expect("recorded");
    assert!(!record.stopped && !record.nothing_sent);
    // A person's own choice may fill again; the typed password was taken.
    let again = typed(&logins, 1);
    let token = ready_token(&again);
    logins.fill_web(token, page.clone()).expect("filled again");
    assert_eq!(page.got().len(), 2);
    logins.cancel_attempt(token);
    // The connection ended: a new one starts again.
    logins.disconnect(1);
    logins.tls_identity_confirmed(1, HOST.to_owned(), 8443, KEY.to_owned());
    let step = logins.connect(WEB.to_owned(), "portal".to_owned(), 1, origin(8443));
    assert!(
        matches!(&step, LoginStep::Picker { reason, .. } if reason == "stopped"),
        "the cancelled fill is recorded as unknown, which stops the entry: {step:?}"
    );
}

#[test]
fn a_page_that_refuses_records_nothing() {
    let logins = logins();
    logins.tls_identity_confirmed(1, HOST.to_owned(), 8443, KEY.to_owned());
    let token = ready_token(&typed(&logins, 1));
    let page = Page::new(false);
    assert_eq!(
        logins.fill_web(token, page.clone()),
        Err(HandFailure::NotFilled)
    );
    // Not counted as filled, and the entry is not stopped.
    let step = logins.connect(WEB.to_owned(), "portal".to_owned(), 1, origin(8443));
    assert!(
        matches!(&step, LoginStep::Picker { reason, .. } if reason == "vault-not-mapped"),
        "{step:?}"
    );
}

#[test]
fn a_rejected_fill_stops_the_entry() {
    let logins = logins();
    logins.tls_identity_confirmed(1, HOST.to_owned(), 8443, KEY.to_owned());
    let token = ready_token(&typed(&logins, 1));
    logins.fill_web(token, Page::new(true)).expect("filled");
    let record = logins
        .finish_attempt(token, LoginResult::Unknown)
        .expect("recorded");
    assert!(record.stopped);
}

#[test]
fn an_ssh_attempt_never_goes_into_a_page() {
    let logins = logins();
    logins.host_key_confirmed(1, "192.0.2.16".to_owned(), 22, "SHA256:host".to_owned());
    let step = logins.manual_login(
        "spaces/lab/resources/srv-pw.yml".to_owned(),
        "ssh".to_owned(),
        1,
        TargetCheck {
            address: "192.0.2.16".to_owned(),
            port: 22,
            agent_keys: Vec::new(),
        },
        "alice".to_owned(),
        TYPED.to_vec(),
    );
    let LoginStep::Ready { token, .. } = step else {
        panic!("expected a ready attempt, got {step:?}");
    };
    let page = Page::new(true);
    assert_eq!(
        logins.fill_web(token, page.clone()),
        Err(HandFailure::UnknownToken)
    );
    assert_eq!(page.got(), Vec::<Vec<u8>>::new());
    logins.cancel_attempt(token);
}

/// A synthetic vault helper: it speaks the helper protocol, unlocks with any
/// password, reports every item as readable for `ops`, and reads
/// `VAULT_VALUE`. Python 3 from `/usr/bin`, as the helper's own `PATH` is.
const FAKE_HELPER: &str = r#"#!/usr/bin/env python3
import json, struct, sys
r, w = sys.stdin.buffer, sys.stdout.buffer
def frame():
    head = r.read(5)
    if len(head) < 5:
        sys.exit(0)
    return head[0], r.read(struct.unpack(">I", head[1:])[0])
def send(kind, body):
    w.write(bytes([kind]) + struct.pack(">I", len(body)) + body)
    w.flush()
while True:
    kind, body = frame()
    request = json.loads(body)
    op = request["op"]
    if op["op"] in ("kdbx-open", "bw-login", "bw-unlock"):
        frame()
    outcome = {"outcome": "done"}
    if op["op"] == "bw-status":
        outcome = {"outcome": "status", "status": "locked"}
    elif op["op"] == "state":
        outcome = {"outcome": "state", "state": {"state": "ok", "user": "ops"}}
    elif op["op"] == "read":
        outcome = {"outcome": "value"}
    answer = {"id": request["id"], "reference": op.get("reference"), "outcome": outcome}
    send(1, json.dumps(answer).encode())
    if op["op"] == "read":
        send(2, b"vault-synthetic-not-a-secret")
"#;

const VAULT_VALUE: &[u8] = b"vault-synthetic-not-a-secret";

/// Logins with the default Vaultwarden account mapped and unlocked through
/// the synthetic helper.
fn unlocked(dir: &std::path::Path) -> Arc<Logins> {
    use std::os::unix::fs::PermissionsExt;
    let helper = dir.join("fake-vault-helper");
    std::fs::write(&helper, FAKE_HELPER).expect("write");
    std::fs::set_permissions(&helper, std::fs::Permissions::from_mode(0o700)).expect("chmod");
    let fixture =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../leyline-core/tests/fixtures/logins");
    let workspace =
        open_workspace(fixture.to_string_lossy().into_owned(), default_limits()).expect("open");
    let paths = HelperPaths {
        vault_helper: helper.to_string_lossy().into_owned(),
        bw_program: Some("/synthetic/bw".to_owned()),
        bw_data: dir.join("bw").to_string_lossy().into_owned(),
    };
    let logins = open_logins(
        workspace,
        "/synthetic/workspaces/logins".to_owned(),
        Arc::new(Memory::default()),
        paths,
        15,
    )
    .expect("logins");
    logins
        .set_vault_mapping(
            "vaultwarden".to_owned(),
            VaultMappingValue::Vaultwarden {
                server: "https://vault.example.com".to_owned(),
                email: "ops@example.com".to_owned(),
                ca_file: None,
            },
        )
        .expect("map");
    logins
        .unlock_vaultwarden(b"synthetic-master".to_vec())
        .expect("unlock");
    logins
}

/// Auto's ready attempt for `portal` on `connection`, after the person
/// confirmed the binding once.
fn auto_token(logins: &Logins, connection: u64) -> u64 {
    let mut step = logins.connect(
        WEB.to_owned(),
        "portal".to_owned(),
        connection,
        origin(8443),
    );
    if let LoginStep::Confirm { token, .. } = step {
        logins.confirm_binding(token).expect("confirm");
        step = logins.connect(
            WEB.to_owned(),
            "portal".to_owned(),
            connection,
            origin(8443),
        );
    }
    match step {
        LoginStep::Ready { token, attempt } => {
            assert!(attempt.delivers_password && !attempt.typed);
            token
        }
        other => panic!("expected auto's ready attempt, got {other:?}"),
    }
}

#[test]
fn auto_fills_once_per_connection_even_with_two_ready_attempts() {
    // Review C4: the once-per-connection rule was checked only when a step
    // was made, so two auto attempts made before a fill both filled.
    let dir = tempfile::tempdir().expect("tempdir");
    let logins = unlocked(dir.path());
    logins.tls_identity_confirmed(1, HOST.to_owned(), 8443, KEY.to_owned());
    let first = auto_token(&logins, 1);
    let second = auto_token(&logins, 1);
    let page = Page::new(true);
    logins.fill_web(first, page.clone()).expect("filled");
    assert_eq!(
        logins.fill_web(second, page.clone()),
        Err(HandFailure::AlreadyFilled)
    );
    assert_eq!(page.got(), vec![VAULT_VALUE.to_vec()]);
    // The refused attempt is used up.
    assert_eq!(
        logins.fill_web(second, page.clone()),
        Err(HandFailure::UnknownToken)
    );
    // A person's own choice may still fill again (ADR 0004).
    let token = ready_token(&typed(&logins, 1));
    logins
        .fill_web(token, page.clone())
        .expect("a person's choice");
    assert_eq!(page.got().len(), 2);
    logins.cancel_attempt(token);
    logins.cancel_attempt(first);
}
