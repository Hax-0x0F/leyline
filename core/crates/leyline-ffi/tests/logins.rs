//! Logins through the FFI, on the core's synthetic `logins` fixture, with
//! an in-memory keychain. Vault helpers are tested in their own crates.

use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use leyline_core::model::{Id, LoginMethod};
use leyline_core::{LocalState, LoginSlot, MethodMapping, WorkspaceMode, WorkspacePlace};
use leyline_ffi::logins::{
    Choice, HandFailure, HelperPaths, KeychainError, KeychainStore, LockEvent, LoginResult,
    LoginStep, Logins, LoginsError, TargetCheck, UnlockFailure, open_logins,
};
use leyline_ffi::{OpenWorkspace, default_limits, open_workspace};

mod support;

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

/// Where the FFI finds the fixture: the same mode, since the fixture may sit
/// in a git working tree.
fn fixture_place() -> WorkspacePlace {
    let core =
        leyline_core::Workspace::open(&fixture(), &leyline_core::Limits::default()).expect("open");
    let mode = if core.is_git_working_tree() {
        WorkspaceMode::Git
    } else {
        WorkspaceMode::Folder
    };
    WorkspacePlace {
        id: Id("eeeeeeee-0005-4000-8000-000000000001".to_owned()),
        mode,
        location: LOCATION.to_owned(),
    }
}

/// alice's local state: slot `admin` with her key, and a KDBX alias.
fn keychain() -> Arc<Memory> {
    let place = fixture_place();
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
            resources: BTreeMap::new(),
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
    seen.push(format!(
        "{:?}",
        logins.picker_search(None, marker.clone(), 10)
    ));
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
fn log_in_as_opens_the_picker_on_a_persons_request() {
    // An emergency entry can be used only from the picker,
    // which a person opens with Log In As….
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), keychain(), paths(), 15).expect("logins");
    for (file, access, address) in [
        (
            "spaces/lab/resources/srv-emerg.yml",
            "break-glass",
            "192.0.2.21",
        ),
        (PERSONAL, "ssh", "192.0.2.12"),
    ] {
        let step = logins.log_in_as(file.to_owned(), access.to_owned(), 1, target(address));
        assert_eq!(
            step,
            LoginStep::Picker {
                reason: "person-asked".to_owned(),
                prefill_user: None,
                slot: None,
            }
        );
    }
    let step = logins.log_in_as(
        "spaces/lab/resources/srv-web.yml".to_owned(),
        "panel".to_owned(),
        1,
        target("192.0.2.23"),
    );
    // A web entry has a login too: the picker opens, and nothing is read.
    assert_eq!(
        step,
        LoginStep::Picker {
            reason: "person-asked".to_owned(),
            prefill_user: None,
            slot: None,
        }
    );
}

const EMERG: &str = "spaces/lab/resources/srv-emerg.yml";
const PW: &str = "spaces/lab/resources/srv-pw.yml";
const OPS_ITEM: &str = "33333333-3333-4333-8333-3333333333a1";
/// srv-emerg's emergency account `root` uses this Vaultwarden item.
const ROOT_ITEM: &str = "33333333-3333-4333-8333-3333333333a4";

/// alice's logins with Vaultwarden mapped and unlocked through the
/// synthetic helper in `dir`.
fn unlocked_vaultwarden(dir: &std::path::Path) -> Arc<Logins> {
    unlocked_vaultwarden_in(dir, workspace())
}

