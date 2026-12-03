//! Logins through the FFI, on the core's synthetic `logins` fixture, with
//! an in-memory keychain. Vault helpers are tested in their own crates.

use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use leyline_core::model::{Id, LoginMethod};
use leyline_core::{LocalState, LoginSlot, MethodMapping, WorkspaceMode, WorkspacePlace};
use leyline_ffi::logins::{
    HandFailure, HelperPaths, KeychainError, KeychainStore, LockEvent, LoginResult, LoginStep,
    Logins, LoginsError, TargetCheck, UnlockFailure, open_logins,
};
use leyline_ffi::{OpenWorkspace, default_limits, open_workspace};

const ALICE_KEY: &str = "SHA256:YWxpY2Uta2V5LXN5bnRoZXRpYy0wMDAwMDAwMDAwMDAwMDA";

fn fixture() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../leyline-core/tests/fixtures/logins")
}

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

const LOCATION: &str = "/synthetic/workspaces/logins";

/// alice's local state: slot `admin` with her key, and a KDBX alias.
fn keychain() -> Arc<Memory> {
    // The same mode as the FFI finds: the fixture may sit in a git working
    // tree.
    let core =
        leyline_core::Workspace::open(&fixture(), &leyline_core::Limits::default()).expect("open");
    let mode = if core.is_git_working_tree() {
        WorkspaceMode::Git
    } else {
        WorkspaceMode::Folder
    };
    let place = WorkspacePlace {
        id: Id("eeeeeeee-0005-4000-8000-000000000001".to_owned()),
        mode,
        location: LOCATION.to_owned(),
    };
    let mut local = LocalState::new(place.clone());
    local.login_slots.insert(
        "admin".to_owned(),
        LoginSlot {
            user: "alice".to_owned(),
            methods: vec![MethodMapping::Key {
                fingerprint: ALICE_KEY.to_owned(),
            }],
            preferred: Some(LoginMethod::Key),
            per_resource: BTreeMap::new(),
            sudo: None,
        },
    );
    local.kdbx.insert(
        "own".to_owned(),
        leyline_core::KdbxDatabase {
            path: "/synthetic/own.kdbx".to_owned(),
            key_file: None,
        },
    );
    let memory = Memory::default();
    let key = leyline_core::StoreKey::for_place(&place);
    memory
        .0
        .lock()
        .expect("lock")
        .insert(key.account, local.encode());
    Arc::new(memory)
}

fn paths() -> HelperPaths {
    HelperPaths {
        vault_helper: "/synthetic/no-such-helper".to_owned(),
        bw_program: None,
        bw_data: "/synthetic/bw".to_owned(),
    }
}

fn workspace() -> Arc<OpenWorkspace> {
    open_workspace(fixture().to_string_lossy().into_owned(), default_limits()).expect("open")
}

fn target(address: &str) -> TargetCheck {
    TargetCheck {
        address: address.to_owned(),
        port: 22,
        agent_keys: vec![ALICE_KEY.to_owned()],
    }
}

const PERSONAL: &str = "spaces/lab/resources/srv-personal.yml";

/// The shell confirmed the host key of `address` for `connection`.
fn host_key(logins: &Logins, connection: u64, address: &str) {
    logins.host_key_confirmed(
        connection,
        address.to_owned(),
        22,
        format!("SHA256:host-{address}"),
    );
}

#[test]
fn a_person_confirms_once_then_auto_is_ready() {
    let store = keychain();
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), store.clone(), paths(), 15).expect("logins");
    host_key(&logins, 1, "192.0.2.12");
    let step = logins.connect(
        PERSONAL.to_owned(),
        "ssh".to_owned(),
        1,
        target("192.0.2.12"),
    );
    let LoginStep::Confirm { token, summary } = step else {
        panic!("expected a confirmation, got {step:?}");
    };
    assert_eq!(summary.account.text, "alice");
    assert_eq!(summary.method, "key");
    logins.confirm_binding(token).expect("confirm");
    // A token is used once.
    assert_eq!(
        logins.confirm_binding(token),
        Err(LoginsError::UnknownToken)
    );
    let step = logins.connect(
        PERSONAL.to_owned(),
        "ssh".to_owned(),
        1,
        target("192.0.2.12"),
    );
    assert!(matches!(step, LoginStep::Ready { .. }), "{step:?}");
    // The binding was saved in the keychain, so a new load is ready too.
    let again = open_logins(workspace(), LOCATION.to_owned(), store, paths(), 15).expect("logins");
    host_key(&again, 1, "192.0.2.12");
    let step = again.connect(
        PERSONAL.to_owned(),
        "ssh".to_owned(),
        1,
        target("192.0.2.12"),
    );
    assert!(matches!(step, LoginStep::Ready { .. }), "{step:?}");
}

