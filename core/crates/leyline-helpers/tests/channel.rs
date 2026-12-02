//! A channel against a hostile helper, played by a thread on the other end
//! of a socket pair (S7).

use std::io::{Read, Write};
use std::os::unix::net::UnixStream;
use std::thread;
use std::time::{Duration, Instant};

use leyline_helpers::{ChannelError, HelperChannel};
use leyline_sealed::{Delivery, PermitIssuer, Sealed, TargetId};
use leyline_vault_protocol::{
    ItemState, KIND_META, KIND_VALUE, Op, Outcome, ProtocolError, Request, Response, VaultRef,
    read_frame, read_message, write_message,
};
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

const TARGET: TargetId = TargetId::from_digest([0x44; 32]);

fn reference() -> VaultRef {
    VaultRef::Vaultwarden {
        item: "33333333-3333-4333-8333-3333333333a1".to_owned(),
        field: "password".to_owned(),
    }
}

fn read_op() -> Op {
    Op::Read {
        reference: reference(),
    }
}

/// A channel whose helper is `helper`, run on its own thread with the other
/// end of the socket.
fn channel(deadline: Duration, helper: impl FnOnce(UnixStream) + Send + 'static) -> HelperChannel {
    let (ours, theirs) = UnixStream::pair().expect("pair");
    thread::spawn(move || helper(theirs));
    let reader = ours.try_clone().expect("clone");
    HelperChannel::over(reader, ours, TARGET, deadline)
}

fn raw(kind: u8, body: &[u8]) -> Vec<u8> {
    let mut out = vec![kind];
    out.extend(u32::try_from(body.len()).expect("short").to_be_bytes());
    out.extend(body);
    out
}

fn answer(stream: &mut UnixStream, response: &Response) {
    write_message(stream, response).expect("write");
}

fn respond_to_one(mut s: UnixStream, change: impl FnOnce(&Request) -> Vec<u8>) {
    let request: Request = read_message(&mut s).expect("request");
    let bytes = change(&request);
    let _ = s.write_all(&bytes);
    // Keep the socket open a while, so the channel's own deadline counts.
    thread::sleep(Duration::from_millis(300));
}

fn meta(response: &Response) -> Vec<u8> {
    let mut out = Vec::new();
    write_message(&mut out, response).expect("encode");
    out
}

#[track_caller]
fn assert_unavailable(result: Result<leyline_helpers::Reply, ChannelError>, cause: ProtocolError) {
    match result {
        Err(ChannelError::Unavailable(e)) => assert_eq!(e, cause),
        other => panic!("expected unavailable ({cause:?}), got {other:?}"),
    }
}

#[test]
fn an_honest_helper_answers() {
    let mut ch = channel(Duration::from_secs(5), |s| {
        respond_to_one(s, |r| {
            let mut out = meta(&Response {
                id: r.id,
                reference: Some(reference()),
                outcome: Outcome::Value,
            });
            out.extend(raw(KIND_VALUE, b"value"));
            out
        });
    });
    let reply = ch.request(read_op(), None).expect("reply");
    assert_eq!(reply.outcome, Outcome::Value);
    assert_eq!(reply.value.expect("value").len(), 5);
}

#[test]
fn another_id_or_reference_breaks_the_channel() {
    let mut ch = channel(Duration::from_secs(5), |s| {
        respond_to_one(s, |r| {
            meta(&Response {
                id: r.id + 1,
                reference: Some(reference()),
                outcome: Outcome::Done,
            })
        });
    });
    assert_unavailable(ch.request(read_op(), None), ProtocolError::Mismatch);
    // Every later request is refused at once.
    assert_unavailable(ch.request(read_op(), None), ProtocolError::Mismatch);

    let mut ch = channel(Duration::from_secs(5), |s| {
        respond_to_one(s, |r| {
            meta(&Response {
                id: r.id,
                reference: Some(VaultRef::Vaultwarden {
                    item: "33333333-3333-4333-8333-3333333333ff".to_owned(),
                    field: "password".to_owned(),
                }),
                outcome: Outcome::State {
                    state: ItemState::Missing,
                },
            })
        });
    });
    assert_unavailable(ch.request(read_op(), None), ProtocolError::Mismatch);
}

