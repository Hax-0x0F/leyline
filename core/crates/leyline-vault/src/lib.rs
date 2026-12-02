//! Reading secret values from vaults, for Leyline's vault helper (ADR 0004).
//!
//! This crate runs in a vault helper process, never in code that serves
//! Claude. It depends on `leyline-sealed`, not on `leyline-core`: a helper
//! gets references, not a workspace. A value leaves only as a
//! [`leyline_sealed::Delivery`] under a permit.
//!
//! - [`kdbx`]: KDBX databases through keepass-rs, by entry UUID, read-only.
//! - [`bw`]: Vaultwarden through its own `bw`, by item id.

pub mod bw;
pub mod error;
pub mod header;
pub mod kdbx;
mod session;
mod uuid;

pub use bw::{BwCommand, BwConfig, BwInvocation, BwStatus, BwVault, ItemSummary};
pub use error::VaultError;
pub use header::KdfLimits;
pub use kdbx::{EntryState, EntrySummary, KdbxFile, KdbxUnlock, OpenKdbx};
pub use session::SessionKey;
pub use uuid::{KdbxUuid, NotAKdbxUuid};
