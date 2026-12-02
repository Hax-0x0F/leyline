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
    AutoLockIdle, IdleOutOfRange, KdbxDatabase, RefState, UnlockError, Vault, VaultError,
    VaultHelpers, VaultId, VaultItem, VaultStatus, VaultView,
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
            now,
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
        Instant::now(),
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
            start,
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
            Instant::now(),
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
            start,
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
            Instant::now(),
        )
        .expect("unlock");
    vaults.lock_all();
    assert_eq!(vaults.status(&own()), VaultStatus::Locked);
}
