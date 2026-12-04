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
//! **Locking wins, at once.** [`VaultHelpers`] can be shared between
//! threads. Its map of open helpers is behind a lock that is only held for
//! a moment, never across a request, and each helper's channel has its own
//! lock. Locking takes the helpers out of the map and stops them with their
//! [`Stopper`], so a search, read or unlock in progress ends at once, and an
//! unlock in progress never installs its helper afterwards. The caller takes
//! an [`UnlockStart`] before it starts the helper, so a lock of every vault
//! that comes while the helper starts, before the unlock is recorded, also
//! cancels it. A value read after the vault was locked is dropped. So `lock`, `lock_all` and
//! `expire` never wait for a helper, and the shell may call them on its main
//! thread.
//!
//! **Quick unlock** (Touch ID, a fingerprint) is decided in
//! [ADR 0004](../../../../../docs/adr/0004-secrets.md#decided-on-2026-12-03-quick-unlock-on-macos)
//! and built in the macOS shell. It uses the `password` delivery of
//! [`VaultHelpers::unlock_kdbx`] and [`VaultHelpers::unlock_vaultwarden`]:
//! the shell seals either what the person types or the password it reads
//! from the system keychain after Touch ID, and nothing here changes. The
//! core still holds no vault password after unlocking.

use std::collections::{BTreeMap, BTreeSet};
use std::fmt;
use std::path::Path;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::thread;
use std::time::{Duration, Instant};

use leyline_helpers::{ChannelError, HelperChannel, Stopper};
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

    /// The setting as a duration.
    #[must_use]
    pub fn duration(self) -> Duration {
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
    /// The vaults were locked while unlocking; the helper was stopped and
    /// nothing is unlocked.
    Cancelled,
    /// `bw` is logged out and needs `login`, which quick unlock never does
    /// (ADR 0004, decided on 2026-12-03): the password was not sent, and
    /// the person types it.
    NeedsLogin,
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
            UnlockError::Cancelled => f.write_str("the vaults were locked while unlocking"),
            UnlockError::NeedsLogin => {
                f.write_str("bw needs a login, which takes a typed password")
            }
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

/// How long `bw lock` may take when a vault locks. The vault is locked for
/// Leyline at once; this only bounds how long the helper may still run.
const BW_LOCK_DEADLINE: Duration = Duration::from_secs(10);

/// One unlocked vault's helper.
struct Slot {
    channel: Arc<Mutex<HelperChannel>>,
    stopper: Stopper,
}

/// What changes under the short lock.
struct Inner {
    open: BTreeMap<VaultId, Slot>,
    /// Unlocks in progress, by ticket: a lock stops them and removes them,
    /// so they never install their helper.
    unlocking: BTreeMap<u64, (VaultId, Stopper)>,
    next_ticket: u64,
    idle: AutoLockIdle,
    last_read: Option<Instant>,
    /// Counts [`VaultHelpers::lock_all`], so an unlock whose helper was
    /// started before a lock never installs it (review S4).
    locks: u64,
}

/// When an unlock started: how many times every vault had been locked, and
/// the time. Take it before starting the unlock's helper. An unlock whose
/// start is older than a lock of every vault is cancelled, so a lock that
/// came while the helper started wins.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct UnlockStart {
    locks: u64,
    now: Instant,
}

/// Every vault this computer knows, and the helpers of those unlocked.
/// Shared between threads; see the module's notes on locking.
pub struct VaultHelpers {
    /// The vaults this computer maps. A person can change the mappings
    /// while helpers run ([`VaultHelpers::set_known`]).
    known: Mutex<BTreeSet<VaultId>>,
    inner: Mutex<Inner>,
}

impl fmt::Debug for VaultHelpers {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("VaultHelpers")
            .field("known", &*locked(&self.known))
            .field("unlocked", &self.unlocked())
            .finish_non_exhaustive()
    }
}