#[test]
fn a_token_from_an_earlier_load_is_refused() {
    let store = keychain();
    let first =
        open_logins(workspace(), LOCATION.to_owned(), store.clone(), paths(), 15).expect("logins");
    host_key(&first, 1, "192.0.2.12");
    let LoginStep::Confirm { token, .. } = first.connect(
        PERSONAL.to_owned(),
        "ssh".to_owned(),
        1,
        target("192.0.2.12"),
    ) else {
        panic!("expected a confirmation");
    };
    let second = open_logins(workspace(), LOCATION.to_owned(), store, paths(), 15).expect("logins");
    assert_eq!(
        second.confirm_binding(token),
        Err(LoginsError::UnknownToken)
    );
}

#[test]
fn no_value_ever_comes_back() {
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), keychain(), paths(), 15).expect("logins");
    host_key(&logins, 7, "192.0.2.17");
    let marker = format!("typed-marker-{}", std::process::id());
    let mut seen = Vec::new();
    seen.push(format!(
        "{:?}",
        logins.manual_login(
            "spaces/lab/resources/srv-useronly.yml".to_owned(),
            "ssh".to_owned(),
            7,
            target("192.0.2.17"),
            "operator".to_owned(),
            marker.clone().into_bytes(),
        )
    ));
    seen.push(format!("{:?}", logins.picker_search(marker.clone(), 10)));
    seen.push(format!("{:?}", logins.vault_statuses()));
    seen.push(format!("{:?}", logins.pending_emergency_changes()));
    logins.lock_all(LockEvent::ScreenLocked);
    seen.push(format!("{:?}", logins.tick()));
    for text in seen {
        assert!(!text.contains(&marker), "{text}");
    }
}

#[test]
fn emergency_access_needs_a_person_every_time() {
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), keychain(), paths(), 15).expect("logins");
    let step = logins.connect(
        "spaces/lab/resources/srv-emerg.yml".to_owned(),
        "break-glass".to_owned(),
        1,
        target("192.0.2.21"),
    );
    assert_eq!(
        step,
        LoginStep::Refused {
            reason: "emergency-never-automatic".to_owned()
        }
    );
}

#[test]
fn vaults_start_locked_and_report_unlock_failures() {
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), keychain(), paths(), 15).expect("logins");
    let statuses = logins.vault_statuses();
    assert_eq!(statuses.len(), 1);
    assert_eq!(statuses[0].vault, "kdbx:own");
    assert!(!statuses[0].unlocked);
    assert_eq!(
        logins.unlock_kdbx("own".to_owned(), b"synthetic".to_vec()),
        Err(UnlockFailure::Unavailable),
        "no helper at that path"
    );
    assert_eq!(
        logins.unlock_vaultwarden(b"synthetic".to_vec()),
        Err(UnlockFailure::NotMapped),
        "no Vaultwarden account on this computer"
    );
    assert_eq!(
        logins.unlock_kdbx("other".to_owned(), b"synthetic".to_vec()),
        Err(UnlockFailure::NotMapped)
    );
    let found = logins.picker_search("router".to_owned(), 10);
    assert_eq!(found.entries.len() + found.emergency.len(), 0);
    assert!(!logins.tick());
}

#[test]
fn the_automatic_lock_time_is_one_to_240_minutes() {
    for minutes in [0, 241, u32::MAX] {
        assert!(
            matches!(
                open_logins(
                    workspace(),
                    LOCATION.to_owned(),
                    keychain(),
                    paths(),
                    minutes
                ),
                Err(LoginsError::AutoLockOutOfRange)
            ),
            "{minutes}"
        );
    }
    let logins = open_logins(workspace(), LOCATION.to_owned(), keychain(), paths(), 1).expect("1");
    assert_eq!(logins.set_auto_lock_minutes(240), Ok(()));
    assert_eq!(
        logins.set_auto_lock_minutes(0),
        Err(LoginsError::AutoLockOutOfRange)
    );
    assert_eq!(
        logins.set_auto_lock_minutes(241),
        Err(LoginsError::AutoLockOutOfRange)
    );
}

