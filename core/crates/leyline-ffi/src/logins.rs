//! Choosing logins and unlocking vaults, for the shell (ADR 0004).
//!
//! **Every call here is a person's action**: no function takes a caller,
//! so the shell cannot claim to be a plan, a connector or anything else
//! (B3.6). **No function returns a secret value**, its length or whether it
//! has control characters; a password the person types goes in once, as
//! bytes, and is sealed at once (O18: the shell clears what it can, best
//! effort). The one exception is `fill_web`, which gives a ready web
//! attempt's password once to the shell's `WebFillSink`, because a page can
//! take a value only from the shell (ADR 0004, "Web logins").
//!
//! **Worker-only:** `open_logins`, every unlock, `connect`, `try_again`,
//! `log_in_as`, `choose`, `manual_login`, `manual_key`, `confirm_emergency_connection`,
//! `picker_search`, `hand_password`, `fill_web`, `finish_attempt`, `vault_settings`,
//! `set_vault_mapping`, `remove_vault_mapping` and the slot calls
//! (`login_slots`, `set_login_slot`, `remove_login_slot`,
//! `set_separate_login`, `remove_separate_login`) read the keychain
//! or ask a vault helper, which can take seconds (Argon2, `bw`). The shell calls them off its main thread
//! (S11). Every other call except those below waits for `Logins`' own
//! lock, which those calls hold, so it is worker-only too.
//!
//! **Main thread allowed:** `lock_all`, `tick`, `set_auto_lock_minutes` and
//! the free functions `check_vault_mapping` and `check_slot_login` never wait for a helper or for another call: the vaults and the typed
//! passwords have their own locks, held only for a moment. Locking stops
//! each helper at once, also in the middle of an unlock or a search, and
//! an unlock in progress then fails as `Cancelled` and unlocks nothing.
//! (`bw lock` still runs, on its own thread, for a `bw` helper that was not
//! busy.)

use std::collections::{BTreeMap, BTreeSet};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use leyline_core::model::{Id, Protocol};
use leyline_core::{
    AccessKey, AgentView, Binding, Caller, ConnectionId, Credential, EmergencyMemory, KdbxDatabase,
    LocalState, LocalStateStore, LoginChooser, LoginOrigin, MappingField, MappingProblem,
    MetadataText, MethodMapping, MethodsOn, Next, Opened, PersonAction, Picked, PickerReason,
    Purpose, ReadyAttempt, RefusedReason, Request, StoreError, StoreKey, Target, TargetIdentity,
    TypedPasswordsHandle, UnlockError, UsableLogin, VaultHelpers, VaultId, VaultItem, VaultMapping,
    VaultStatus, VaultwardenAccount, WorkspaceMode, WorkspacePlace,
};
use leyline_core::{AttemptResult, AttemptTicket};
use leyline_helpers::askpass::{AskpassHandoff, DEFAULT_WAIT};
use leyline_helpers::start_vault_helper;
use leyline_sealed::{
    Delivery, Outcome as Delivered, PermitIssuer, Receipt, Sealed, TargetId, TargetSink,
};

use crate::OpenWorkspace;
use crate::types::AccessProtocol;

mod last_access;
mod reachability;
mod slots;
pub use slots::*;

/// Each load of a workspace for logins has its own generation, so a token
/// or permit of an earlier one is never used.
static GENERATION: AtomicU64 = AtomicU64::new(1);

/// The target that unlocking deliveries name: the channel to a helper.
const HELPER_CHANNEL: TargetId = TargetId::from_digest([0x48; 32]);

/// How long one request to a vault helper may take.
const HELPER_DEADLINE: Duration = Duration::from_mins(2);

/// The platform keychain, which the shell implements: the Keychain on
/// macOS (decided on 2026-12-02, O10). It stores one item per location, and
/// one per workspace id naming where it was last opened; the core gives the
/// service, account and label.
#[uniffi::export(with_foreign)]
pub trait KeychainStore: Send + Sync {
    /// The item's bytes, or `None` if there is none.
    ///
    /// # Errors
    ///
    /// If the keychain cannot be read, for example while it is locked.
    fn load(&self, service: String, account: String) -> Result<Option<Vec<u8>>, KeychainError>;

    /// Replaces the item's bytes, or creates it.
    ///
    /// # Errors
    ///
    /// If the keychain cannot be written.
    fn save(
        &self,
        service: String,
        account: String,
        label: String,
        bytes: Vec<u8>,
    ) -> Result<(), KeychainError>;
}

/// The keychain failed.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Error)]
pub enum KeychainError {
    /// It could not be read or written; the message is for people.
    Failed {
        /// What happened.
        message: String,
    },
}

impl std::fmt::Display for KeychainError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            KeychainError::Failed { message } => f.write_str(message),
        }
    }
}

impl std::error::Error for KeychainError {}

pub(crate) struct Keychain(pub(crate) Arc<dyn KeychainStore>);

impl LocalStateStore for Keychain {
    fn load(&self, key: &StoreKey) -> Result<Option<Vec<u8>>, StoreError> {
        self.0
            .load(key.service.to_owned(), key.account.clone())
            .map_err(|e| StoreError(e.to_string()))
    }

    fn save(&mut self, key: &StoreKey, bytes: &[u8]) -> Result<(), StoreError> {
        self.0
            .save(
                key.service.to_owned(),
                key.account.clone(),
                key.label.clone(),
                bytes.to_vec(),
            )
            .map_err(|e| StoreError(e.to_string()))
    }
}

/// Where the helper programs are, from the app's bundle and settings.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct HelperPaths {
    /// The `leyline-vault-helper` program.
    pub vault_helper: String,
    /// The `bw` program, from the settings (O4); `None` if not set.
    pub bw_program: Option<String>,
    /// The app's private folder for `bw`'s data. Each Vaultwarden account
    /// gets its own folder inside it (`VaultwardenAccount::bw_folder`).
    pub bw_data: String,
}

/// Why logins could not be opened, or a change not saved.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Error)]
pub enum LoginsError {
    /// The workspace has no readable id.
    NoWorkspaceId,
    /// Local state cannot be read, or was not saved; nothing is chosen
    /// automatically.
    LocalState {
        /// What happened.
        message: String,
    },
    /// The token is unknown, already used, or from an earlier load.
    UnknownToken,
    /// The automatic lock time is outside 1 to 240 minutes.
    AutoLockOutOfRange,
}

impl std::fmt::Display for LoginsError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            LoginsError::NoWorkspaceId => f.write_str("the workspace has no id"),
            LoginsError::LocalState { message } => write!(f, "local state: {message}"),
            LoginsError::UnknownToken => f.write_str("the step is no longer valid"),
            LoginsError::AutoLockOutOfRange => {
                f.write_str("the automatic lock time is 1 to 240 minutes")
            }
        }
    }
}

impl std::error::Error for LoginsError {}

/// Why a vault was not unlocked.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Error)]
pub enum UnlockFailure {
    /// This computer maps no such vault.
    NotMapped,
    /// The `bw` program is not set.
    NoBwProgram,
    /// The password or key file is wrong.
    WrongPassword,
    /// The `bw` program, or a folder on its path, can be changed by other
    /// users.
    ProgramUnsafe,
    /// The helper could not be started, or stopped answering.
    Unavailable,
    /// The vault refused, with this fixed code.
    Refused {
        /// The code.
        code: String,
    },
    /// The vaults were locked while unlocking; nothing is unlocked.
    Cancelled,
    /// A quick unlock only: `bw` is logged out and needs `login`, which
    /// takes a typed password (ADR 0004). Nothing was sent.
    NeedsTypedPassword,
    /// A quick unlock only: the vault is no longer mapped where its item
    /// was named for. Nothing was sent.
    MappingChanged,
}

impl std::fmt::Display for UnlockFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for UnlockFailure {}

/// What the route checks found for the target. Its SSH host key is not
/// here: the shell reports it with `Logins::host_key_confirmed` for the
/// same connection, once it is confirmed, so a host key can never be passed
/// along without that step (decided on 2026-12-02).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct TargetCheck {
    /// The address the program will connect to.
    pub address: String,
    /// The port it will use.
    pub port: u16,
    /// The fingerprints of the keys in the SSH agent.
    pub agent_keys: Vec<String>,
}

/// Untrusted text with its flags (S6).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ShownText {
    /// The text, cut to 256 characters.
    pub text: String,
    /// Whether it was cut.
    pub cut: bool,
    /// Whether it holds control, invisible or direction-changing characters.
    pub suspicious: bool,
}

impl From<MetadataText> for ShownText {
    fn from(m: MetadataText) -> Self {
        ShownText {
            text: m.text,
            cut: m.cut,
            suspicious: m.suspicious,
        }
    }
}

fn shown(text: &str) -> ShownText {
    MetadataText::new(text).into()
}

/// What a confirmation screen shows of a binding.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct BindingSummary {
    /// The access entry's id.
    pub access: String,
    /// The access entry's protocol: a slot's password now goes to SSH,
    /// web and RDP entries, so the screen says which (ADR 0028).
    pub protocol: AccessProtocol,
    /// For a web entry, the origin the password is filled in at, with its
    /// scheme, such as `https://192.0.2.10:8443`; the default port is left
    /// out, as a browser writes an origin. `None` for other protocols.
    pub origin: Option<String>,
    /// Where the connection goes.
    pub address: String,
    /// The port.
    pub port: u16,
    /// The account.
    pub account: ShownText,
    /// The method: `password`, `key`, `certificate` or `kerberos`.
    pub method: String,
    /// What it uses: `vault`, `slot`, `key`, `certificate` or `ticket`.
    /// The shell names it in the person's language.
    pub credential_kind: String,
    /// Which one: the vault and its item, the slot, the key's
    /// fingerprint, the certificate's key id or the ticket's principal.
    /// Names and identifiers only, no words to translate.
    pub credential: String,
    /// Whether the target has no identity that can be verified.
    pub unverified_target: bool,
    /// Whether it is emergency access.
    pub emergency: bool,
}

/// The next step for the shell.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum LoginStep {
    /// One screen and one click confirm the binding and the first use on
    /// this target; then call `confirm_binding(token)` and connect again.
    Confirm {
        /// For `confirm_binding`.
        token: u64,
        /// What the screen shows.
        summary: BindingSummary,
    },
    /// A person confirms a connection with emergency access; then call
    /// `confirm_emergency_connection(token)`, which returns the next step.
    /// On the first use the same screen shows `binding`, which that click
    /// also confirms: there is no separate `Confirm` (issue #5).
    ConfirmEmergency {
        /// For `confirm_emergency_connection`.
        token: u64,
        /// The target's address.
        target: String,
        /// The port.
        port: u16,
        /// The account.
        account: ShownText,
        /// The access entry.
        access: String,
        /// The binding the same click confirms, when this use is not bound
        /// yet.
        binding: Option<BindingSummary>,
    },
    /// The vault must be unlocked first.
    Unlock {
        /// `kdbx:<alias>` or `vaultwarden`.
        vault: String,
    },
    /// The picker opens, with why.
    Picker {
        /// A stable code, such as `stopped` or `item-user-differs`.
        reason: String,
        /// A user name to fill in.
        prefill_user: Option<String>,
        /// For `slot-not-mapped`: the personal login slot that is not set
        /// up on this computer, so the shell can offer to set it up.
        slot: Option<String>,
    },
    /// The person types the password, then calls `manual_login`.
    TypePassword {
        /// The user name.
        user: String,
    },
    /// Nothing is sent, with why: a stable code.
    Refused {
        /// The code.
        reason: String,
    },
    /// One attempt is ready: the shell starts the program with exactly this
    /// user name and method. A password goes only through `hand_password`;
    /// a key is the agent's. Afterwards `finish_attempt(token, result)`
    /// records the server's answer; `cancel_attempt(token)` drops an
    /// attempt that was never started.
    Ready {
        /// For `hand_password`, `finish_attempt` or `cancel_attempt`.
        token: u64,
        /// The one user name and method.
        attempt: AttemptInfo,
    },
}

/// What a ready attempt uses, without any value.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct AttemptInfo {
    /// The exact user name, for the program's arguments.
    pub user: String,
    /// The same, for people (S6).
    pub shown_user: ShownText,
    /// `password` or `key`.
    pub method: String,
    /// The key's fingerprint, for `key`.
    pub key_fingerprint: Option<String>,
    /// Whether Leyline delivers a password (from a vault, or typed in
    /// Leyline) through `hand_password`.
    pub delivers_password: bool,
    /// Whether the password is one the person typed for this connection.
    pub typed: bool,
    /// Whether it is emergency access.
    pub emergency: bool,
}

/// The server's answer to one attempt, as the shell read it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum LoginResult {
    /// The login worked.
    Accepted,
    /// The server rejected it.
    Rejected,
    /// Not known, for example the connection dropped: treated as rejected.
    Unknown,
}

