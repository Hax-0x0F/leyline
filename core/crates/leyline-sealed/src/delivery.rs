//! Permits, deliveries and receipts: a secret value goes once, and only to
//! the target that its permit names.

use std::collections::HashSet;
use std::fmt;
use std::io;
use std::sync::atomic::{AtomicU64, Ordering};

use crate::sealed::Sealed;

/// The approved use of a secret, as a 32-byte digest that the caller
/// computes. In Leyline, the core computes it from a confirmed binding, so
/// any change to the target, account, purpose or anything else bound gives
/// another `TargetId`. It is not secret.
#[derive(Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct TargetId([u8; 32]);

impl TargetId {
    /// A target from its digest.
    #[must_use]
    pub const fn from_digest(digest: [u8; 32]) -> TargetId {
        TargetId(digest)
    }

    /// The digest.
    #[must_use]
    pub const fn digest(&self) -> &[u8; 32] {
        &self.0
    }
}

impl fmt::Debug for TargetId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("TargetId(")?;
        for byte in &self.0 {
            write!(f, "{byte:02x}")?;
        }
        f.write_str(")")
    }
}

/// Which permit a delivery or receipt came from: the issuer and a serial
/// number that the issuer never gives twice.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct PermitId {
    issuer: u64,
    serial: u64,
}

/// Issuers are numbered for the life of the process, so a receipt from one
/// issuer is never taken for one of another.
static NEXT_ISSUER: AtomicU64 = AtomicU64::new(1);

/// Issues permits, and takes back the receipt of each one.
///
/// It keeps the permits that are still outstanding: issued, and neither
/// settled nor withdrawn. A permit whose delivery panicked, or that was
/// dropped, stays outstanding; its caller treats the attempt as unknown.
#[derive(Debug)]
pub struct PermitIssuer {
    id: u64,
    next_serial: u64,
    outstanding: HashSet<u64>,
}

impl PermitIssuer {
    /// A new issuer, with no permits.
    #[must_use]
    pub fn new() -> PermitIssuer {
        PermitIssuer {
            id: NEXT_ISSUER.fetch_add(1, Ordering::Relaxed),
            next_serial: 1,
            outstanding: HashSet::new(),
        }
    }

    /// A permit for one value to `target`.
    pub fn issue(&mut self, target: TargetId) -> Permit {
        let serial = self.next_serial;
        self.next_serial += 1;
        self.outstanding.insert(serial);
        Permit {
            id: PermitId {
                issuer: self.id,
                serial,
            },
            target,
        }
    }

    /// Takes back a permit that will not be used, so it is no longer
    /// outstanding. A permit of another issuer is ignored.
    pub fn withdraw(&mut self, permit: Permit) {
        let (id, _) = permit.into_parts();
        if id.issuer == self.id {
            self.outstanding.remove(&id.serial);
        }
    }

    /// Takes back the receipt of a delivery, once, and says what happened.
    ///
    /// # Errors
    ///
    /// The receipt itself, unchanged, if this issuer did not issue its
    /// permit.
    pub fn settle(&mut self, receipt: Receipt) -> Result<Settled, Receipt> {
        if receipt.permit.issuer != self.id || !self.outstanding.remove(&receipt.permit.serial) {
            return Err(receipt);
        }
        Ok(Settled {
            permit: receipt.permit,
            target: receipt.target,
            outcome: receipt.outcome,
        })
    }

    /// How many permits are outstanding.
    #[must_use]
    pub fn outstanding(&self) -> usize {
        self.outstanding.len()
    }
}

impl Default for PermitIssuer {
    fn default() -> Self {
        PermitIssuer::new()
    }
}