/// A vault helper that reads nothing and never answers, for a minute.
fn silent_helper(dir: &std::path::Path) -> String {
    use std::os::unix::fs::PermissionsExt;
    let path = dir.join("silent-helper");
    std::fs::write(&path, "#!/bin/sh\nexec /bin/sleep 60\n").expect("write");
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o700)).expect("chmod");
    path.to_string_lossy().into_owned()
}

#[test]
fn locking_never_waits_for_an_unlock_in_progress() {
    // Review S2: the screen locks while a slow unlock runs. The lock must
    // win at once, and the unlock must not install its helper afterwards.
    let dir = tempfile::tempdir().expect("tempdir");
    let mut helper_paths = paths();
    helper_paths.vault_helper = silent_helper(dir.path());
    let logins = open_logins(
        workspace(),
        LOCATION.to_owned(),
        keychain(),
        helper_paths,
        15,
    )
    .expect("logins");
    let unlocking = Arc::clone(&logins);
    let unlock = std::thread::spawn(move || {
        let start = std::time::Instant::now();
        let result = unlocking.unlock_kdbx("own".to_owned(), b"synthetic".to_vec());
        (result, start.elapsed())
    });
    std::thread::sleep(std::time::Duration::from_millis(300));
    let start = std::time::Instant::now();
    logins.lock_all(LockEvent::ScreenLocked);
    let _ = logins.tick();
    logins.set_auto_lock_minutes(5).expect("5");
    assert!(
        start.elapsed() < std::time::Duration::from_millis(500),
        "{:?}",
        start.elapsed()
    );
    let (result, took) = unlock.join().expect("join");
    assert_eq!(result, Err(UnlockFailure::Cancelled));
    assert!(took < std::time::Duration::from_secs(5), "{took:?}");
    assert!(logins.vault_statuses().iter().all(|v| !v.unlocked));
}

#[test]
fn a_changed_workspace_mode_carries_local_state_over_without_bindings() {
    // Review B1: local state is found by location, never by what shared
    // data can change. A changed id or mode keeps the limits and drops the
    // bindings, and the shell is told.
    let store = keychain();
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), store.clone(), paths(), 15).expect("logins");
    assert_eq!(logins.carried_over_from(), None);
    host_key(&logins, 1, "192.0.2.12");
    let LoginStep::Confirm { token, .. } = logins.connect(
        PERSONAL.to_owned(),
        "ssh".to_owned(),
        1,
        target("192.0.2.12"),
    ) else {
        panic!("expected a confirmation");
    };
    logins.confirm_binding(token).expect("confirm");
    // The stored state now names the other mode, as if `.git` had been
    // added or removed since.
    let key = leyline_core::StoreKey::for_location(LOCATION);
    let bytes = store.0.lock().expect("lock").get(&key.account).cloned();
    let mut text = String::from_utf8(bytes.expect("stored")).expect("utf8");
    let (found, other) = if text.contains("\"mode\":\"git\"") {
        ("\"mode\":\"git\"", "\"mode\":\"folder\"")
    } else {
        ("\"mode\":\"folder\"", "\"mode\":\"git\"")
    };
    text = text.replace(found, other);
    store
        .0
        .lock()
        .expect("lock")
        .insert(key.account, text.into_bytes());
    let again = open_logins(workspace(), LOCATION.to_owned(), store, paths(), 15).expect("logins");
    let from = again.carried_over_from().expect("carried over");
    host_key(&again, 1, "192.0.2.12");
    assert_eq!(from.location, LOCATION);
    assert_eq!(from.id, "eeeeeeee-0005-4000-8000-000000000001");
    assert!(matches!(
        again.connect(
            PERSONAL.to_owned(),
            "ssh".to_owned(),
            1,
            target("192.0.2.12"),
        ),
        LoginStep::Confirm { .. }
    ));
    assert_eq!(
        again.connect(
            "spaces/lab/resources/srv-emerg.yml".to_owned(),
            "break-glass".to_owned(),
            1,
            target("192.0.2.21"),
        ),
        LoginStep::Refused {
            reason: "emergency-never-automatic".to_owned()
        }
    );
}

