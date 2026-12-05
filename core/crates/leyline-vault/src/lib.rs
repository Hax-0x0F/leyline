//! Reading secret values from vaults, for Leyline's vault helper (ADR 0004).
//!
//! This crate runs in a vault helper process, never in code that serves
//! Claude. It depends on `leyline-sealed`, not on `leyline-core`: a helper
//! gets references, not a workspace. A value leaves only as a
//! [`leyline_sealed::Delivery`] under a permit.
//!
//! - [`kdbx`]: KDBX databases through keepass-rs, by entry UUID, read-only.
//! - [`bw`]: Vaultwarden through its own `bw`, by item id.
//! - [`bw_folders`]: the `bw` folders that no mapped account uses, listed
//!   and removed on a person's request. It needs no feature and runs in the
//!   app, without `reading`: it never runs `bw` and reads no vault.

#[cfg(feature = "reading")]
pub mod bw;
pub mod bw_folders;
pub mod error;
#[cfg(feature = "reading")]
pub mod header;
#[cfg(feature = "reading")]
pub mod kdbx;
#[cfg(feature = "reading")]
mod session;
#[cfg(feature = "reading")]
mod uuid;

#[cfg(feature = "reading")]
pub use bw::{BwCommand, BwConfig, BwInvocation, BwStatus, BwVault, ItemSummary};
pub use bw_folders::{BwFolder, BwFolderName, FolderError, FolderProblem};
pub use error::VaultError;
#[cfg(feature = "reading")]
pub use header::KdfLimits;
#[cfg(feature = "reading")]
pub use kdbx::{EntryState, EntrySummary, KdbxFile, KdbxUnlock, OpenKdbx};
#[cfg(feature = "reading")]
pub use session::SessionKey;
#[cfg(feature = "reading")]
pub use uuid::{KdbxUuid, NotAKdbxUuid};
