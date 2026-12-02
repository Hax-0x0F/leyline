//! The helper binary through `leyline-helpers`: a KDBX helper that keeps
//! the database open until the channel closes, a Vaultwarden helper (with the fake `bw`) whose
//! lock drops the session key, and the hardening.

use std::path::PathBuf;
use std::time::Duration;

use leyline_helpers::{HelperChannel, start_vault_helper};
use leyline_sealed::{Delivery, PermitIssuer, Sealed, TargetId};
use leyline_vault_protocol::{ItemState, Op, Outcome, VaultRef};

const TARGET: TargetId = TargetId::from_digest([0x55; 32]);
const ROUTER: &str = "aaaaaaaa-0007-4000-8000-000000000001";

fn start() -> HelperChannel {
    let program = PathBuf::from(env!("CARGO_BIN_EXE_leyline-vault-helper"));
    start_vault_helper(&program, TARGET, Duration::from_secs(30)).expect("start")
}

fn vault_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../leyline-vault/tests")
}

fn value(issuer: &mut PermitIssuer, text: &str) -> Delivery {
    Delivery::seal(
        issuer.issue(TARGET),
        Sealed::from_vec(text.as_bytes().to_vec()),
    )
}

fn open_kdbx(ch: &mut HelperChannel, password: &str) -> Outcome {
    let mut issuer = PermitIssuer::new();
    let op = Op::KdbxOpen {
        path: vault_dir()
            .join("fixtures/kdbx/v4-argon2id.kdbx")
            .to_string_lossy()
            .into_owned(),
        key_file: None,
    };
    ch.request(op, Some(value(&mut issuer, password)))
        .expect("reply")
        .outcome
}

fn router(field: &str) -> VaultRef {
    VaultRef::Kdbx {
        entry: ROUTER.to_owned(),
        field: field.to_owned(),
    }
}

#[test]
fn kdbx_helper_stays_open_while_unlocked() {
    let mut ch = start();
    assert_eq!(
        open_kdbx(&mut ch, "leyline-fixture-not-a-secret"),
        Outcome::Done
    );
    let reply = ch
        .request(
            Op::Read {
                reference: router("Password"),
            },
            None,
        )
        .expect("reply");
    assert_eq!(reply.outcome, Outcome::Value);
    // The value's length only: its bytes leave through a delivery.
    assert_eq!(
        reply.value.expect("value").len(),
        "fake-password-router".len()
    );
    // Still open: more requests, without the password again.
    for _ in 0..3 {
        let state = ch
            .request(
                Op::State {
                    reference: router("Password"),
                },
                None,
            )
            .expect("state");
        assert_eq!(
            state.outcome,
            Outcome::State {
                state: ItemState::Ok {
                    user: Some("ops".to_owned())
                }
            }
        );
    }
}

#[test]
fn kdbx_helper_states_and_searches() {
    let mut ch = start();
    assert_eq!(
        open_kdbx(&mut ch, "leyline-fixture-not-a-secret"),
        Outcome::Done
    );
    let reply = ch
        .request(
            Op::State {
                reference: router("Notes"),
            },
            None,
        )
        .expect("reply");
    assert_eq!(
        reply.outcome,
        Outcome::State {
            state: ItemState::FieldRefused
        }
    );
    let reply = ch
        .request(
            Op::Search {
                query: "fake-password-router".to_owned(),
                limit: 10,
            },
            None,
        )
        .expect("reply");
    assert_eq!(reply.outcome, Outcome::Items { items: Vec::new() });
}

#[test]
fn kdbx_helper_with_a_wrong_password_gives_a_fixed_code() {
    let mut ch = start();
    assert_eq!(
        open_kdbx(&mut ch, "wrong-fixture-password"),
        Outcome::Error {
            code: "WrongKeyOrDamaged".to_owned()
        }
    );
    ch.expect_end().expect("ends");
}

#[test]
fn helper_is_hardened() {
    let mut ch = start();
    let reply = ch.request(Op::Hardening, None).expect("reply");
    let Outcome::Hardening {
        core_limit,
        dumpable,
    } = reply.outcome
    else {
        panic!("expected hardening, got {:?}", reply.outcome);
    };
    assert_eq!(core_limit, 0);
    if cfg!(target_os = "linux") {
        assert_eq!(dumpable, Some(false));
    }
}

#[test]
fn bw_lock_drops_the_session_key() {
    let dir = tempfile::tempdir().expect("tempdir");
    let root = dir.path().join("vault");
    let fake = root.join("data/fake");
    std::fs::create_dir_all(&fake).expect("fake dir");
    std::fs::write(fake.join("out-unlock"), "synthetic-session-key\n").expect("write");
    std::fs::write(fake.join("out-list"), "[]").expect("write");
    std::fs::write(fake.join("exit-get"), "1").expect("write");
    let mut ch = start();
    let start_op = Op::BwStart {
        program: vault_dir()
            .join("fixtures/fake-bw/bw")
            .to_string_lossy()
            .into_owned(),
        root: root.to_string_lossy().into_owned(),
        ca_file: None,
    };
    assert_eq!(
        ch.request(start_op, None).expect("start").outcome,
        Outcome::Done
    );
    let mut issuer = PermitIssuer::new();
    let reply = ch
        .request(Op::BwUnlock, Some(value(&mut issuer, "synthetic-master")))
        .expect("unlock");
    assert_eq!(reply.outcome, Outcome::Done);
    let reference = VaultRef::Vaultwarden {
        item: "33333333-3333-4333-8333-3333333333a1".to_owned(),
        field: "password".to_owned(),
    };
    let state = ch
        .request(
            Op::State {
                reference: reference.clone(),
            },
            None,
        )
        .expect("state");
    assert_eq!(
        state.outcome,
        Outcome::State {
            state: ItemState::Missing
        }
    );
    assert_eq!(
        ch.request(Op::BwLock, None).expect("lock").outcome,
        Outcome::Done
    );
    let after = ch.request(Op::State { reference }, None).expect("state");
    assert_eq!(
        after.outcome,
        Outcome::Error {
            code: "Locked".to_owned()
        }
    );
}
