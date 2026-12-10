//! RDP logins through the FFI: a password goes only to a server whose TLS
//! key the shell confirmed for the connection, only through
//! `hand_rdp_password` into the session's pipe, once for each session
//! attempt that matched that key; a reconnection reads the vault again, or
//! gets a copy of the password typed for the session until the connection
//! ends, Leyline locks or the key changes. The shell never gets the value
//! back.

use std::collections::BTreeMap;
use std::io::Read;
use std::os::fd::AsRawFd;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use leyline_ffi::logins::{
    HandFailure, HelperPaths, KeychainError, KeychainStore, LoginResult, LoginStep, Logins,
    TargetCheck, VaultMappingValue, open_logins,
};
use leyline_ffi::ssh::RdpTargetOutcome;
use leyline_ffi::{default_limits, open_workspace};

mod support;

const FILE: &str = "spaces/lab/resources/srv-web.yml";
const HOST: &str = "192.0.2.23";
const KEY: &str = "sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
const OTHER: &str = "sha256/BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=";
const TYPED: &[u8] = b"typed-synthetic-not-a-secret";
const VAULT_VALUE: &[u8] = b"vault-synthetic-not-a-secret";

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

fn fixture() -> String {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../leyline-core/tests/fixtures/logins")
        .to_string_lossy()
        .into_owned()
}