#[test]
fn an_ssh_password_needs_a_host_key_confirmed_for_this_connection() {
    // Decided on 2026-12-02: a password reaches an SSH target only after
    // its host key was confirmed in the same flow.
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), keychain(), paths(), 15).expect("logins");
    let useronly = "spaces/lab/resources/srv-useronly.yml";
    let typed = |connection: u64| {
        logins.manual_login(
            useronly.to_owned(),
            "ssh".to_owned(),
            connection,
            target("192.0.2.17"),
            "operator".to_owned(),
            b"synthetic".to_vec(),
        )
    };
    let refused = LoginStep::Refused {
        reason: "host-key-not-confirmed".to_owned(),
    };
    assert_eq!(typed(3), refused, "no host key at all");
    // A host key confirmed for another connection, address or port does
    // not count.
    host_key(&logins, 4, "192.0.2.17");
    assert_eq!(typed(3), refused);
    logins.host_key_confirmed(3, "192.0.2.99".to_owned(), 22, "SHA256:x".to_owned());
    assert_eq!(typed(3), refused);
    logins.host_key_confirmed(3, "192.0.2.17".to_owned(), 2222, "SHA256:x".to_owned());
    assert_eq!(typed(3), refused);
    host_key(&logins, 3, "192.0.2.17");
    assert!(
        matches!(typed(3), LoginStep::Ready { .. }),
        "{:?}",
        typed(3)
    );
}

/// The askpass helper's side: connects once and reads what the app sends.
fn ask_once(socket: &str) -> Vec<u8> {
    use std::io::Read;
    let mut stream = std::os::unix::net::UnixStream::connect(socket).expect("connect");
    let mut got = Vec::new();
    stream.read_to_end(&mut got).expect("read");
    got
}

const USERONLY: &str = "spaces/lab/resources/srv-useronly.yml";

#[test]
fn a_key_attempt_is_recorded_and_a_rejection_stops_the_entry() {
    let store = keychain();
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), store.clone(), paths(), 15).expect("logins");
    let connect = |connection: u64| {
        logins.connect(
            PERSONAL.to_owned(),
            "ssh".to_owned(),
            connection,
            target("192.0.2.12"),
        )
    };
    let LoginStep::Confirm { token, .. } = connect(1) else {
        panic!("expected a confirmation");
    };
    logins.confirm_binding(token).expect("confirm");
    let LoginStep::Ready { token, attempt } = connect(1) else {
        panic!("expected a ready attempt");
    };
    assert_eq!(attempt.user, "alice");
    assert_eq!(attempt.method, "key");
    assert_eq!(attempt.key_fingerprint.as_deref(), Some(ALICE_KEY));
    assert!(!attempt.delivers_password);
    // A key sends no value from Leyline.
    assert_eq!(logins.hand_password(token), Err(HandFailure::UnknownToken));
    let record = logins
        .finish_attempt(token, LoginResult::Rejected)
        .expect("record");
    assert!(record.stopped);
    assert!(!record.nothing_sent);
    assert_eq!(
        logins.finish_attempt(token, LoginResult::Rejected),
        Err(LoginsError::UnknownToken),
        "a token is used once"
    );
    // A person's connect opens the picker; the stop is kept in the keychain.
    assert_eq!(
        connect(2),
        LoginStep::Picker {
            reason: "stopped".to_owned(),
            prefill_user: None
        }
    );
    let again = open_logins(workspace(), LOCATION.to_owned(), store, paths(), 15).expect("logins");
    assert!(matches!(
        again.connect(
            PERSONAL.to_owned(),
            "ssh".to_owned(),
            2,
            target("192.0.2.12")
        ),
        LoginStep::Picker { .. }
    ));
    // Trying the same login again is a person's new attempt; when it works,
    // the stop is cleared.
    let LoginStep::Ready { token, .. } = again.try_again(
        PERSONAL.to_owned(),
        "ssh".to_owned(),
        3,
        target("192.0.2.12"),
    ) else {
        panic!("expected a ready attempt");
    };
    let record = again
        .finish_attempt(token, LoginResult::Accepted)
        .expect("record");
    assert!(!record.stopped);
    assert!(matches!(
        again.connect(
            PERSONAL.to_owned(),
            "ssh".to_owned(),
            4,
            target("192.0.2.12")
        ),
        LoginStep::Ready { .. }
    ));
}