#[test]
fn a_value_frame_where_a_message_belongs_is_refused() {
    let mut ch = channel(Duration::from_secs(5), |s| {
        respond_to_one(s, |_| raw(KIND_VALUE, b"value"));
    });
    assert_unavailable(ch.request(read_op(), None), ProtocolError::Unexpected);
}

#[test]
fn a_value_announced_but_a_message_sent_is_refused() {
    let mut ch = channel(Duration::from_secs(5), |s| {
        respond_to_one(s, |r| {
            let mut out = meta(&Response {
                id: r.id,
                reference: Some(reference()),
                outcome: Outcome::Value,
            });
            out.extend(raw(KIND_META, b"{}"));
            out
        });
    });
    assert_unavailable(ch.request(read_op(), None), ProtocolError::Unexpected);
}

#[test]
fn an_unsolicited_frame_after_an_answer_breaks_the_channel() {
    let mut ch = channel(Duration::from_secs(5), |mut s| {
        let request: Request = read_message(&mut s).expect("request");
        let mut out = meta(&Response {
            id: request.id,
            reference: None,
            outcome: Outcome::Done,
        });
        out.extend(raw(KIND_VALUE, b"extra"));
        s.write_all(&out).expect("write");
        thread::sleep(Duration::from_millis(500));
    });
    ch.request(Op::BwLock, None).expect("first answer");
    thread::sleep(Duration::from_millis(100));
    assert_unavailable(ch.request(Op::BwLock, None), ProtocolError::Unexpected);
}

#[test]
fn invalid_json_and_oversized_frames_are_refused() {
    let mut ch = channel(Duration::from_secs(5), |s| {
        respond_to_one(s, |_| raw(KIND_META, b"{not json"));
    });
    assert_unavailable(ch.request(Op::BwLock, None), ProtocolError::BadMessage);
    let mut ch = channel(Duration::from_secs(5), |s| {
        respond_to_one(s, |_| {
            let mut out = vec![KIND_META];
            out.extend(u32::MAX.to_be_bytes());
            out
        });
    });
    assert_unavailable(ch.request(Op::BwLock, None), ProtocolError::TooLarge);
}

#[test]
fn a_helper_that_ends_mid_frame_is_unavailable_never_missing() {
    let mut ch = channel(Duration::from_secs(5), |mut s| {
        let _: Request = read_message(&mut s).expect("request");
        let mut out = vec![KIND_META];
        out.extend(100u32.to_be_bytes());
        out.extend(b"{\"id\":1,");
        s.write_all(&out).expect("write");
        // The socket closes here.
    });
    assert_unavailable(ch.request(read_op(), None), ProtocolError::Closed);
}

#[test]
fn a_helper_that_stops_answering_is_unavailable_after_the_deadline() {
    let mut ch = channel(Duration::from_millis(500), |mut s| {
        let _: Request = read_message(&mut s).expect("request");
        thread::sleep(Duration::from_secs(3));
    });
    let start = Instant::now();
    assert_unavailable(
        ch.request(read_op(), None),
        ProtocolError::Io(std::io::ErrorKind::TimedOut),
    );
    assert!(start.elapsed() < Duration::from_secs(2));
}