fn logins(helper: String, bw_data: String) -> Arc<Logins> {
    let workspace = open_workspace(fixture(), default_limits()).expect("open");
    let paths = HelperPaths {
        vault_helper: helper,
        bw_program: Some("/synthetic/bw".to_owned()),
        bw_data,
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

fn plain() -> Arc<Logins> {
    logins(
        "/synthetic/no-such-helper".to_owned(),
        "/synthetic/bw".to_owned(),
    )
}

fn server() -> TargetCheck {
    TargetCheck {
        address: HOST.to_owned(),
        port: 3389,
        agent_keys: Vec::new(),
    }
}

fn typed(logins: &Logins, connection: u64) -> LoginStep {
    logins.manual_login(
        FILE.to_owned(),
        "desktop".to_owned(),
        connection,
        server(),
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

/// Hands the password into a new pipe and returns what the session would
/// read from it.
fn hand(logins: &Logins, token: u64, key: &str, attempt: u32) -> Result<Vec<u8>, HandFailure> {
    let (mut reader, writer) = std::io::pipe().expect("pipe");
    let result = logins.hand_rdp_password(token, writer.as_raw_fd(), key.to_owned(), attempt);
    drop(writer);
    let mut got = Vec::new();
    reader.read_to_end(&mut got).expect("read");
    result.map(|()| got)
}

#[test]
fn the_target_has_the_address_rules_and_the_expected_keys() {
    let workspace = open_workspace(fixture(), default_limits()).expect("open");
    match workspace.rdp_target(FILE.to_owned(), "desktop".to_owned()) {
        RdpTargetOutcome::Ready { target } => {
            assert_eq!(target.host, HOST);
            assert_eq!(target.port, 3389);
            assert_eq!(target.expected_keys, Vec::<String>::new());
            assert_eq!(target.access_id, "desktop");
        }
        other @ RdpTargetOutcome::Refused { .. } => panic!("expected a target, got {other:?}"),
    }
    assert!(matches!(
        workspace.rdp_target(FILE.to_owned(), "portal".to_owned()),
        RdpTargetOutcome::Refused { .. }
    ));
}

#[test]
fn no_rdp_password_without_a_confirmed_tls_key() {
    let logins = plain();
    let refused = LoginStep::Refused {
        reason: "rdp-identity-not-confirmed".to_owned(),
    };
    assert_eq!(typed(&logins, 1), refused);
    // An SSH host key is not the server's TLS key.
    logins.host_key_confirmed(1, HOST.to_owned(), 3389, "SHA256:host".to_owned());
    assert_eq!(typed(&logins, 1), refused);
    // A key confirmed for another port or connection does not count.
    logins.tls_identity_confirmed(2, HOST.to_owned(), 3390, KEY.to_owned());
    assert_eq!(typed(&logins, 2), refused);
}

#[test]
fn a_typed_password_carries_over_to_each_matched_reconnection() {
    // Decided on 2026-12-09: as the Windows client does, the person types
    // the password once and each reconnection of the session uses it.
    let logins = plain();
    logins.tls_identity_confirmed(1, HOST.to_owned(), 3389, KEY.to_owned());
    let token = ready_token(&typed(&logins, 1));
    // Never to the askpass helper or into a page.
    assert_eq!(logins.hand_password(token), Err(HandFailure::UnknownToken));
    // The session matched the key the attempt was chosen for.
    assert_eq!(hand(&logins, token, KEY, 0), Ok(TYPED.to_vec()));
    // The same session attempt never gets it twice.
    assert_eq!(hand(&logins, token, KEY, 0), Err(HandFailure::NotMatched));
    // Each reconnection that matched gets it once, with no new prompt.
    assert_eq!(hand(&logins, token, KEY, 1), Ok(TYPED.to_vec()));
    assert_eq!(hand(&logins, token, KEY, 1), Err(HandFailure::NotMatched));
    assert_eq!(hand(&logins, token, KEY, 3), Ok(TYPED.to_vec()));
    assert_eq!(hand(&logins, token, KEY, 2), Err(HandFailure::NotMatched));
    let record = logins
        .finish_attempt(token, LoginResult::Accepted)
        .expect("recorded");
    assert!(!record.stopped && !record.nothing_sent);
    assert_eq!(hand(&logins, token, KEY, 4), Err(HandFailure::UnknownToken));
}

/// A typed attempt on connection 1 whose first delivery went, for the
/// tests of what stops the carried password.
fn carried() -> (Arc<Logins>, u64) {
    let logins = plain();
    logins.tls_identity_confirmed(1, HOST.to_owned(), 3389, KEY.to_owned());
    let token = ready_token(&typed(&logins, 1));
    assert_eq!(hand(&logins, token, KEY, 0), Ok(TYPED.to_vec()));
    (logins, token)
}

#[test]
fn another_key_in_a_reconnection_clears_the_typed_password() {
    let (logins, token) = carried();
    assert_eq!(hand(&logins, token, OTHER, 1), Err(HandFailure::NotMatched));
    // A later attempt that matched the confirmed key gets nothing either.
    assert_eq!(hand(&logins, token, KEY, 2), Err(HandFailure::Unavailable));
    // The attempt can still be finished: the password went once.
    let record = logins
        .finish_attempt(token, LoginResult::Unknown)
        .expect("recorded");
    assert!(record.stopped && !record.nothing_sent);
}

#[test]
fn disconnect_lock_and_cancel_stop_the_typed_password() {
    let (logins, token) = carried();
    logins.disconnect(1);
    assert_eq!(hand(&logins, token, KEY, 1), Err(HandFailure::Unavailable));

    let (logins, token) = carried();
    logins.lock_all(leyline_ffi::logins::LockEvent::ScreenLocked);
    assert_eq!(hand(&logins, token, KEY, 1), Err(HandFailure::Unavailable));
    // The attempt stays, to be finished.
    logins
        .finish_attempt(token, LoginResult::Accepted)
        .expect("recorded");

    let (logins, token) = carried();
    logins.cancel_attempt(token);
    assert_eq!(hand(&logins, token, KEY, 1), Err(HandFailure::UnknownToken));
}

#[test]
fn another_key_gets_nothing_and_drops_the_attempt() {
    let logins = plain();
    logins.tls_identity_confirmed(1, HOST.to_owned(), 3389, KEY.to_owned());
    let token = ready_token(&typed(&logins, 1));
    assert_eq!(hand(&logins, token, OTHER, 0), Err(HandFailure::NotMatched));
    assert_eq!(hand(&logins, token, KEY, 0), Err(HandFailure::UnknownToken));
}

#[test]
fn a_descriptor_that_is_not_a_pipe_gets_nothing() {
    let logins = plain();
    logins.tls_identity_confirmed(1, HOST.to_owned(), 3389, KEY.to_owned());
    let token = ready_token(&typed(&logins, 1));
    let dir = tempfile::tempdir().expect("tempdir");
    let path = dir.path().join("not-a-pipe");
    let file = std::fs::File::create(&path).expect("file");
    assert_eq!(
        logins.hand_rdp_password(token, file.as_raw_fd(), KEY.to_owned(), 0),
        Err(HandFailure::Pipe)
    );
    assert_eq!(std::fs::read(&path).expect("read"), Vec::<u8>::new());
}

#[test]
fn a_socket_gets_nothing() {
    let logins = plain();
    logins.tls_identity_confirmed(1, HOST.to_owned(), 3389, KEY.to_owned());
    let token = ready_token(&typed(&logins, 1));
    let (ours, mut theirs) = std::os::unix::net::UnixStream::pair().expect("pair");
    assert_eq!(
        logins.hand_rdp_password(token, ours.as_raw_fd(), KEY.to_owned(), 0),
        Err(HandFailure::Pipe)
    );
    drop(ours);
    let mut got = Vec::new();
    theirs.read_to_end(&mut got).expect("read");
    assert_eq!(got, Vec::<u8>::new());
}

/// A named FIFO is a pipe that any process of the user can open by its
/// name and read, so it never gets the password.
#[test]
fn a_named_fifo_gets_nothing() {
    use std::io::Write;
    let logins = plain();
    logins.tls_identity_confirmed(1, HOST.to_owned(), 3389, KEY.to_owned());
    let token = ready_token(&typed(&logins, 1));
    let dir = tempfile::tempdir().expect("tempdir");
    let path = dir.path().join("fifo");
    let made = std::process::Command::new("mkfifo")
        .arg(&path)
        .status()
        .expect("mkfifo");
    assert!(made.success());
    // Read and write: opening it so never waits for the other end.
    let mut fifo = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(&path)
        .expect("open");
    assert_eq!(
        logins.hand_rdp_password(token, fifo.as_raw_fd(), KEY.to_owned(), 0),
        Err(HandFailure::Pipe)
    );
    // One byte of our own: a read gives everything the FIFO holds, so
    // anything written before it would come back too.
    fifo.write_all(b"!").expect("write");
    let mut got = [0u8; 256];
    let n = fifo.read(&mut got).expect("read");
    assert_eq!(&got[..n], b"!");
}

/// Logins with the synthetic Vaultwarden vault mapped and unlocked, and the
/// token of a ready attempt from it for the confirmed key.
fn vault_attempt(dir: &std::path::Path) -> (Arc<Logins>, u64) {
    let helper = support::fake_vault_helper(dir);
    let logins = logins(helper, dir.join("bw").to_string_lossy().into_owned());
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
    logins.tls_identity_confirmed(1, HOST.to_owned(), 3389, KEY.to_owned());
    let mut step = logins.connect(FILE.to_owned(), "desktop".to_owned(), 1, server());
    if let LoginStep::Confirm { token, summary } = step {
        assert!(!summary.unverified_target, "the binding names the key");
        logins.confirm_binding(token).expect("confirm");
        step = logins.connect(FILE.to_owned(), "desktop".to_owned(), 1, server());
    }
    let token = ready_token(&step);
    (logins, token)
}

/// `hand`, which must answer within a second: it runs on the session's
/// password queue, and nobody is there to answer a question.
fn hand_quickly(logins: &Logins, token: u64, attempt: u32) -> Result<Vec<u8>, HandFailure> {
    let started = std::time::Instant::now();
    let result = hand(logins, token, KEY, attempt);
    assert!(
        started.elapsed() < std::time::Duration::from_secs(1),
        "the hand waited {:?}",
        started.elapsed()
    );
    result
}

#[test]
fn a_reconnection_reads_the_vault_again_once_per_matched_attempt() {
    let dir = tempfile::tempdir().expect("tempdir");
    let (logins, token) = vault_attempt(dir.path());
    let reads = || {
        support::requests(dir.path())
            .iter()
            .filter(|r| r.contains("\"read\""))
            .count()
    };
    assert_eq!(reads(), 0, "nothing is read before the session matched");
    assert_eq!(hand(&logins, token, KEY, 0), Ok(VAULT_VALUE.to_vec()));
    assert_eq!(hand(&logins, token, KEY, 1), Ok(VAULT_VALUE.to_vec()));
    assert_eq!(hand(&logins, token, KEY, 1), Err(HandFailure::NotMatched));
    assert_eq!(hand(&logins, token, OTHER, 2), Err(HandFailure::NotMatched));
    assert_eq!(reads(), 2);
    // After a lock, a reconnection gets nothing at once, with no question
    // to a person, and the attempt can still be finished.
    logins.lock_all(leyline_ffi::logins::LockEvent::Person);
    assert_eq!(hand_quickly(&logins, token, 2), Err(HandFailure::Locked));
    assert_eq!(reads(), 2);
    let record = logins
        .finish_attempt(token, LoginResult::Accepted)
        .expect("recorded");
    assert!(!record.stopped && !record.nothing_sent);
}

#[test]
fn a_vault_locked_before_the_first_hand_fails_at_once_and_reads_nothing() {
    let dir = tempfile::tempdir().expect("tempdir");
    let (logins, token) = vault_attempt(dir.path());
    // The vault locks while the session reaches the server.
    logins.lock_all(leyline_ffi::logins::LockEvent::Person);
    assert_eq!(hand_quickly(&logins, token, 0), Err(HandFailure::Locked));
    let reads = support::requests(dir.path())
        .iter()
        .filter(|r| r.contains("\"read\""))
        .count();
    assert_eq!(reads, 0);
}