/// Leave to send one value to one target. It cannot be copied, and
/// [`Delivery::seal`] consumes it.
///
/// ```compile_fail
/// # use leyline_sealed::{Delivery, PermitIssuer, Sealed, TargetId};
/// let mut issuer = PermitIssuer::new();
/// let permit = issuer.issue(TargetId::from_digest([1; 32]));
/// let a = Delivery::seal(permit, Sealed::from_string(String::from("synthetic")));
/// let b = Delivery::seal(permit, Sealed::from_string(String::from("synthetic")));
/// ```
///
/// ```compile_fail
/// # use leyline_sealed::{PermitIssuer, TargetId};
/// let mut issuer = PermitIssuer::new();
/// let permit = issuer.issue(TargetId::from_digest([1; 32]));
/// let copy = permit.clone();
/// ```
///
/// Only an issuer makes one:
///
/// ```compile_fail
/// let permit = leyline_sealed::Permit {
///     id: todo!(),
///     target: leyline_sealed::TargetId::from_digest([1; 32]),
/// };
/// ```
#[derive(Debug)]
#[must_use = "an unused permit stays outstanding; withdraw it"]
pub struct Permit {
    id: PermitId,
    target: TargetId,
}

impl Permit {
    /// Which permit this is.
    #[must_use]
    pub fn id(&self) -> PermitId {
        self.id
    }

    /// The target it allows.
    #[must_use]
    pub fn target(&self) -> TargetId {
        self.target
    }

    /// Uses the permit up.
    fn into_parts(self) -> (PermitId, TargetId) {
        (self.id, self.target)
    }
}

/// One secret value on its way to the one target that its permit names.
///
/// It is consumed by [`Delivery::deliver`] or [`Delivery::cancel`], so it
/// cannot be delivered twice:
///
/// ```compile_fail
/// # use leyline_sealed::{Delivery, PermitIssuer, Sealed, TargetId, TargetSink};
/// # struct Pipe(TargetId);
/// # impl TargetSink for Pipe {
/// #     fn target(&self) -> TargetId { self.0 }
/// #     fn accept(&mut self, _: &[u8]) -> std::io::Result<()> { Ok(()) }
/// # }
/// let target = TargetId::from_digest([1; 32]);
/// let mut issuer = PermitIssuer::new();
/// let delivery = Delivery::seal(issuer.issue(target), Sealed::from_string(String::from("synthetic")));
/// let first = delivery.deliver(&mut Pipe(target));
/// let second = delivery.deliver(&mut Pipe(target));
/// ```
///
/// Its `Debug` shows the permit and target, never the value.
#[must_use = "a delivery that is dropped clears its value and leaves its permit outstanding"]
pub struct Delivery {
    value: Sealed,
    permit: PermitId,
    target: TargetId,
}

impl Delivery {
    /// Puts `value` under `permit`. Both are consumed: one permit carries
    /// one value.
    pub fn seal(permit: Permit, value: Sealed) -> Delivery {
        let (permit, target) = permit.into_parts();
        Delivery {
            value,
            permit,
            target,
        }
    }

    /// Puts a copy of `value` under `permit`, and leaves `value` with its
    /// owner. The permit is consumed: one permit still carries one value.
    ///
    /// For a value that one approved use needs more than once, such as a
    /// typed RDP password that each reconnection of the same session needs
    /// again (decided on 2026-12-09). Why this is safe: the copy is made
    /// here, into a buffer of exactly the value's length that never grows,
    /// and it exists only inside the returned delivery. So it leaves only as
    /// any delivery does, once and only to a sink for the permit's target,
    /// and it is cleared when the delivery ends. No caller ever holds the
    /// copy as a `Sealed`, and only an issuer makes a permit, so each copy
    /// is one more single-use permit that its issuer counts. Clearing the
    /// original is its owner's job, as for any `Sealed`.
    pub fn seal_copy(permit: Permit, value: &Sealed) -> Delivery {
        let mut bytes = Vec::with_capacity(value.len());
        bytes.extend_from_slice(value.bytes());
        Delivery::seal(permit, Sealed::from_vec(bytes))
    }