/// What recording an attempt did.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct AttemptRecord {
    /// Whether the entry is now stopped: nothing tries it again by itself.
    pub stopped: bool,
    /// Whether nothing was recorded, because no password left Leyline
    /// (the program ended before asking for it).
    pub nothing_sent: bool,
    /// Set when emergency access worked: for the reminder that rules may
    /// require changing the password.
    pub emergency_use: Option<EmergencyUseInfo>,
}

/// A use of emergency access that worked.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct EmergencyUseInfo {
    /// The access entry.
    pub access: String,
    /// The account.
    pub account: ShownText,
    /// Where the connection went.
    pub address: String,
    /// The port it went to.
    pub port: u16,
    /// `password` or `key`.
    pub method: String,
}

/// Why a password was not handed to the program. Nothing was sent.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Error)]
pub enum HandFailure {
    /// The token is unknown, already used, or not a password attempt.
    UnknownToken,
    /// The vault is locked now.
    Locked,
    /// The item is missing, deleted or ambiguous now.
    Missing,
    /// The binding or workspace changed since the attempt was chosen.
    Stale,
    /// The vault or the typed password cannot be reached.
    Unavailable,
    /// The private socket for the askpass helper could not be made.
    Socket,
    /// The page, or Leyline's window for HTTP authentication, did not take
    /// the password (`WebFillSink::fill` returned false): its checks
    /// refused at the last moment. Nothing is recorded.
    NotFilled,
    /// Auto's attempt, but a password was already filled on this
    /// connection: nothing was read, the attempt is dropped, and a person
    /// chooses a login (ADR 0004: auto fills once per connection).
    AlreadyFilled,
    /// `hand_rdp_password` only: the key that the session matched is not
    /// the one the attempt was chosen for, or this session attempt already
    /// had the password. Nothing was read.
    NotMatched,
    /// `hand_rdp_password` only: the descriptor is not an anonymous pipe,
    /// or the password could not be written into it whole.
    Pipe,
}

impl std::fmt::Display for HandFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for HandFailure {}

/// Where `fill_web` puts a web login's password: the shell's fill of the
/// page (its script in Leyline's own content world), or the secure field of
/// Leyline's own window for HTTP authentication. Implemented by the shell.
///
/// `fill` gets the value once, makes its last checks, puts it in and
/// returns whether it did; it keeps nothing and logs nothing. **The bytes
/// cross into the shell:** the buffer that carries them and the shell's
/// copies (a Swift string for `WebKit`, the field's text) are not cleared by Leyline, and the
/// page can read the value as soon as it is filled (ADR 0004, threat
/// model). This is the only call that gives the shell a secret, and only
/// for a ready web attempt.
#[uniffi::export(with_foreign)]
pub trait WebFillSink: Send + Sync {
    /// Puts `password` in; `true` if it was put in. Runs on the caller's
    /// worker thread.
    fn fill(&self, password: Vec<u8>) -> bool;
}

/// A `TargetSink` for one web attempt: the shell's fill, under the target
/// of the attempt's permit.
struct PageSink<'a> {
    target: TargetId,
    page: &'a dyn WebFillSink,
}

impl TargetSink for PageSink<'_> {
    fn target(&self) -> TargetId {
        self.target
    }

    fn accept(&mut self, value: &[u8]) -> std::io::Result<()> {
        if self.page.fill(value.to_vec()) {
            Ok(())
        } else {
            Err(std::io::ErrorKind::Other.into())
        }
    }
}

fn hand_failure(e: leyline_core::VaultError) -> HandFailure {
    match e {
        leyline_core::VaultError::Locked => HandFailure::Locked,
        leyline_core::VaultError::Missing
        | leyline_core::VaultError::Deleted
        | leyline_core::VaultError::Ambiguous => HandFailure::Missing,
        leyline_core::VaultError::Stale => HandFailure::Stale,
        _ => HandFailure::Unavailable,
    }
}

/// The pipe that an RDP session reads its password from: the write end,
/// which the shell owns and closes. What is checked: the descriptor is a
/// FIFO on the device of anonymous pipes, so a descriptor of another file
/// or a named FIFO (which any process of the user could open and read)
/// never gets the value. Only a value that the helper can pass on whole as
/// a C string goes, without a zero byte or a line break.
///
/// What is not checked: that the pipe was made for this hand-off. An
/// anonymous pipe carries no mark of who made it or who reads it, so any
/// anonymous pipe the app holds passes (`Logins::hand_rdp_password`); a
/// pipe that the core makes itself is #81. The uid check in
/// `is_anonymous_pipe` does not narrow this on macOS, see there.
struct PipeSink {
    target: TargetId,
    fd: i32,
}

impl PipeSink {
    fn new(target: TargetId, fd: i32) -> PipeSink {
        PipeSink { target, fd }
    }
}

impl TargetSink for PipeSink {
    fn target(&self) -> TargetId {
        self.target
    }

    fn accept(&mut self, value: &[u8]) -> std::io::Result<()> {
        use std::io::Write;
        if value.is_empty() || value.iter().any(|b| matches!(b, 0 | b'\n' | b'\r')) {
            return Err(std::io::ErrorKind::InvalidData.into());
        }
        if self.fd < 0 {
            return Err(std::io::ErrorKind::InvalidInput.into());
        }
        // Opening `/dev/fd/N` duplicates the shell's descriptor (macOS and
        // Linux), so the duplicate is written to and closed here, never the
        // shell's own, and no `unsafe` is needed.
        let mut file = std::fs::OpenOptions::new()
            .write(true)
            .open(format!("/dev/fd/{}", self.fd))?;
        // The checks read the duplicate, which stays the same file until it
        // is closed, so nothing can change between the checks and the write.
        if !is_anonymous_pipe(&file.metadata()?)? {
            return Err(std::io::ErrorKind::InvalidInput.into());
        }
        file.write_all(value)
    }
}

/// Whether `meta` is of an anonymous pipe: a FIFO on the device of a pipe
/// made here and now. Anonymous pipes live on no file system (device 0 on
/// macOS, the kernel's pipefs on Linux), and a named FIFO lives on the file
/// system of its folder, so the device tells them apart without `unsafe`.
///
/// The uid is compared too, but it means something only on Linux, where
/// a pipefs inode keeps the uid of the process that made it (`fs/pipe.c`,
/// `get_pipe_inode`: `current_fsuid()`; not tested here). On macOS
/// `fstat` of a pipe reports the uid of the caller, not of the maker
/// (XNU `bsd/kern/sys_pipe.c`, `pipe_stat`: `st_uid = kauth_getuid()`,
/// read on 2026-12-10), so there the comparison always passes and a pipe
/// of another user is not told apart.
fn is_anonymous_pipe(meta: &std::fs::Metadata) -> std::io::Result<bool> {
    use std::os::unix::fs::{FileTypeExt, MetadataExt};
    let (reader, _writer) = std::io::pipe()?;
    let own = std::fs::File::from(std::os::fd::OwnedFd::from(reader)).metadata()?;
    Ok(meta.file_type().is_fifo() && meta.dev() == own.dev() && meta.uid() == own.uid())
}

/// Where a workspace was, as local state names it.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PlaceInfo {
    /// The workspace id from `leyline.yml`.
    pub id: String,
    /// `folder`, `git` or `archive`.
    pub mode: String,
    /// Where this computer opened it.
    pub location: String,
}

/// A vault's status for the shell.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct VaultInfo {
    /// `kdbx:<alias>` or `vaultwarden`.
    pub vault: String,
    /// Whether it is unlocked.
    pub unlocked: bool,
}

/// The kind of a vault.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum VaultKind {
    /// A `KeePassXC` (KDBX) database.
    Kdbx,
    /// A Vaultwarden account, through `bw`.
    Vaultwarden,
}

/// Where a vault alias points on this computer: local state, never shared
/// data. Paths are kept exactly as the person chose them.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum VaultMappingValue {
    /// A KDBX database file, and its key file if it has one.
    Kdbx {
        /// The database file.
        path: String,
        /// The key file.
        key_file: Option<String>,
    },
    /// A Vaultwarden server and account.
    Vaultwarden {
        /// The server's address, `https://`.
        server: String,
        /// The account's e-mail address.
        email: String,
        /// A CA file for a server with a self-signed certificate, given only
        /// to `bw`.
        ca_file: Option<String>,
    },
}

impl From<VaultMapping> for VaultMappingValue {
    fn from(mapping: VaultMapping) -> Self {
        match mapping {
            VaultMapping::Kdbx(d) => VaultMappingValue::Kdbx {
                path: d.path,
                key_file: d.key_file,
            },
            VaultMapping::Vaultwarden(a) => VaultMappingValue::Vaultwarden {
                server: a.server,
                email: a.email,
                ca_file: a.ca_file,
            },
        }
    }
}

impl From<VaultMappingValue> for VaultMapping {
    fn from(value: VaultMappingValue) -> Self {
        match value {
            VaultMappingValue::Kdbx { path, key_file } => {
                VaultMapping::Kdbx(KdbxDatabase { path, key_file })
            }
            VaultMappingValue::Vaultwarden {
                server,
                email,
                ca_file,
            } => VaultMapping::Vaultwarden(VaultwardenAccount {
                server,
                email,
                ca_file,
            }),
        }
    }
}

/// One vault in the settings: named by the workspace's references or the
/// person's own choices, or mapped on this computer.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct VaultSetting {
    /// `kdbx:<alias>`, `vaultwarden`, or `vaultwarden:<alias>`.
    pub vault: String,
    /// Its kind.
    pub kind: VaultKind,
    /// The alias; `None` for the default Vaultwarden account.
    pub alias: Option<String>,
    /// Whether the workspace's secret references name it.
    pub named_by_workspace: bool,
    /// Whether the person's own logins on this computer name it.
    pub named_by_own_logins: bool,
    /// Where it points on this computer; `None` if it is not mapped.
    pub mapping: Option<VaultMappingValue>,
    /// Whether it is unlocked now.
    pub unlocked: bool,
    /// The name of its quick unlock item, from where it is mapped
    /// (`VaultMapping::quick_unlock_key`): set for a mapped KDBX vault and
    /// for the Vaultwarden account that `unlock_vaultwarden` opens, which
    /// are the vaults a quick unlock can open.
    pub quick_unlock_key: Option<String>,
}

/// The part of a mapping that a problem is about.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum MappingPart {
    /// The vault's alias.
    Alias,
    /// The database file.
    Database,
    /// The key file.
    KeyFile,
    /// The server's address.
    Server,
    /// The account.
    Email,
    /// The CA file.
    CaFile,
}

impl From<MappingField> for MappingPart {
    fn from(field: MappingField) -> Self {
        match field {
            MappingField::Alias => MappingPart::Alias,
            MappingField::Database => MappingPart::Database,
            MappingField::KeyFile => MappingPart::KeyFile,
            MappingField::Server => MappingPart::Server,
            MappingField::Email => MappingPart::Email,
            MappingField::CaFile => MappingPart::CaFile,
        }
    }
}

/// Why a mapping cannot be used: the core's rules.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum MappingCheck {
    /// The part is empty.
    Empty {
        /// Which part.
        part: MappingPart,
    },
    /// A path that is not a full path (from `/`).
    NotAbsolute {
        /// Which part.
        part: MappingPart,
    },
    /// A control character, such as a line break.
    ControlCharacter {
        /// Which part.
        part: MappingPart,
    },
    /// Too long.
    TooLong {
        /// Which part.
        part: MappingPart,
    },
    /// The server's address is not `https://`.
    NotHttps,
    /// The server's address has no host, or has a user name, a query, a
    /// fragment, a space or a bad port.
    BadServer,
    /// The account is not one e-mail address.
    BadEmail,
    /// The alias is not valid.
    BadAlias,
    /// A mapping of the other kind of vault.
    WrongKind,
}

impl From<MappingProblem> for MappingCheck {
    fn from(problem: MappingProblem) -> Self {
        match problem {
            MappingProblem::Empty(f) => MappingCheck::Empty { part: f.into() },
            MappingProblem::NotAbsolute(f) => MappingCheck::NotAbsolute { part: f.into() },
            MappingProblem::ControlCharacter(f) => {
                MappingCheck::ControlCharacter { part: f.into() }
            }
            MappingProblem::TooLong(f) => MappingCheck::TooLong { part: f.into() },
            MappingProblem::NotHttps => MappingCheck::NotHttps,
            MappingProblem::BadServer => MappingCheck::BadServer,
            MappingProblem::BadEmail => MappingCheck::BadEmail,
            MappingProblem::BadAlias => MappingCheck::BadAlias,
            MappingProblem::WrongKind => MappingCheck::WrongKind,
        }
    }
}