#[test]
fn values_go_only_with_requests_that_take_them_and_to_this_target() {
    let mut issuer = PermitIssuer::new();
    let mut ch = channel(Duration::from_secs(5), |mut s| {
        // The helper sees the unlock request, then the value frame.
        let request: Request = read_message(&mut s).expect("request");
        let frame = read_frame(&mut s).expect("value");
        assert!(matches!(frame, leyline_vault_protocol::Frame::Value(_)));
        answer(
            &mut s,
            &Response {
                id: request.id,
                reference: None,
                outcome: Outcome::Done,
            },
        );
        let mut rest = Vec::new();
        let _ = s.read_to_end(&mut rest);
    });
    assert_eq!(
        ch.request(Op::BwUnlock, None).err(),
        Some(ChannelError::NoValue)
    );
    let other = Delivery::seal(
        issuer.issue(TargetId::from_digest([1; 32])),
        Sealed::from_vec(b"master".to_vec()),
    );
    assert_eq!(
        ch.request(Op::BwUnlock, Some(other)).err(),
        Some(ChannelError::NoValue)
    );
    let stray = Delivery::seal(issuer.issue(TARGET), Sealed::from_vec(b"master".to_vec()));
    assert_eq!(
        ch.request(Op::BwLock, Some(stray)).err(),
        Some(ChannelError::UnexpectedValue)
    );
    let good = Delivery::seal(issuer.issue(TARGET), Sealed::from_vec(b"master".to_vec()));
    let reply = ch.request(Op::BwUnlock, Some(good)).expect("reply");
    assert_eq!(reply.outcome, Outcome::Done);
}

#[test]
fn the_helper_environment_holds_nothing_of_the_parent() {
    assert_eq!(
        leyline_helpers::helper_env(),
        vec![("PATH".into(), "/usr/bin:/bin".into())]
    );
}

#[test]
fn a_flooding_helper_cannot_grow_memory_and_breaks_the_channel() {
    // Review S4: between requests nobody reads; the reader must wait after
    // one unread frame instead of buffering every frame the helper writes.
    let written = Arc::new(AtomicUsize::new(0));
    let count = Arc::clone(&written);
    let mut ch = channel(Duration::from_secs(5), move |mut s| {
        let frame = raw(KIND_META, &vec![b'x'; 512 * 1024]);
        for _ in 0..64 {
            if s.write_all(&frame).is_err() {
                return;
            }
            count.fetch_add(1, Ordering::SeqCst);
        }
    });
    thread::sleep(Duration::from_millis(500));
    let held = written.load(Ordering::SeqCst);
    assert!(held <= 4, "{held} frames of 512 KiB were taken in");
    // Found while idle: the channel breaks, so the vault locks.
    assert!(!ch.check_idle());
    assert_unavailable(ch.request(read_op(), None), ProtocolError::Unexpected);
}

#[test]
fn check_idle_keeps_a_quiet_channel() {
    let mut ch = channel(Duration::from_secs(5), |s| {
        thread::sleep(Duration::from_millis(300));
        drop(s);
    });
    assert!(ch.check_idle());
}

#[test]
fn a_stopper_ends_a_request_in_progress_at_once() {
    // Review S2: locking must not wait for a slow request. The helper never
    // answers; the deadline is long.
    let mut ch = channel(Duration::from_secs(60), |s| {
        thread::sleep(Duration::from_secs(5));
        drop(s);
    });
    let stopper = ch.stopper();
    let waiter = thread::spawn(move || {
        let start = Instant::now();
        let result = ch.request(read_op(), None);
        (result.map(|_| ()), start.elapsed(), ch)
    });
    thread::sleep(Duration::from_millis(200));
    stopper.stop();
    let (result, took, mut ch) = waiter.join().expect("join");
    assert_eq!(
        result,
        Err(ChannelError::Unavailable(ProtocolError::Closed))
    );
    assert!(took < Duration::from_secs(2), "{took:?}");
    assert!(stopper.is_stopped());
    assert!(ch.is_broken());
    assert_unavailable(ch.request(read_op(), None), ProtocolError::Closed);
}

#[test]
fn a_stopper_kills_a_real_helper_process() {
    let mut ch = leyline_helpers::start_vault_helper(
        // Reads its input and writes nothing until it ends.
        std::path::Path::new("/usr/bin/tail"),
        TARGET,
        Duration::from_secs(60),
    )
    .expect("start");
    let stopper = ch.stopper();
    let waiter = thread::spawn(move || ch.request(Op::BwStatus, None).map(|_| ()));
    thread::sleep(Duration::from_millis(200));
    let start = Instant::now();
    stopper.stop();
    let result = waiter.join().expect("join");
    assert!(
        matches!(result, Err(ChannelError::Unavailable(_))),
        "{result:?}"
    );
    assert!(start.elapsed() < Duration::from_secs(2));
}