/// Like `unlocked_vaultwarden`, for `workspace`, such as a copy of the
/// fixture that a test changes.
fn unlocked_vaultwarden_in(dir: &std::path::Path, workspace: Arc<OpenWorkspace>) -> Arc<Logins> {
    let paths = HelperPaths {
        vault_helper: support::fake_vault_helper(dir),
        bw_program: Some("/synthetic/bw".to_owned()),
        bw_data: dir.join("bw").to_string_lossy().into_owned(),
    };
    let logins =
        open_logins(workspace, LOCATION.to_owned(), keychain(), paths, 15).expect("logins");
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

fn ids(entries: &[leyline_ffi::logins::PickerEntry]) -> Vec<&str> {
    entries.iter().map(|e| e.id.as_str()).collect()
}

fn choose_root(logins: &Logins, file: &str, connection: u64, address: &str) -> LoginStep {
    logins.choose(
        file.to_owned(),
        "ssh".to_owned(),
        connection,
        target(address),
        Choice::VaultEntry {
            vault: "vaultwarden".to_owned(),
            id: ROOT_ITEM.to_owned(),
            field: "password".to_owned(),
        },
        false,
    )
}

#[test]
fn the_picker_lists_an_emergency_secret_apart_on_its_own_resource_only() {
    // ADR 0004 recognises an emergency account by its resource. The picker
    // for srv-emerg lists `root`'s item under emergency access; the picker
    // for srv-pw lists it as an ordinary entry.
    let dir = tempfile::tempdir().expect("tempdir");
    let logins = unlocked_vaultwarden(dir.path());

    let own = logins.picker_search(Some(EMERG.to_owned()), String::new(), 10);
    assert_eq!(ids(&own.emergency), vec![ROOT_ITEM]);
    assert_eq!(ids(&own.entries), vec![OPS_ITEM]);

    let other = logins.picker_search(Some(PW.to_owned()), String::new(), 10);
    assert!(other.emergency.is_empty(), "{other:?}");
    assert_eq!(ids(&other.entries), vec![OPS_ITEM, ROOT_ITEM]);

    // Without a resource, as for a slot's everyday login: any resource.
    let none = logins.picker_search(None, String::new(), 10);
    assert_eq!(ids(&none.emergency), vec![ROOT_ITEM]);
    assert_eq!(ids(&none.entries), vec![OPS_ITEM]);
}

#[test]
fn an_emergency_secret_chosen_for_its_own_resource_takes_the_emergency_path() {
    // The synthetic helper gives every item the user `ops`, so the account
    // does not match by user name: the item alone, on its own resource,
    // takes the emergency path (`EmergencyRecord::names_item`).
    let dir = tempfile::tempdir().expect("tempdir");
    let logins = unlocked_vaultwarden(dir.path());
    host_key(&logins, 1, "192.0.2.21");
    let step = choose_root(&logins, EMERG, 1, "192.0.2.21");
    let LoginStep::ConfirmEmergency { account, .. } = &step else {
        panic!("expected the emergency screen, got {step:?}");
    };
    assert_eq!(account.text, "ops");
}

#[test]
fn an_emergency_secret_of_another_resource_is_an_ordinary_choice() {
    // The same item chosen for srv-pw: the ordinary binding and attempt,
    // without the emergency screen or mark.
    let dir = tempfile::tempdir().expect("tempdir");
    let logins = unlocked_vaultwarden(dir.path());
    host_key(&logins, 1, "192.0.2.16");
    let seen = follow(&logins, &|| choose_root(&logins, PW, 1, "192.0.2.16"));
    let [
        LoginStep::Confirm { summary, .. },
        LoginStep::Ready { attempt, .. },
    ] = seen.as_slice()
    else {
        panic!("expected a binding, then a ready attempt, got {seen:?}");
    };
    assert!(!summary.emergency);
    assert!(!attempt.emergency);
}

/// What a person saw, step by step, following the shell's loop
/// (`SSHLoginFlow.run`): a confirmation is given, a `Confirm` is saved and
/// the same call is made again. Stops at the first step that is not a
/// confirmation.
fn follow(logins: &Logins, call: &dyn Fn() -> LoginStep) -> Vec<LoginStep> {
    let mut seen = Vec::new();
    let mut given = None;
    for _ in 0..8 {
        let step = given.take().unwrap_or_else(call);
        seen.push(step.clone());
        match step {
            LoginStep::ConfirmEmergency { token, .. } => {
                given = Some(logins.confirm_emergency_connection(token).expect("token"));
            }
            LoginStep::Confirm { token, .. } => logins.confirm_binding(token).expect("saved"),
            _ => break,
        }
    }
    seen
}

#[test]
fn the_first_emergency_use_shows_one_screen_with_its_binding() {
    // Issue #5: the emergency screen, then the binding, then the emergency
    // screen again. One screen now shows both, and one click confirms both.
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), keychain(), paths(), 15).expect("logins");
    let file = "spaces/lab/resources/srv-emerg.yml";
    let key = |connection: u64| {
        let logins = &logins;
        move || {
            logins.manual_key(
                file.to_owned(),
                "break-glass".to_owned(),
                connection,
                target("192.0.2.21"),
                "root".to_owned(),
                ALICE_KEY.to_owned(),
            )
        }
    };
    let seen = follow(&logins, &key(1));
    assert_eq!(seen.len(), 2, "{seen:?}");
    let LoginStep::ConfirmEmergency {
        access, binding, ..
    } = &seen[0]
    else {
        panic!("expected the emergency screen, got {seen:?}");
    };
    assert_eq!(access, "break-glass");
    let binding = binding.as_ref().expect("the screen shows the binding");
    assert!(binding.emergency);
    // The kind is a code for the shell to name; the text has no words.
    assert_eq!(binding.credential_kind, "key");
    assert_eq!(binding.credential, ALICE_KEY);
    assert!(matches!(seen[1], LoginStep::Ready { .. }), "{seen:?}");

    // Another connection, also a second tab of the same entry, asks again,
    // without the binding, which is saved.
    let seen = follow(&logins, &key(2));
    assert_eq!(seen.len(), 2, "{seen:?}");
    assert!(
        matches!(
            &seen[0],
            LoginStep::ConfirmEmergency {
                binding: None,
                port: 22,
                ..
            }
        ),
        "the second use shows the port without the binding: {seen:?}"
    );
    assert!(matches!(seen[1], LoginStep::Ready { .. }), "{seen:?}");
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
    let found = logins.picker_search(None, "router".to_owned(), 10);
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
            prefill_user: None,
            slot: None,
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
fn a_hand_over_cancelled_after_the_helper_asked_stays_stopped_after_a_restart() {
    // Review C1: the stop was kept only in memory, so a new load of the
    // same local state tried again by itself.
    let store = keychain();
    let logins = open_logins(
        workspace(),
        LOCATION.to_owned(),
        Arc::clone(&store) as Arc<dyn KeychainStore>,
        paths(),
        15,
    )
    .expect("logins");
    host_key(&logins, 17, "192.0.2.17");
    let LoginStep::Ready { token, .. } = logins.manual_login(
        USERONLY.to_owned(),
        "ssh".to_owned(),
        17,
        target("192.0.2.17"),
        "operator".to_owned(),
        b"fake-typed-value".to_vec(),
    ) else {
        panic!("expected a ready attempt");
    };
    let socket = logins.hand_password(token).expect("handed");
    assert_eq!(ask_once(&socket), b"fake-typed-value\n");
    logins.cancel_attempt(token);
    drop(logins);
    let key = stored(&store).stopped.iter().any(|k| k.access == "ssh");
    assert!(key, "the stop is saved in local state");
    let again =
        open_logins(workspace(), LOCATION.to_owned(), store, paths(), 15).expect("logins again");
    host_key(&again, 18, "192.0.2.17");
    assert!(matches!(
        again.connect(
            USERONLY.to_owned(),
            "ssh".to_owned(),
            18,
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

// --- Vault mappings in the settings

use leyline_ffi::logins::{
    MappingCheck, MappingFailure, MappingPart, MappingSaved, VaultKind, VaultMappingValue,
    check_vault_mapping,
};

/// The state stored for the fixture at `LOCATION`.
fn stored(store: &Memory) -> LocalState {
    let key = leyline_core::StoreKey::for_location(LOCATION);
    let bytes = store.0.lock().expect("lock").get(&key.account).cloned();
    LocalState::decode(&bytes.expect("stored"), &fixture_place()).expect("decode")
}

/// alice's keychain with a confirmed use of an item in her KDBX `own`.
fn keychain_with_kdbx_binding() -> Arc<Memory> {
    let store = keychain();
    let mut local = stored(&store);
    let item = leyline_core::VaultItem::new(leyline_core::model::SecretRef::Keepass {
        database: "own".to_owned(),
        entry: Id("44444444-4444-4444-8444-4444444444a1".to_owned()),
        field: None,
    })
    .expect("item");
    local
        .confirm_binding(leyline_core::Binding {
            workspace: local.workspace.clone(),
            resource: Id("eeeeeeee-0005-4000-8000-000000000103".to_owned()),
            access: "ssh".to_owned(),
            protocol: leyline_core::model::Protocol::Ssh,
            address: "192.0.2.13".to_owned(),
            port: 22,
            route: None,
            peer: None,
            identity: leyline_core::TargetIdentity::SshHostKey {
                fingerprint: "SHA256:host-192.0.2.13".to_owned(),
            },
            account: "alice".to_owned(),
            method: LoginMethod::Password,
            credential: leyline_core::Credential::Vault { item },
            slot: Some("admin".to_owned()),
            purpose: leyline_core::Purpose::Login,
            emergency: false,
        })
        .expect("bind");
    let key = leyline_core::StoreKey::for_place(&local.workspace);
    store
        .0
        .lock()
        .expect("lock")
        .insert(key.account, local.encode());
    store
}

fn own_db(path: &str) -> VaultMappingValue {
    VaultMappingValue::Kdbx {
        path: path.to_owned(),
        key_file: None,
    }
}

#[test]
fn the_settings_list_named_and_mapped_vaults() {
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), keychain(), paths(), 15).expect("logins");
    let rows = logins.vault_settings();
    let names: Vec<&str> = rows.iter().map(|r| r.vault.as_str()).collect();
    assert_eq!(names, ["kdbx:own", "vaultwarden"]);
    // `own` is alice's own mapping, not named by the workspace.
    assert_eq!(rows[0].kind, VaultKind::Kdbx);
    assert_eq!(rows[0].alias.as_deref(), Some("own"));
    assert!(!rows[0].named_by_workspace);
    assert_eq!(rows[0].mapping, Some(own_db("/synthetic/own.kdbx")));
    assert!(!rows[0].unlocked);
    // The workspace's shared logins name the default Vaultwarden account,
    // which this computer does not map.
    assert_eq!(rows[1].kind, VaultKind::Vaultwarden);
    assert_eq!(rows[1].alias, None);
    assert!(rows[1].named_by_workspace);
    assert_eq!(rows[1].mapping, None);
}

#[test]
fn a_mapping_is_saved_at_once_and_read_again() {
    let store = keychain();
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), store.clone(), paths(), 15).expect("logins");
    let account = VaultMappingValue::Vaultwarden {
        server: "https://vault.example.com".to_owned(),
        email: "alice@example.com".to_owned(),
        ca_file: Some("/synthetic/ca.pem".to_owned()),
    };
    let saved = logins
        .set_vault_mapping("vaultwarden".to_owned(), account.clone())
        .expect("map");
    assert_eq!(
        saved,
        MappingSaved {
            changed: true,
            dropped_bindings: 0
        }
    );
    let local = stored(&store);
    assert_eq!(local.default_vaultwarden.as_deref(), Some("default"));
    assert_eq!(
        local.vaultwarden["default"].server,
        "https://vault.example.com"
    );
    // The helpers know it now: unlocking asks for the `bw` program, not
    // for a mapping.
    assert_eq!(
        logins.unlock_vaultwarden(b"synthetic".to_vec()),
        Err(UnlockFailure::NoBwProgram)
    );
    logins.set_bw_program(Some("/synthetic/bw".to_owned()));
    assert_eq!(
        logins.unlock_vaultwarden(b"synthetic".to_vec()),
        Err(UnlockFailure::Unavailable),
        "no helper at that path"
    );
    // The same again changes nothing.
    assert!(
        !logins
            .set_vault_mapping("vaultwarden".to_owned(), account.clone())
            .expect("same")
            .changed
    );
    // A new load reads it from the keychain.
    let again = open_logins(workspace(), LOCATION.to_owned(), store, paths(), 15).expect("logins");
    let rows = again.vault_settings();
    assert_eq!(rows[1].mapping, Some(account));
    assert_eq!(
        again
            .vault_statuses()
            .iter()
            .map(|v| v.vault.as_str())
            .collect::<Vec<_>>(),
        ["kdbx:own", "vaultwarden"]
    );
}