/// Why a mapping was not changed. Nothing changed.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Error)]
pub enum MappingFailure {
    /// The vault's name is not `kdbx:<alias>`, `vaultwarden` or
    /// `vaultwarden:<alias>`.
    UnknownVault,
    /// The mapping breaks a rule.
    Invalid {
        /// Which rule.
        check: MappingCheck,
    },
    /// Local state could not be saved; the mapping is as it was.
    LocalState {
        /// What happened.
        message: String,
    },
}

impl std::fmt::Display for MappingFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for MappingFailure {}

/// What changing a mapping did.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct MappingSaved {
    /// Whether the mapping changed; the same mapping again changes nothing.
    pub changed: bool,
    /// How many confirmed uses of this vault's items were dropped: each asks
    /// a person again (ADR 0004: a new mapping asks again).
    pub dropped_bindings: u32,
}

/// One picker entry: metadata only.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PickerEntry {
    /// `kdbx:<alias>` or `vaultwarden`.
    pub vault: String,
    /// The entry UUID or item id.
    pub id: String,
    /// The title.
    pub title: ShownText,
    /// The user name.
    pub user: Option<ShownText>,
    /// URLs.
    pub urls: Vec<String>,
    /// Whether it is deleted.
    pub deleted: bool,
    /// Fields that can be read as secrets.
    pub secret_fields: Vec<String>,
}

/// Picker results: emergency logins are listed apart (S12).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PickerResults {
    /// Ordinary entries.
    pub entries: Vec<PickerEntry>,
    /// Entries that are a remembered emergency account.
    pub emergency: Vec<PickerEntry>,
}

/// What a person chose in the picker or typed.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum Choice {
    /// A vault entry, with its own user name: the picker never combines
    /// another user name with its password (decided on 2026-12-02). An
    /// entry without a user name asks for manual entry.
    VaultEntry {
        /// `kdbx:<alias>` or `vaultwarden`.
        vault: String,
        /// The entry UUID or item id.
        id: String,
        /// The field.
        field: String,
    },
    /// A key in the agent.
    Key {
        /// Its fingerprint.
        fingerprint: String,
        /// The user name.
        user: String,
    },
}

/// A change to emergency access that waits for a person.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct EmergencyChange {
    /// The resource id.
    pub resource: String,
    /// The access entry.
    pub access: String,
}

/// An event that locks every vault (decided on 2026-12-02).
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum LockEvent {
    /// A person locked them.
    Person,
    /// The screen locked.
    ScreenLocked,
    /// The person logged out.
    LoggedOut,
    /// The computer is going to sleep.
    Sleep,
}

/// A request the shell can repeat: which entry, which connection, which
/// target, and what the person did.
#[derive(Clone)]
struct Ask {
    resource: String,
    access: String,
    connection: u64,
    target: TargetCheck,
    action: PersonAction,
}

enum Pending {
    Binding(Box<Binding>),
    /// The emergency screen, for this ask only; with the binding that the
    /// same click confirms, on the first use.
    Emergency {
        ask: Ask,
        binding: Option<Box<Binding>>,
    },
    /// One attempt; `web` for a web access entry, whose password goes only
    /// through `fill_web`, never to the askpass helper. `auto` when no
    /// person chose the login (connect, try again): such a web attempt
    /// fills a connection only once.
    Ready {
        attempt: Box<ReadyAttempt>,
        web: bool,
        auto: bool,
        /// For an RDP access entry, the TLS key confirmed for the
        /// connection when the attempt was chosen: its password goes only
        /// through `hand_rdp_password`, to a session that matched this key.
        rdp: Option<String>,
    },
    /// An RDP password written into a session's pipe, waiting for the
    /// answer. `session_attempt` is the last session attempt (0 for the
    /// first connection, then each reconnection) that had it.
    Piped {
        ticket: Box<AttemptTicket>,
        receipt: Receipt,
        key: String,
        session_attempt: u32,
    },
    /// A password filled into a page, or into Leyline's own window for
    /// HTTP authentication, waiting for the answer.
    Filled {
        ticket: Box<AttemptTicket>,
        receipt: Receipt,
    },
    /// A password waiting for, or handed to, the askpass helper.
    Handed {
        ticket: Box<AttemptTicket>,
        handoff: AskpassHandoff,
    },
}

impl Pending {
    /// The connection of an RDP attempt whose typed password is kept for
    /// the session's reconnections: the end of the attempt clears it.
    fn carried_typed(&self) -> Option<ConnectionId> {
        match self {
            Self::Piped { ticket, .. } if ticket.attempt().login().mapping.is_none() => {
                Some(ticket.attempt().connection())
            }
            _ => None,
        }
    }

    /// The binding a click on this step would confirm.
    fn binding(&self) -> Option<&Binding> {
        match self {
            Self::Binding(binding) => Some(binding),
            Self::Emergency { binding, .. } => binding.as_deref(),
            _ => None,
        }
    }
}

/// What a confirmation screen shows of `binding`.
fn binding_summary(binding: &Binding, account: MetadataText) -> BindingSummary {
    BindingSummary {
        access: binding.access.clone(),
        protocol: crate::convert::protocol(binding.protocol),
        origin: (binding.protocol == Protocol::Web).then(|| web_origin(binding)),
        address: binding.address.clone(),
        port: binding.port,
        account: account.into(),
        method: method_text(binding.method),
        credential_kind: credential_kind(&binding.credential).to_owned(),
        credential: credential_text(&binding.credential),
        unverified_target: binding.identity == TargetIdentity::NotVerifiable,
        emergency: binding.emergency,
    }
}

/// The origin of a web binding. Only HTTPS gets this far (rule 8b of the
/// chooser refuses a web password without a confirmed TLS key), but the
/// scheme follows the identity, so the screen never claims HTTPS for a
/// target without one.
fn web_origin(binding: &Binding) -> String {
    let (scheme, default) = match binding.identity {
        TargetIdentity::TlsSpki { .. } => ("https", 443),
        _ => ("http", 80),
    };
    let host = if binding.address.contains(':') {
        format!("[{}]", binding.address)
    } else {
        binding.address.clone()
    };
    if binding.port == default {
        format!("{scheme}://{host}")
    } else {
        format!("{scheme}://{host}:{}", binding.port)
    }
}

struct Agent(BTreeSet<String>);

impl AgentView for Agent {
    fn has_key(&self, fingerprint: &str) -> bool {
        self.0.contains(fingerprint)
    }
}

struct State {
    workspace: Arc<OpenWorkspace>,
    store: Keychain,
    opened: Opened,
    chooser: LoginChooser,
    vaults: Arc<VaultHelpers>,
    paths: HelperPaths,
    issuer: PermitIssuer,
    pending: BTreeMap<u64, Pending>,
    next_token: u64,
    /// The generation of this load, for permits.
    generation: u64,
    /// Host keys confirmed for a connection: its address, port and
    /// fingerprint.
    host_keys: BTreeMap<u64, (String, u16, String)>,
    /// TLS keys confirmed for a web connection: its address, port and the
    /// `sha256/…` hash of the key.
    tls_keys: BTreeMap<u64, (String, u16, String)>,
    /// Web connections that already got a password: auto fills once per
    /// connection (ADR 0004).
    filled: BTreeSet<u64>,
    /// Counts changes of vault mappings, so an unlock that started before a
    /// change never keeps the vault open at its old place.
    mapping_epoch: u64,
}

/// Logins for one load of a workspace on this computer.
#[derive(uniffi::Object)]
pub struct Logins {
    state: Mutex<State>,
    /// The same as `state.vaults`, reachable without `state`'s lock, so
    /// locking never waits for a login being chosen.
    vaults: Arc<VaultHelpers>,
    /// The chooser's typed passwords, for the same reason.
    typed: TypedPasswordsHandle,
}

/// Opens logins for `workspace`, opened at `location` (as the shell names
/// it, for example its folder path): loads local state from the keychain,
/// remembers the workspace's emergency marks and saves them first. Every
/// vault starts locked. Worker-only.
///
/// # Errors
///
/// See [`LoginsError`].
#[uniffi::export]
pub fn open_logins(
    workspace: Arc<OpenWorkspace>,
    location: String,
    keychain: Arc<dyn KeychainStore>,
    paths: HelperPaths,
    auto_lock_minutes: u32,
) -> Result<Arc<Logins>, LoginsError> {
    let idle = leyline_core::AutoLockIdle::from_minutes(auto_lock_minutes)
        .map_err(|_| LoginsError::AutoLockOutOfRange)?;
    let core = workspace.view.workspace();
    let id = core.identity().ok_or(LoginsError::NoWorkspaceId)?.0.clone();
    let mode = if core.source_kind() == leyline_core::SourceKind::Archive {
        WorkspaceMode::Archive
    } else if core.is_git_working_tree() {
        WorkspaceMode::Git
    } else {
        WorkspaceMode::Folder
    };
    let place = WorkspacePlace { id, mode, location };
    let mut store = Keychain(keychain);
    let generation = GENERATION.fetch_add(1, Ordering::Relaxed);
    let opened =
        leyline_core::open_for_logins(&mut store, core, &place, generation).map_err(|e| {
            LoginsError::LocalState {
                message: e.to_string(),
            }
        })?;
    let vaults = Arc::new(VaultHelpers::new(known_vaults(&opened.local), idle));
    let mut chooser = LoginChooser::new(MethodsOn::default());
    chooser.set_typed_idle(idle);
    let typed = chooser.typed_passwords();
    Ok(Arc::new(Logins {
        state: Mutex::new(State {
            workspace,
            store,
            opened,
            chooser,
            vaults: Arc::clone(&vaults),
            paths,
            issuer: PermitIssuer::new(),
            pending: BTreeMap::new(),
            next_token: 1,
            generation,
            host_keys: BTreeMap::new(),
            tls_keys: BTreeMap::new(),
            filled: BTreeSet::new(),
            mapping_epoch: 0,
        }),
        vaults,
        typed,
    }))
}

/// The vaults that the helpers can open: each mapped KDBX alias, and the
/// default Vaultwarden account if it is mapped (references name no other
/// Vaultwarden alias yet).
fn known_vaults(local: &LocalState) -> BTreeSet<VaultId> {
    local
        .mapped_vaults()
        .into_iter()
        .filter(|v| !matches!(v, VaultId::Vaultwarden(Some(_))))
        .collect()
}

/// The vault a shell names: `kdbx:<alias>`, `vaultwarden` or
/// `vaultwarden:<alias>`.
fn parse_vault(name: &str) -> Option<VaultId> {
    if let Some(alias) = name.strip_prefix("kdbx:") {
        return Some(VaultId::Kdbx(alias.to_owned()));
    }
    if name == "vaultwarden" {
        return Some(VaultId::Vaultwarden(None));
    }
    name.strip_prefix("vaultwarden:")
        .map(|alias| VaultId::Vaultwarden(Some(alias.to_owned())))
}

fn vault_name(id: &VaultId) -> String {
    match id {
        VaultId::Kdbx(alias) => format!("kdbx:{alias}"),
        VaultId::Vaultwarden(Some(alias)) => format!("vaultwarden:{alias}"),
        VaultId::Vaultwarden(None) => "vaultwarden".to_owned(),
    }
}

fn picker_code(reason: &PickerReason) -> &'static str {
    match reason {
        PickerReason::Stopped => "stopped",
        PickerReason::NothingToUse => "nothing-to-use",
        PickerReason::SuggestionUnknown => "suggestion-unknown",
        PickerReason::SlotNotMapped(_) => "slot-not-mapped",
        PickerReason::MethodNotInSlot(_) => "method-not-in-slot",
        PickerReason::SlotHasNoMethod => "slot-has-no-method",
        PickerReason::UserOnly => "user-only",
        PickerReason::NoUserName => "no-user-name",
        PickerReason::ItemUserDiffers => "item-user-differs",
        PickerReason::ItemMissing => "item-missing",
        PickerReason::ItemDeleted => "item-deleted",
        PickerReason::ItemAmbiguous => "item-ambiguous",
        PickerReason::VaultNotMapped => "vault-not-mapped",
        PickerReason::VaultUnavailable => "vault-unavailable",
        PickerReason::ChooseAgain => "choose-again",
        PickerReason::MethodOff(_) => "method-off",
        PickerReason::PasswordOnly(_) => "password-only",
        PickerReason::KeyNotInAgent => "key-not-in-agent",
        PickerReason::PersonAsked => "person-asked",
    }
}