fn locked<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    // Every change under these locks is a single insert or remove, so a
    // poisoned lock still holds consistent state.
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Ends a helper that was taken out of the map. A `bw` helper that is not
/// busy runs `bw lock` first, on its own thread, within a short deadline;
/// anything else is stopped at once.
fn retire(vault: &VaultId, slot: Slot) {
    let idle = matches!(vault, VaultId::Vaultwarden(_))
        && slot.channel.try_lock().is_ok_and(|mut channel| {
            channel.set_deadline(BW_LOCK_DEADLINE);
            true
        });
    if idle {
        thread::spawn(move || {
            if let Ok(mut channel) = slot.channel.try_lock() {
                let _ = channel.request(Op::BwLock, None);
            }
            slot.stopper.stop();
        });
        return;
    }
    slot.stopper.stop();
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
            known: Mutex::new(known),
            inner: Mutex::new(Inner {
                open: BTreeMap::new(),
                unlocking: BTreeMap::new(),
                next_ticket: 1,
                idle,
                last_read: None,
                locks: 0,
            }),
        }
    }

    /// The vaults this computer maps changed: a vault no longer in `known`
    /// is `NotMapped` from now on. The caller locks each vault whose mapping
    /// changed or went, so no helper keeps a database or account that the
    /// person moved away from.
    pub fn set_known(&self, known: BTreeSet<VaultId>) {
        *locked(&self.known) = known;
    }

    /// Whether `vault` is unlocked.
    #[must_use]
    pub fn status(&self, vault: &VaultId) -> VaultStatus {
        if locked(&self.inner).open.contains_key(vault) {
            VaultStatus::Unlocked
        } else {
            VaultStatus::Locked
        }
    }

    /// Take this before starting an unlock's helper, and give it to the
    /// unlock: every vault locked since then cancels it. `now` counts as the
    /// last vault read once it unlocks.
    #[must_use]
    pub fn unlock_start(&self, now: Instant) -> UnlockStart {
        UnlockStart {
            locks: locked(&self.inner).locks,
            now,
        }
    }

    /// Records an unlock in progress, so a lock can stop it. `None` if every
    /// vault was locked since `start`: the caller stops the helper and sends
    /// nothing.
    fn begin(&self, vault: &VaultId, channel: &HelperChannel, start: UnlockStart) -> Option<u64> {
        let mut inner = locked(&self.inner);
        if inner.locks != start.locks {
            return None;
        }
        let ticket = inner.next_ticket;
        inner.next_ticket += 1;
        inner
            .unlocking
            .insert(ticket, (vault.clone(), channel.stopper()));
        Some(ticket)
    }

    /// Ends an unlock in progress: installs the helper if nothing locked
    /// the vaults meanwhile, and otherwise stops it.
    fn finish(
        &self,
        ticket: u64,
        vault: &VaultId,
        channel: HelperChannel,
        result: Result<(), UnlockError>,
        now: Instant,
    ) -> Result<(), UnlockError> {
        let mut inner = locked(&self.inner);
        if inner.unlocking.remove(&ticket).is_none() {
            drop(inner);
            channel.stopper().stop();
            return Err(UnlockError::Cancelled);
        }
        if let Err(e) = result {
            drop(inner);
            channel.stopper().stop();
            return Err(e);
        }
        let slot = Slot {
            stopper: channel.stopper(),
            channel: Arc::new(Mutex::new(channel)),
        };
        let replaced = inner.open.insert(vault.clone(), slot);
        inner.last_read = Some(now);
        drop(inner);
        if let Some(old) = replaced {
            retire(vault, old);
        }
        Ok(())
    }

    /// Opens the KDBX database `alias` in the helper on `channel`, with the
    /// password from `password`, a delivery for the channel's value target.
    /// The helper keeps the database; the core keeps nothing of the
    /// password. A lock meanwhile stops the helper at once.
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
        start: UnlockStart,
    ) -> Result<(), UnlockError> {
        let vault = VaultId::Kdbx(alias.to_owned());
        let Some(ticket) = self.begin(&vault, &channel, start) else {
            return cancelled(&channel, password);
        };
        let op = Op::KdbxOpen {
            path: database.path.clone(),
            key_file: database.key_file.clone(),
        };
        let result = expect_done(channel.request(op, Some(password)));
        self.finish(ticket, &vault, channel, result, start.now)
    }

    /// Unlocks the Vaultwarden `account` with the helper on `channel`: sets
    /// up `bw` (which refuses a program that other users can change), logs
    /// in or unlocks with the master password from `password`, and syncs
    /// once. The helper keeps the session key. A lock meanwhile stops the
    /// helper at once.
    ///
    /// # Errors
    ///
    /// See [`UnlockError`]; the helper is stopped.
    pub fn unlock_vaultwarden(
        &self,
        vault: &VaultId,
        account: &VaultwardenAccount,
        bw: &BwPaths<'_>,
        mut channel: HelperChannel,
        password: Delivery,
        start: UnlockStart,
    ) -> Result<(), UnlockError> {
        let Some(ticket) = self.begin(vault, &channel, start) else {
            return cancelled(&channel, password);
        };
        let result = unlock_bw(account, bw, &mut channel, password, BwLogin::Allowed);
        self.finish(ticket, vault, channel, result, start.now)
    }

    /// The same as [`VaultHelpers::unlock_vaultwarden`] for a quick unlock:
    /// the password came from the Keychain, not the keyboard, so it only
    /// ever goes to `bw unlock`. When `bw` is logged out, for example after
    /// a logout or with two-step login, nothing is sent and the person types
    /// the password (ADR 0004, decided on 2026-12-03).
    ///
    /// # Errors
    ///
    /// [`UnlockError::NeedsLogin`], or as [`VaultHelpers::unlock_vaultwarden`];
    /// the helper is stopped.
    pub fn quick_unlock_vaultwarden(
        &self,
        vault: &VaultId,
        account: &VaultwardenAccount,
        bw: &BwPaths<'_>,
        mut channel: HelperChannel,
        password: Delivery,
        start: UnlockStart,
    ) -> Result<(), UnlockError> {
        let Some(ticket) = self.begin(vault, &channel, start) else {
            return cancelled(&channel, password);
        };
        let result = unlock_bw(account, bw, &mut channel, password, BwLogin::NotAllowed);
        self.finish(ticket, vault, channel, result, start.now)
    }

    /// Locks one vault: its helper ends, and an unlock of it in progress is
    /// stopped. Never waits for a helper.
    pub fn lock(&self, vault: &VaultId) {
        let mut inner = locked(&self.inner);
        let slot = inner.open.remove(vault);
        let stopped: Vec<u64> = inner
            .unlocking
            .iter()
            .filter(|(_, (v, _))| v == vault)
            .map(|(ticket, _)| *ticket)
            .collect();
        let unlocking: Vec<Stopper> = stopped
            .iter()
            .filter_map(|t| inner.unlocking.remove(t).map(|(_, s)| s))
            .collect();
        drop(inner);
        for stopper in unlocking {
            stopper.stop();
        }
        if let Some(slot) = slot {
            retire(vault, slot);
        }
    }

    /// Locks every vault and stops every unlock in progress: when a person
    /// asks, the screen locks, the person logs out or the computer sleeps
    /// (decided on 2026-12-02). Never waits for a helper.
    pub fn lock_all(&self) {
        let mut inner = locked(&self.inner);
        let open = std::mem::take(&mut inner.open);
        let unlocking = std::mem::take(&mut inner.unlocking);
        inner.last_read = None;
        inner.locks += 1;
        drop(inner);
        for (_, stopper) in unlocking.into_values() {
            stopper.stop();
        }
        for (vault, slot) in open {
            retire(&vault, slot);
        }
    }

    /// Changes the idle time; it counts from the last vault read.
    pub fn set_idle(&self, idle: AutoLockIdle) {
        locked(&self.inner).idle = idle;
    }

    /// The idle time.
    #[must_use]
    pub fn idle(&self) -> AutoLockIdle {
        locked(&self.inner).idle
    }

    /// Locks every vault if none was read for the idle time, and locks a
    /// vault whose helper sent something nobody asked for or ended. Returns
    /// whether a vault locked. Never waits for a helper: one that is busy
    /// is checked next time.
    pub fn expire(&self, now: Instant) -> bool {
        let inner = locked(&self.inner);
        let idle = inner
            .last_read
            .is_some_and(|last| now.saturating_duration_since(last) >= inner.idle.duration());
        if idle {
            drop(inner);
            self.lock_all();
            return true;
        }
        let quiet: Vec<(VaultId, Arc<Mutex<HelperChannel>>)> = inner
            .open
            .iter()
            .map(|(v, slot)| (v.clone(), Arc::clone(&slot.channel)))
            .collect();
        drop(inner);
        let mut any = false;
        for (vault, channel) in quiet {
            let broken = channel.try_lock().is_ok_and(|mut c| !c.check_idle());
            if broken {
                self.drop_if_same(&vault, &channel);
                any = true;
            }
        }
        any
    }

    /// Removes and stops `vault`'s helper if it is still `channel`'s.
    fn drop_if_same(&self, vault: &VaultId, channel: &Arc<Mutex<HelperChannel>>) {
        let mut inner = locked(&self.inner);
        let same = inner
            .open
            .get(vault)
            .is_some_and(|slot| Arc::ptr_eq(&slot.channel, channel));
        if same && let Some(slot) = inner.open.remove(vault) {
            drop(inner);
            slot.stopper.stop();
        }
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
        match reply.outcome {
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
        locked(&self.inner).open.keys().cloned().collect()
    }

    /// Sends one request that takes no value to `vault`'s helper, holding
    /// only that helper's lock. A broken channel locks that vault. If the
    /// vault was locked meanwhile, the answer, and any value in it, is
    /// dropped.
    fn ask(&self, vault: &VaultId, op: Op) -> Result<leyline_helpers::Reply, VaultError> {
        let (channel, stopper) = {
            let inner = locked(&self.inner);
            let Some(slot) = inner.open.get(vault) else {
                return Err(VaultError::Locked);
            };
            (Arc::clone(&slot.channel), slot.stopper.clone())
        };
        let reply = locked(&channel).request(op, None);
        if stopper.is_stopped() {
            return Err(VaultError::Locked);
        }
        reply.map_err(|_| {
            self.drop_if_same(vault, &channel);
            VaultError::Unavailable
        })
    }

    /// Reads a value with `permit`; see [`Vault::read`].
    fn read_value(&self, permit: Permit, item: &VaultItem) -> Result<Delivery, VaultError> {
        let vault = VaultId::of(item);
        let Some(reference) = vault_ref(item) else {
            return Err(VaultError::Missing);
        };
        let reply = self.ask(&vault, Op::Read { reference })?;
        match (reply.outcome, reply.value) {
            (Outcome::Value, Some(value)) => {
                locked(&self.inner).last_read = Some(Instant::now());
                Ok(Delivery::seal(permit, value))
            }
            (Outcome::Error { code }, _) => Err(vault_error(&code)),
            _ => Err(VaultError::Unavailable),
        }
    }
}

