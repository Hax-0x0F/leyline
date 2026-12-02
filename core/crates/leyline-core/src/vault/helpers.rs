//! Vaults behind their helpers (ADR 0004): one helper process for each
//! unlocked vault, which keeps the opened database or `bw` session key and
//! gives the core metadata only (decided on 2026-12-02). The core never
//! holds a vault's password after unlocking: it is a delivery that goes
//! into the helper's channel once. Locking drops the channel, which ends
//! the helper, and its memory goes with it.
//!
//! The core starts no program: the caller starts each helper with
//! `leyline_helpers::start_vault_helper` and hands its channel to an unlock
//! function here.
//!
//! **Quick unlock** (Touch ID, a fingerprint) is not designed yet. Its seam
//! is the `password` delivery of [`VaultHelpers::unlock_kdbx`] and
//! [`VaultHelpers::unlock_vaultwarden`]: today the shell seals what the
//! person types; quick unlock would seal a password it gets from the
//! system keychain, and nothing here would change.

use std::cell::{Cell, RefCell};
use std::collections::{BTreeMap, BTreeSet};
use std::fmt;
use std::path::Path;
use std::time::{Duration, Instant};

use leyline_helpers::{ChannelError, HelperChannel};
use leyline_sealed::{Delivery, Permit};
use leyline_vault_protocol::{ItemState, Op, Outcome, Summary, VaultRef};

use crate::binding::VaultItem;
use crate::local::{KdbxDatabase, VaultwardenAccount};
use crate::model::SecretRef;

use super::{RefState, Vault, VaultError, VaultId, VaultView};

/// How long vaults stay unlocked without a vault read: a local app
/// setting of 1 to 240 minutes, 15 by default, never shared data (decided
/// on 2026-12-02). Screen lock, logout and sleep always lock, whatever it
/// is.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct AutoLockIdle(u32);

/// An idle time outside 1 to 240 minutes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct IdleOutOfRange;

impl fmt::Display for IdleOutOfRange {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "the automatic lock time is {} to {} minutes",
            AutoLockIdle::MIN_MINUTES,
            AutoLockIdle::MAX_MINUTES
        )
    }
}

impl std::error::Error for IdleOutOfRange {}

impl AutoLockIdle {
    /// The shortest setting.
    pub const MIN_MINUTES: u32 = 1;
    /// The longest setting.
    pub const MAX_MINUTES: u32 = 240;
    /// The default.
    pub const DEFAULT_MINUTES: u32 = 15;

    /// The setting, in minutes.
    ///
    /// # Errors
    ///
    /// [`IdleOutOfRange`] outside 1 to 240.
    pub fn from_minutes(minutes: u32) -> Result<AutoLockIdle, IdleOutOfRange> {
        if (AutoLockIdle::MIN_MINUTES..=AutoLockIdle::MAX_MINUTES).contains(&minutes) {
            Ok(AutoLockIdle(minutes))
        } else {
            Err(IdleOutOfRange)
        }
    }

    /// The minutes.
    #[must_use]
    pub fn minutes(self) -> u32 {
        self.0
    }

    fn duration(self) -> Duration {
        Duration::from_mins(u64::from(self.0))
    }
}

impl Default for AutoLockIdle {
    fn default() -> Self {
        AutoLockIdle(AutoLockIdle::DEFAULT_MINUTES)
    }
}

/// Why a vault was not unlocked. The helper was stopped in every case.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum UnlockError {
    /// The password, or key file, is wrong, or the database is damaged.
    WrongPassword,
    /// The `bw` program, or a folder on its path, can be changed by other
    /// users (decided on 2026-12-02).
    ProgramUnsafe,
    /// The helper refused, with this fixed code.
    Refused(String),
    /// The helper broke the protocol, ended or did not answer in time.
    Unavailable,
}