#[test]
fn remapping_or_removing_drops_the_vaults_bindings() {
    let store = keychain_with_kdbx_binding();
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), store.clone(), paths(), 15).expect("logins");
    assert_eq!(stored(&store).bindings.len(), 1);
    let saved = logins
        .set_vault_mapping("kdbx:own".to_owned(), own_db("/synthetic/moved/own.kdbx"))
        .expect("remap");
    assert_eq!(saved.dropped_bindings, 1);
    let local = stored(&store);
    assert!(local.bindings.is_empty(), "saved at once without it");
    assert_eq!(local.kdbx["own"].path, "/synthetic/moved/own.kdbx");

    let store = keychain_with_kdbx_binding();
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), store.clone(), paths(), 15).expect("logins");
    let saved = logins
        .remove_vault_mapping("kdbx:own".to_owned())
        .expect("remove");
    assert_eq!(saved.dropped_bindings, 1);
    let local = stored(&store);
    assert!(local.bindings.is_empty());
    assert!(local.kdbx.is_empty());
    // Its slot still names it, so the settings still list it, unmapped.
    assert_eq!(
        logins.unlock_kdbx("own".to_owned(), b"synthetic".to_vec()),
        Err(UnlockFailure::NotMapped)
    );
    assert_eq!(logins.vault_statuses().len(), 0, "nothing is mapped");
}

#[test]
fn invalid_mappings_and_unknown_vaults_change_nothing() {
    let store = keychain();
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), store.clone(), paths(), 15).expect("logins");
    let before = stored(&store);
    let cases = [
        (
            "kdbx:own",
            own_db("own.kdbx"),
            MappingFailure::Invalid {
                check: MappingCheck::NotAbsolute {
                    part: MappingPart::Database,
                },
            },
        ),
        (
            "vaultwarden",
            own_db("/synthetic/own.kdbx"),
            MappingFailure::Invalid {
                check: MappingCheck::WrongKind,
            },
        ),
        (
            "kdbx:Own",
            own_db("/synthetic/own.kdbx"),
            MappingFailure::Invalid {
                check: MappingCheck::BadAlias,
            },
        ),
        (
            "keepass:own",
            own_db("/synthetic/own.kdbx"),
            MappingFailure::UnknownVault,
        ),
    ];
    for (vault, mapping, failure) in cases {
        assert_eq!(
            logins.set_vault_mapping(vault.to_owned(), mapping),
            Err(failure),
            "{vault}"
        );
    }
    assert_eq!(
        logins.remove_vault_mapping("other".to_owned()),
        Err(MappingFailure::UnknownVault)
    );
    assert_eq!(stored(&store), before);
}

/// A keychain that refuses writes once `refuse` is set, as a locked one.
struct Refusing(Arc<Memory>, std::sync::atomic::AtomicBool);

impl KeychainStore for Refusing {
    fn load(&self, service: String, account: String) -> Result<Option<Vec<u8>>, KeychainError> {
        self.0.load(service, account)
    }

    fn save(&self, s: String, a: String, l: String, b: Vec<u8>) -> Result<(), KeychainError> {
        if self.1.load(std::sync::atomic::Ordering::SeqCst) {
            return Err(KeychainError::Failed {
                message: "synthetic: the keychain is locked".to_owned(),
            });
        }
        self.0.save(s, a, l, b)
    }
}

#[test]
fn a_mapping_that_cannot_be_saved_is_not_used() {
    let store = keychain_with_kdbx_binding();
    let keychain = Arc::new(Refusing(
        Arc::clone(&store),
        std::sync::atomic::AtomicBool::new(false),
    ));
    let logins = open_logins(
        workspace(),
        LOCATION.to_owned(),
        keychain.clone(),
        paths(),
        15,
    )
    .expect("logins");
    keychain.1.store(true, std::sync::atomic::Ordering::SeqCst);
    let result = logins.set_vault_mapping("kdbx:own".to_owned(), own_db("/synthetic/moved.kdbx"));
    assert!(
        matches!(result, Err(MappingFailure::LocalState { .. })),
        "{result:?}"
    );
    let result = logins.remove_vault_mapping("kdbx:own".to_owned());
    assert!(
        matches!(result, Err(MappingFailure::LocalState { .. })),
        "{result:?}"
    );
    // In memory and in the keychain, the mapping and its binding stay.
    let rows = logins.vault_settings();
    assert_eq!(rows[0].mapping, Some(own_db("/synthetic/own.kdbx")));
    assert_eq!(stored(&store).bindings.len(), 1);
    // Once the keychain works again, the change goes through.
    keychain.1.store(false, std::sync::atomic::Ordering::SeqCst);
    let saved = logins
        .set_vault_mapping("kdbx:own".to_owned(), own_db("/synthetic/moved.kdbx"))
        .expect("saved now");
    assert_eq!(saved.dropped_bindings, 1);
}

#[test]
fn changing_a_mapping_cancels_an_unlock_in_progress() {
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
    let unlock =
        std::thread::spawn(move || unlocking.unlock_kdbx("own".to_owned(), b"synthetic".to_vec()));
    std::thread::sleep(std::time::Duration::from_millis(300));
    logins
        .set_vault_mapping("kdbx:own".to_owned(), own_db("/synthetic/moved.kdbx"))
        .expect("remap");
    assert_eq!(unlock.join().expect("join"), Err(UnlockFailure::Cancelled));
    assert!(logins.vault_statuses().iter().all(|v| !v.unlocked));
}

