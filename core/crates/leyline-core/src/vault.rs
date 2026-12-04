//! What the core sees of vaults and the SSH agent (ADR 0004).
//!
//! [`VaultView`] and [`AgentView`] give metadata only: whether an item
//! exists, is locked or deleted, and its user name; whether a key is in the
//! agent. They never give a secret, and the choice of logins needs nothing
//! more. [`Vault`], with the `vault` feature, reads a value: it consumes a
//! [`leyline_sealed::Permit`] and returns a [`leyline_sealed::Delivery`] for
//! that permit's target, so a value is read once, for one approved use.

use std::fmt;

use crate::binding::VaultItem;
use crate::model::SecretRef;

#[cfg(feature = "vault")]
mod helpers;
#[cfg(feature = "vault")]
pub use helpers::{
    AutoLockIdle, BwPaths, IdleOutOfRange, PickerItem, UnlockError, UnlockStart, VaultHelpers,
    VaultStatus,
};

/// Which vault an item is in: a KDBX database alias, or a Vaultwarden
/// account (the default one until references name a vault alias).
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum VaultId {
    /// A KDBX database, by its alias.
    Kdbx(String),
    /// A Vaultwarden account, by its alias, or the person's default one.
    Vaultwarden(Option<String>),
}

impl VaultId {
    /// The vault of an item.
    #[must_use]
    pub fn of(item: &VaultItem) -> VaultId {
        match item.reference() {
            SecretRef::Keepass { database, .. } => VaultId::Kdbx(database.clone()),
            // `VaultItem` never holds a local slot; a Vaultwarden reference
            // names no alias yet.
            SecretRef::Vaultwarden { .. } | SecretRef::Local { .. } => VaultId::Vaultwarden(None),
        }
    }
}

/// The state of one vault item, without its value.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RefState {
    /// The item exists and can be read, with its user name if it has one.
    Ok {
        /// The item's own user name. Untrusted text: compare it exactly, and
        /// show it through [`MetadataText`].
        user: Option<String>,
    },
    /// The vault is locked.
    Locked,
    /// No item has this id.
    Missing,
    /// The item is in the recycle bin or trash: a person deleted it.
    Deleted,
    /// More than one item has this id, so none is used.
    Ambiguous,
    /// This computer maps no vault for the reference's alias.
    NotMapped,
    /// The vault cannot be reached now, for example its helper stopped.
    Unavailable,
}

/// Vault metadata, never a value.
pub trait VaultView {
    /// The state of `item`.
    fn state(&self, item: &VaultItem) -> RefState;
}

/// The keys in the SSH agent, by fingerprint.
pub trait AgentView {
    /// Whether the agent holds the key with this fingerprint.
    fn has_key(&self, fingerprint: &str) -> bool;
}

/// Reads a vault value for one permit.
#[cfg(feature = "vault")]
pub trait Vault: VaultView {
    /// Reads `item` and seals its value under `permit`. The permit is used up
    /// whether or not the read succeeds.
    ///
    /// # Errors
    ///
    /// If the item cannot be read now.
    fn read(
        &mut self,
        permit: leyline_sealed::Permit,
        item: &VaultItem,
    ) -> Result<leyline_sealed::Delivery, VaultError>;
}

/// Why a vault value was not read. It never holds a value or a vault's own
/// message, which could quote one.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VaultError {
    /// The vault is locked.
    Locked,
    /// No item has this id.
    Missing,
    /// The item was deleted.
    Deleted,
    /// More than one item has this id.
    Ambiguous,
    /// The vault cannot be reached.
    Unavailable,
    /// The vault returned another item than the one asked for.
    WrongItem,
    /// The permit is from an older workspace, or its binding is no longer
    /// confirmed.
    Stale,
}

impl fmt::Display for VaultError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            VaultError::Locked => "the vault is locked",
            VaultError::Missing => "the item is missing",
            VaultError::Deleted => "the item was deleted",
            VaultError::Ambiguous => "more than one item has this id",
            VaultError::Unavailable => "the vault cannot be reached",
            VaultError::WrongItem => "the vault returned another item",
            VaultError::Stale => "the login was approved for another state of the workspace",
        })
    }
}

impl std::error::Error for VaultError {}

/// Untrusted text from a vault or a workspace, ready to show on a screen
/// where a person decides: cut to [`MetadataText::MAX_CHARS`] characters, and
/// flagged when it holds characters that can make one name look like
/// another.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MetadataText {
    /// The text, cut if it was longer than the limit.
    pub text: String,
    /// Whether it was cut.
    pub cut: bool,
    /// Whether it holds control, invisible or direction-changing
    /// characters. The shell shows a warning; the text is never changed.
    pub suspicious: bool,
}

impl MetadataText {
    /// The most characters shown.
    pub const MAX_CHARS: usize = 256;

    /// The text as it can be shown.
    #[must_use]
    pub fn new(text: &str) -> MetadataText {
        let suspicious = text.chars().any(is_suspicious);
        let cut = text.chars().count() > MetadataText::MAX_CHARS;
        MetadataText {
            text: text.chars().take(MetadataText::MAX_CHARS).collect(),
            cut,
            suspicious,
        }
    }
}

/// Control characters, line and paragraph separators, characters that change
/// the direction of text, and characters that are not shown.
fn is_suspicious(c: char) -> bool {
    c.is_control()
        || matches!(
            c,
            '\u{00AD}'
                | '\u{034F}'
                | '\u{061C}'
                | '\u{115F}'
                | '\u{1160}'
                | '\u{17B4}'
                | '\u{17B5}'
                | '\u{180B}'..='\u{180F}'
                | '\u{200B}'..='\u{200F}'
                | '\u{2028}'..='\u{202E}'
                | '\u{2060}'..='\u{206F}'
                | '\u{3164}'
                | '\u{FE00}'..='\u{FE0F}'
                | '\u{FEFF}'
                | '\u{FFA0}'
                | '\u{FFF0}'..='\u{FFFB}'
                | '\u{1D173}'..='\u{1D17A}'
                | '\u{E0000}'..='\u{E0FFF}'
        )
}
