//! Vaults behind their helpers: unlocking, metadata, one read through a
//! permit, locking and the automatic lock. A thread plays the helper on the
//! other end of a socket pair; the real helper is tested in
//! `leyline-vault-helper`.

use std::collections::BTreeSet;
use std::os::unix::net::UnixStream;
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, Instant};

use leyline_core::model::{Id, SecretRef};
use leyline_core::{
    AutoLockIdle, BwPaths, IdleOutOfRange, KdbxDatabase, RefState, UnlockError, Vault, VaultError,
    VaultHelpers, VaultId, VaultItem, VaultStatus, VaultView, VaultwardenAccount,
};
use leyline_helpers::HelperChannel;
use leyline_sealed::{Delivery, PermitIssuer, Sealed, TargetId, TargetSink};
use leyline_vault_protocol::{
    Frame, ItemState, Op, Outcome, Request, Response, Summary, ValueFrameSink, read_frame,
    read_message, write_message,
};

const CHANNEL: TargetId = TargetId::from_digest([0x66; 32]);
const ENTRY: &str = "aaaaaaaa-0007-4000-8000-000000000001";

fn item() -> VaultItem {
    VaultItem::new(SecretRef::Keepass {
        database: "own".to_owned(),
        entry: Id(ENTRY.to_owned()),
        field: None,
    })
    .expect("item")
}

/// What the fake helper saw.
#[derive(Debug, Default)]
struct Seen {
    ops: Vec<Op>,
    passwords: usize,
    ended: bool,
}

/// A KDBX helper that accepts `password`, answers state, read and search
/// from one entry, and reports what it saw when its input ends.
fn fake_kdbx(
    password: &'static [u8],
    value: &'static [u8],
) -> (HelperChannel, mpsc::Receiver<Seen>) {
    // Two one-way streams, like a helper's standard input and output, so
    // closing the channel ends the helper's input.
    let (to_helper, mut from_app) = UnixStream::pair().expect("pair");
    let (from_helper, mut theirs) = UnixStream::pair().expect("pair");
    let (report, seen_rx) = mpsc::channel();
    thread::spawn(move || {
        let mut seen = Seen::default();
        let mut issuer = PermitIssuer::new();
        while let Ok(request) = read_message::<Request>(&mut from_app) {
            seen.ops.push(request.op.clone());
            let reference = request.op.reference().cloned();
            let outcome = match &request.op {
                Op::KdbxOpen { .. } => {
                    let Ok(Frame::Value(got)) = read_frame(&mut from_app) else {
                        break;
                    };
                    seen.passwords += 1;
                    // Compare through a delivery, as everything else does.
                    let mut check = Check(CHANNEL, password, false);
                    let receipt = Delivery::seal(issuer.issue(CHANNEL), got).deliver(&mut check);
                    let _ = issuer.settle(receipt);
                    if check.2 {
                        Outcome::Done
                    } else {
                        Outcome::Error {
                            code: "WrongKeyOrDamaged".to_owned(),
                        }
                    }
                }
                Op::State { .. } => Outcome::State {
                    state: ItemState::Ok {
                        user: Some("ops".to_owned()),
                    },
                },
                Op::Search { .. } => Outcome::Items {
                    items: vec![Summary {
                        id: ENTRY.to_owned(),
                        title: "router".to_owned(),
                        user: Some("ops".to_owned()),
                        urls: Vec::new(),
                        deleted: false,
                        secret_fields: vec!["Password".to_owned()],
                    }],
                },
                Op::Read { .. } => Outcome::Value,
                _ => Outcome::Error {
                    code: "protocol".to_owned(),
                },
            };
            let is_value = outcome == Outcome::Value;
            write_message(
                &mut theirs,
                &Response {
                    id: request.id,
                    reference,
                    outcome,
                },
            )
            .expect("answer");
            if is_value {
                let receipt =
                    Delivery::seal(issuer.issue(CHANNEL), Sealed::from_vec(value.to_vec()))
                        .deliver(&mut ValueFrameSink::new(CHANNEL, &mut theirs));
                let _ = issuer.settle(receipt);
            }
        }
        seen.ended = true;
        let _ = report.send(seen);
    });
    (
        HelperChannel::over(from_helper, to_helper, CHANNEL, Duration::from_secs(5)),
        seen_rx,
    )
}

