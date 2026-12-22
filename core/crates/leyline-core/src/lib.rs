//! The Leyline core: reads a workspace and checks it.
//!
//! This crate has no UI code. It starts no programs, except the person's
//! chosen `git` for commit, pull and push ([`GitWorkspace`], feature
//! `git`, which the `leyline` command leaves out). It reads files through
//! a [`Source`], which a platform can replace. It writes notes in a
//! workspace folder ([`Workspace::save_note`]), which it can also rename or
//! move ([`Workspace::move_note`]), and spaces and resources with their
//! access entries ([`Workspace::save_object`]). A
//! workspace is a folder ([`FolderSource`]) or a `.leyline` file
//! ([`ArchiveSource`]), which is read in memory and never extracted.
//!
//! ```no_run
//! use std::path::Path;
//! use leyline_core::{Limits, Workspace};
//!
//! let workspace = Workspace::open(Path::new("my-workspace"), &Limits::default())?;
//! let report = workspace.check();
//! for problem in &report.problems {
//!     println!("{}: {} {}", problem.code, problem.message, problem.hint);
//! }
//! let found = workspace.search("router", 100);
//! # Ok::<(), std::io::Error>(())
//! ```

mod archive;
mod binding;
mod check;
mod conflict_copy;
mod diagnostic;
mod draft;
mod emergency;
mod git;
#[cfg(feature = "git")]
mod git_ops;
mod layout;
mod limits;
mod links;
mod local;
mod logins;
mod mapping;
mod markdown;
pub mod message;
pub mod model;
mod query;
mod reachability;
mod reader;
mod resolve;
mod schema;
mod search;
mod secrets;
mod single_file;
mod slots;
mod source;
mod ssh;
mod telnet;
mod terminal;
mod validate;
mod vault;
mod web;
mod workspace;
mod write;
mod yaml;
mod yaml_edit;