/// An unlock that a lock overtook: its helper is stopped and gets nothing.
fn cancelled(channel: &HelperChannel, password: Delivery) -> Result<(), UnlockError> {
    let _ = password.cancel();
    channel.stopper().stop();
    Err(UnlockError::Cancelled)
}

/// Whether an unlock may log `bw` in with the password.
#[derive(Clone, Copy, PartialEq, Eq)]
enum BwLogin {
    /// A typed password: `bw login` when it is logged out.
    Allowed,
    /// A quick unlock: only `bw unlock`.
    NotAllowed,
}

/// The steps of unlocking `bw`, on a channel not yet installed.
fn unlock_bw(
    account: &VaultwardenAccount,
    bw: &BwPaths<'_>,
    channel: &mut HelperChannel,
    password: Delivery,
    login: BwLogin,
) -> Result<(), UnlockError> {
    let start = Op::BwStart {
        program: bw.program.to_string_lossy().into_owned(),
        root: bw.root.to_string_lossy().into_owned(),
        ca_file: account.ca_file.clone(),
    };
    if let Err(e) = expect_done(channel.request(start, None)) {
        let _ = password.cancel();
        return Err(e);
    }
    let Ok(status) = channel.request(Op::BwStatus, None) else {
        let _ = password.cancel();
        return Err(UnlockError::Unavailable);
    };
    let logged_in =
        !matches!(&status.outcome, Outcome::Status { status } if status == "unauthenticated");
    if logged_in {
        expect_done(channel.request(Op::BwUnlock, Some(password)))?;
    } else if login == BwLogin::NotAllowed {
        let _ = password.cancel();
        return Err(UnlockError::NeedsLogin);
    } else {
        let server = Op::BwServer {
            url: account.server.clone(),
        };
        if let Err(e) = expect_done(channel.request(server, None)) {
            let _ = password.cancel();
            return Err(e);
        }
        let login = Op::BwLogin {
            email: account.email.clone(),
        };
        expect_done(channel.request(login, Some(password)))?;
    }
    // An offline sync leaves the last copy; it does not stop unlocking.
    let _ = channel.request(Op::BwSync, None);
    Ok(())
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
        if !locked(&self.known).contains(&vault) {
            return RefState::NotMapped;
        }
        let Some(reference) = vault_ref(item) else {
            return RefState::NotMapped;
        };
        match self.ask(&vault, Op::State { reference }).map(|r| r.outcome) {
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
        self.read_value(permit, item)
    }
}

/// The same through a shared reference: `VaultHelpers` is shared between
/// threads (in an `Arc`), and a read only holds its helper's own lock.
impl VaultView for &VaultHelpers {
    fn state(&self, item: &VaultItem) -> RefState {
        (**self).state(item)
    }
}

impl Vault for &VaultHelpers {
    fn read(&mut self, permit: Permit, item: &VaultItem) -> Result<Delivery, VaultError> {
        self.read_value(permit, item)
    }
}