struct Check(TargetId, &'static [u8], bool);

impl TargetSink for Check {
    fn target(&self) -> TargetId {
        self.0
    }

    fn accept(&mut self, value: &[u8]) -> std::io::Result<()> {
        self.2 = value == self.1;
        Ok(())
    }
}

struct Keep(TargetId, Vec<u8>);

impl TargetSink for Keep {
    fn target(&self) -> TargetId {
        self.0
    }

    fn accept(&mut self, value: &[u8]) -> std::io::Result<()> {
        self.1 = value.to_vec();
        Ok(())
    }
}

fn database() -> KdbxDatabase {
    KdbxDatabase {
        path: "/synthetic/own.kdbx".to_owned(),
        key_file: None,
    }
}

fn helpers() -> VaultHelpers {
    VaultHelpers::new(
        BTreeSet::from([VaultId::Kdbx("own".to_owned())]),
        AutoLockIdle::default(),
    )
}

fn password(issuer: &mut PermitIssuer, bytes: &[u8]) -> Delivery {
    Delivery::seal(issuer.issue(CHANNEL), Sealed::from_vec(bytes.to_vec()))
}

fn own() -> VaultId {
    VaultId::Kdbx("own".to_owned())
}

#[test]
fn unlock_keeps_the_helper_not_the_password() {
    let mut issuer = PermitIssuer::new();
    let vaults = helpers();
    assert_eq!(vaults.state(&item()), RefState::Locked);
    let (channel, seen) = fake_kdbx(b"synthetic-master", b"synthetic-value");
    let now = Instant::now();
    vaults
        .unlock_kdbx(
            "own",
            &database(),
            channel,
            password(&mut issuer, b"synthetic-master"),
            vaults.unlock_start(now),
        )
        .expect("unlock");
    assert_eq!(vaults.status(&own()), VaultStatus::Unlocked);
    // Metadata from the open helper, as often as needed, with no password.
    for _ in 0..3 {
        assert_eq!(
            vaults.state(&item()),
            RefState::Ok {
                user: Some("ops".to_owned())
            }
        );
    }
    let found = vaults.search(&own(), "router", 10).expect("search");
    assert_eq!(found[0].id, ENTRY);
    // A value only through a permit, into a sink for its target.
    let mut vaults = vaults;
    let target = TargetId::from_digest([0x77; 32]);
    let mut reader = PermitIssuer::new();
    let delivery = vaults.read(reader.issue(target), &item()).expect("read");
    let mut sink = Keep(target, Vec::new());
    let receipt = delivery.deliver(&mut sink);
    reader.settle(receipt).expect("settled");
    assert_eq!(sink.1, b"synthetic-value");
    // Locking ends the helper.
    vaults.lock_all();
    assert_eq!(vaults.status(&own()), VaultStatus::Locked);
    assert_eq!(vaults.state(&item()), RefState::Locked);
    let seen = seen
        .recv_timeout(Duration::from_secs(5))
        .expect("helper ended");
    assert!(seen.ended);
    assert_eq!(seen.passwords, 1, "the password went to the helper once");
}

#[test]
fn a_wrong_password_unlocks_nothing() {
    let mut issuer = PermitIssuer::new();
    let vaults = helpers();
    let (channel, seen) = fake_kdbx(b"synthetic-master", b"x");
    let result = vaults.unlock_kdbx(
        "own",
        &database(),
        channel,
        password(&mut issuer, b"wrong"),
        vaults.unlock_start(Instant::now()),
    );
    assert_eq!(result, Err(UnlockError::WrongPassword));
    assert_eq!(vaults.status(&own()), VaultStatus::Locked);
    assert!(
        seen.recv_timeout(Duration::from_secs(5))
            .expect("ended")
            .ended
    );
}

#[test]
fn vaults_lock_after_the_idle_time_without_a_read() {
    let mut issuer = PermitIssuer::new();
    let vaults = helpers();
    let (channel, seen) = fake_kdbx(b"m", b"v");
    let start = Instant::now();
    vaults
        .unlock_kdbx(
            "own",
            &database(),
            channel,
            password(&mut issuer, b"m"),
            vaults.unlock_start(start),
        )
        .expect("unlock");
    assert!(!vaults.expire(start + Duration::from_mins(14)));
    assert_eq!(vaults.status(&own()), VaultStatus::Unlocked);
    assert!(vaults.expire(start + Duration::from_mins(15)));
    assert_eq!(vaults.status(&own()), VaultStatus::Locked);
    assert!(
        seen.recv_timeout(Duration::from_secs(5))
            .expect("ended")
            .ended
    );
}

#[test]
fn an_unknown_vault_is_not_mapped_and_a_locked_one_cannot_be_read() {
    let mut vaults = VaultHelpers::new(BTreeSet::new(), AutoLockIdle::default());
    assert_eq!(vaults.state(&item()), RefState::NotMapped);
    let mut issuer = PermitIssuer::new();
    let read = vaults.read(issuer.issue(TargetId::from_digest([1; 32])), &item());
    assert_eq!(read.err(), Some(VaultError::Locked));
}

#[test]
fn a_vault_whose_mapping_went_is_not_mapped() {
    // A person removed or changed the mapping in the settings: the caller
    // locks the vault and gives the new set of mapped vaults.
    let vaults = helpers();
    assert_eq!(vaults.state(&item()), RefState::Locked);
    vaults.set_known(BTreeSet::new());
    assert_eq!(vaults.state(&item()), RefState::NotMapped);
    vaults.set_known(BTreeSet::from([own()]));
    assert_eq!(vaults.state(&item()), RefState::Locked);
}

#[test]
fn a_broken_helper_locks_its_vault() {
    let mut issuer = PermitIssuer::new();
    let vaults = helpers();
    // A helper that accepts the password, then answers with another id.
    let (ours, mut theirs) = UnixStream::pair().expect("pair");
    thread::spawn(move || {
        let request: Request = read_message(&mut theirs).expect("open");
        let _ = read_frame(&mut theirs);
        write_message(
            &mut theirs,
            &Response {
                id: request.id,
                reference: None,
                outcome: Outcome::Done,
            },
        )
        .expect("done");
        let request: Request = read_message(&mut theirs).expect("state");
        write_message(
            &mut theirs,
            &Response {
                id: request.id + 9,
                reference: request.op.reference().cloned(),
                outcome: Outcome::Done,
            },
        )
        .expect("wrong id");
        let _ = read_message::<Request>(&mut theirs);
    });
    let reader = ours.try_clone().expect("clone");
    let channel = HelperChannel::over(reader, ours, CHANNEL, Duration::from_secs(5));
    vaults
        .unlock_kdbx(
            "own",
            &database(),
            channel,
            password(&mut issuer, b"m"),
            vaults.unlock_start(Instant::now()),
        )
        .expect("unlock");
    assert_eq!(vaults.state(&item()), RefState::Unavailable);
    assert_eq!(vaults.status(&own()), VaultStatus::Locked);
}

#[test]
fn the_idle_time_is_a_setting_of_one_to_240_minutes() {
    assert_eq!(AutoLockIdle::default().minutes(), 15);
    for minutes in [0, 241, u32::MAX] {
        assert_eq!(
            AutoLockIdle::from_minutes(minutes),
            Err(IdleOutOfRange),
            "{minutes}"
        );
    }
    assert_eq!(
        AutoLockIdle::from_minutes(1).map(AutoLockIdle::minutes),
        Ok(1)
    );
    assert_eq!(
        AutoLockIdle::from_minutes(240).map(AutoLockIdle::minutes),
        Ok(240)
    );
    // A changed setting counts from the last read.
    let mut issuer = PermitIssuer::new();
    let vaults = helpers();
    let (channel, seen) = fake_kdbx(b"m", b"v");
    let start = Instant::now();
    vaults
        .unlock_kdbx(
            "own",
            &database(),
            channel,
            password(&mut issuer, b"m"),
            vaults.unlock_start(start),
        )
        .expect("unlock");
    vaults.set_idle(AutoLockIdle::from_minutes(2).expect("2"));
    assert!(!vaults.expire(start + Duration::from_secs(119)));
    assert!(vaults.expire(start + Duration::from_mins(2)));
    assert!(
        seen.recv_timeout(Duration::from_secs(5))
            .expect("ended")
            .ended
    );
    // Screen lock, logout and sleep always lock, whatever the setting.
    let vaults = VaultHelpers::new(
        BTreeSet::from([own()]),
        AutoLockIdle::from_minutes(240).expect("240"),
    );
    let (channel, _seen) = fake_kdbx(b"m", b"v");
    vaults
        .unlock_kdbx(
            "own",
            &database(),
            channel,
            password(&mut issuer, b"m"),
            vaults.unlock_start(Instant::now()),
        )
        .expect("unlock");
    vaults.lock_all();
    assert_eq!(vaults.status(&own()), VaultStatus::Locked);
}

/// A KDBX helper that accepts any password if `open` is true and then
/// never answers again, or never answers the open at all. It keeps its end
/// open for a minute.
fn hanging_helper(open: bool) -> HelperChannel {
    let (ours, mut theirs) = UnixStream::pair().expect("pair");
    thread::spawn(move || {
        if open {
            let request: Request = read_message(&mut theirs).expect("open");
            let _ = read_frame(&mut theirs);
            write_message(
                &mut theirs,
                &Response {
                    id: request.id,
                    reference: None,
                    outcome: Outcome::Done,
                },
            )
            .expect("done");
        }
        thread::sleep(Duration::from_mins(1));
        drop(theirs);
    });
    let reader = ours.try_clone().expect("clone");
    HelperChannel::over(reader, ours, CHANNEL, Duration::from_mins(2))
}

#[test]
fn locking_does_not_wait_for_a_search_in_progress() {
    // Review S2: a lock on screen lock or sleep must win at once, also while
    // a slow helper is asked something.
    let mut issuer = PermitIssuer::new();
    let vaults = std::sync::Arc::new(helpers());
    vaults
        .unlock_kdbx(
            "own",
            &database(),
            hanging_helper(true),
            password(&mut issuer, b"m"),
            vaults.unlock_start(Instant::now()),
        )
        .expect("unlock");
    let searching = std::sync::Arc::clone(&vaults);
    let search = thread::spawn(move || {
        let start = Instant::now();
        (searching.search(&own(), "router", 10), start.elapsed())
    });
    thread::sleep(Duration::from_millis(200));
    let start = Instant::now();
    vaults.lock_all();
    assert!(start.elapsed() < Duration::from_millis(500));
    assert_eq!(vaults.status(&own()), VaultStatus::Locked);
    let (result, took) = search.join().expect("join");
    assert_eq!(result.err(), Some(VaultError::Locked));
    assert!(took < Duration::from_secs(2), "{took:?}");
}

#[test]
fn a_lock_while_the_helper_starts_wins_over_the_unlock() {
    // Review S4: the screen locks after the caller took the epoch and
    // started the helper, before the unlock is recorded. The helper gets no
    // password, ends, and nothing is unlocked.
    let mut issuer = PermitIssuer::new();
    let vaults = helpers();
    let since = vaults.unlock_start(Instant::now());
    let (channel, seen) = fake_kdbx(b"synthetic-master", b"x");
    vaults.lock_all();
    let result = vaults.unlock_kdbx(
        "own",
        &database(),
        channel,
        password(&mut issuer, b"synthetic-master"),
        since,
    );
    assert_eq!(result, Err(UnlockError::Cancelled));
    assert_eq!(vaults.status(&own()), VaultStatus::Locked);
    let seen = seen.recv_timeout(Duration::from_secs(5)).expect("ended");
    assert!(seen.ended);
    assert_eq!(seen.passwords, 0, "{:?}", seen.ops);
    // Locking one vault, as an unlock does before it starts, is not a lock
    // of every vault: an epoch taken before it still unlocks.
    let since = vaults.unlock_start(Instant::now());
    vaults.lock(&own());
    let (channel, _seen) = fake_kdbx(b"synthetic-master", b"x");
    vaults
        .unlock_kdbx(
            "own",
            &database(),
            channel,
            password(&mut issuer, b"synthetic-master"),
            since,
        )
        .expect("unlock");
    // An idle lock counts too.
    let since = vaults.unlock_start(Instant::now());
    assert!(vaults.expire(Instant::now() + Duration::from_hours(24)));
    let (channel, _seen) = fake_kdbx(b"synthetic-master", b"x");
    let result = vaults.unlock_kdbx(
        "own",
        &database(),
        channel,
        password(&mut issuer, b"synthetic-master"),
        since,
    );
    assert_eq!(result, Err(UnlockError::Cancelled));
}

#[test]
fn locking_stops_an_unlock_in_progress_and_it_installs_nothing() {
    let mut issuer = PermitIssuer::new();
    let vaults = std::sync::Arc::new(helpers());
    let unlocking = std::sync::Arc::clone(&vaults);
    let delivery = password(&mut issuer, b"m");
    let unlock = thread::spawn(move || {
        let start = Instant::now();
        let result = unlocking.unlock_kdbx(
            "own",
            &database(),
            hanging_helper(false),
            delivery,
            unlocking.unlock_start(Instant::now()),
        );
        (result, start.elapsed())
    });
    thread::sleep(Duration::from_millis(200));
    let start = Instant::now();
    vaults.lock_all();
    assert!(start.elapsed() < Duration::from_millis(500));
    let (result, took) = unlock.join().expect("join");
    assert_eq!(result, Err(UnlockError::Cancelled));
    assert!(took < Duration::from_secs(2), "{took:?}");
    assert_eq!(vaults.status(&own()), VaultStatus::Locked);
    // Locking one vault also stops its unlock.
    let unlocking = std::sync::Arc::clone(&vaults);
    let delivery = password(&mut issuer, b"m");
    let unlock = thread::spawn(move || {
        unlocking.unlock_kdbx(
            "own",
            &database(),
            hanging_helper(false),
            delivery,
            unlocking.unlock_start(Instant::now()),
        )
    });
    thread::sleep(Duration::from_millis(200));
    vaults.lock(&own());
    assert_eq!(unlock.join().expect("join"), Err(UnlockError::Cancelled));
    assert_eq!(vaults.status(&own()), VaultStatus::Locked);
}

#[test]
fn a_helper_that_writes_unasked_locks_its_vault_on_the_next_tick() {
    // Review S4: a flooding helper is treated as broken between requests.
    let mut issuer = PermitIssuer::new();
    let vaults = helpers();
    let (ours, mut theirs) = UnixStream::pair().expect("pair");
    thread::spawn(move || {
        let request: Request = read_message(&mut theirs).expect("open");
        let _ = read_frame(&mut theirs);
        write_message(
            &mut theirs,
            &Response {
                id: request.id,
                reference: None,
                outcome: Outcome::Done,
            },
        )
        .expect("done");
        while write_message(
            &mut theirs,
            &Response {
                id: 99,
                reference: None,
                outcome: Outcome::Done,
            },
        )
        .is_ok()
        {}
    });
    let reader = ours.try_clone().expect("clone");
    let channel = HelperChannel::over(reader, ours, CHANNEL, Duration::from_secs(5));
    let now = Instant::now();
    vaults
        .unlock_kdbx(
            "own",
            &database(),
            channel,
            password(&mut issuer, b"m"),
            vaults.unlock_start(now),
        )
        .expect("unlock");
    thread::sleep(Duration::from_millis(100));
    assert!(vaults.expire(now));
    assert_eq!(vaults.status(&own()), VaultStatus::Locked);
}

/// A `bw` helper whose `bw status` answers `status`, and which accepts any
/// password for `unlock` and `login`. It reports the operations and how
/// many passwords it read.
fn fake_bw(status: &'static str) -> (HelperChannel, mpsc::Receiver<Seen>) {
    let (to_helper, mut from_app) = UnixStream::pair().expect("pair");
    let (from_helper, mut theirs) = UnixStream::pair().expect("pair");
    let (report, seen_rx) = mpsc::channel();
    thread::spawn(move || {
        let mut seen = Seen::default();
        while let Ok(request) = read_message::<Request>(&mut from_app) {
            seen.ops.push(request.op.clone());
            let outcome = match &request.op {
                Op::BwStatus => Outcome::Status {
                    status: status.to_owned(),
                },
                Op::BwUnlock | Op::BwLogin { .. } => {
                    if !matches!(read_frame(&mut from_app), Ok(Frame::Value(_))) {
                        break;
                    }
                    seen.passwords += 1;
                    Outcome::Done
                }
                _ => Outcome::Done,
            };
            write_message(
                &mut theirs,
                &Response {
                    id: request.id,
                    reference: None,
                    outcome,
                },
            )
            .expect("answer");
        }
        seen.ended = true;
        let _ = report.send(seen);
    });
    (
        HelperChannel::over(from_helper, to_helper, CHANNEL, Duration::from_secs(5)),
        seen_rx,
    )
}

fn account() -> VaultwardenAccount {
    VaultwardenAccount {
        server: "https://vault.example.com".to_owned(),
        email: "ops@example.com".to_owned(),
        ca_file: None,
    }
}

fn bw_vaults() -> VaultHelpers {
    VaultHelpers::new(
        BTreeSet::from([VaultId::Vaultwarden(None)]),
        AutoLockIdle::default(),
    )
}

fn is_login(op: &Op) -> bool {
    matches!(op, Op::BwLogin { .. } | Op::BwServer { .. })
}

#[test]
fn a_quick_unlock_of_bw_only_unlocks_and_never_logs_in() {
    let paths = BwPaths {
        program: std::path::Path::new("/synthetic/bw"),
        root: std::path::Path::new("/synthetic/bw-data"),
    };
    let vault = VaultId::Vaultwarden(None);

    // Logged in and locked: `bw unlock` gets the password once.
    let mut issuer = PermitIssuer::new();
    let vaults = bw_vaults();
    let (channel, seen) = fake_bw("locked");
    vaults
        .quick_unlock_vaultwarden(
            &vault,
            &account(),
            &paths,
            channel,
            password(&mut issuer, b"synthetic-master"),
            vaults.unlock_start(Instant::now()),
        )
        .expect("quick unlock");
    assert_eq!(vaults.status(&vault), VaultStatus::Unlocked);
    vaults.lock_all();
    let seen = seen.recv_timeout(Duration::from_secs(5)).expect("ended");
    assert!(seen.ops.contains(&Op::BwUnlock));
    assert!(!seen.ops.iter().any(is_login));
    assert_eq!(seen.passwords, 1);

    // Logged out: nothing is sent, and the person types the password.
    let vaults = bw_vaults();
    let (channel, seen) = fake_bw("unauthenticated");
    let result = vaults.quick_unlock_vaultwarden(
        &vault,
        &account(),
        &paths,
        channel,
        password(&mut issuer, b"synthetic-master"),
        vaults.unlock_start(Instant::now()),
    );
    assert_eq!(result, Err(UnlockError::NeedsLogin));
    assert_eq!(vaults.status(&vault), VaultStatus::Locked);
    let seen = seen.recv_timeout(Duration::from_secs(5)).expect("ended");
    assert!(seen.ended, "the helper was stopped");
    assert_eq!(seen.passwords, 0, "the stored password was not sent");
    assert!(!seen.ops.iter().any(is_login));
    assert!(!seen.ops.contains(&Op::BwUnlock));

    // A typed password still logs in.
    let vaults = bw_vaults();
    let (channel, seen) = fake_bw("unauthenticated");
    vaults
        .unlock_vaultwarden(
            &vault,
            &account(),
            &paths,
            channel,
            password(&mut issuer, b"synthetic-master"),
            vaults.unlock_start(Instant::now()),
        )
        .expect("typed unlock");
    vaults.lock_all();
    let seen = seen.recv_timeout(Duration::from_secs(5)).expect("ended");
    assert!(seen.ops.iter().any(|op| matches!(op, Op::BwLogin { .. })));
    assert_eq!(seen.passwords, 1);
}
