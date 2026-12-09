//! `Sealed`, permits and deliveries. Clearing on drop is observed through a
//! hook that runs inside `Drop`, after the bytes in use are overwritten and
//! before the allocation is released; the last step is `zeroize`'s own.

use std::borrow::Borrow;
use std::cell::RefCell;
use std::fmt;
use std::hash::Hash;
use std::io::{self, Read};
use std::ops::Deref;
use std::panic::{self, AssertUnwindSafe};

use static_assertions::{assert_impl_all, assert_not_impl_any};

use crate::{Delivery, Outcome, Permit, PermitIssuer, Receipt, Sealed, TargetId, TargetSink};

/// A synthetic value that no test text or message contains by chance.
const MARKER: &str = "synthetic-marker-7f3a9c";

const A: TargetId = TargetId::from_digest([0xa; 32]);
const B: TargetId = TargetId::from_digest([0xb; 32]);

thread_local! {
    /// What each drop of a `Sealed` on this thread saw: its length, and
    /// whether every byte was zero.
    static DROPS: RefCell<Vec<(usize, bool)>> = const { RefCell::new(Vec::new()) };
}

pub(crate) fn observe_drop(bytes: &[u8]) {
    DROPS.with(|drops| {
        drops
            .borrow_mut()
            .push((bytes.len(), bytes.iter().all(|&b| b == 0)));
    });
}

fn take_drops() -> Vec<(usize, bool)> {
    DROPS.with(|drops| std::mem::take(&mut *drops.borrow_mut()))
}

fn marker() -> Sealed {
    Sealed::from_string(MARKER.to_owned())
}

fn sealed_for(issuer: &mut PermitIssuer, target: TargetId) -> Delivery {
    Delivery::seal(issuer.issue(target), marker())
}

/// Keeps what it receives, as a test of what reached the target.
struct Keep {
    target: TargetId,
    got: Vec<Vec<u8>>,
}

impl Keep {
    fn new(target: TargetId) -> Keep {
        Keep {
            target,
            got: Vec::new(),
        }
    }
}

impl TargetSink for Keep {
    fn target(&self) -> TargetId {
        self.target
    }
    fn accept(&mut self, value: &[u8]) -> io::Result<()> {
        self.got.push(value.to_vec());
        Ok(())
    }
}

/// Fails, and puts the value in its error message, as a careless sink
/// might.
struct Careless;

impl TargetSink for Careless {
    fn target(&self) -> TargetId {
        A
    }
    fn accept(&mut self, value: &[u8]) -> io::Result<()> {
        Err(io::Error::new(
            io::ErrorKind::BrokenPipe,
            format!("could not send {}", String::from_utf8_lossy(value)),
        ))
    }
}

/// Panics without looking at the value.
struct Explode;

impl TargetSink for Explode {
    fn target(&self) -> TargetId {
        A
    }
    fn accept(&mut self, _: &[u8]) -> io::Result<()> {
        panic!("the target failed");
    }
}

/// Gives `head`, then fails with `error`, or ends if `error` is `None`.
struct Broken {
    head: Vec<u8>,
    error: Option<io::Error>,
}

impl Read for Broken {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if !self.head.is_empty() {
            let n = buf.len().min(self.head.len());
            buf[..n].copy_from_slice(&self.head[..n]);
            self.head.drain(..n);
            return Ok(n);
        }
        match self.error.take() {
            Some(error) => Err(error),
            None => Ok(0),
        }
    }
}

/// Panics after giving part of the value.
struct PanicsMidway(bool);

impl Read for PanicsMidway {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        assert!(!self.0, "the reader failed");
        self.0 = true;
        let n = buf.len().min(4);
        buf[..n].copy_from_slice(&MARKER.as_bytes()[..n]);
        Ok(n)
    }
}

/// The error of a result whose value is a `Sealed`, which cannot be printed,
/// so `expect_err` does not apply.
fn error_of<T>(result: io::Result<T>) -> io::Error {
    match result {
        Ok(_) => panic!("expected an error"),
        Err(error) => error,
    }
}

fn panic_text(payload: &(dyn std::any::Any + Send)) -> String {
    payload
        .downcast_ref::<&str>()
        .map(|s| (*s).to_owned())
        .or_else(|| payload.downcast_ref::<String>().cloned())
        .unwrap_or_default()
}

fn assert_no_marker(text: &str) {
    assert!(!text.contains(MARKER), "the value leaked: {text}");
    assert!(
        !text.contains(&MARKER[..4]),
        "part of the value leaked: {text}"
    );
}