fn refused_code(reason: &RefusedReason) -> &'static str {
    match reason {
        RefusedReason::SudoOff => "sudo-off",
        RefusedReason::WebIdentityNotConfirmed => "web-identity-not-confirmed",
        RefusedReason::RdpIdentityNotConfirmed => "rdp-identity-not-confirmed",
        RefusedReason::WebOnlyForAPerson => "web-only-for-a-person",
        RefusedReason::PlainTextTypedOnly => "plain-text-typed-only",
        RefusedReason::OpensOutsideLeyline => "opens-outside-leyline",
        RefusedReason::NoLogin => "no-login",
        RefusedReason::NoSuchAccess => "no-such-access",
        RefusedReason::Stopped => "stopped",
        RefusedReason::EmergencyNeverAutomatic => "emergency-never-automatic",
        RefusedReason::ProgramTakesNoPassword => "program-takes-no-password",
        RefusedReason::HostKeyNotConfirmed => "host-key-not-confirmed",
        RefusedReason::NotObserved => "not-observed",
        RefusedReason::NeedsPerson(_) => "needs-person",
    }
}

fn credential_kind(credential: &Credential) -> &'static str {
    match credential {
        Credential::Vault { item } => match item.reference() {
            leyline_core::model::SecretRef::Local { .. } => "slot",
            _ => "vault",
        },
        Credential::Key { .. } => "key",
        Credential::Certificate(_) => "certificate",
        Credential::Ticket { .. } => "ticket",
    }
}

/// The part of what a login uses that needs no translation: the shell puts
/// the word for `credential_kind` before it.
fn credential_text(credential: &Credential) -> String {
    match credential {
        Credential::Vault { item } => match item.reference() {
            leyline_core::model::SecretRef::Keepass {
                database, entry, ..
            } => {
                format!("KeePassXC {database} {}", entry.0)
            }
            leyline_core::model::SecretRef::Vaultwarden { item, .. } => {
                format!("Vaultwarden {}", item.0)
            }
            leyline_core::model::SecretRef::Local { slot } => slot.clone(),
        },
        Credential::Key { fingerprint } => fingerprint.clone(),
        Credential::Certificate(identity) => identity.key_id.clone(),
        Credential::Ticket { principal, .. } => principal.clone(),
    }
}

fn method_text(method: leyline_core::model::LoginMethod) -> String {
    format!("{method:?}").to_lowercase()
}

impl State {
    fn token(&mut self, pending: Pending) -> u64 {
        let token = self.next_token;
        self.next_token += 1;
        self.pending.insert(token, pending);
        token
    }

    #[expect(
        clippy::too_many_lines,
        reason = "one step per core answer, read in one place"
    )]
    fn step(&mut self, ask: &Ask) -> LoginStep {
        let workspace = Arc::clone(&self.workspace);
        let core = workspace.view.workspace();
        let resource = core
            .documents()
            .iter()
            .find(|d| d.path == ask.resource)
            .and_then(|d| d.object_file())
            .and_then(|f| f.id())
            .and_then(|id| core.resolve_resource(&Id(id.to_owned())).ok());
        let Some(resource) = resource else {
            return LoginStep::Refused {
                reason: "no-such-access".to_owned(),
            };
        };
        let target = Target {
            address: ask.target.address.clone(),
            port: ask.target.port,
            route: None,
            peer: None,
            // Only a host key or TLS key confirmed for this connection,
            // address and port counts.
            identity: self.identity(ask),
        };
        let web = is_web(&resource, &ask.access);
        let rdp = is_rdp(&resource, &ask.access).then(|| match &target.identity {
            TargetIdentity::TlsSpki { hash } => hash.clone(),
            _ => String::new(),
        });
        if web && self.already_filled(ask) {
            return already_filled();
        }
        let agent = Agent(ask.target.agent_keys.iter().cloned().collect());
        let place = self.opened.local.workspace.clone();
        let request = Request {
            resource: &resource,
            access: &ask.access,
            target: &target,
            place: &place,
            observed: &self.opened.observed,
            caller: Caller::Person(ask.action.clone()),
            purpose: Purpose::Login,
            connection: ConnectionId(ask.connection),
        };
        let next = self
            .chooser
            .next(&self.opened.local, &request, &*self.vaults, &agent);
        match next {
            Next::Confirm {
                binding, account, ..
            } => {
                let summary = binding_summary(&binding, account);
                let token = self.token(Pending::Binding(Box::new(binding)));
                LoginStep::Confirm { token, summary }
            }
            Next::ConfirmEmergency {
                screen, binding, ..
            } => {
                let summary = binding
                    .as_ref()
                    .map(|b| binding_summary(b, screen.account.clone()));
                let token = self.token(Pending::Emergency {
                    ask: ask.clone(),
                    binding: binding.map(Box::new),
                });
                LoginStep::ConfirmEmergency {
                    token,
                    target: screen.target,
                    port: screen.port,
                    account: screen.account.into(),
                    access: screen.access,
                    binding: summary,
                }
            }
            Next::Unlock { vault } => LoginStep::Unlock {
                vault: vault_name(&vault),
            },
            Next::Picker {
                reason,
                prefill_user,
            } => LoginStep::Picker {
                reason: picker_code(&reason).to_owned(),
                prefill_user,
                slot: match &reason {
                    PickerReason::SlotNotMapped(slot) => Some(slot.clone()),
                    _ => None,
                },
            },
            Next::TypePassword { user, .. } => LoginStep::TypePassword { user },
            Next::Refused(reason) => LoginStep::Refused {
                reason: refused_code(&reason).to_owned(),
            },
            Next::Ready(attempt) => {
                let info = attempt_info(&attempt);
                let token = self.token(Pending::Ready {
                    attempt: Box::new(attempt),
                    web,
                    auto: is_auto(&ask.action),
                    rdp,
                });
                LoginStep::Ready {
                    token,
                    attempt: info,
                }
            }
        }
    }

    /// Auto fills a web login once per connection: a login form that
    /// appears again may mean that the server rejected it, so a person
    /// chooses in the picker (ADR 0004). A person's own choice may fill
    /// again.
    fn already_filled(&self, ask: &Ask) -> bool {
        self.filled.contains(&ask.connection) && is_auto(&ask.action)
    }

    /// The identity confirmed for `ask`'s connection, address and port: an
    /// SSH host key, else a TLS key, else none.
    fn identity(&self, ask: &Ask) -> TargetIdentity {
        let same = |(address, port, _): &&(String, u16, String)| {
            *address == ask.target.address && *port == ask.target.port
        };
        if let Some((_, _, fingerprint)) = self.host_keys.get(&ask.connection).filter(same) {
            return TargetIdentity::SshHostKey {
                fingerprint: fingerprint.clone(),
            };
        }
        if let Some((_, _, hash)) = self.tls_keys.get(&ask.connection).filter(same) {
            return TargetIdentity::TlsSpki { hash: hash.clone() };
        }
        TargetIdentity::NotVerifiable
    }

    /// Ends a handoff and records it. A password the helper never took
    /// is not recorded: nothing left Leyline.
    fn finish_handed(
        &mut self,
        ticket: AttemptTicket,
        handoff: AskpassHandoff,
        result: AttemptResult,
    ) -> Result<(AccessKey, Option<leyline_core::EmergencyUse>, bool), LoginsError> {
        let receipt = handoff.finish();
        let access = ticket.attempt().access().clone();
        if receipt.outcome() == Delivered::NotSent {
            // The permit stays outstanding in the chooser's count; the
            // attempt is dropped with its ticket.
            drop((receipt, ticket));
            return Ok((access, None, true));
        }
        let used = self
            .chooser
            .record_delivery(&mut self.opened.local, ticket, receipt, result)
            .map_err(|_| LoginsError::UnknownToken)?;
        Ok((access, used, false))
    }

    /// Saves a changed mapping at once, or puts the state back; then the
    /// vault is locked, the helpers learn which vaults are mapped, and
    /// confirmation steps for the vault's items that wait for a click are
    /// dropped, so a screen shown before the change cannot bind the new
    /// place.
    fn after_mapping_change(
        &mut self,
        vaults: &VaultHelpers,
        vault: &VaultId,
        before: LocalState,
        change: leyline_core::MappingChange,
    ) -> Result<MappingSaved, MappingFailure> {
        if !change.changed {
            return Ok(MappingSaved {
                changed: false,
                dropped_bindings: 0,
            });
        }
        if let Err(e) = self.save() {
            self.opened.local = before;
            return Err(MappingFailure::LocalState {
                message: e.to_string(),
            });
        }
        self.mapping_epoch += 1;
        // A Vaultwarden alias that was the default one stands for the
        // default account's helper and items.
        let item_vault = match vault {
            VaultId::Vaultwarden(Some(alias))
                if before.default_vaultwarden.as_deref() == Some(alias.as_str()) =>
            {
                VaultId::Vaultwarden(None)
            }
            other => other.clone(),
        };
        vaults.lock(&item_vault);
        vaults.set_known(known_vaults(&self.opened.local));
        self.pending.retain(|_, pending| match pending.binding() {
            Some(binding) => match &binding.credential {
                Credential::Vault { item } => VaultId::of(item) != item_vault,
                _ => true,
            },
            None => true,
        });
        Ok(MappingSaved {
            changed: true,
            dropped_bindings: u32::try_from(change.dropped_bindings).unwrap_or(u32::MAX),
        })
    }

    fn save(&mut self) -> Result<(), LoginsError> {
        let version = leyline_core::save_local_state(
            &mut self.store,
            &self.opened.local,
            self.opened.version,
        )
        .map_err(|e| LoginsError::LocalState {
            message: e.to_string(),
        })?;
        self.opened.version = version;
        Ok(())
    }
}

/// Whether `access` of `resource` is a web entry.
fn is_web(resource: &leyline_core::ResolvedResource, access: &str) -> bool {
    resource
        .access
        .iter()
        .find(|a| a.id == access)
        .is_some_and(|a| a.protocol == Protocol::Web)
}

fn is_rdp(resource: &leyline_core::ResolvedResource, access: &str) -> bool {
    resource
        .access
        .iter()
        .find(|a| a.id == access)
        .is_some_and(|a| a.protocol == Protocol::Rdp)
}

/// Whether no person chose the login: auto, also after Try Again.
fn is_auto(action: &PersonAction) -> bool {
    matches!(action, PersonAction::Connect | PersonAction::TryAgain)
}

/// The picker for a web connection that already got a password.
fn already_filled() -> LoginStep {
    LoginStep::Picker {
        reason: "already-filled".to_owned(),
        prefill_user: None,
        slot: None,
    }
}

fn attempt_info(attempt: &ReadyAttempt) -> AttemptInfo {
    let login = attempt.login();
    let key_fingerprint = match &login.mapping {
        Some(MethodMapping::Key { fingerprint }) => Some(fingerprint.clone()),
        _ => None,
    };
    AttemptInfo {
        user: login.user.clone(),
        shown_user: shown(&login.user),
        method: method_text(login.method),
        key_fingerprint,
        delivers_password: sends_value(attempt),
        typed: login.mapping.is_none(),
        emergency: attempt.emergency(),
    }
}

/// Whether the attempt's value comes from Leyline: a vault password or one
/// the person typed in Leyline.
fn sends_value(attempt: &ReadyAttempt) -> bool {
    matches!(
        attempt.login().mapping,
        None | Some(MethodMapping::Password { .. })
    )
}

fn result_of(result: LoginResult) -> AttemptResult {
    match result {
        LoginResult::Accepted => AttemptResult::Accepted,
        LoginResult::Rejected => AttemptResult::Rejected,
        LoginResult::Unknown => AttemptResult::Unknown,
    }
}

fn ask(
    resource: String,
    access: String,
    connection: u64,
    target: TargetCheck,
    action: PersonAction,
) -> Ask {
    Ask {
        resource,
        access,
        connection,
        target,
        action,
    }
}

/// What unlocking a vault needs, found before any helper starts.
enum Plan {
    Kdbx(String, leyline_core::KdbxDatabase),
    Vaultwarden(leyline_core::VaultwardenAccount, PathBuf),
}

impl Plan {
    /// The name of the quick unlock item for where this unlock goes.
    fn quick_unlock_key(&self) -> String {
        match self {
            Plan::Kdbx(_, database) => VaultMapping::Kdbx(database.clone()).quick_unlock_key(),
            Plan::Vaultwarden(account, _) => {
                VaultMapping::Vaultwarden(account.clone()).quick_unlock_key()
            }
        }
    }
}