    /// The permit it came from.
    #[must_use]
    pub fn permit(&self) -> PermitId {
        self.permit
    }

    /// The one target it may reach.
    #[must_use]
    pub fn target(&self) -> TargetId {
        self.target
    }

    /// Gives the value to `sink` if the sink is for this delivery's target,
    /// then clears it. A sink for another target never sees the value.
    ///
    /// The receipt keeps only the kind of a sink's error, never its message,
    /// which a sink could have written from the value. If the sink panics,
    /// the value is cleared while the panic unwinds, no receipt is made, and
    /// the permit stays outstanding.
    pub fn deliver(self, sink: &mut dyn TargetSink) -> Receipt {
        let found = sink.target();
        let outcome = if found == self.target {
            match sink.accept(self.value.bytes()) {
                Ok(()) => Outcome::Delivered,
                Err(error) => Outcome::Failed(error.kind()),
            }
        } else {
            Outcome::WrongTarget { sink: found }
        };
        Receipt {
            permit: self.permit,
            target: self.target,
            outcome,
        }
        // `self` is dropped here, and its value is cleared.
    }

    /// Clears the value without sending it, for example when the connection
    /// ended first.
    pub fn cancel(self) -> Receipt {
        Receipt {
            permit: self.permit,
            target: self.target,
            outcome: Outcome::NotSent,
        }
    }
}

impl fmt::Debug for Delivery {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Delivery")
            .field("permit", &self.permit)
            .field("target", &self.target)
            .field("value", &format_args!("<sealed>"))
            .finish()
    }
}

/// Where a value goes: the one program or channel of one approved target,
/// such as the pipe that a program reads its password from. Only adapters
/// that connect to a target implement it.
///
/// An implementation must name the target it was built for, pass the bytes
/// on and keep nothing: no copy, no log line, no error message or panic that
/// contains them.
pub trait TargetSink {
    /// The target this sink was built for.
    fn target(&self) -> TargetId;

    /// Receives the value. The bytes are cleared after this returns.
    ///
    /// # Errors
    ///
    /// If the value could not be passed on.
    fn accept(&mut self, value: &[u8]) -> io::Result<()>;
}

/// What happened to a delivery, without its value.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Outcome {
    /// The sink accepted the value.
    Delivered,
    /// The sink was for another target, and never saw the value.
    WrongTarget {
        /// The target the sink named.
        sink: TargetId,
    },
    /// The sink failed. Part of the value may have reached the target.
    Failed(io::ErrorKind),
    /// The delivery was cancelled; nothing was sent.
    NotSent,
}

/// The record of one delivery, for its issuer. It cannot be copied, and
/// [`PermitIssuer::settle`] takes it back once.
///
/// ```compile_fail
/// # use leyline_sealed::{Delivery, PermitIssuer, Sealed, TargetId};
/// let mut issuer = PermitIssuer::new();
/// let delivery = Delivery::seal(issuer.issue(TargetId::from_digest([1; 32])), Sealed::from_vec(Vec::new()));
/// let receipt = delivery.cancel();
/// let copy = receipt.clone();
/// ```
#[derive(Debug)]
#[must_use = "a receipt that is not settled leaves its permit outstanding"]
pub struct Receipt {
    permit: PermitId,
    target: TargetId,
    outcome: Outcome,
}

impl Receipt {
    /// The permit it came from.
    #[must_use]
    pub fn permit(&self) -> PermitId {
        self.permit
    }

    /// The target of the delivery.
    #[must_use]
    pub fn target(&self) -> TargetId {
        self.target
    }

    /// What happened.
    #[must_use]
    pub fn outcome(&self) -> Outcome {
        self.outcome
    }
}

/// A receipt that its issuer took back.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Settled {
    /// The permit.
    pub permit: PermitId,
    /// The target of the delivery.
    pub target: TargetId,
    /// What happened.
    pub outcome: Outcome,
}