pub use archive::{ArchiveError, ArchiveSource};
pub use binding::{
    Binding, BindingDigest, BindingField, CertificateIdentity, Credential, NotAVaultItem, Peer,
    Purpose, TargetIdentity, VaultItem, WorkspaceMode, WorkspacePlace,
};
pub use diagnostic::{Code, Diagnostic, Position, Related, Severity, readable_path};
pub use draft::{Draft, DraftError, Drafts, MAX_DRAFT_TEXT, WorkspaceDrafts};
pub use emergency::{EmergencyMemory, EmergencyUse, Observed, OpenError, Opened, open_for_logins};
pub use git::{GitOperation, check_this_computers_side, conflict_markers};
#[cfg(feature = "git")]
pub use git_ops::{
    ChangeKind, CloneProblem, CloneRefusal, Cloned, ConflictFile, ConflictSide,
    DEFAULT_GIT_TIMEOUT, GIT_MINIMUM, GitCancel, GitChange, GitCommitInfo, GitCommitRequest,
    GitError, GitSettings, GitStatus, GitVersion, GitWorkspace, HostKeyQuestion,
    MAX_COMMIT_MESSAGE, MAX_GIT_COMMITS, MAX_SAVE_MESSAGE, MergeProblem, NEW_BRANCH, NewRepository,
    PullResult, PushApproval, PushInfo, REMOTE, RemoteView, Resolution, SaveCommit, SaveCommitted,
    SyncResult, git_public_key_fingerprint, remote_view,
};
#[cfg(all(feature = "git", feature = "vault"))]
pub use git_ops::{DEFAULT_TOKEN_USER, HttpsAccess, TokenHost, TokenKeeper};
#[cfg(feature = "git")]
pub use git_ops::{
    MergePlan, MergePreview, PlanChange, PlanChoice, PlanFile, PlanOutcome, PlanResult, PlanSide,
    SyncCounts,
};
pub use layout::Expected;
pub use limits::Limits;
pub use links::{
    Broken, EditsSaved, LinkChange, LinkEdit, LinkForm, LinkSaveError, LinkState, LinkTarget,
    MAX_LINKS, MAX_SUGGESTIONS, NoteLink, NoteMove, NoteSecrets, ResolvedLink, markdown_link,
    note_link, note_links, object_link,
};
pub use local::{
    AccessKey, EmergencyAccount, EmergencyRecord, GitAuthor, GitLocal, GitLocalProblem,
    GitRemoteLocal, KdbxDatabase, KeySlot, LOCAL_STATE_FORMAT, Loaded, LocalLogin, LocalState,
    LocalStateError, LocalStateStore, LoginSlot, MAX_GIT_AUDIENCE, MAX_GIT_AUTHOR,
    MAX_GIT_KEY_PATH, MAX_LOCAL_STATE, MemoryStore, MethodMapping, OtherWorkspace, SeparateLogin,
    SlotForResource, StoreError, StoreKey, StoredVersion, VaultwardenAccount, load_local_state,
    save_local_state, stored_vaultwarden_accounts,
};
pub use logins::{
    ApprovedPlan, AttemptResult, Caller, ConnectionId, EmergencyScreen, LoginChooser, LoginOrigin,
    MethodsOn, Next, PersonAction, PersonStep, Picked, PickerReason, ReadyAttempt, RefusedReason,
    Request, Target, UsableLogin,
};
#[cfg(feature = "vault")]
pub use logins::{AttemptTicket, TypedPasswords, TypedPasswordsHandle};
pub use mapping::{
    DEFAULT_VAULTWARDEN_ALIAS, MAX_MAPPING_PATH, MAX_VAULTWARDEN_EMAIL, MAX_VAULTWARDEN_SERVER,
    MappingChange, MappingField, MappingProblem, VaultMapping, named_vaults,
};
pub use query::{EventFile, ProblemCounts, ProblemsByFile};
pub use reachability::{
    Board as ReachabilityBoard, EntryKey as ReachabilityKey, LocalNetwork,
    MAX_AT_ONCE as MAX_REACHABILITY_AT_ONCE, Plan as ReachabilityPlan, Reachability,
    Reason as ReachabilityReason, Settings as ReachabilitySettings, State as ReachabilityState,
    TIME_LIMIT as REACHABILITY_TIME_LIMIT, Target as ReachabilityTarget,
    check_targets as check_reachability_targets, is_local_network, plan as reachability_plan,
    probe as probe_reachability, reachability_summary,
};
pub use resolve::{
    Candidate, EffectiveColour, Level, LookupError, Place, Reference, Resolved, ResolvedAccess,
    ResolvedResource, SpaceInfo, Unresolved,
};
pub use schema::SCHEMA_V0;
pub use search::{MAX_WORDS, Match, SearchResults};
pub use secrets::{MAX_SUSPECTED, SecretKind, SuspectedSecret, suspected_secrets};
pub use single_file::{
    Backup, ChangedBy, ChoiceNeeded, Comparison, DEFAULT_BACKUPS, DiffPlace, Difference, Exchange,
    FileChange, FileConflict, FileEdit, Leftover, SaveError, SaveStore, SavedFile, SingleFile,
    Volume, VolumeKind, compare_versions,
};
pub use slots::{
    NamedSlot, SlotChange, SlotLogin, SlotProblem, key_fingerprint_is_valid, named_login_slots,
    slot_name_is_valid,
};
pub use source::{
    Entry, EntryKind, FolderId, FolderSource, GitRepository, ReadError, Source, SourceKind,
};
pub use ssh::{
    MAX_SSH_HOST, MAX_SSH_USER, RDP_DEFAULT_PORT, RdpTarget, SshLoginNote, SshRefusal, SshTarget,
    TerminalKind, VncTarget, rdp_target, ssh_host_is_valid, ssh_target, ssh_user_is_valid,
    vnc_target,
};
pub use telnet::{
    DEFAULT_TERMINAL_TYPE, MAX_SUBNEGOTIATION, MAX_TERMINAL_TYPE, TelnetClient, TelnetReceived,
    TelnetSent,
};
pub use terminal::{
    DEFAULT_FONT as TERMINAL_DEFAULT_FONT, DEFAULT_SIZE as TERMINAL_DEFAULT_SIZE,
    MAX_TERMINAL_SETTINGS, Palette, Rgb, SIZE_RANGE as TERMINAL_SIZE_RANGE, TERMINAL_FORMAT,
    TerminalSettings, TerminalSettingsError,
};
pub use validate::SchemaVersion;
pub use vault::{AgentView, MetadataText, RefState, VaultError, VaultId, VaultView};
#[cfg(feature = "vault")]
pub use vault::{
    AutoLockIdle, BwPaths, IdleOutOfRange, PickerItem, UnlockError, UnlockStart, Vault,
    VaultHelpers, VaultStatus,
};
pub use web::{MAX_WEB_URL, WebRefusal, WebScheme, WebTarget, host_is_loopback, web_target};
pub use workspace::{Body, Content, Document, ObjectFile, ReadOnly, Report, Workspace, check_file};
pub use write::{
    AccessForm, Base, ClearedField, ClearedReference, Conflict, ConflictKind, CreatedWorkspace,
    DeleteTarget, DeletionCheck, DeletionItem, DeletionPlan, LocationForm, NewWorkspaceFolder,
    NotANote, NotAnObject, NotWritable, NoteChange, ObjectChange, ObjectForm, PROCEDURE_SECTIONS,
    ProcedureChange, ProcedureForm, RemovedBecause, RemovedFile, ResourceForm, SaveAction, Saved,
    SavedChange, SavedObject, SavedProcedure, SecretCheck, SpaceForm, SuspectedField, TrashCheck,
    Unsafe, Version, WriteError, create_file_workspace, create_workspace, new_procedure_text,
};
pub use yaml_edit::NotEditable;