#[test]
fn a_typed_password_goes_once_through_the_askpass_socket() {
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), keychain(), paths(), 15).expect("logins");
    host_key(&logins, 5, "192.0.2.17");
    let step = logins.manual_login(
        USERONLY.to_owned(),
        "ssh".to_owned(),
        5,
        target("192.0.2.17"),
        "operator".to_owned(),
        b"fake-typed-value".to_vec(),
    );
    let LoginStep::Ready { token, attempt } = step else {
        panic!("expected a ready attempt, got {step:?}");
    };
    assert_eq!(attempt.user, "operator");
    assert_eq!(attempt.method, "password");
    assert!(attempt.delivers_password && attempt.typed);
    let socket = logins.hand_password(token).expect("handed");
    assert!(!socket.contains("fake"), "the path holds no value");
    assert_eq!(ask_once(&socket), b"fake-typed-value\n");
    assert!(
        std::os::unix::net::UnixStream::connect(&socket).is_err(),
        "a second ask finds nothing"
    );
    let record = logins
        .finish_attempt(token, LoginResult::Accepted)
        .expect("record");
    assert!(!record.stopped && !record.nothing_sent);
    // The typed password was taken out: the next attempt needs it again.
    let step = logins.try_again(
        USERONLY.to_owned(),
        "ssh".to_owned(),
        5,
        target("192.0.2.17"),
    );
    assert!(!matches!(step, LoginStep::Ready { .. }), "{step:?}");
}

#[test]
fn a_password_the_program_never_asked_for_records_nothing() {
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), keychain(), paths(), 15).expect("logins");
    host_key(&logins, 6, "192.0.2.17");
    let LoginStep::Ready { token, .. } = logins.manual_login(
        USERONLY.to_owned(),
        "ssh".to_owned(),
        6,
        target("192.0.2.17"),
        "operator".to_owned(),
        b"fake-typed-value".to_vec(),
    ) else {
        panic!("expected a ready attempt");
    };
    let socket = logins.hand_password(token).expect("handed");
    let record = logins
        .finish_attempt(token, LoginResult::Unknown)
        .expect("record");
    assert!(record.nothing_sent);
    assert!(!record.stopped, "nothing left Leyline, so nothing stops");
    assert!(
        !std::path::Path::new(&socket).exists(),
        "the socket is removed"
    );
}

#[test]
fn a_rejected_handed_password_stops_the_entry() {
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), keychain(), paths(), 15).expect("logins");
    host_key(&logins, 7, "192.0.2.17");
    let LoginStep::Ready { token, .. } = logins.manual_login(
        USERONLY.to_owned(),
        "ssh".to_owned(),
        7,
        target("192.0.2.17"),
        "operator".to_owned(),
        b"fake-typed-value".to_vec(),
    ) else {
        panic!("expected a ready attempt");
    };
    let socket = logins.hand_password(token).expect("handed");
    assert_eq!(ask_once(&socket), b"fake-typed-value\n");
    let record = logins
        .finish_attempt(token, LoginResult::Rejected)
        .expect("record");
    assert!(record.stopped);
    assert!(matches!(
        logins.connect(
            USERONLY.to_owned(),
            "ssh".to_owned(),
            8,
            target("192.0.2.17")
        ),
        LoginStep::Picker { .. }
    ));
}

#[test]
fn disconnecting_forgets_the_typed_password_and_the_host_key() {
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), keychain(), paths(), 15).expect("logins");
    host_key(&logins, 9, "192.0.2.17");
    let typed = || {
        logins.manual_login(
            USERONLY.to_owned(),
            "ssh".to_owned(),
            9,
            target("192.0.2.17"),
            "operator".to_owned(),
            b"fake-typed-value".to_vec(),
        )
    };
    let LoginStep::Ready { token, .. } = typed() else {
        panic!("expected a ready attempt");
    };
    logins.cancel_attempt(token);
    logins.disconnect(9);
    assert_eq!(
        typed(),
        LoginStep::Refused {
            reason: "host-key-not-confirmed".to_owned()
        }
    );
}