impl Logins {
    /// The `bw` folders this load keeps: every Vaultwarden account its
    /// local state maps, under any alias, and the folders of its unlocked
    /// Vaultwarden vaults. `unlock_vaultwarden` opens the default account,
    /// and a change of a mapping locks the vault, so an unlocked vault's
    /// folder is its default account's.
    pub(crate) fn kept_bw_folders(&self) -> (BTreeSet<String>, BTreeSet<String>) {
        let unlocked_ids = self.vaults.unlocked();
        let state = self.lock();
        let local = &state.opened.local;
        let in_use = local
            .vaultwarden
            .values()
            .map(VaultwardenAccount::bw_folder)
            .collect();
        let default_folder = local
            .default_vaultwarden
            .as_ref()
            .and_then(|alias| local.vaultwarden.get(alias))
            .map(VaultwardenAccount::bw_folder);
        let unlocked = unlocked_ids
            .iter()
            .filter(|id| matches!(id, VaultId::Vaultwarden(_)))
            .filter_map(|_| default_folder.clone())
            .collect();
        (in_use, unlocked)
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        // A poisoned lock still holds consistent state: every change is a
        // single insert or remove.
        self.state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// A copy of the git part of local state, for a git operation that
    /// then runs without this lock.
    pub(crate) fn git_local(&self) -> leyline_core::GitLocal {
        self.lock().opened.local.git.clone()
    }

    /// Changes the git part of local state and saves it at once. Nothing
    /// changes if `change` or the save fails.
    pub(crate) fn change_git<E>(
        &self,
        change: impl FnOnce(&mut leyline_core::GitLocal) -> Result<(), E>,
        save_failed: impl FnOnce(LoginsError) -> E,
    ) -> Result<(), E> {
        let mut state = self.lock();
        let before = state.opened.local.git.clone();
        change(&mut state.opened.local.git)?;
        if state.opened.local.git == before {
            return Ok(());
        }
        if let Err(error) = state.save() {
            state.opened.local.git = before;
            return Err(save_failed(error));
        }
        Ok(())
    }

    /// Unlocks `vault` with `password`, sealed by the caller as its first
    /// step, so no early return leaves the typed bytes in a plain buffer
    /// (review S3). `state`'s lock is held only while the plan is made, never
    /// while the helper works, so a lock is never delayed by an unlock.
    ///
    /// `quick` is a quick unlock's item name: the vault must still be mapped
    /// where the item was named for, and `bw` is never logged in with it.
    fn unlock_with(
        &self,
        vault: &VaultId,
        password: Sealed,
        quick: Option<&str>,
    ) -> Result<(), UnlockFailure> {
        // Taken first: a lock from now on, also one that comes while the
        // helper starts, cancels this unlock (review S4).
        let since = self.vaults.unlock_start(Instant::now());
        let (plan, program, bw_root, permit, epoch) = {
            let mut state = self.lock();
            // What the vault needs, checked before any helper starts.
            let plan = match vault {
                VaultId::Kdbx(alias) => {
                    let database = state
                        .opened
                        .local
                        .kdbx
                        .get(alias)
                        .cloned()
                        .ok_or(UnlockFailure::NotMapped)?;
                    Plan::Kdbx(alias.clone(), database)
                }
                VaultId::Vaultwarden(_) => {
                    let local = &state.opened.local;
                    let account = local
                        .default_vaultwarden
                        .as_ref()
                        .and_then(|alias| local.vaultwarden.get(alias))
                        .cloned()
                        .ok_or(UnlockFailure::NotMapped)?;
                    let bw = state
                        .paths
                        .bw_program
                        .clone()
                        .ok_or(UnlockFailure::NoBwProgram)?;
                    Plan::Vaultwarden(account, PathBuf::from(bw))
                }
            };
            if let Some(key) = quick
                && plan.quick_unlock_key() != key
            {
                return Err(UnlockFailure::MappingChanged);
            }
            let program = PathBuf::from(&state.paths.vault_helper);
            // Each account has its own `bw` folder: `bw` stays logged in to
            // one account there, so a remapped vault never opens the old
            // one (review C2).
            let bw_root = match &plan {
                Plan::Vaultwarden(account, _) => {
                    PathBuf::from(&state.paths.bw_data).join(account.bw_folder())
                }
                Plan::Kdbx(..) => PathBuf::from(&state.paths.bw_data),
            };
            let epoch = state.mapping_epoch;
            (
                plan,
                program,
                bw_root,
                state.issuer.issue(HELPER_CHANNEL),
                epoch,
            )
        };
        let password = Delivery::seal(permit, password);
        self.vaults.lock(vault);
        let Ok(channel) = start_vault_helper(&program, HELPER_CHANNEL, HELPER_DEADLINE) else {
            let _ = password.cancel();
            return Err(UnlockFailure::Unavailable);
        };
        let result = match plan {
            Plan::Kdbx(alias, database) => self
                .vaults
                .unlock_kdbx(&alias, &database, channel, password, since),
            Plan::Vaultwarden(account, bw) => {
                let paths = leyline_core::BwPaths {
                    program: &bw,
                    root: &bw_root,
                };
                if quick.is_some() {
                    self.vaults
                        .quick_unlock_vaultwarden(vault, &account, &paths, channel, password, since)
                } else {
                    self.vaults
                        .unlock_vaultwarden(vault, &account, &paths, channel, password, since)
                }
            }
        };
        // A person changed the mapping while this unlock ran: the helper
        // opened the old place, so it is locked again and nothing is
        // unlocked. The order of locks is `state`, then the vaults', as in
        // `set_vault_mapping`.
        if result.is_ok() && self.lock().mapping_epoch != epoch {
            self.vaults.lock(vault);
            return Err(UnlockFailure::Cancelled);
        }
        result.map_err(|e| match e {
            UnlockError::WrongPassword => UnlockFailure::WrongPassword,
            UnlockError::ProgramUnsafe => UnlockFailure::ProgramUnsafe,
            UnlockError::Refused(code) => UnlockFailure::Refused { code },
            UnlockError::Unavailable => UnlockFailure::Unavailable,
            UnlockError::Cancelled => UnlockFailure::Cancelled,
            UnlockError::NeedsLogin => UnlockFailure::NeedsTypedPassword,
        })
    }
}

// UniFFI passes owned values across the boundary, so arguments are owned.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl Logins {
    /// A person connects: auto chooses. Worker-only.
    pub fn connect(
        &self,
        resource_file: String,
        access: String,
        connection: u64,
        target: TargetCheck,
    ) -> LoginStep {
        let a = ask(
            resource_file,
            access,
            connection,
            target,
            PersonAction::Connect,
        );
        self.lock().step(&a)
    }

    /// A person tries again after a rejected login. Worker-only.
    pub fn try_again(
        &self,
        resource_file: String,
        access: String,
        connection: u64,
        target: TargetCheck,
    ) -> LoginStep {
        let a = ask(
            resource_file,
            access,
            connection,
            target,
            PersonAction::TryAgain,
        );
        self.lock().step(&a)
    }

    /// A person asked for the picker (**Log in as…**, PL *Wybierz
    /// logowanie…*): a `Picker` step with `person-asked`, whatever auto would
    /// use, also for an emergency or a stopped entry (ADR 0004). Nothing is
    /// read. Protocols without a login are refused as for `connect`. The
    /// person's choice then goes to `choose`, `manual_key` or
    /// `manual_login`, with the same rules as any other. Worker-only.
    pub fn log_in_as(
        &self,
        resource_file: String,
        access: String,
        connection: u64,
        target: TargetCheck,
    ) -> LoginStep {
        let a = ask(
            resource_file,
            access,
            connection,
            target,
            PersonAction::LogInAs,
        );
        self.lock().step(&a)
    }

    /// A person chose in the picker, once or remembered for this entry.
    /// Worker-only.
    pub fn choose(
        &self,
        resource_file: String,
        access: String,
        connection: u64,
        target: TargetCheck,
        choice: Choice,
        remember: bool,
    ) -> LoginStep {
        let mut state = self.lock();
        let login = match choice {
            Choice::VaultEntry { vault, id, field } => {
                let reference = if let Some(alias) = vault.strip_prefix("kdbx:") {
                    leyline_core::model::SecretRef::Keepass {
                        database: alias.to_owned(),
                        entry: Id(id),
                        field: Some(field),
                    }
                } else {
                    leyline_core::model::SecretRef::Vaultwarden {
                        item: Id(id),
                        field: Some(field),
                    }
                };
                let Ok(item) = VaultItem::new(reference) else {
                    return LoginStep::Refused {
                        reason: "no-such-access".to_owned(),
                    };
                };
                // The entry's own user name. Without one, the core opens
                // the picker for manual entry; a locked or missing entry
                // gets its own step from the core.
                let user = match leyline_core::VaultView::state(&*state.vaults, &item) {
                    leyline_core::RefState::Ok { user: Some(user) } => user,
                    _ => String::new(),
                };
                UsableLogin::picked(&user, MethodMapping::Password { item }, LoginOrigin::Picker)
            }
            Choice::Key { fingerprint, user } => UsableLogin::picked(
                &user,
                MethodMapping::Key { fingerprint },
                LoginOrigin::Picker,
            ),
        };
        let action = PersonAction::Pick(Box::new(Picked {
            login,
            remember,
            emergency_confirmed: false,
        }));
        let a = ask(resource_file, access, connection, target, action);
        state.step(&a)
    }

    /// The shell read the SSH host key of `address` and `port` for
    /// `connection`, and it is confirmed: it matches the one this person
    /// confirmed before, or the person confirmed it now, on first use. Only
    /// then can a password go to that target in this connection; without
    /// it, an SSH password login is refused with `host-key-not-confirmed`
    /// (decided on 2026-12-02). Call it again if the host key changes.
    pub fn host_key_confirmed(
        &self,
        connection: u64,
        address: String,
        port: u16,
        fingerprint: String,
    ) {
        self.lock()
            .host_keys
            .insert(connection, (address, port, fingerprint));
    }

    /// The shell confirmed the TLS identity of a web connection's origin:
    /// `address` and `port` served the page with a certificate that the
    /// system trusts, or whose key the person confirmed, and `spki` is the
    /// `sha256/…` hash of that key. Only then can a web password go to that
    /// origin in this connection; without it, a web login is refused with
    /// `web-identity-not-confirmed`. Plain HTTP has no identity and is
    /// never reported. Call it again if the key changes.
    pub fn tls_identity_confirmed(
        &self,
        connection: u64,
        address: String,
        port: u16,
        spki: String,
    ) {
        self.lock()
            .tls_keys
            .insert(connection, (address, port, spki));
    }

    /// A person typed a user name and a key's fingerprint. Worker-only.
    pub fn manual_key(
        &self,
        resource_file: String,
        access: String,
        connection: u64,
        target: TargetCheck,
        user: String,
        fingerprint: String,
    ) -> LoginStep {
        let login = UsableLogin::picked(
            &user,
            MethodMapping::Key { fingerprint },
            LoginOrigin::Manual,
        );
        let action = PersonAction::Pick(Box::new(Picked {
            login,
            remember: false,
            emergency_confirmed: false,
        }));
        let a = ask(resource_file, access, connection, target, action);
        self.lock().step(&a)
    }

    /// A person typed a user name and a password for this connection only.
    /// The bytes are sealed at once and never saved; the shell clears its
    /// own copy (best effort, O18). Worker-only.
    pub fn manual_login(
        &self,
        resource_file: String,
        access: String,
        connection: u64,
        target: TargetCheck,
        user: String,
        password: Vec<u8>,
    ) -> LoginStep {
        let password = Sealed::from_vec(password);
        let mut state = self.lock();
        state
            .chooser
            .type_password(ConnectionId(connection), &user, password, Instant::now());
        let action = PersonAction::Pick(Box::new(Picked {
            login: UsableLogin::typed(&user),
            remember: false,
            emergency_confirmed: false,
        }));
        let a = ask(resource_file, access, connection, target, action);
        state.step(&a)
    }

    /// The person confirmed the binding of a `Confirm` step; it is saved in
    /// the keychain. Connect again afterwards.
    ///
    /// # Errors
    ///
    /// [`LoginsError::UnknownToken`], or a failed save.
    pub fn confirm_binding(&self, token: u64) -> Result<(), LoginsError> {
        let mut state = self.lock();
        let Some(Pending::Binding(binding)) = state.pending.remove(&token) else {
            return Err(LoginsError::UnknownToken);
        };
        state
            .opened
            .local
            .confirm_binding(*binding)
            .map_err(|_| LoginsError::UnknownToken)?;
        state.save()
    }

    /// The person confirmed a connection with emergency access, for this
    /// connection only: the confirmation is not remembered, and the next
    /// connection asks again. On the first use the same click confirmed the
    /// binding the screen showed, which is saved in the keychain like
    /// `confirm_binding`'s. Returns the next step, which needs no second
    /// emergency screen. Worker-only.
    ///
    /// # Errors
    ///
    /// [`LoginsError::UnknownToken`], or a failed save.
    pub fn confirm_emergency_connection(&self, token: u64) -> Result<LoginStep, LoginsError> {
        let mut state = self.lock();
        let Some(Pending::Emergency { mut ask, binding }) = state.pending.remove(&token) else {
            return Err(LoginsError::UnknownToken);
        };
        if let Some(binding) = binding {
            state
                .opened
                .local
                .confirm_binding(*binding)
                .map_err(|_| LoginsError::UnknownToken)?;
            state.save()?;
        }
        if let PersonAction::Pick(picked) = &mut ask.action {
            picked.emergency_confirmed = true;
        }
        Ok(state.step(&ask))
    }