impl fmt::Display for UnlockError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            UnlockError::WrongPassword => f.write_str("the password or key file is wrong"),
            UnlockError::ProgramUnsafe => {
                f.write_str("the bw program can be changed by other users")
            }
            UnlockError::Refused(code) => write!(f, "the vault refused to unlock ({code})"),
            UnlockError::Unavailable => f.write_str("the vault helper is unavailable"),
        }
    }
}

impl std::error::Error for UnlockError {}

/// Whether a vault is unlocked.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VaultStatus {
    /// Its helper runs.
    Unlocked,
    /// No helper runs.
    Locked,
}

/// One picker entry: metadata only, never a value.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PickerItem {
    /// The vault.
    pub vault: VaultId,
    /// The entry UUID or item id.
    pub id: String,
    /// The title. Untrusted text.
    pub title: String,
    /// The user name. Untrusted text.
    pub user: Option<String>,
    /// URLs.
    pub urls: Vec<String>,
    /// Whether it is deleted.
    pub deleted: bool,
    /// Fields that can be read as secrets.
    pub secret_fields: Vec<String>,
}

/// Where a Vaultwarden helper's `bw` runs.
#[derive(Clone, Copy, Debug)]
pub struct BwPaths<'a> {
    /// The `bw` program, from the app's settings; the helper refuses one
    /// that other users can change.
    pub program: &'a Path,
    /// A private folder for this account's `bw` data.
    pub root: &'a Path,
}

/// Every vault this computer knows, and the helpers of those unlocked.
pub struct VaultHelpers {
    known: BTreeSet<VaultId>,
    open: RefCell<BTreeMap<VaultId, HelperChannel>>,
    idle: std::cell::Cell<AutoLockIdle>,
    last_read: Cell<Option<Instant>>,
}

impl fmt::Debug for VaultHelpers {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("VaultHelpers")
            .field("known", &self.known)
            .field("unlocked", &self.open.borrow().keys().collect::<Vec<_>>())
            .finish_non_exhaustive()
    }
}

/// The reference a helper understands.
fn vault_ref(item: &VaultItem) -> Option<VaultRef> {
    match item.reference() {
        SecretRef::Keepass { entry, .. } => Some(VaultRef::Kdbx {
            entry: entry.0.clone(),
            field: item.reference().field().unwrap_or_default().to_owned(),
        }),
        SecretRef::Vaultwarden { item: id, .. } => Some(VaultRef::Vaultwarden {
            item: id.0.clone(),
            field: item.reference().field().unwrap_or_default().to_owned(),
        }),
        SecretRef::Local { .. } => None,
    }
}

fn vault_error(code: &str) -> VaultError {
    match code {
        "Locked" => VaultError::Locked,
        "EntryMissing" | "FieldMissing" | "FieldRefused" => VaultError::Missing,
        "EntryDeleted" => VaultError::Deleted,
        "Ambiguous" | "DuplicateIds" => VaultError::Ambiguous,
        "WrongItem" => VaultError::WrongItem,
        _ => VaultError::Unavailable,
    }
}

impl VaultHelpers {
    /// Helpers for the vaults this computer knows; every one starts locked.
    /// Vaults lock after `idle` without a vault read.
    #[must_use]
    pub fn new(known: BTreeSet<VaultId>, idle: AutoLockIdle) -> VaultHelpers {
        VaultHelpers {
            known,
            open: RefCell::new(BTreeMap::new()),
            idle: std::cell::Cell::new(idle),
            last_read: Cell::new(None),
        }
    }

    /// Whether `vault` is unlocked.
    #[must_use]
    pub fn status(&self, vault: &VaultId) -> VaultStatus {
        if self.open.borrow().contains_key(vault) {
            VaultStatus::Unlocked
        } else {
            VaultStatus::Locked
        }
    }