/// The `root` that each `bw-start` request named, in order.
fn bw_roots(dir: &std::path::Path) -> Vec<String> {
    support::requests(dir)
        .iter()
        .filter(|op| op.contains(r#""op": "bw-start""#))
        .map(|op| {
            let at = op.find(r#""root": ""#).expect("root") + 9;
            op[at..at + op[at..].find('"').expect("end")].to_owned()
        })
        .collect()
}

#[test]
fn each_vaultwarden_account_has_its_own_bw_data() {
    // Review C2: one `bw` folder for every account kept `bw` logged in to
    // the old account after a remap, so the next unlock opened it.
    let dir = tempfile::tempdir().expect("tempdir");
    let mut helper_paths = paths();
    helper_paths.vault_helper = support::fake_vault_helper(dir.path());
    helper_paths.bw_data = dir.path().join("bw").to_string_lossy().into_owned();
    let logins = open_logins(
        workspace(),
        LOCATION.to_owned(),
        keychain(),
        helper_paths,
        15,
    )
    .expect("logins");
    logins.set_bw_program(Some("/synthetic/bw".to_owned()));
    let account = |email: &str| VaultMappingValue::Vaultwarden {
        server: "https://vault.example.com".to_owned(),
        email: email.to_owned(),
        ca_file: None,
    };
    for email in ["alice@example.com", "ops@example.com", "alice@example.com"] {
        logins
            .set_vault_mapping("vaultwarden".to_owned(), account(email))
            .expect("map");
        logins
            .unlock_vaultwarden(b"synthetic-master".to_vec())
            .expect("unlock");
    }
    let roots = bw_roots(dir.path());
    assert_eq!(roots.len(), 3, "{roots:?}");
    let base = dir.path().join("bw").to_string_lossy().into_owned();
    assert!(
        roots.iter().all(|r| r.starts_with(&base) && *r != base),
        "{roots:?}"
    );
    assert_ne!(roots[0], roots[1], "another account, another folder");
    assert_eq!(roots[0], roots[2], "the same account, the same folder");
}

#[test]
fn a_mapping_is_checked_without_saving() {
    assert_eq!(check_vault_mapping(own_db("/synthetic/own.kdbx")), None);
    assert_eq!(
        check_vault_mapping(own_db("")),
        Some(MappingCheck::Empty {
            part: MappingPart::Database
        })
    );
    assert_eq!(
        check_vault_mapping(VaultMappingValue::Vaultwarden {
            server: "http://vault.example.com".to_owned(),
            email: "a@example.com".to_owned(),
            ca_file: None,
        }),
        Some(MappingCheck::NotHttps)
    );
    assert_eq!(
        check_vault_mapping(VaultMappingValue::Vaultwarden {
            server: "https://vault.example.com".to_owned(),
            email: "a@example.com".to_owned(),
            ca_file: Some("ca.pem".to_owned()),
        }),
        Some(MappingCheck::NotAbsolute {
            part: MappingPart::CaFile
        })
    );
}

// --- Personal login slots, set up by a person through the FFI

mod slots {
    use super::*;
    use leyline_ffi::logins::{
        SlotCheck, SlotFailure, SlotLoginValue, SlotMethodKind, SlotMethodValue, SlotStatus,
        check_slot_login,
    };

    /// Fingerprints in the schema's form, as `ssh-keygen -l` shows them.
    const SLOT_KEY: &str = "SHA256:c2xvdC1rZXktc3ludGhldGljLTAwMDAwMDAwMDAwMDA";
    const SLOT_OLD_KEY: &str = "SHA256:c2xvdC1vbGQta2V5LXN5bnRoZXRpYy0wMDAwMDAwMDA";
    const SPACE: &str = "spaces/lab/resources/srv-space.yml";

    fn empty_keychain() -> Arc<Memory> {
        Arc::new(Memory::default())
    }

    fn open(store: &Arc<Memory>) -> Arc<Logins> {
        open_logins(workspace(), LOCATION.to_owned(), store.clone(), paths(), 15).expect("logins")
    }

    fn key_login(user: &str, fingerprint: &str) -> SlotLoginValue {
        SlotLoginValue {
            user: user.to_owned(),
            methods: vec![SlotMethodValue::Key {
                fingerprint: fingerprint.to_owned(),
            }],
            preferred: Some(SlotMethodKind::Key),
        }
    }

    fn password_login(user: &str) -> SlotLoginValue {
        SlotLoginValue {
            user: user.to_owned(),
            methods: vec![SlotMethodValue::VaultEntry {
                vault: "kdbx:own".to_owned(),
                id: "44444444-4444-4444-8444-4444444444a1".to_owned(),
                field: "Password".to_owned(),
            }],
            preferred: None,
        }
    }

    fn agent_target(address: &str) -> TargetCheck {
        TargetCheck {
            address: address.to_owned(),
            port: 22,
            agent_keys: vec![SLOT_KEY.to_owned(), SLOT_OLD_KEY.to_owned()],
        }
    }

    fn connect(logins: &Logins, file: &str, address: &str) -> LoginStep {
        logins.connect(file.to_owned(), "ssh".to_owned(), 1, agent_target(address))
    }

    #[test]
    fn a_slot_named_by_the_workspace_is_listed_and_offered() {
        let store = empty_keychain();
        let logins = open(&store);
        let rows = logins.login_slots();
        assert_eq!(rows.len(), 1);
        let admin = &rows[0];
        assert_eq!(admin.name, "admin");
        assert!(admin.named_by_workspace);
        assert_eq!(admin.status, SlotStatus::NotSetUp);
        assert_eq!(admin.login, None);
        assert!(admin.resources.iter().any(|r| r.file == SPACE));
        assert!(
            admin
                .resources
                .iter()
                .any(|r| r.name.text == "srv-personal")
        );
        assert!(admin.shared_methods.contains(&SlotMethodKind::Key));
        // The picker says which slot to set up.
        assert_eq!(
            connect(&logins, PERSONAL, "192.0.2.12"),
            LoginStep::Picker {
                reason: "slot-not-mapped".to_owned(),
                prefill_user: None,
                slot: Some("admin".to_owned()),
            }
        );
    }

    #[test]
    fn a_slot_set_up_here_is_saved_at_once_and_logs_in() {
        let store = empty_keychain();
        let logins = open(&store);
        let saved = logins
            .set_login_slot("admin".to_owned(), key_login("alice", SLOT_KEY))
            .expect("saved");
        assert!(saved.changed);
        assert_eq!(stored(&store).login_slots["admin"].user, "alice");
        // A new load reads it from the keychain.
        let logins = open(&store);
        let row = &logins.login_slots()[0];
        // Shared data also names `password` and `kerberos` for `admin`.
        assert_eq!(
            row.status,
            SlotStatus::MissingMethods {
                methods: vec![SlotMethodKind::Password, SlotMethodKind::Kerberos]
            }
        );
        let login = row.login.as_ref().expect("set up");
        assert_eq!(login.user, "alice");
        assert_eq!(login.methods[0].fingerprint.as_deref(), Some(SLOT_KEY));
        let LoginStep::Confirm { token, .. } = connect(&logins, PERSONAL, "192.0.2.12") else {
            panic!("expected a confirmation");
        };
        logins.confirm_binding(token).expect("confirm");
        let LoginStep::Ready { attempt, .. } = connect(&logins, PERSONAL, "192.0.2.12") else {
            panic!("expected a ready attempt");
        };
        assert_eq!(attempt.user, "alice");
        assert_eq!(attempt.key_fingerprint.as_deref(), Some(SLOT_KEY));
        assert!(!attempt.delivers_password);
    }

    #[test]
    fn a_method_the_slot_lacks_opens_the_picker() {
        let store = empty_keychain();
        let logins = open(&store);
        logins
            .set_login_slot("admin".to_owned(), password_login("alice"))
            .expect("saved");
        assert!(matches!(
            connect(&logins, PERSONAL, "192.0.2.12"),
            LoginStep::Picker { reason, .. } if reason == "method-not-in-slot"
        ));
    }

    #[test]
    fn invalid_slots_change_nothing() {
        let store = empty_keychain();
        let logins = open(&store);
        logins
            .set_login_slot("admin".to_owned(), key_login("alice", SLOT_KEY))
            .expect("saved");
        let before = stored(&store);
        let cases = [
            ("Admin", key_login("alice", SLOT_KEY), SlotCheck::BadName),
            ("admin", key_login("", SLOT_KEY), SlotCheck::BadUser),
            (
                "admin",
                key_login("alice", "SHA256:x"),
                SlotCheck::BadFingerprint,
            ),
            (
                "admin",
                SlotLoginValue {
                    methods: vec![],
                    ..key_login("alice", SLOT_KEY)
                },
                SlotCheck::NoMethod,
            ),
            (
                "admin",
                SlotLoginValue {
                    preferred: Some(SlotMethodKind::Key),
                    ..password_login("alice")
                },
                SlotCheck::PreferredMissing,
            ),
            (
                "admin",
                SlotLoginValue {
                    methods: vec![SlotMethodValue::VaultEntry {
                        vault: "vaultwarden:other".to_owned(),
                        id: "33333333-3333-4333-8333-3333333333b1".to_owned(),
                        field: "password".to_owned(),
                    }],
                    ..password_login("alice")
                },
                SlotCheck::BadVault,
            ),
        ];
        for (name, login, check) in cases {
            assert_eq!(
                check_slot_login(name.to_owned(), login.clone()),
                Some(check)
            );
            assert_eq!(
                logins.set_login_slot(name.to_owned(), login),
                Err(SlotFailure::Invalid { check })
            );
            assert_eq!(stored(&store), before);
        }
        assert_eq!(
            check_slot_login("admin".to_owned(), key_login("alice", SLOT_KEY)),
            None
        );
        assert_eq!(
            logins.set_separate_login(
                "admin".to_owned(),
                "spaces/lab/space.yml".to_owned(),
                key_login("alice", SLOT_KEY)
            ),
            Err(SlotFailure::UnknownResource)
        );
        assert_eq!(
            logins.set_separate_login(
                "other".to_owned(),
                SPACE.to_owned(),
                key_login("a", SLOT_KEY)
            ),
            Err(SlotFailure::Invalid {
                check: SlotCheck::NotSetUp
            })
        );
        assert_eq!(stored(&store), before);
    }

    #[test]
    fn a_change_asks_again_and_drops_a_waiting_confirmation() {
        let store = empty_keychain();
        let logins = open(&store);
        logins
            .set_login_slot("admin".to_owned(), key_login("alice", SLOT_KEY))
            .expect("saved");
        let LoginStep::Confirm { token, .. } = connect(&logins, PERSONAL, "192.0.2.12") else {
            panic!("expected a confirmation");
        };
        logins.confirm_binding(token).expect("confirm");
        assert_eq!(stored(&store).bindings.len(), 1);
        // A screen shown before a change cannot bind the new key.
        let shown = connect(&logins, SPACE, "192.0.2.13");
        let LoginStep::Confirm { token: waiting, .. } = shown else {
            panic!("expected a confirmation, got {shown:?}");
        };
        let saved = logins
            .set_login_slot("admin".to_owned(), key_login("alice", SLOT_OLD_KEY))
            .expect("saved");
        assert_eq!((saved.changed, saved.dropped_bindings), (true, 1));
        assert!(stored(&store).bindings.is_empty(), "saved at once");
        assert_eq!(
            logins.confirm_binding(waiting),
            Err(LoginsError::UnknownToken)
        );
        let LoginStep::Confirm { summary, .. } = connect(&logins, PERSONAL, "192.0.2.12") else {
            panic!("expected a confirmation");
        };
        assert!(summary.credential.contains(SLOT_OLD_KEY));
        // Removing it drops it from the keychain too.
        let removed = logins.remove_login_slot("admin".to_owned()).expect("saved");
        assert!(removed.changed);
        assert!(stored(&store).login_slots.is_empty());
        assert_eq!(logins.login_slots()[0].status, SlotStatus::NotSetUp);
    }

    #[test]
    fn a_resource_gets_its_own_login() {
        let store = empty_keychain();
        let logins = open(&store);
        logins
            .set_login_slot("admin".to_owned(), key_login("alice", SLOT_KEY))
            .expect("saved");
        logins
            .set_separate_login(
                "admin".to_owned(),
                SPACE.to_owned(),
                key_login("alice-adm", SLOT_OLD_KEY),
            )
            .expect("saved");
        let row = &logins.login_slots()[0];
        assert_eq!(row.separate_logins.len(), 1);
        let own = &row.separate_logins[0];
        assert_eq!(own.resource.as_ref().map(|r| r.file.as_str()), Some(SPACE));
        assert_eq!(own.login.user, "alice-adm");
        let LoginStep::Confirm { summary, .. } = connect(&logins, SPACE, "192.0.2.13") else {
            panic!("expected a confirmation");
        };
        assert_eq!(summary.account.text, "alice-adm");
        logins
            .remove_separate_login("admin".to_owned(), SPACE.to_owned())
            .expect("saved");
        assert_eq!(logins.login_slots()[0].separate_logins.len(), 0);
        let LoginStep::Confirm { summary, .. } = connect(&logins, SPACE, "192.0.2.13") else {
            panic!("expected a confirmation");
        };
        assert_eq!(summary.account.text, "alice");
    }

    /// Issue #10: a resource's separate login replaces the slot there, so
    /// the slot's status follows what each resource uses.
    #[test]
    fn a_separate_login_counts_for_the_slots_status() {
        const PW: &str = "spaces/lab/resources/srv-pw.yml";
        let store = empty_keychain();
        let logins = open(&store);
        logins
            .set_login_slot("admin".to_owned(), password_login("alice"))
            .expect("saved");
        let status = || logins.login_slots()[0].status.clone();
        assert_eq!(
            status(),
            SlotStatus::MissingMethods {
                methods: vec![SlotMethodKind::Key, SlotMethodKind::Kerberos]
            }
        );
        // srv-personal names `key`: its own login with a key gives it.
        logins
            .set_separate_login(
                "admin".to_owned(),
                PERSONAL.to_owned(),
                key_login("alice-adm", SLOT_KEY),
            )
            .expect("saved");
        assert_eq!(
            status(),
            SlotStatus::MissingMethods {
                methods: vec![SlotMethodKind::Kerberos]
            }
        );
        // srv-pw names `password`: its own login with only a key lacks it,
        // although the slot itself has one.
        logins
            .set_separate_login(
                "admin".to_owned(),
                PW.to_owned(),
                key_login("alice-pw", SLOT_KEY),
            )
            .expect("saved");
        assert_eq!(
            status(),
            SlotStatus::MissingMethods {
                methods: vec![SlotMethodKind::Password, SlotMethodKind::Kerberos]
            }
        );
    }

    #[test]
    fn a_slot_that_cannot_be_saved_is_not_used() {
        let store = empty_keychain();
        let keychain = Arc::new(Refusing(
            Arc::clone(&store),
            std::sync::atomic::AtomicBool::new(false),
        ));
        let logins = open_logins(
            workspace(),
            LOCATION.to_owned(),
            keychain.clone(),
            paths(),
            15,
        )
        .expect("logins");
        keychain.1.store(true, std::sync::atomic::Ordering::SeqCst);
        let result = logins.set_login_slot("admin".to_owned(), key_login("alice", SLOT_KEY));
        assert!(
            matches!(result, Err(SlotFailure::LocalState { .. })),
            "{result:?}"
        );
        assert_eq!(logins.login_slots()[0].status, SlotStatus::NotSetUp);
        assert!(matches!(
            connect(&logins, PERSONAL, "192.0.2.12"),
            LoginStep::Picker { reason, .. } if reason == "slot-not-mapped"
        ));
    }
}

#[test]
fn a_quick_unlock_is_named_by_the_mapping_and_refused_after_a_change() {
    // ADR 0004, decided on 2026-12-03: the item is found by where the vault
    // is on this computer, never by its alias, and a stored password goes
    // only to the place it was stored for.
    let logins =
        open_logins(workspace(), LOCATION.to_owned(), keychain(), paths(), 15).expect("logins");
    let own = leyline_core::VaultMapping::Kdbx(leyline_core::KdbxDatabase {
        path: "/synthetic/own.kdbx".to_owned(),
        key_file: None,
    })
    .quick_unlock_key();
    assert_eq!(
        logins.quick_unlock_key("kdbx:own".to_owned()),
        Some(own.clone())
    );
    let rows = logins.vault_settings();
    assert_eq!(rows[0].quick_unlock_key.as_deref(), Some(own.as_str()));
    // Not mapped here: no item, and no quick unlock.
    assert_eq!(logins.quick_unlock_key("kdbx:other".to_owned()), None);
    assert_eq!(logins.quick_unlock_key("vaultwarden".to_owned()), None);
    assert_eq!(logins.quick_unlock_key("nonsense".to_owned()), None);
    assert_eq!(rows[1].quick_unlock_key, None);
    assert_eq!(
        logins.quick_unlock("nonsense".to_owned(), own.clone(), b"synthetic".to_vec()),
        Err(UnlockFailure::NotMapped)
    );
    // Another item's name: refused before any helper starts.
    assert_eq!(
        logins.quick_unlock("kdbx:own".to_owned(), "0".repeat(64), b"synthetic".to_vec()),
        Err(UnlockFailure::MappingChanged)
    );
    // The right name passes the check and goes to the helper as a typed
    // password would (there is no helper at that path).
    assert_eq!(
        logins.quick_unlock("kdbx:own".to_owned(), own.clone(), b"synthetic".to_vec()),
        Err(UnlockFailure::Unavailable)
    );
    // Remapped: the old item is refused, and the new place has a new name.
    logins
        .set_vault_mapping("kdbx:own".to_owned(), own_db("/synthetic/moved/own.kdbx"))
        .expect("remap");
    assert_eq!(
        logins.quick_unlock("kdbx:own".to_owned(), own.clone(), b"synthetic".to_vec()),
        Err(UnlockFailure::MappingChanged)
    );
    let moved = logins
        .quick_unlock_key("kdbx:own".to_owned())
        .expect("mapped");
    assert_ne!(moved, own);

    // The default Vaultwarden account: one name for each way the shell
    // names it, the same in the settings.
    let account = VaultMappingValue::Vaultwarden {
        server: "https://vault.example.com".to_owned(),
        email: "alice@example.com".to_owned(),
        ca_file: None,
    };
    logins
        .set_vault_mapping("vaultwarden".to_owned(), account)
        .expect("map");
    let bw = logins
        .quick_unlock_key("vaultwarden".to_owned())
        .expect("mapped");
    assert_eq!(
        logins.quick_unlock_key("vaultwarden:default".to_owned()),
        Some(bw.clone())
    );
    assert!(
        logins
            .vault_settings()
            .iter()
            .filter(|r| r.kind == VaultKind::Vaultwarden && r.mapping.is_some())
            .all(|r| r.quick_unlock_key.as_deref() == Some(bw.as_str()))
    );
    assert_eq!(
        logins.quick_unlock("vaultwarden".to_owned(), bw.clone(), b"synthetic".to_vec()),
        Err(UnlockFailure::NoBwProgram)
    );
    logins.set_bw_program(Some("/synthetic/bw".to_owned()));
    assert_eq!(
        logins.quick_unlock("vaultwarden".to_owned(), bw, b"synthetic".to_vec()),
        Err(UnlockFailure::Unavailable),
        "no helper at that path"
    );
}

#[test]
fn check_bw_program_refuses_a_bw_others_can_change_and_never_runs_it() {
    // Issue #4, F6: the settings offer the Homebrew `bw` only when this
    // check passes. /tmp is reachable by every user, so modes there matter.
    use leyline_ffi::logins::check_bw_program;
    use std::fs;
    use std::os::unix::fs::PermissionsExt;
    let dir = tempfile::Builder::new()
        .prefix("leyline-ffi-bw-check")
        .tempdir_in("/tmp")
        .expect("tempdir");
    let mode = |path: &std::path::Path, mode: u32| {
        fs::set_permissions(path, fs::Permissions::from_mode(mode)).expect("chmod");
    };
    mode(dir.path(), 0o755);
    let ran = dir.path().join("ran");
    let bw = dir.path().join("bw");
    // If anything ran it, it would leave a file behind.
    fs::write(&bw, format!("#!/bin/sh\ntouch {}\n", ran.display())).expect("write");
    mode(&bw, 0o755);
    let path = bw.display().to_string();
    assert!(check_bw_program(path.clone()), "a safe program passes");
    mode(&bw, 0o757);
    assert!(!check_bw_program(path.clone()), "anyone can write the file");
    mode(&bw, 0o755);
    mode(dir.path(), 0o777);
    assert!(
        !check_bw_program(path.clone()),
        "anyone can write the folder"
    );
    mode(dir.path(), 0o755);
    assert!(!check_bw_program(
        dir.path().join("missing").display().to_string()
    ));
    assert!(!check_bw_program("bw".to_owned()), "a relative path");
    assert!(!ran.exists(), "the check never runs bw");
}

fn copy_tree(from: &std::path::Path, to: &std::path::Path) {
    std::fs::create_dir_all(to).expect("mkdir");
    for entry in std::fs::read_dir(from).expect("read dir") {
        let entry = entry.expect("entry");
        let target = to.join(entry.file_name());
        if entry.file_type().expect("type").is_dir() {
            copy_tree(&entry.path(), &target);
        } else {
            std::fs::copy(entry.path(), target).expect("copy");
        }
    }
}

/// A resource added in the app after the workspace opened: one entry
/// names slot `admin`, the other is emergency access.
const ADDED: &str = "spaces/lab/resources/srv-added.yml";
const ADDED_YAML: &str = "schema: leyline/v0
kind: resource
id: eeeeeeee-0005-4000-8000-000000000140
name: srv-added
type: device
address: 192.0.2.40
access:
  - id: ssh
    protocol: ssh
    login: {account: personal, slot: admin}
  - id: rescue
    protocol: ssh
    emergency: true
    login:
      account: shared
      user: root
      secret: {provider: vaultwarden, item: 33333333-3333-4333-8333-3333333333a4}
";

fn refused_code(step: &LoginStep) -> &str {
    match step {
        LoginStep::Refused { reason } => reason,
        other => panic!("expected a refusal, got {other:?}"),
    }
}

#[test]
fn an_entry_added_after_opening_logs_in_once_the_workspace_is_read_again() {
    let dir = tempfile::tempdir().expect("tempdir");
    let root = dir.path().join("logins");
    copy_tree(&fixture(), &root);
    let open =
        || open_workspace(root.to_string_lossy().into_owned(), default_limits()).expect("open");
    let logins = open_logins(open(), LOCATION.to_owned(), keychain(), paths(), 15).expect("logins");
    std::fs::write(root.join(ADDED), ADDED_YAML).expect("write");
    host_key(&logins, 1, "192.0.2.40");
    let step = logins.connect(ADDED.to_owned(), "ssh".to_owned(), 1, target("192.0.2.40"));
    assert_eq!(
        refused_code(&step),
        "no-such-access",
        "the earlier load does not have it"
    );

    logins.reload(open()).expect("reload");
    let step = logins.connect(ADDED.to_owned(), "ssh".to_owned(), 1, target("192.0.2.40"));
    let LoginStep::Confirm { summary, .. } = step else {
        panic!("expected a confirmation, got {step:?}");
    };
    assert_eq!(summary.account.text, "alice");
    assert_eq!(summary.method, "key");
    // The new entry's emergency mark was remembered before any login.
    let step = logins.connect(
        ADDED.to_owned(),
        "rescue".to_owned(),
        1,
        target("192.0.2.40"),
    );
    assert_eq!(refused_code(&step), "emergency-never-automatic");
}

#[test]
fn a_reload_keeps_unchanged_bindings() {
    let dir = tempfile::tempdir().expect("tempdir");
    let root = dir.path().join("logins");
    copy_tree(&fixture(), &root);
    let open =
        || open_workspace(root.to_string_lossy().into_owned(), default_limits()).expect("open");
    let logins = open_logins(open(), LOCATION.to_owned(), keychain(), paths(), 15).expect("logins");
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
    assert!(matches!(
        logins.connect(
            PERSONAL.to_owned(),
            "ssh".to_owned(),
            1,
            target("192.0.2.12")
        ),
        LoginStep::Ready { .. }
    ));
    logins.reload(open()).expect("reload");
    // The binding stays: the same entry is ready again without asking.
    assert!(matches!(
        logins.connect(
            PERSONAL.to_owned(),
            "ssh".to_owned(),
            1,
            target("192.0.2.12")
        ),
        LoginStep::Ready { .. }
    ));
}

#[test]
fn a_reload_with_another_workspace_id_keeps_the_earlier_load() {
    let dir = tempfile::tempdir().expect("tempdir");
    let root = dir.path().join("logins");
    copy_tree(&fixture(), &root);
    let open =
        || open_workspace(root.to_string_lossy().into_owned(), default_limits()).expect("open");
    let logins = open_logins(open(), LOCATION.to_owned(), keychain(), paths(), 15).expect("logins");
    std::fs::write(
        root.join("leyline.yml"),
        "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0005-4000-8000-0000000000ff\nname: Another\n",
    )
    .expect("write");
    std::fs::write(root.join(ADDED), ADDED_YAML).expect("write");
    assert!(matches!(
        logins.reload(open()),
        Err(LoginsError::LocalState { .. })
    ));
    host_key(&logins, 1, "192.0.2.40");
    let step = logins.connect(ADDED.to_owned(), "ssh".to_owned(), 1, target("192.0.2.40"));
    assert_eq!(refused_code(&step), "no-such-access");
}

// --- A slot on web and RDP entries (ADR 0028)

/// `srv-desk` names slot `admin` on an RDP entry, `desktop`, and a web
/// entry, `panel`.
const DESK: &str = "spaces/lab/resources/srv-desk.yml";
const DESK_HOST: &str = "srv-desk.example.com";
const DESK_KEY: &str = "sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";

/// alice's logins with slot `admin` mapped to a password in the synthetic
/// Vaultwarden, unlocked.
fn desk_logins(dir: &std::path::Path) -> Arc<Logins> {
    let logins = unlocked_vaultwarden(dir);
    map_slot(&logins, "admin");
    logins
}

/// Maps `slot` to `ops`'s password in the synthetic Vaultwarden.
fn map_slot(logins: &Logins, slot: &str) {
    use leyline_ffi::logins::{SlotLoginValue, SlotMethodValue};
    logins
        .set_login_slot(
            slot.to_owned(),
            SlotLoginValue {
                user: "ops".to_owned(),
                methods: vec![SlotMethodValue::VaultEntry {
                    vault: "vaultwarden".to_owned(),
                    id: OPS_ITEM.to_owned(),
                    field: "password".to_owned(),
                }],
                preferred: None,
            },
        )
        .expect("saved");
}

fn desk(logins: &Logins, access: &str, port: u16) -> LoginStep {
    logins.tls_identity_confirmed(1, DESK_HOST.to_owned(), port, DESK_KEY.to_owned());
    logins.connect(
        DESK.to_owned(),
        access.to_owned(),
        1,
        TargetCheck {
            address: DESK_HOST.to_owned(),
            port,
            agent_keys: Vec::new(),
        },
    )
}

#[test]
fn the_first_use_of_a_slot_names_the_protocol_and_the_web_origin() {
    use leyline_ffi::types::AccessProtocol;
    let dir = tempfile::tempdir().expect("tempdir");
    let logins = desk_logins(dir.path());
    let cases = [
        ("desktop", 3389, AccessProtocol::Rdp, None),
        (
            "panel",
            443,
            AccessProtocol::Web,
            Some("https://srv-desk.example.com"),
        ),
        (
            "panel",
            8443,
            AccessProtocol::Web,
            Some("https://srv-desk.example.com:8443"),
        ),
    ];
    for (access, port, protocol, origin) in cases {
        let step = desk(&logins, access, port);
        let LoginStep::Confirm { summary, .. } = &step else {
            panic!("{access}:{port}: expected a confirmation, got {step:?}");
        };
        assert_eq!(summary.protocol, protocol, "{access}");
        assert_eq!(summary.origin.as_deref(), origin, "{access}:{port}");
        assert_eq!(summary.method, "password");
        assert_eq!(summary.account.text, "ops");
    }
    // An SSH binding names its protocol and no origin: srv-pw names the
    // same slot with `method: password`.
    host_key(&logins, 2, "192.0.2.16");
    let step = logins.connect(PW.to_owned(), "ssh".to_owned(), 2, target("192.0.2.16"));
    let LoginStep::Confirm { summary, .. } = &step else {
        panic!("expected a confirmation, got {step:?}");
    };
    assert_eq!(summary.protocol, AccessProtocol::Ssh);
    assert_eq!(summary.origin, None);
}

// --- A reload of the workspace while a step or an attempt waits

/// A copy of the fixture that a test may change, and how to open it.
struct Copy {
    _dir: tempfile::TempDir,
    root: PathBuf,
}

impl Copy {
    fn new() -> Copy {
        let dir = tempfile::tempdir().expect("tempdir");
        let root = dir.path().join("logins");
        copy_tree(&fixture(), &root);
        Copy { _dir: dir, root }
    }

    fn open(&self) -> Arc<OpenWorkspace> {
        open_workspace(self.root.to_string_lossy().into_owned(), default_limits()).expect("open")
    }

    /// Replaces `from` with `to` in the resource file `file`.
    fn edit(&self, file: &str, from: &str, to: &str) {
        let path = self.root.join(file);
        let text = std::fs::read_to_string(&path).expect("read");
        assert!(text.contains(from), "{file} has no {from:?}");
        std::fs::write(&path, text.replace(from, to)).expect("write");
    }

    /// Logins on the copy, with Vaultwarden unlocked and slot `admin`
    /// mapped to `ops`'s password, through the helper in `helper`.
    fn logins(&self, helper: &std::path::Path) -> Arc<Logins> {
        let logins = unlocked_vaultwarden_in(helper, self.open());
        map_slot(&logins, "admin");
        logins
    }
}

/// The shell's fill, keeping what it got.
#[derive(Default)]
struct Page(Mutex<Vec<Vec<u8>>>);

impl leyline_ffi::logins::WebFillSink for Page {
    fn fill(&self, password: Vec<u8>) -> bool {
        self.0.lock().expect("lock").push(password);
        true
    }
}

const TYPED: &[u8] = b"typed-synthetic-not-a-secret";

fn ready(step: LoginStep) -> u64 {
    match step {
        LoginStep::Ready { token, attempt } => {
            assert!(attempt.delivers_password, "{attempt:?}");
            token
        }
        other => panic!("expected a ready attempt, got {other:?}"),
    }
}

/// Follows a person's confirmation to the ready attempt.
fn ready_after(logins: &Logins, call: &dyn Fn() -> LoginStep) -> u64 {
    let seen = follow(logins, call);
    ready(seen.last().expect("a step").clone())
}

/// What an RDP session got through its pipe.
fn rdp_hand(logins: &Logins, token: u64) -> Result<Vec<u8>, HandFailure> {
    rdp_hand_in(logins, token, 0)
}

/// What an RDP session got through its pipe in session attempt `attempt`.
fn rdp_hand_in(logins: &Logins, token: u64, attempt: u32) -> Result<Vec<u8>, HandFailure> {
    use std::io::Read;
    use std::os::fd::AsRawFd;
    let (mut reader, writer) = std::io::pipe().expect("pipe");
    let result = logins.hand_rdp_password(token, writer.as_raw_fd(), DESK_KEY.to_owned(), attempt);
    drop(writer);
    let mut got = Vec::new();
    reader.read_to_end(&mut got).expect("read");
    result.map(|()| got)
}

fn desk_check(port: u16) -> TargetCheck {
    TargetCheck {
        address: DESK_HOST.to_owned(),
        port,
        agent_keys: Vec::new(),
    }
}

/// Ready attempts on `logins`, one of each kind: SSH from the vault and
/// typed, web typed (a Fill Here the person deferred), RDP typed and from
/// the vault.
struct ChosenAttempts {
    ssh_vault: u64,
    ssh_typed: u64,
    web_typed: u64,
    rdp_typed: u64,
    rdp_vault: u64,
}

fn choose_each_kind(logins: &Logins) -> ChosenAttempts {
    // SSH, the slot's password from the vault, and a typed one.
    host_key(logins, 1, "192.0.2.16");
    let ssh_vault = ready_after(logins, &|| {
        logins.connect(PW.to_owned(), "ssh".to_owned(), 1, target("192.0.2.16"))
    });
    host_key(logins, 2, "192.0.2.16");
    let ssh_typed = ready(logins.manual_login(
        PW.to_owned(),
        "ssh".to_owned(),
        2,
        target("192.0.2.16"),
        "ops".to_owned(),
        TYPED.to_vec(),
    ));
    // Web and RDP, typed, and RDP from the vault.
    logins.tls_identity_confirmed(3, DESK_HOST.to_owned(), 443, DESK_KEY.to_owned());
    let web_typed = ready(logins.manual_login(
        DESK.to_owned(),
        "panel".to_owned(),
        3,
        desk_check(443),
        "ops".to_owned(),
        TYPED.to_vec(),
    ));
    logins.tls_identity_confirmed(4, DESK_HOST.to_owned(), 3389, DESK_KEY.to_owned());
    let rdp_typed = ready(logins.manual_login(
        DESK.to_owned(),
        "desktop".to_owned(),
        4,
        desk_check(3389),
        "ops".to_owned(),
        TYPED.to_vec(),
    ));
    logins.tls_identity_confirmed(5, DESK_HOST.to_owned(), 3389, DESK_KEY.to_owned());
    let rdp_vault = ready_after(logins, &|| {
        logins.connect(DESK.to_owned(), "desktop".to_owned(), 5, desk_check(3389))
    });
    ChosenAttempts {
        ssh_vault,
        ssh_typed,
        web_typed,
        rdp_typed,
        rdp_vault,
    }
}

/// Writes in the app that change nothing a login reads: a note, and a fact
/// in srv-pw's file, which moves the lines of its entry.
fn unrelated_writes(copy: &Copy) {
    let notes = copy.root.join("spaces/lab/notes");
    std::fs::create_dir_all(&notes).expect("mkdir");
    std::fs::write(notes.join("maintenance.md"), "# Maintenance\n\nCleaned.\n").expect("write");
    copy.edit(PW, "access:\n", "facts:\n  rack-unit: 4\naccess:\n");
}

#[test]
fn an_attempt_chosen_before_a_reload_that_changes_a_value_sends_nothing() {
    // Logins::reload: an attempt of an earlier generation sends nothing,
    // whether its password comes from a vault or was typed, for SSH, web
    // and RDP alike. The change is on another resource: any change to a
    // value that the choice of logins reads starts a new generation.
    let copy = Copy::new();
    let helper = tempfile::tempdir().expect("tempdir");
    let logins = copy.logins(helper.path());
    let ChosenAttempts {
        ssh_vault,
        ssh_typed,
        web_typed,
        rdp_typed,
        rdp_vault,
    } = choose_each_kind(&logins);

    copy.edit(EMERG, "address: 192.0.2.21", "address: 192.0.2.22");
    logins.reload(copy.open()).expect("reload");

    assert_eq!(logins.hand_password(ssh_vault), Err(HandFailure::Stale));
    assert_eq!(logins.hand_password(ssh_typed), Err(HandFailure::Stale));
    let page = Arc::new(Page::default());
    assert_eq!(
        logins.fill_web(web_typed, page.clone()),
        Err(HandFailure::Stale)
    );
    assert!(
        page.0.lock().expect("lock").is_empty(),
        "the page got nothing"
    );
    assert_eq!(rdp_hand(&logins, rdp_typed), Err(HandFailure::Stale));
    assert_eq!(rdp_hand(&logins, rdp_vault), Err(HandFailure::Stale));

    // Chosen again after the reload, the same logins go: the bindings
    // stayed, and the typed password is still kept for its connection.
    let again = ready(logins.connect(PW.to_owned(), "ssh".to_owned(), 1, target("192.0.2.16")));
    assert!(logins.hand_password(again).is_ok());
    let again = ready(logins.connect(DESK.to_owned(), "desktop".to_owned(), 5, desk_check(3389)));
    assert!(rdp_hand(&logins, again).is_ok_and(|got| !got.is_empty()));
}

#[test]
fn an_attempt_chosen_before_an_unchanged_reload_goes_on() {
    // Issue #79: a write in the app reads the workspace again. When no
    // value a login reads changed, the generation stays and each attempt
    // chosen before sends its password, once.
    let copy = Copy::new();
    let helper = tempfile::tempdir().expect("tempdir");
    let logins = copy.logins(helper.path());
    let ChosenAttempts {
        ssh_vault,
        ssh_typed,
        web_typed,
        rdp_typed,
        rdp_vault,
    } = choose_each_kind(&logins);

    unrelated_writes(&copy);
    logins.reload(copy.open()).expect("reload");

    assert!(logins.hand_password(ssh_vault).is_ok());
    assert!(logins.hand_password(ssh_typed).is_ok());
    let page = Arc::new(Page::default());
    assert_eq!(logins.fill_web(web_typed, page.clone()), Ok(()));
    assert_eq!(*page.0.lock().expect("lock"), vec![TYPED.to_vec()]);
    assert_eq!(rdp_hand(&logins, rdp_typed), Ok(TYPED.to_vec()));
    assert!(rdp_hand(&logins, rdp_vault).is_ok_and(|got| !got.is_empty()));
}

/// A reconnection after a reload that changed nothing goes on; after one
/// that changed a value it gets nothing, and says why: `Stale`, as a first
/// delivery does, not `Unavailable` (the password is still kept for its
/// connection).
#[test]
fn a_reconnection_goes_on_after_an_unchanged_reload_only() {
    let copy = Copy::new();
    let helper = tempfile::tempdir().expect("tempdir");
    let logins = copy.logins(helper.path());
    logins.tls_identity_confirmed(4, DESK_HOST.to_owned(), 3389, DESK_KEY.to_owned());
    let typed = ready(logins.manual_login(
        DESK.to_owned(),
        "desktop".to_owned(),
        4,
        desk_check(3389),
        "ops".to_owned(),
        TYPED.to_vec(),
    ));
    assert_eq!(rdp_hand_in(&logins, typed, 0), Ok(TYPED.to_vec()));
    // Unchanged (issue #79): the reconnection gets the password again.
    unrelated_writes(&copy);
    logins.reload(copy.open()).expect("reload");
    assert_eq!(rdp_hand_in(&logins, typed, 1), Ok(TYPED.to_vec()));
    // A value changed: the next reconnection gets nothing.
    copy.edit(EMERG, "address: 192.0.2.21", "address: 192.0.2.22");
    logins.reload(copy.open()).expect("reload");
    assert_eq!(rdp_hand_in(&logins, typed, 2), Err(HandFailure::Stale));
}

#[test]
fn a_reload_that_changes_the_host_or_the_slot_asks_again() {
    let copy = Copy::new();
    let helper = tempfile::tempdir().expect("tempdir");
    let logins = copy.logins(helper.path());
    host_key(&logins, 1, "192.0.2.16");
    ready_after(&logins, &|| {
        logins.connect(PW.to_owned(), "ssh".to_owned(), 1, target("192.0.2.16"))
    });

    // The entry's host changed: the shell connects to the new address,
    // and the binding of the old one does not cover it.
    copy.edit(PW, "address: 192.0.2.16", "address: 192.0.2.17");
    logins.reload(copy.open()).expect("reload");
    host_key(&logins, 2, "192.0.2.17");
    let step = logins.connect(PW.to_owned(), "ssh".to_owned(), 2, target("192.0.2.17"));
    let LoginStep::Confirm { summary, .. } = &step else {
        panic!("expected a confirmation, got {step:?}");
    };
    assert_eq!(summary.address, "192.0.2.17");

    // The entry names another slot, mapped to the same vault entry: the
    // binding names its slot, so the person is asked again.
    copy.edit(PW, "slot: admin", "slot: oncall");
    logins.reload(copy.open()).expect("reload");
    let step = logins.connect(PW.to_owned(), "ssh".to_owned(), 2, target("192.0.2.17"));
    assert!(
        matches!(&step, LoginStep::Picker { reason, slot, .. }
            if reason == "slot-not-mapped" && slot.as_deref() == Some("oncall")),
        "{step:?}"
    );
    map_slot(&logins, "oncall");
    let step = logins.connect(PW.to_owned(), "ssh".to_owned(), 2, target("192.0.2.17"));
    assert!(matches!(step, LoginStep::Confirm { .. }), "{step:?}");
}

#[test]
fn a_binding_confirmed_after_a_reload_covers_only_what_the_person_saw() {
    // The confirmation screen was open while the workspace was read again.
    // The click saves the binding that the screen showed; if the entry
    // changed, the next step asks again instead of using it.
    let copy = Copy::new();
    let helper = tempfile::tempdir().expect("tempdir");
    let logins = copy.logins(helper.path());
    host_key(&logins, 1, "192.0.2.16");
    let LoginStep::Confirm { token, .. } =
        logins.connect(PW.to_owned(), "ssh".to_owned(), 1, target("192.0.2.16"))
    else {
        panic!("expected a confirmation");
    };
    // Unchanged: the click counts, and the login is ready.
    logins.reload(copy.open()).expect("reload");
    logins.confirm_binding(token).expect("confirmed");
    ready(logins.connect(PW.to_owned(), "ssh".to_owned(), 1, target("192.0.2.16")));

    // Changed while the screen was open: srv-pw now names another slot.
    host_key(&logins, 2, "192.0.2.17");
    let LoginStep::Confirm { token, .. } =
        logins.connect(PW.to_owned(), "ssh".to_owned(), 2, target("192.0.2.17"))
    else {
        panic!("expected a confirmation");
    };
    map_slot(&logins, "oncall");
    copy.edit(PW, "slot: admin", "slot: oncall");
    logins.reload(copy.open()).expect("reload");
    logins.confirm_binding(token).expect("confirmed");
    let step = logins.connect(PW.to_owned(), "ssh".to_owned(), 2, target("192.0.2.17"));
    assert!(matches!(step, LoginStep::Confirm { .. }), "{step:?}");
}

#[test]
fn an_emergency_confirmation_after_a_reload_follows_the_new_load() {
    let copy = Copy::new();
    let helper = tempfile::tempdir().expect("tempdir");
    let logins = copy.logins(helper.path());
    host_key(&logins, 1, "192.0.2.21");
    let LoginStep::ConfirmEmergency { token, .. } = choose_root(&logins, EMERG, 1, "192.0.2.21")
    else {
        panic!("expected the emergency screen");
    };
    // Unchanged: the same click confirms the connection and its binding.
    logins.reload(copy.open()).expect("reload");
    let step = logins.confirm_emergency_connection(token).expect("token");
    let LoginStep::Ready { attempt, .. } = &step else {
        panic!("expected a ready attempt, got {step:?}");
    };
    assert!(attempt.emergency);

    // The resource is gone while the screen is open: the step after the
    // click is chosen from the new load, and nothing is ready.
    host_key(&logins, 2, "192.0.2.21");
    let LoginStep::ConfirmEmergency { token, .. } = choose_root(&logins, EMERG, 2, "192.0.2.21")
    else {
        panic!("expected the emergency screen");
    };
    std::fs::remove_file(copy.root.join(EMERG)).expect("remove");
    logins.reload(copy.open()).expect("reload");
    let step = logins.confirm_emergency_connection(token).expect("token");
    assert_eq!(refused_code(&step), "no-such-access");
}