    /// Drops an attempt whose program was never started. A password
    /// already handed that the helper took is recorded as unknown, so the
    /// entry stops; one never taken is dropped. Worker-only.
    pub fn cancel_attempt(&self, token: u64) {
        let mut state = self.lock();
        if let Some(connection) = state.pending.get(&token).and_then(Pending::carried_typed) {
            state.chooser.disconnect(connection);
        }
        match state.pending.remove(&token) {
            Some(Pending::Ready { .. }) | None => {}
            Some(Pending::Handed { ticket, handoff }) => {
                // A stop is kept in local state, as every other stop, so a
                // restart never tries again by itself (ADR 0004).
                if let Ok((_, _, false)) =
                    state.finish_handed(*ticket, handoff, AttemptResult::Unknown)
                {
                    let _ = state.save();
                }
            }
            Some(
                Pending::Filled { ticket, receipt }
                | Pending::Piped {
                    ticket, receipt, ..
                },
            ) => {
                let State {
                    chooser, opened, ..
                } = &mut *state;
                let _ = chooser.record_delivery(
                    &mut opened.local,
                    *ticket,
                    receipt,
                    AttemptResult::Unknown,
                );
                let _ = state.save();
            }
            Some(other) => {
                state.pending.insert(token, other);
            }
        }
    }

    /// Hands the password of a ready attempt to OpenSSH's askpass helper:
    /// reads it from its vault, or takes the password the person typed for
    /// this connection, and waits (up to two minutes) on a private unix
    /// socket for the helper to ask, once. Returns the socket's path, which
    /// the shell gives `ssh` in `LEYLINE_ASKPASS_SOCKET`, with
    /// `SSH_ASKPASS` naming `leyline-askpass` and
    /// `SSH_ASKPASS_REQUIRE=force`. **No value comes back**: the shell
    /// never sees it. Then start `ssh`, and call `finish_attempt`.
    /// Worker-only.
    ///
    /// # Errors
    ///
    /// See [`HandFailure`]; nothing was sent, and the attempt is dropped.
    pub fn hand_password(&self, token: u64) -> Result<String, HandFailure> {
        let mut state = self.lock();
        let attempt = match state.pending.remove(&token) {
            Some(Pending::Ready {
                attempt,
                web: false,
                rdp: None,
                ..
            }) if sends_value(&attempt) => attempt,
            Some(other) => {
                state.pending.insert(token, other);
                return Err(HandFailure::UnknownToken);
            }
            None => return Err(HandFailure::UnknownToken),
        };
        let State {
            chooser,
            vaults,
            opened,
            generation,
            ..
        } = &mut *state;
        let typed = attempt.login().mapping.is_none();
        let (permit, ticket) = chooser.issue(*attempt);
        let target = ticket.target();
        let delivery = if typed {
            chooser
                .typed_delivery(permit, &ticket, *generation, Instant::now())
                .map_err(hand_failure)?
        } else {
            let mut vault: &VaultHelpers = vaults;
            chooser
                .read(&mut vault, &opened.local, permit, &ticket, *generation)
                .map_err(|e| match e {
                    leyline_core::VaultError::Locked => HandFailure::Locked,
                    leyline_core::VaultError::Missing
                    | leyline_core::VaultError::Deleted
                    | leyline_core::VaultError::Ambiguous => HandFailure::Missing,
                    leyline_core::VaultError::Stale => HandFailure::Stale,
                    _ => HandFailure::Unavailable,
                })?
        };
        let handoff = AskpassHandoff::start(&std::env::temp_dir(), target, delivery, DEFAULT_WAIT)
            .map_err(|_| HandFailure::Socket)?;
        let socket = handoff.socket_path().to_string_lossy().into_owned();
        state.pending.insert(
            token,
            Pending::Handed {
                ticket: Box::new(ticket),
                handoff,
            },
        );
        Ok(socket)
    }

    /// Fills the password of a ready web attempt: reads it from its vault,
    /// or takes the one the person typed for this connection, and gives it
    /// once to `sink`, under the attempt's permit. The connection then
    /// counts as filled: `connect` and `try_again` open the picker
    /// (`already-filled`) until it ends, and auto's attempts made earlier
    /// are refused here (`AlreadyFilled`; ADR 0004: auto fills once per
    /// connection). Then call `finish_attempt` with what the page showed,
    /// or `cancel_attempt`, which records it as unknown. Worker-only; the
    /// sink is called on this thread, with `Logins` busy until it returns.
    ///
    /// # Errors
    ///
    /// See [`HandFailure`]: `UnknownToken` also for an attempt that is not
    /// a web one or sends no password. Nothing was sent, except that after
    /// `NotFilled` the sink had the value and said it did not put it in.
    pub fn fill_web(&self, token: u64, sink: Arc<dyn WebFillSink>) -> Result<(), HandFailure> {
        let mut state = self.lock();
        let (attempt, auto) = match state.pending.remove(&token) {
            Some(Pending::Ready {
                attempt,
                web: true,
                auto,
                rdp: None,
            }) if sends_value(&attempt) => (attempt, auto),
            Some(other) => {
                state.pending.insert(token, other);
                return Err(HandFailure::UnknownToken);
            }
            None => return Err(HandFailure::UnknownToken),
        };
        let connection = attempt.connection().0;
        // Auto fills a connection once, checked here under the same lock
        // that records the fill: an attempt made before another one filled
        // is refused (ADR 0004). A person's own choice may fill again.
        if auto && state.filled.contains(&connection) {
            return Err(HandFailure::AlreadyFilled);
        }
        let State {
            chooser,
            vaults,
            opened,
            generation,
            ..
        } = &mut *state;
        let typed = attempt.login().mapping.is_none();
        let (permit, ticket) = chooser.issue(*attempt);
        let target = ticket.target();
        let delivery = if typed {
            chooser
                .typed_delivery(permit, &ticket, *generation, Instant::now())
                .map_err(hand_failure)?
        } else {
            let mut vault: &VaultHelpers = vaults;
            chooser
                .read(&mut vault, &opened.local, permit, &ticket, *generation)
                .map_err(|e| match e {
                    leyline_core::VaultError::Locked => HandFailure::Locked,
                    leyline_core::VaultError::Missing
                    | leyline_core::VaultError::Deleted
                    | leyline_core::VaultError::Ambiguous => HandFailure::Missing,
                    leyline_core::VaultError::Stale => HandFailure::Stale,
                    _ => HandFailure::Unavailable,
                })?
        };
        let receipt = delivery.deliver(&mut PageSink {
            target,
            page: &*sink,
        });
        if receipt.outcome() != Delivered::Delivered {
            // The page refused at the last moment: the permit stays
            // outstanding in the chooser's count, and nothing is recorded.
            drop((receipt, ticket));
            return Err(HandFailure::NotFilled);
        }
        state.filled.insert(connection);
        state.pending.insert(
            token,
            Pending::Filled {
                ticket: Box::new(ticket),
                receipt,
            },
        );
        Ok(())
    }