// No trait that could print, copy, compare, store or expose the value.
assert_not_impl_any!(
    Sealed: fmt::Debug,
    fmt::Display,
    Clone,
    Copy,
    PartialEq,
    Eq,
    PartialOrd,
    Hash,
    Default,
    AsRef<[u8]>,
    AsRef<str>,
    Deref,
    Borrow<[u8]>,
    Into<Vec<u8>>,
);
// A permit, a delivery and a receipt are each used once.
assert_not_impl_any!(Permit: Clone, Copy, Default, PartialEq);
assert_not_impl_any!(Delivery: Clone, Copy, Default, PartialEq, fmt::Display);
assert_not_impl_any!(Receipt: Clone, Copy, Default, PartialEq);
// Values may move to the thread that delivers them.
assert_impl_all!(Sealed: Send, Sync);
assert_impl_all!(Delivery: Send, Sync);
assert_impl_all!(Permit: Send, Sync);

#[test]
fn delivers_once_to_its_target_then_clears_the_value() {
    take_drops();
    let mut issuer = PermitIssuer::new();
    let mut sink = Keep::new(A);
    let receipt = sealed_for(&mut issuer, A).deliver(&mut sink);
    assert_eq!(sink.got, vec![MARKER.as_bytes().to_vec()]);
    assert_eq!(receipt.outcome(), Outcome::Delivered);
    assert_eq!(receipt.target(), A);
    assert_eq!(take_drops(), vec![(MARKER.len(), true)]);
    let settled = issuer.settle(receipt).expect("settled");
    assert_eq!(settled.outcome, Outcome::Delivered);
    assert_eq!(issuer.outstanding(), 0);
}

#[test]
fn a_copy_goes_once_to_its_target_and_the_original_stays_with_its_owner() {
    take_drops();
    let mut issuer = PermitIssuer::new();
    let value = marker();
    let mut sink = Keep::new(A);
    let first = Delivery::seal_copy(issuer.issue(A), &value).deliver(&mut sink);
    // Only the copy was cleared; the original is still whole.
    assert_eq!(take_drops(), vec![(MARKER.len(), true)]);
    let second = Delivery::seal_copy(issuer.issue(A), &value).deliver(&mut sink);
    assert_eq!(
        sink.got,
        vec![MARKER.as_bytes().to_vec(), MARKER.as_bytes().to_vec()]
    );
    // A copy for another target is never seen by its sink, and is cleared.
    let mut other = Keep::new(B);
    let wrong = Delivery::seal_copy(issuer.issue(A), &value).deliver(&mut other);
    assert_eq!(other.got, Vec::<Vec<u8>>::new());
    assert_eq!(wrong.outcome(), Outcome::WrongTarget { sink: B });
    // Each copy took one permit of its own.
    assert_eq!(issuer.outstanding(), 3);
    for receipt in [first, second, wrong] {
        issuer.settle(receipt).expect("settled");
    }
    drop(value);
    assert_eq!(
        take_drops(),
        vec![
            (MARKER.len(), true),
            (MARKER.len(), true),
            (MARKER.len(), true)
        ]
    );
}

#[test]
fn a_sink_for_another_target_never_sees_the_value() {
    take_drops();
    let mut issuer = PermitIssuer::new();
    let mut sink = Keep::new(B);
    let receipt = sealed_for(&mut issuer, A).deliver(&mut sink);
    assert_eq!(sink.got, Vec::<Vec<u8>>::new());
    assert_eq!(receipt.outcome(), Outcome::WrongTarget { sink: B });
    // The value is gone: there is nothing left to deliver to the right sink.
    assert_eq!(take_drops(), vec![(MARKER.len(), true)]);
    assert_eq!(
        issuer.settle(receipt).expect("settled").outcome,
        Outcome::WrongTarget { sink: B }
    );
}

#[test]
fn a_target_differs_by_any_byte_of_its_digest() {
    for i in 0..32 {
        let mut digest = [0xa; 32];
        digest[i] ^= 1;
        let mut issuer = PermitIssuer::new();
        let mut sink = Keep::new(TargetId::from_digest(digest));
        let receipt = sealed_for(&mut issuer, A).deliver(&mut sink);
        assert_eq!(sink.got, Vec::<Vec<u8>>::new(), "byte {i}");
        assert!(matches!(receipt.outcome(), Outcome::WrongTarget { .. }));
        issuer.settle(receipt).expect("settled");
    }
}

#[test]
fn a_failing_sink_keeps_only_the_kind_of_its_error() {
    take_drops();
    let mut issuer = PermitIssuer::new();
    let receipt = sealed_for(&mut issuer, A).deliver(&mut Careless);
    assert_eq!(
        receipt.outcome(),
        Outcome::Failed(io::ErrorKind::BrokenPipe)
    );
    assert_no_marker(&format!("{receipt:?}"));
    assert_eq!(take_drops(), vec![(MARKER.len(), true)]);
    let settled = issuer.settle(receipt).expect("settled");
    assert_no_marker(&format!("{settled:?}"));
}

