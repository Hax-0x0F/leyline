//! Secret values in memory, and the only way they leave: once, to the target
//! they were approved for (ADR 0004).
//!
//! Leyline offers Claude no tool that returns or accepts a secret, and a
//! secret goes only to the target it was approved for. This crate is where
//! that promise meets Rust's types:
//!
//! - A password, token, passphrase or session key exists only as a
//!   [`Sealed`] value. It cannot be printed, compared, copied or borrowed, and
//!   it has no method that gives its bytes to the caller.
//! - A [`PermitIssuer`] issues a [`Permit`] for one [`TargetId`]: a digest of
//!   the approved use, which its caller computes (in Leyline, the core does,
//!   from a confirmed binding). A permit cannot be copied.
//! - [`Delivery::seal`] consumes the permit and the value, so one permit
//!   carries at most one value.
//! - [`Delivery::deliver`] consumes the delivery and gives the bytes to a
//!   [`TargetSink`] only if the sink is for the same target. Otherwise the
//!   sink never sees them. Either way the value is cleared, and a
//!   [`Receipt`] says what happened, without the value.
//! - [`PermitIssuer::settle`] takes the receipt back, once, so the caller can
//!   record the attempt.
//!
//! ```
//! use leyline_sealed::{Delivery, Outcome, PermitIssuer, Sealed, TargetId, TargetSink};
//!
//! /// Stands in for the pipe that a program reads its password from.
//! struct Pipe {
//!     target: TargetId,
//!     got: Vec<u8>,
//! }
//! impl TargetSink for Pipe {
//!     fn target(&self) -> TargetId {
//!         self.target
//!     }
//!     fn accept(&mut self, value: &[u8]) -> std::io::Result<()> {
//!         self.got.extend_from_slice(value);
//!         Ok(())
//!     }
//! }
//!
//! let target = TargetId::from_digest([7; 32]);
//! let mut issuer = PermitIssuer::new();
//! let permit = issuer.issue(target);
//! let delivery = Delivery::seal(permit, Sealed::from_string(String::from("synthetic")));
//! let mut pipe = Pipe { target, got: Vec::new() };
//! let receipt = delivery.deliver(&mut pipe);
//! assert_eq!(pipe.got, b"synthetic");
//! let settled = issuer.settle(receipt).expect("issued here");
//! assert_eq!(settled.outcome, Outcome::Delivered);
//! ```
//!
//! **What the types cannot do.** Any code that depends on this crate can
//! issue permits and write a sink that claims any target, so the types stop
//! mistakes, not a hostile crate. Code that serves Claude must therefore not
//! depend on this crate at all, and Leyline's checks refuse such a
//! dependency. **Clearing memory is best effort**: see [`Sealed`].

mod delivery;
mod sealed;

pub use delivery::{
    Delivery, Outcome, Permit, PermitId, PermitIssuer, Receipt, Settled, TargetId, TargetSink,
};
pub use sealed::Sealed;

#[cfg(test)]
mod tests;