    /// Opens the KDBX database `alias` in the helper on `channel`, with the
    /// password from `password`, a delivery for the channel's value target.
    /// The helper keeps the database; the core keeps nothing of the
    /// password.
    ///
    /// # Errors
    ///
    /// See [`UnlockError`]; the helper is stopped.
    pub fn unlock_kdbx(
        &self,
        alias: &str,
        database: &KdbxDatabase,
        mut channel: HelperChannel,
        password: Delivery,
        now: Instant,
    ) -> Result<(), UnlockError> {
        let op = Op::KdbxOpen {
            path: database.path.clone(),
            key_file: database.key_file.clone(),
        };
        expect_done(channel.request(op, Some(password)))?;
        self.opened(VaultId::Kdbx(alias.to_owned()), channel, now);
        Ok(())
    }

    /// Unlocks the Vaultwarden `account` with the helper on `channel`: sets
    /// up `bw` (which refuses a program that other users can change), logs
    /// in or unlocks with the master password from `password`, and syncs
    /// once. The helper keeps the session key.
    ///
    /// # Errors
    ///
    /// See [`UnlockError`]; the helper is stopped.
    pub fn unlock_vaultwarden(
        &self,
        vault: VaultId,
        account: &VaultwardenAccount,
        bw: &BwPaths<'_>,
        mut channel: HelperChannel,
        password: Delivery,
        now: Instant,
    ) -> Result<(), UnlockError> {
        let start = Op::BwStart {
            program: bw.program.to_string_lossy().into_owned(),
            root: bw.root.to_string_lossy().into_owned(),
            ca_file: account.ca_file.clone(),
        };
        expect_done(channel.request(start, None))?;
        let status = channel.request(Op::BwStatus, None);
        let logged_in = match status {
            Ok(reply) => {
                !matches!(&reply.outcome, Outcome::Status { status } if status == "unauthenticated")
            }
            Err(_) => return Err(UnlockError::Unavailable),
        };
        if logged_in {
            expect_done(channel.request(Op::BwUnlock, Some(password)))?;
        } else {
            let server = Op::BwServer {
                url: account.server.clone(),
            };
            expect_done(channel.request(server, None))?;
            let login = Op::BwLogin {
                email: account.email.clone(),
            };
            expect_done(channel.request(login, Some(password)))?;
        }
        // An offline sync leaves the last copy; it does not stop unlocking.
        let _ = channel.request(Op::BwSync, None);
        self.opened(vault, channel, now);
        Ok(())
    }

    fn opened(&self, vault: VaultId, channel: HelperChannel, now: Instant) {
        self.open.borrow_mut().insert(vault, channel);
        self.last_read.set(Some(now));
    }

    /// Locks one vault: its helper ends.
    pub fn lock(&self, vault: &VaultId) {
        if let Some(mut channel) = self.open.borrow_mut().remove(vault) {
            if matches!(vault, VaultId::Vaultwarden(_)) {
                let _ = channel.request(Op::BwLock, None);
            }
            drop(channel);
        }
    }

    /// Locks every vault: when a person asks, the screen locks, the person
    /// logs out or the computer sleeps (decided on 2026-12-02).
    pub fn lock_all(&self) {
        let ids: Vec<VaultId> = self.open.borrow().keys().cloned().collect();
        for id in ids {
            self.lock(&id);
        }
        self.last_read.set(None);
    }

    /// Changes the idle time; it counts from the last vault read.
    pub fn set_idle(&self, idle: AutoLockIdle) {
        self.idle.set(idle);
    }

    /// Locks every vault if none was read for the idle time. Returns
    /// whether it locked.
    pub fn expire(&self, now: Instant) -> bool {
        let idle = self
            .last_read
            .get()
            .is_some_and(|last| now.saturating_duration_since(last) >= self.idle.get().duration());
        if idle {
            self.lock_all();
        }
        idle
    }