    /// Writes the password of a ready RDP attempt into the pipe that the
    /// shell's RDP session reads it from, and keeps nothing: `pipe` is the
    /// write end, which the shell opened, made not raise `SIGPIPE`, and
    /// closes after this returns. Call it only when the session reported
    /// that the server presents `matched_key` (`sha256/…`) in session
    /// attempt `session_attempt`: 0 for the first connection, then each
    /// reconnection. The core refuses a key other than the one the attempt
    /// was chosen for, and a session attempt that already had the password,
    /// so each matched attempt gets it once. A reconnection reads the vault
    /// again under a new permit with every check of the first. A typed
    /// password is kept, sealed, for the session's connection and account
    /// (decided on 2026-12-09, as the Windows client does), and each
    /// reconnection gets a copy under a new permit, with no new prompt.
    /// Another key clears it; so do `disconnect`, `lock_all`, the idle time
    /// (`tick`) and the end of the attempt (`finish_attempt`,
    /// `cancel_attempt`), after which a reconnection gets `Unavailable`.
    /// **No value comes back**: the shell never holds it. Then call
    /// `finish_attempt` once, when the session ends. Worker-only.
    ///
    /// `pipe` must be the write end of the pipe that the shell made for
    /// this session attempt, whose read end only this session's helper
    /// holds. The core refuses a descriptor that is not an anonymous pipe
    /// (`HandFailure::Pipe`): another file or a named FIFO. That is all it
    /// checks. It cannot tell the pipe made for this hand-off from any
    /// other anonymous pipe the app holds, and on macOS not even from one
    /// another user made (`is_anonymous_pipe`): a shell that passes another
    /// pipe sends the password to whatever reads that one.
    ///
    /// # Errors
    ///
    /// See [`HandFailure`]; `UnknownToken` also for an attempt that is not
    /// an RDP one or sends no password. On the first call the attempt is
    /// dropped after a failure; on a later one it stays, to be finished.
    #[expect(
        clippy::too_many_lines,
        reason = "the first delivery and a reconnection's, each with its checks, in one place"
    )]
    pub fn hand_rdp_password(
        &self,
        token: u64,
        pipe: i32,
        matched_key: String,
        session_attempt: u32,
    ) -> Result<(), HandFailure> {
        let mut state = self.lock();
        match state.pending.remove(&token) {
            Some(Pending::Ready {
                attempt,
                web: false,
                rdp: Some(key),
                ..
            }) if sends_value(&attempt) => {
                if key.is_empty() || key != matched_key {
                    // The attempt was chosen for another key: nothing is
                    // read, it is dropped, and a password typed for it is
                    // cleared.
                    if attempt.login().mapping.is_none() {
                        state.chooser.disconnect(attempt.connection());
                    }
                    return Err(HandFailure::NotMatched);
                }
                let State {
                    chooser,
                    vaults,
                    opened,
                    generation,
                    ..
                } = &mut *state;
                let typed = attempt.login().mapping.is_none();
                let (permit, ticket) = chooser.issue(*attempt);
                let delivery = if typed {
                    // Kept for this session's reconnections (decided on
                    // 2026-12-09); cleared with the connection, on lock,
                    // after the idle time and when the attempt finishes.
                    chooser
                        .typed_copy(permit, &ticket, *generation, Instant::now())
                        .map_err(hand_failure)?
                } else {
                    let mut vault: &VaultHelpers = vaults;
                    chooser
                        .read(&mut vault, &opened.local, permit, &ticket, *generation)
                        .map_err(hand_failure)?
                };
                let receipt = delivery.deliver(&mut PipeSink::new(ticket.target(), pipe));
                if receipt.outcome() != Delivered::Delivered {
                    // Nothing reached the session: the permit stays
                    // outstanding in the chooser's count, nothing is
                    // recorded, and a typed password is not kept.
                    if typed {
                        chooser.disconnect(ticket.attempt().connection());
                    }
                    drop((receipt, ticket));
                    return Err(HandFailure::Pipe);
                }
                state.pending.insert(
                    token,
                    Pending::Piped {
                        ticket: Box::new(ticket),
                        receipt,
                        key,
                        session_attempt,
                    },
                );
                Ok(())
            }
            Some(Pending::Piped {
                mut ticket,
                receipt,
                key,
                session_attempt: last,
            }) => {
                let again = |ticket, receipt| Pending::Piped {
                    ticket,
                    receipt,
                    key: key.clone(),
                    session_attempt: last,
                };
                let typed = ticket.attempt().login().mapping.is_none();
                if key != matched_key {
                    // The session presented another key: a password typed
                    // for it is cleared, so no later attempt gets it.
                    if typed {
                        state.chooser.disconnect(ticket.attempt().connection());
                    }
                    state.pending.insert(token, again(ticket, receipt));
                    return Err(HandFailure::NotMatched);
                }
                if session_attempt <= last {
                    state.pending.insert(token, again(ticket, receipt));
                    return Err(HandFailure::NotMatched);
                }
                let State {
                    chooser,
                    vaults,
                    opened,
                    generation,
                    ..
                } = &mut *state;
                let delivery = if typed {
                    // The password typed for this session, kept since its
                    // first delivery, under a new permit.
                    // After a reload `Stale` says what happened; a
                    // password no longer kept is `Unavailable`.
                    match chooser.typed_again(&mut ticket, receipt, *generation, Instant::now()) {
                        Ok(delivery) => delivery,
                        Err((receipt, e)) => {
                            state.pending.insert(token, again(ticket, receipt));
                            return Err(hand_failure(e));
                        }
                    }
                } else {
                    let mut vault: &VaultHelpers = vaults;
                    match chooser.read_again(
                        &mut vault,
                        &opened.local,
                        &mut ticket,
                        receipt,
                        *generation,
                    ) {
                        Ok(delivery) => delivery,
                        Err((receipt, e)) => {
                            state.pending.insert(token, again(ticket, receipt));
                            return Err(hand_failure(e));
                        }
                    }
                };
                let receipt = delivery.deliver(&mut PipeSink::new(ticket.target(), pipe));
                let failed = receipt.outcome() != Delivered::Delivered;
                state.pending.insert(
                    token,
                    Pending::Piped {
                        ticket,
                        receipt,
                        key,
                        session_attempt,
                    },
                );
                if failed {
                    return Err(HandFailure::Pipe);
                }
                Ok(())
            }
            Some(other) => {
                state.pending.insert(token, other);
                Err(HandFailure::UnknownToken)
            }
            None => Err(HandFailure::UnknownToken),
        }
    }

    /// Records the server's answer to a ready attempt, as the shell read it
    /// from the program: `Rejected` and `Unknown` stop the entry for every
    /// caller until a person acts, and `Accepted` clears the stop (ADR
    /// 0004). For a handed password, the helper must have taken it: if the
    /// program ended without asking, nothing left Leyline and nothing is
    /// recorded (`nothing_sent`). Worker-only.
    ///
    /// # Errors
    ///
    /// [`LoginsError::UnknownToken`], or a failed save of local state.
    pub fn finish_attempt(
        &self,
        token: u64,
        result: LoginResult,
    ) -> Result<AttemptRecord, LoginsError> {
        let mut state = self.lock();
        // The session ended: a password typed for it is not kept.
        if let Some(connection) = state.pending.get(&token).and_then(Pending::carried_typed) {
            state.chooser.disconnect(connection);
        }
        let record = match state.pending.remove(&token) {
            Some(Pending::Ready { attempt, .. }) => {
                if sends_value(&attempt) {
                    // A password that was never handed: nothing was sent.
                    return Ok(AttemptRecord {
                        stopped: false,
                        nothing_sent: true,
                        emergency_use: None,
                    });
                }
                let State {
                    chooser, opened, ..
                } = &mut *state;
                let access = attempt.access().clone();
                let used = chooser.record(&mut opened.local, *attempt, result_of(result));
                (access, used, false)
            }
            Some(Pending::Handed { ticket, handoff }) => {
                state.finish_handed(*ticket, handoff, result_of(result))?
            }
            Some(
                Pending::Filled { ticket, receipt }
                | Pending::Piped {
                    ticket, receipt, ..
                },
            ) => {
                let State {
                    chooser, opened, ..
                } = &mut *state;
                let access = ticket.attempt().access().clone();
                let used = chooser
                    .record_delivery(&mut opened.local, *ticket, receipt, result_of(result))
                    .map_err(|_| LoginsError::UnknownToken)?;
                (access, used, false)
            }
            Some(other) => {
                state.pending.insert(token, other);
                return Err(LoginsError::UnknownToken);
            }
            None => return Err(LoginsError::UnknownToken),
        };
        let (access, used, nothing_sent) = record;
        if nothing_sent {
            return Ok(AttemptRecord {
                stopped: false,
                nothing_sent: true,
                emergency_use: None,
            });
        }
        state.save()?;
        Ok(AttemptRecord {
            stopped: state.opened.local.is_stopped(&access),
            nothing_sent: false,
            emergency_use: used.map(|u| EmergencyUseInfo {
                access: u.access.access,
                account: shown(&u.account),
                address: u.address,
                port: u.port,
                method: method_text(u.method),
            }),
        })
    }

    /// A connection ended: its typed password and its confirmed host key
    /// are forgotten. Worker-only.
    pub fn disconnect(&self, connection: u64) {
        let mut state = self.lock();
        state.chooser.disconnect(ConnectionId(connection));
        state.host_keys.remove(&connection);
        state.tls_keys.remove(&connection);
        state.filled.remove(&connection);
    }

    /// Searches the unlocked vaults' metadata. Never a value. Worker-only.
    ///
    /// `resource_file` is the resource the picker is for, as `connect`
    /// names it. An entry that is the secret of an emergency account on
    /// that resource is listed apart, and `choose` for that resource takes
    /// the emergency path: the core applies the same rule
    /// (`EmergencyRecord::names_item`). An emergency secret of another
    /// resource is an ordinary entry here (ADR 0004 recognises an account on
    /// its resource only). Without a resource, as for a slot's everyday
    /// login, or for a file that names no resource, an emergency secret of
    /// any resource is listed apart.
    pub fn picker_search(
        &self,
        resource_file: Option<String>,
        query: String,
        limit: u32,
    ) -> PickerResults {
        let limit = usize::try_from(limit).unwrap_or(usize::MAX);
        // Only the emergency marks and the resource are read under
        // `state`'s lock; the search itself holds only each helper's own
        // lock.
        let (emergency, resource) = {
            let state = self.lock();
            let resource = resource_file.and_then(|file| state.resource_id(&file));
            (state.opened.local.emergency.clone(), resource)
        };
        let mut results = PickerResults {
            entries: Vec::new(),
            emergency: Vec::new(),
        };
        for vault in self.vaults.unlocked() {
            let Ok(items) = self.vaults.search(&vault, &query, limit) else {
                continue;
            };
            for item in items {
                let reference = match &vault {
                    VaultId::Kdbx(alias) => leyline_core::model::SecretRef::Keepass {
                        database: alias.clone(),
                        entry: Id(item.id.clone()),
                        field: None,
                    },
                    VaultId::Vaultwarden(_) => leyline_core::model::SecretRef::Vaultwarden {
                        item: Id(item.id.clone()),
                        field: None,
                    },
                };
                let is_emergency = VaultItem::new(reference).is_ok_and(|v| match &resource {
                    Some(resource) => emergency.names_item(resource, &v),
                    None => emergency.names_item_on_any_resource(&v),
                });
                let entry = PickerEntry {
                    vault: vault_name(&vault),
                    id: item.id,
                    title: shown(&item.title),
                    user: item.user.as_deref().map(shown),
                    urls: item.urls,
                    deleted: item.deleted,
                    secret_fields: item.secret_fields,
                };
                if is_emergency {
                    results.emergency.push(entry);
                } else {
                    results.entries.push(entry);
                }
            }
        }
        results
    }

    /// Unlocks the KDBX database `alias` with the password the person
    /// typed. The helper keeps the open database; the core keeps nothing of
    /// the password (decided on 2026-12-02). Quick unlock would give the
    /// same call a password from the keychain (not designed yet).
    /// Worker-only.
    ///
    /// # Errors
    ///
    /// See [`UnlockFailure`].
    pub fn unlock_kdbx(&self, alias: String, password: Vec<u8>) -> Result<(), UnlockFailure> {
        let password = Sealed::from_vec(password);
        self.unlock_with(&VaultId::Kdbx(alias), password, None)
    }

    /// Unlocks the default Vaultwarden account with its master password,
    /// logging in first if needed. A `bw` that other users can change is
    /// refused. Worker-only.
    ///
    /// # Errors
    ///
    /// See [`UnlockFailure`].
    pub fn unlock_vaultwarden(&self, password: Vec<u8>) -> Result<(), UnlockFailure> {
        let password = Sealed::from_vec(password);
        self.unlock_with(&VaultId::Vaultwarden(None), password, None)
    }

    /// The name of the quick unlock item for an unlock of `vault`
    /// (`kdbx:<alias>`, or `vaultwarden` or `vaultwarden:<alias>`, which
    /// `unlock_vaultwarden` opens as the default account): a digest of where
    /// it is mapped on this computer, never of its alias. `None` if it is not
    /// mapped. Worker-only.
    pub fn quick_unlock_key(&self, vault: String) -> Option<String> {
        let id = parse_vault(&vault)?;
        let state = self.lock();
        let local = &state.opened.local;
        let mapping = match id {
            VaultId::Kdbx(alias) => VaultMapping::Kdbx(local.kdbx.get(&alias)?.clone()),
            VaultId::Vaultwarden(_) => {
                let alias = local.default_vaultwarden.as_ref()?;
                VaultMapping::Vaultwarden(local.vaultwarden.get(alias)?.clone())
            }
        };
        Some(mapping.quick_unlock_key())
    }

    /// A person clicked **Unlock with Touch ID**: unlocks `vault` with the
    /// password the shell read from its quick unlock item `key`, as a typed
    /// one goes (ADR 0004, decided on 2026-12-03). The core keeps nothing
    /// of it. Refused, with nothing sent, when `vault` is no longer mapped
    /// where `key` was named for (`MappingChanged`), and when `bw` is logged
    /// out and needs `login` (`NeedsTypedPassword`): only `bw unlock` takes a
    /// stored password. Worker-only.
    ///
    /// # Errors
    ///
    /// See [`UnlockFailure`]. `WrongPassword` means the stored password was
    /// rejected: the shell deletes the item and never tries it again.
    pub fn quick_unlock(
        &self,
        vault: String,
        key: String,
        password: Vec<u8>,
    ) -> Result<(), UnlockFailure> {
        let password = Sealed::from_vec(password);
        let id = match parse_vault(&vault).ok_or(UnlockFailure::NotMapped)? {
            VaultId::Vaultwarden(_) => VaultId::Vaultwarden(None),
            kdbx @ VaultId::Kdbx(_) => kdbx,
        };
        self.unlock_with(&id, password, Some(&key))
    }

    /// Locks every vault and clears typed passwords: a person's lock, the
    /// screen lock, a logout or sleep. These always lock; no setting turns
    /// them off (decided on 2026-12-02). Open sessions continue. Never
    /// waits for a helper or another call: an unlock or search in progress
    /// is stopped. Main thread allowed.
    pub fn lock_all(&self, event: LockEvent) {
        let _ = event;
        self.vaults.lock_all();
        self.typed.clear();
    }

    /// The app setting changed: vaults lock after `minutes` (1 to 240)
    /// without a vault read, and a typed password is cleared after as long
    /// without use. A local setting, never shared data; screen lock, logout
    /// and sleep always lock. Main thread allowed.
    ///
    /// # Errors
    ///
    /// [`LoginsError::AutoLockOutOfRange`]; the time is then unchanged.
    pub fn set_auto_lock_minutes(&self, minutes: u32) -> Result<(), LoginsError> {
        let idle = leyline_core::AutoLockIdle::from_minutes(minutes)
            .map_err(|_| LoginsError::AutoLockOutOfRange)?;
        self.vaults.set_idle(idle);
        self.typed.set_idle(idle);
        Ok(())
    }

    /// The shell calls this about once a minute: vaults lock after the idle
    /// time without a vault read, a helper that sent something nobody asked
    /// for locks its vault, and typed passwords not used for the idle time
    /// are cleared. Returns whether a vault locked. Main thread allowed.
    pub fn tick(&self) -> bool {
        let now = Instant::now();
        self.typed.expire(now);
        self.vaults.expire(now)
    }

    /// Every vault that the workspace's references or the person's own
    /// logins name, and every vault mapped on this computer, with where it
    /// points and whether it is unlocked: for the settings. KDBX aliases
    /// first, by alias, then Vaultwarden. Worker-only.
    pub fn vault_settings(&self) -> Vec<VaultSetting> {
        // `state`'s lock is let go before the helpers are asked.
        let rows: Vec<(VaultId, VaultSetting)> = {
            let state = self.lock();
            let workspace = leyline_core::named_vaults(state.workspace.view.workspace());
            let local = &state.opened.local;
            let own = local.named_vaults();
            let mut all: BTreeSet<VaultId> = workspace.clone();
            all.extend(own.iter().cloned());
            all.extend(local.mapped_vaults());
            // `unlock_vaultwarden` opens the default account only.
            let default_account = local
                .default_vaultwarden
                .as_ref()
                .and_then(|alias| local.vaultwarden.get(alias))
                .cloned()
                .map(VaultMapping::Vaultwarden);
            all.into_iter()
                .map(|id| {
                    let (kind, alias) = match &id {
                        VaultId::Kdbx(alias) => (VaultKind::Kdbx, Some(alias.clone())),
                        VaultId::Vaultwarden(alias) => (VaultKind::Vaultwarden, alias.clone()),
                    };
                    let mapping = local.mapping(&id);
                    let quick_unlock_key = mapping
                        .as_ref()
                        .filter(|m| {
                            matches!(m, VaultMapping::Kdbx(_))
                                || Some(*m) == default_account.as_ref()
                        })
                        .map(VaultMapping::quick_unlock_key);
                    let row = VaultSetting {
                        vault: vault_name(&id),
                        kind,
                        alias,
                        named_by_workspace: workspace.contains(&id),
                        named_by_own_logins: own.contains(&id),
                        mapping: mapping.map(Into::into),
                        unlocked: false,
                        quick_unlock_key,
                    };
                    (id, row)
                })
                .collect()
        };
        rows.into_iter()
            .map(|(id, mut row)| {
                row.unlocked = self.vaults.status(&id) == VaultStatus::Unlocked;
                row
            })
            .collect()
    }

    /// A person mapped `vault` (`kdbx:<alias>`, `vaultwarden` or
    /// `vaultwarden:<alias>`) on this computer, in the settings. Local
    /// state only, saved in the keychain at once; never shared data. If the
    /// mapping changed, every binding of the vault's items is dropped, so
    /// each use asks again, and the vault is locked, so no helper keeps its
    /// old database or account. Worker-only.
    ///
    /// # Errors
    ///
    /// See [`MappingFailure`]; nothing changed.
    pub fn set_vault_mapping(
        &self,
        vault: String,
        mapping: VaultMappingValue,
    ) -> Result<MappingSaved, MappingFailure> {
        let id = parse_vault(&vault).ok_or(MappingFailure::UnknownVault)?;
        let mut state = self.lock();
        let before = state.opened.local.clone();
        let change = state
            .opened
            .local
            .set_mapping(&id, mapping.into())
            .map_err(|p| MappingFailure::Invalid { check: p.into() })?;
        state.after_mapping_change(&self.vaults, &id, before, change)
    }

    /// A person removed the mapping of `vault` in the settings: saved at
    /// once, the vault's bindings are dropped and it is locked. Emergency
    /// marks, stops and remembered choices stay. Worker-only.
    ///
    /// # Errors
    ///
    /// See [`MappingFailure`]; nothing changed.
    pub fn remove_vault_mapping(&self, vault: String) -> Result<MappingSaved, MappingFailure> {
        let id = parse_vault(&vault).ok_or(MappingFailure::UnknownVault)?;
        let mut state = self.lock();
        let before = state.opened.local.clone();
        let change = state.opened.local.remove_mapping(&id);
        state.after_mapping_change(&self.vaults, &id, before, change)
    }

    /// The `bw` program changed in the settings: the next Vaultwarden
    /// unlock uses it. A helper already running keeps its program until the
    /// vault locks. Worker-only.
    pub fn set_bw_program(&self, program: Option<String>) {
        self.lock().paths.bw_program = program.filter(|p| !p.is_empty());
    }

    /// Every vault this computer maps, and whether it is unlocked. Waits
    /// for `state`'s lock; worker-only.
    pub fn vault_statuses(&self) -> Vec<VaultInfo> {
        let ids: Vec<VaultId> = {
            let state = self.lock();
            let mut ids: Vec<VaultId> = state
                .opened
                .local
                .kdbx
                .keys()
                .map(|a| VaultId::Kdbx(a.clone()))
                .collect();
            if state.opened.local.default_vaultwarden.is_some() {
                ids.push(VaultId::Vaultwarden(None));
            }
            ids
        };
        ids.iter()
            .map(|id| VaultInfo {
                vault: vault_name(id),
                unlocked: self.vaults.status(id) == VaultStatus::Unlocked,
            })
            .collect()
    }

    /// Set when this load carried local state over from another place: the
    /// workspace id or mode changed (for example after a pull), or the
    /// folder moved. Emergency marks, stops, choices and mappings were
    /// kept; every binding was dropped, so each use asks a person again.
    /// The shell says so once.
    pub fn carried_over_from(&self) -> Option<PlaceInfo> {
        let state = self.lock();
        state.opened.carried_from.as_ref().map(|from| PlaceInfo {
            id: from.id.0.clone(),
            mode: match from.mode {
                WorkspaceMode::Folder => "folder",
                WorkspaceMode::Git => "git",
                WorkspaceMode::Archive => "archive",
            }
            .to_owned(),
            location: from.location.clone(),
        })
    }

    /// Uses `workspace`, the same workspace read again after a write in the
    /// app or a pull, from now on: its emergency marks are remembered and
    /// saved first, as after any load, and then the choice of logins sees
    /// its resources and access entries. Without this, an entry added in
    /// the app was unknown here until the workspace was opened again.
    /// Unlocked vaults stay unlocked, and stored choices, bindings and
    /// stops are kept: a binding names its target, so a changed entry asks
    /// again. When every value the choice of logins reads is the same in
    /// both loads, and so are the remembered emergency marks, the
    /// generation stays, and an attempt chosen before goes on: an RDP
    /// reconnection, or a web fill a person deferred. Otherwise the load is
    /// a new generation, and an attempt chosen before sends nothing,
    /// whether its password comes from a vault or was typed
    /// (`HandFailure::Stale`). Worker-only.
    ///
    /// # Errors
    ///
    /// [`LoginsError::LocalState`] if the workspace now has another id, or
    /// the marks could not be saved. The earlier load is then still used,
    /// and the shell opens the workspace again.
    pub fn reload(&self, workspace: Arc<OpenWorkspace>) -> Result<(), LoginsError> {
        let mut guard = self.lock();
        let state = &mut *guard;
        let before = Arc::clone(&state.workspace);
        LoginChooser::reload_workspace(
            &mut state.store,
            &mut state.opened,
            before.view.workspace(),
            workspace.view.workspace(),
            || GENERATION.fetch_add(1, Ordering::Relaxed),
        )
        .map_err(|e| LoginsError::LocalState {
            message: e.to_string(),
        })?;
        state.workspace = workspace;
        state.generation = state.opened.observed.generation();
        Ok(())
    }

    /// Emergency marks that shared data dropped, waiting for a person.
    pub fn pending_emergency_changes(&self) -> Vec<EmergencyChange> {
        let state = self.lock();
        let core = state.workspace.view.workspace();
        EmergencyMemory::pending_removals(core, &state.opened.local)
            .into_iter()
            .map(|key| EmergencyChange {
                resource: key.resource.0,
                access: key.access,
            })
            .collect()
    }

    /// A person confirmed that an entry is no longer emergency access. Its
    /// account still waits until a person chooses it again.
    ///
    /// # Errors
    ///
    /// [`LoginsError::UnknownToken`] if the change is not pending, or a
    /// failed save.
    pub fn confirm_emergency_change(&self, change: EmergencyChange) -> Result<(), LoginsError> {
        let mut state = self.lock();
        let workspace = Arc::clone(&state.workspace);
        let key = AccessKey {
            resource: Id(change.resource),
            access: change.access,
        };
        if !EmergencyMemory::confirm_removed(
            workspace.view.workspace(),
            &mut state.opened.local,
            &key,
        ) {
            return Err(LoginsError::UnknownToken);
        }
        state.save()
    }
}