#[test]
fn a_panicking_sink_never_carries_the_value_and_it_is_cleared() {
    take_drops();
    let mut issuer = PermitIssuer::new();
    let delivery = sealed_for(&mut issuer, A);
    let result = panic::catch_unwind(AssertUnwindSafe(move || delivery.deliver(&mut Explode)));
    let payload = result.expect_err("the sink panicked");
    assert_no_marker(&panic_text(payload.as_ref()));
    assert_eq!(take_drops(), vec![(MARKER.len(), true)]);
    // No receipt was made, so the permit stays outstanding: the caller
    // treats the attempt as unknown.
    assert_eq!(issuer.outstanding(), 1);
}

#[test]
fn a_cancelled_or_dropped_delivery_is_cleared() {
    take_drops();
    let mut issuer = PermitIssuer::new();
    let receipt = sealed_for(&mut issuer, A).cancel();
    assert_eq!(receipt.outcome(), Outcome::NotSent);
    issuer.settle(receipt).expect("settled");
    drop(sealed_for(&mut issuer, A));
    assert_eq!(
        take_drops(),
        vec![(MARKER.len(), true), (MARKER.len(), true)]
    );
    assert_eq!(issuer.outstanding(), 1);
}

#[test]
fn a_delivery_prints_its_permit_and_target_never_its_value() {
    let mut issuer = PermitIssuer::new();
    let delivery = sealed_for(&mut issuer, A);
    let text = format!("{delivery:?} {delivery:#?}");
    assert_no_marker(&text);
    assert!(text.contains("<sealed>"));
    assert!(text.contains(&"0a".repeat(32)));
    let _ = delivery.cancel();
}

#[test]
fn a_receipt_is_settled_once_and_only_by_its_issuer() {
    let mut first = PermitIssuer::new();
    let mut second = PermitIssuer::new();
    let receipt = sealed_for(&mut first, A).deliver(&mut Keep::new(A));
    // Another issuer gives it back unchanged.
    let receipt = second.settle(receipt).expect_err("not issued there");
    assert_eq!(receipt.outcome(), Outcome::Delivered);
    first.settle(receipt).expect("settled");
    assert_eq!(first.outstanding(), 0);
    assert_eq!(second.outstanding(), 0);
}

#[test]
fn permits_are_never_issued_twice() {
    let mut first = PermitIssuer::new();
    let mut second = PermitIssuer::new();
    let mut ids = std::collections::HashSet::new();
    for _ in 0..100 {
        let a = first.issue(A);
        let b = second.issue(A);
        assert!(ids.insert(a.id()));
        assert!(ids.insert(b.id()));
        assert_eq!(a.target(), A);
        first.withdraw(a);
        second.withdraw(b);
    }
    assert_eq!(first.outstanding(), 0);
    assert_eq!(second.outstanding(), 0);
}

#[test]
fn withdrawing_or_settling_another_issuers_permit_changes_nothing() {
    // Both issuers give serial number 1 first, so a check by serial alone
    // would remove the wrong permit.
    let mut first = PermitIssuer::new();
    let mut second = PermitIssuer::new();
    let theirs = first.issue(A);
    let ours = second.issue(A);
    second.withdraw(theirs);
    assert_eq!(second.outstanding(), 1);
    assert_eq!(first.outstanding(), 1);
    let receipt = Delivery::seal(first.issue(A), marker()).cancel();
    let receipt = second.settle(receipt).expect_err("not issued there");
    assert_eq!(second.outstanding(), 1);
    first.settle(receipt).expect("settled");
    second.withdraw(ours);
    assert_eq!(second.outstanding(), 0);
}

#[test]
fn a_value_dropped_without_a_permit_is_cleared() {
    take_drops();
    drop(marker());
    drop(Sealed::from_vec(vec![0xff; 100]));
    drop(Sealed::from_vec(Vec::new()));
    assert_eq!(
        take_drops(),
        vec![(MARKER.len(), true), (100, true), (0, true)]
    );
}

#[test]
fn reads_exactly_the_length() {
    take_drops();
    let mut reader = io::Cursor::new(format!("{MARKER}rest").into_bytes());
    let value = Sealed::read_exact_from(&mut reader, MARKER.len()).expect("read");
    assert_eq!(value.len(), MARKER.len());
    assert_eq!(reader.position(), MARKER.len() as u64);
    let mut issuer = PermitIssuer::new();
    let mut sink = Keep::new(A);
    let receipt = Delivery::seal(issuer.issue(A), value).deliver(&mut sink);
    assert_eq!(sink.got, vec![MARKER.as_bytes().to_vec()]);
    issuer.settle(receipt).expect("settled");
    assert_eq!(take_drops(), vec![(MARKER.len(), true)]);
}