    /// Entries of `vault` whose metadata contains `query`; never a value.
    ///
    /// # Errors
    ///
    /// [`VaultError::Locked`], or [`VaultError::Unavailable`].
    pub fn search(
        &self,
        vault: &VaultId,
        query: &str,
        limit: usize,
    ) -> Result<Vec<PickerItem>, VaultError> {
        let reply = self.ask(
            vault,
            Op::Search {
                query: query.to_owned(),
                limit,
            },
        )?;
        match reply {
            Outcome::Items { items } => Ok(items
                .into_iter()
                .map(|s: Summary| PickerItem {
                    vault: vault.clone(),
                    id: s.id,
                    title: s.title,
                    user: s.user,
                    urls: s.urls,
                    deleted: s.deleted,
                    secret_fields: s.secret_fields,
                })
                .collect()),
            Outcome::Error { code } => Err(vault_error(&code)),
            _ => Err(VaultError::Unavailable),
        }
    }

    /// The unlocked vaults.
    #[must_use]
    pub fn unlocked(&self) -> Vec<VaultId> {
        self.open.borrow().keys().cloned().collect()
    }

    /// Sends one request that takes no value to `vault`'s helper. A broken
    /// channel locks that vault.
    fn ask(&self, vault: &VaultId, op: Op) -> Result<Outcome, VaultError> {
        let mut open = self.open.borrow_mut();
        let Some(channel) = open.get_mut(vault) else {
            return Err(VaultError::Locked);
        };
        let Ok(reply) = channel.request(op, None) else {
            open.remove(vault);
            return Err(VaultError::Unavailable);
        };
        Ok(reply.outcome)
    }
}

fn expect_done(reply: Result<leyline_helpers::Reply, ChannelError>) -> Result<(), UnlockError> {
    match reply {
        Ok(reply) => match reply.outcome {
            Outcome::Done => Ok(()),
            Outcome::Error { code } => Err(match code.as_str() {
                "WrongKeyOrDamaged" | "KeyFile" | "ProgramFailed" => UnlockError::WrongPassword,
                "ProgramUnsafe" => UnlockError::ProgramUnsafe,
                _ => UnlockError::Refused(code),
            }),
            _ => Err(UnlockError::Unavailable),
        },
        Err(_) => Err(UnlockError::Unavailable),
    }
}

impl VaultView for VaultHelpers {
    fn state(&self, item: &VaultItem) -> RefState {
        let vault = VaultId::of(item);
        if !self.known.contains(&vault) {
            return RefState::NotMapped;
        }
        let Some(reference) = vault_ref(item) else {
            return RefState::NotMapped;
        };
        match self.ask(&vault, Op::State { reference }) {
            Ok(Outcome::State { state }) => match state {
                ItemState::Ok { user } => RefState::Ok { user },
                ItemState::Missing | ItemState::FieldMissing | ItemState::FieldRefused => {
                    RefState::Missing
                }
                ItemState::Deleted => RefState::Deleted,
                ItemState::Ambiguous => RefState::Ambiguous,
            },
            Ok(Outcome::Error { code }) if code == "Locked" => RefState::Locked,
            Err(VaultError::Locked) => RefState::Locked,
            _ => RefState::Unavailable,
        }
    }
}

impl Vault for VaultHelpers {
    fn read(&mut self, permit: Permit, item: &VaultItem) -> Result<Delivery, VaultError> {
        let vault = VaultId::of(item);
        let reference = vault_ref(item).ok_or(VaultError::Missing)?;
        let mut open = self.open.borrow_mut();
        let Some(channel) = open.get_mut(&vault) else {
            return Err(VaultError::Locked);
        };
        let Ok(reply) = channel.request(Op::Read { reference }, None) else {
            open.remove(&vault);
            return Err(VaultError::Unavailable);
        };
        match (reply.outcome, reply.value) {
            (Outcome::Value, Some(value)) => {
                self.last_read.set(Some(Instant::now()));
                Ok(Delivery::seal(permit, value))
            }
            (Outcome::Error { code }, _) => Err(vault_error(&code)),
            _ => Err(VaultError::Unavailable),
        }
    }
}