/// The folder in Leyline's `bw` folder where `bw_program_version` runs
/// `bw --version`.
const BW_PROGRAM_CHECK_FOLDER: &str = "program-check";

/// The version of the `bw` program at `program`, for the settings, after
/// checking that other users cannot change it (decided on 2026-12-02).
/// Starts a vault helper for the check. Worker-only.
///
/// # Errors
///
/// [`UnlockFailure::ProgramUnsafe`], [`UnlockFailure::Unavailable`], or a
/// refusal.
#[uniffi::export]
#[allow(clippy::needless_pass_by_value)] // UniFFI passes owned values.
pub fn bw_program_version(paths: HelperPaths, program: String) -> Result<String, UnlockFailure> {
    use leyline_vault_protocol::{Op, Outcome};
    let mut channel = start_vault_helper(
        &PathBuf::from(&paths.vault_helper),
        HELPER_CHANNEL,
        HELPER_DEADLINE,
    )
    .map_err(|_| UnlockFailure::Unavailable)?;
    // A folder of its own, never Leyline's `bw` folder itself: `BwStart`
    // makes `home`, `tmp` and `data` in its root, which in the `bw` folder
    // are the earlier shared folder that Settings offers to remove
    // (`bw_folders`). This name is neither an account folder nor a part of
    // the shared one, so that listing leaves it alone.
    let start = Op::BwStart {
        program,
        root: PathBuf::from(&paths.bw_data)
            .join(BW_PROGRAM_CHECK_FOLDER)
            .to_string_lossy()
            .into_owned(),
        ca_file: None,
    };
    let code = |outcome: Outcome| match outcome {
        Outcome::Error { code } if code == "ProgramUnsafe" => UnlockFailure::ProgramUnsafe,
        Outcome::Error { code } => UnlockFailure::Refused { code },
        _ => UnlockFailure::Unavailable,
    };
    match channel.request(start, None) {
        Ok(reply) if reply.outcome == Outcome::Done => {}
        Ok(reply) => return Err(code(reply.outcome)),
        Err(_) => return Err(UnlockFailure::Unavailable),
    }
    match channel.request(Op::BwVersion, None) {
        Ok(reply) => match reply.outcome {
            Outcome::Version { version } => Ok(version),
            other => Err(code(other)),
        },
        Err(_) => Err(UnlockFailure::Unavailable),
    }
}

/// Whether the `bw` program at `program` passes the check that other users
/// cannot change it: its owner, write permissions and ACLs, its folders, and
/// its interpreter (`leyline_program_check::check_program`, the same rule
/// as the vault helper's). It reads file
/// metadata and a script's first line only, and **never runs `bw`**, unlike
/// `bw_program_version`. The settings offer a suggested path only when this
/// passes, so a suggestion is never refused at once (issue #4, F6).
/// Worker-only, since it reads the file system.
#[uniffi::export]
#[must_use]
#[allow(clippy::needless_pass_by_value)] // UniFFI passes an owned String.
pub fn check_bw_program(program: String) -> bool {
    leyline_program_check::check_program(std::path::Path::new(&program)).is_ok()
}

/// Checks a mapping by the core's rules, without saving it, so the
/// settings can say what is wrong while the person types. `None` when it can
/// be used. Reads nothing; main thread allowed.
#[uniffi::export]
pub fn check_vault_mapping(mapping: VaultMappingValue) -> Option<MappingCheck> {
    VaultMapping::from(mapping).check().err().map(Into::into)
}

#[cfg(test)]
mod tests {
    use std::io::Read;
    use std::os::fd::AsRawFd;

    use super::*;

    /// Local state in memory.
    #[derive(Default)]
    struct Memory(Mutex<BTreeMap<String, Vec<u8>>>);

    impl KeychainStore for Memory {
        fn load(
            &self,
            _service: String,
            account: String,
        ) -> Result<Option<Vec<u8>>, KeychainError> {
            Ok(self.0.lock().expect("lock").get(&account).cloned())
        }

        fn save(
            &self,
            _service: String,
            account: String,
            _label: String,
            bytes: Vec<u8>,
        ) -> Result<(), KeychainError> {
            self.0.lock().expect("lock").insert(account, bytes);
            Ok(())
        }
    }

    const KEY: &str = "sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";

    /// The end of an RDP attempt clears the password typed for its session
    /// in the core, also when the shell would not disconnect: the store is
    /// not reachable through the FFI, so this test is inside the crate.
    #[test]
    fn the_end_of_an_rdp_attempt_clears_its_typed_password() {
        let fixture = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../leyline-core/tests/fixtures/logins")
            .to_string_lossy()
            .into_owned();
        let workspace = crate::open_workspace(fixture, crate::default_limits()).expect("workspace");
        let paths = HelperPaths {
            vault_helper: "/synthetic/no-such-helper".to_owned(),
            bw_program: None,
            bw_data: "/synthetic/bw".to_owned(),
        };
        for finish in [true, false] {
            let logins = open_logins(
                Arc::clone(&workspace),
                "/synthetic/workspaces/logins".to_owned(),
                Arc::new(Memory::default()),
                paths.clone(),
                15,
            )
            .expect("logins");
            let address = "192.0.2.23".to_owned();
            logins.tls_identity_confirmed(1, address.clone(), 3389, KEY.to_owned());
            let step = logins.manual_login(
                "spaces/lab/resources/srv-web.yml".to_owned(),
                "desktop".to_owned(),
                1,
                TargetCheck {
                    address,
                    port: 3389,
                    agent_keys: Vec::new(),
                },
                "ops".to_owned(),
                b"typed-synthetic-not-a-secret".to_vec(),
            );
            let LoginStep::Ready { token, .. } = step else {
                panic!("expected a ready attempt, got {step:?}");
            };
            let (mut reader, writer) = std::io::pipe().expect("pipe");
            logins
                .hand_rdp_password(token, writer.as_raw_fd(), KEY.to_owned(), 0)
                .expect("handed");
            drop(writer);
            reader.read_to_end(&mut Vec::new()).expect("read");
            assert_eq!(logins.typed.len(), 1, "kept for reconnections");
            if finish {
                logins
                    .finish_attempt(token, LoginResult::Accepted)
                    .expect("recorded");
            } else {
                logins.cancel_attempt(token);
            }
            assert!(logins.typed.is_empty(), "finish {finish}");
        }
    }
}