#[test]
fn a_short_read_keeps_nothing_and_says_nothing_of_the_value() {
    take_drops();
    let mut reader = Broken {
        head: MARKER.as_bytes()[..10].to_vec(),
        error: None,
    };
    let error = error_of(Sealed::read_exact_from(&mut reader, MARKER.len()));
    assert_eq!(error.kind(), io::ErrorKind::UnexpectedEof);
    assert_no_marker(&error.to_string());
    assert_no_marker(&format!("{error:?}"));
    // The partly filled buffer was cleared.
    assert_eq!(take_drops(), vec![(MARKER.len(), true)]);
}

#[test]
fn a_reader_error_is_passed_on_and_the_partial_value_is_cleared() {
    take_drops();
    let mut reader = Broken {
        head: MARKER.as_bytes()[..6].to_vec(),
        error: Some(io::Error::new(io::ErrorKind::ConnectionReset, "reset")),
    };
    let error = error_of(Sealed::read_exact_from(&mut reader, MARKER.len()));
    assert_eq!(error.kind(), io::ErrorKind::ConnectionReset);
    assert_no_marker(&format!("{error:?}"));
    assert_eq!(take_drops(), vec![(MARKER.len(), true)]);
}

#[test]
fn a_panicking_reader_leaves_the_partial_value_cleared() {
    take_drops();
    let result = panic::catch_unwind(|| {
        Sealed::read_exact_from(&mut PanicsMidway(false), MARKER.len()).map(|v| v.len())
    });
    let payload = result.expect_err("the reader panicked");
    assert_no_marker(&panic_text(payload.as_ref()));
    assert_eq!(take_drops(), vec![(MARKER.len(), true)]);
}

#[test]
fn a_length_over_the_limit_is_refused_before_reading() {
    take_drops();
    let mut reader = Broken {
        head: MARKER.as_bytes().to_vec(),
        error: None,
    };
    let error = error_of(Sealed::read_exact_from(&mut reader, Sealed::MAX_LEN + 1));
    assert_eq!(error.kind(), io::ErrorKind::InvalidInput);
    assert_no_marker(&format!("{error:?}"));
    // Nothing was read, and nothing was allocated for a value.
    assert_eq!(reader.head.len(), MARKER.len());
    assert_eq!(take_drops(), Vec::<(usize, bool)>::new());
    // The limit itself is accepted.
    let value = Sealed::read_exact_from(&mut io::repeat(0), Sealed::MAX_LEN).expect("limit");
    assert_eq!(value.len(), Sealed::MAX_LEN);
}

#[test]
fn an_empty_value() {
    let value = Sealed::read_exact_from(&mut io::empty(), 0).expect("empty");
    assert!(value.is_empty());
    assert!(!value.has_control_characters());
    let mut issuer = PermitIssuer::new();
    let mut sink = Keep::new(A);
    let receipt = Delivery::seal(issuer.issue(A), value).deliver(&mut sink);
    assert_eq!(sink.got, vec![Vec::<u8>::new()]);
    issuer.settle(receipt).expect("settled");
}

#[test]
fn control_characters() {
    let has = |text: &str| Sealed::from_string(text.to_owned()).has_control_characters();
    for text in [
        "pass\nword",
        "pass\rword",
        "pass\0word",
        "\u{1b}[2J",
        "tab\there",
        "del\u{7f}",
        "next\u{85}line",
        "csi\u{9b}",
        "line\u{2028}sep",
        "para\u{2029}sep",
        "\u{202e}desrever",
        "\u{2066}isolate\u{2069}",
        "mark\u{200f}",
        "arabic\u{061c}mark",
    ] {
        assert!(has(text), "{}", text.escape_unicode());
    }
    for text in [
        "",
        "correct horse battery staple",
        "zażółć gęślą jaźń",
        "日本語",
        "p@ss: w0rd!",
        "\u{a0}nbsp",
    ] {
        assert!(!has(text), "{text}");
    }
    // Bytes that are not UTF-8 count as control characters.
    assert!(Sealed::from_vec(vec![b'a', 0xff, b'b']).has_control_characters());
    assert!(Sealed::from_vec(vec![0xc3]).has_control_characters());
}

#[test]
fn from_string_takes_the_allocation_without_copying() {
    let text = MARKER.to_owned();
    let pointer = text.as_ptr();
    let value = Sealed::from_string(text);
    assert_eq!(value.bytes().as_ptr(), pointer);
}
