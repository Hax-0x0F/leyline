//! Opening and saving a `.leyline` file (ADR 0015; issue 57).
//!
//! [`open_file`] opens a file, keeps its base in the local store and cleans
//! up after a save that did not finish. [`OpenFile::workspace`] gives the
//! workspace to show, which reads only memory. A change is checked first,
//! with the same checks as in a folder ([`OpenFile::note_change`],
//! [`OpenFile::note_removal`], [`OpenFile::space_change`],
//! [`OpenFile::resource_change`]), and saved second, in place
//! ([`OpenFile::save`]) or as a copy ([`OpenFile::save_copy`]) where the
//! volume cannot replace the file. A conflict with the file on disk comes
//! back with the comparison, and nothing is overwritten
//! ([core: Writing in a `.leyline` file]).
//!
//! [core: Writing in a `.leyline` file]: ../../../docs/single-file.md

use std::collections::HashMap;
use std::fmt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, LazyLock, Mutex, MutexGuard};

use leyline_core::{
    self as core, Base, NoteChange, ObjectChange, ObjectForm, SaveStore, SecretCheck, SingleFile,
    Version,
};

use crate::convert;
use crate::deleting::Deletion;
use crate::notes::{DraftFolder, NoteDrafts};
use crate::objects::{
    ObjectWriteError, ResourceForm, SpaceForm, core_location, core_resource, core_space,
};
use crate::procedures::{ProcedureForm, core_procedure};
use crate::types::{
    ConflictKind, DraftFailure, NoteWriteError, Problem, ReadOnlyReason, UnsafeKind,
    WorkspaceLimits, WriteRefusal,
};
use crate::{OpenWorkspace, view};

/// The versions of each file, by its path, that this run of Leyline opened,
/// saved or replaced. A file opened again, such as after a conflict, still
/// knows them as older versions; a version that another copy of Leyline
/// saved is never one of them (`SingleFile::earlier`).
static HISTORY: LazyLock<Mutex<HashMap<PathBuf, Vec<Version>>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

/// Gives `file` the versions this run knew of its path, and records its own.
fn share_history(file: &mut SingleFile) {
    let mut history = HISTORY
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    let known = history.entry(file.path().to_path_buf()).or_default();
    file.remember(known);
    known.clear();
    known.extend_from_slice(file.earlier());
    known.push(file.version());
}

/// A `.leyline` file opened for editing. One save runs at a time; every
/// call that reads or writes files runs off the shell's main thread.
#[derive(uniffi::Object)]
pub struct OpenFile {
    /// The path as the shell gave it.
    path: String,
    file: Mutex<SingleFile>,
    store: SaveStore,
    pub(crate) limits: core::Limits,
    leftovers: Vec<FileLeftover>,
    /// The file is in the store, such as a backup that was opened: it opens
    /// read-only, and only a copy of it can be saved.
    in_store: bool,
}

/// Why a `.leyline` file did not open.
#[derive(Debug, uniffi::Error)]
pub enum FileOpenError {
    /// The file was refused as a whole, such as a damaged archive or one
    /// encrypted with age (`archive-age-encrypted`). Nothing in it was read.
    Refused {
        /// The first problem found, alone: a list, as elsewhere, keeps the
        /// error small.
        problems: Vec<Problem>,
    },
    /// The local store of bases and backups cannot be opened.
    Store {
        /// What the system said.
        message: String,
    },
    /// The file cannot be read.
    Other {
        /// What the system said.
        message: String,
    },
}

impl fmt::Display for FileOpenError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for FileOpenError {}

/// A file left next to the `.leyline` file by a save that did not finish.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FileLeftover {
    /// Its path on this computer.
    pub path: String,
    /// Its version, if it could be read.
    pub version: Option<String>,
    /// Whether it was removed, because its bytes are kept elsewhere. One
    /// that was not holds a version that is nowhere else: show it to the
    /// person.
    pub removed: bool,
}

/// What kind of volume a file is on (`leyline_core::VolumeKind`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum VolumeKind {
    /// A local volume, where saving was tested.
    Local,
    /// A network share: saving there is not tested.
    Network,
    /// A folder that a sync tool keeps: saving there is not tested.
    Synced,
    /// The core cannot tell.
    Unknown,
}

/// Whether the volume can replace a file in one step
/// (`leyline_core::Exchange`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ExchangeSupport {
    /// Yes (APFS).
    Yes,
    /// No (HFS+, exFAT, FAT): only a copy can be saved.
    No,
    /// Not tested; a save finds out.
    Unknown,
}

/// The volume of a `.leyline` file.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FileVolume {
    /// What kind of volume.
    pub kind: VolumeKind,
    /// The file system's name (`apfs`, `exfat`, `smbfs`) or type number.
    pub file_system: String,
    /// Whether it can replace the file in one step.
    pub exchange: ExchangeSupport,
    /// Why a save could not replace the file, as far as can be told when it
    /// was read; `None` if nothing stands in the way. A save checks again.
    pub blocked: Option<WriteBlock>,
}

/// Why a `.leyline` file cannot be written in place
/// (`leyline_core::SingleFile::check_writable`). Only a copy can be saved.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum WriteBlock {
    /// The volume is read-only, or the folder does not let Leyline make a
    /// file in it.
    ReadOnlyFolder,
    /// The file is a link, has more than one hard link, is read-only or
    /// locked.
    Unsafe {
        /// What it is.
        kind: UnsafeKind,
    },
}

/// Where a file's backups are on this computer.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FileBackups {
    /// The folder of the file's base and backups.
    pub folder: String,
    /// The backups' paths, the newest first.
    pub backups: Vec<String>,
}

/// A change that passed its checks and waits to be saved. It names the
/// version of its file that it was based on, so saving it after another
/// change of the same file is refused.
#[derive(uniffi::Object)]
pub struct PendingChange {
    inner: core::FileChange,
    /// The other files of a change that touches several, such as a
    /// deletion, saved together with `inner`.
    more: Vec<core::FileChange>,
}

impl PendingChange {
    pub(crate) fn one(inner: core::FileChange) -> Arc<PendingChange> {
        Arc::new(PendingChange {
            inner,
            more: Vec::new(),
        })
    }

    /// A change of several files, saved together; `None` for no change.
    pub(crate) fn many(mut changes: Vec<core::FileChange>) -> Option<Arc<PendingChange>> {
        if changes.is_empty() {
            return None;
        }
        let inner = changes.remove(0);
        Some(Arc::new(PendingChange {
            inner,
            more: changes,
        }))
    }

    fn edits(&self) -> Vec<core::FileEdit<'_>> {
        let mut edits = self.inner.edits();
        for change in &self.more {
            edits.extend(change.edits());
        }
        edits
    }
}

#[uniffi::export]
impl PendingChange {
    /// The file's path in the workspace.
    #[must_use]
    pub fn path(&self) -> String {
        self.inner.path.clone()
    }

    /// The file's version after the change, which the next change of it
    /// names; `None` for a removal.
    #[must_use]
    pub fn version(&self) -> Option<String> {
        self.inner.version.map(|v| v.to_string())
    }

    /// Whether the change removes its file.
    #[must_use]
    pub fn removes(&self) -> bool {
        self.inner.bytes.is_none()
    }

    /// A space's or resource's id: new for a new object.
    #[must_use]
    pub fn id(&self) -> Option<String> {
        self.inner.id.as_ref().map(ToString::to_string)
    }

    /// A resource's access entries' ids in the form's order, new ones
    /// included.
    #[must_use]
    pub fn access_ids(&self) -> Vec<String> {
        self.inner.access.clone()
    }
}

/// A file saved in place.
#[derive(Clone, uniffi::Record)]
pub struct SavedFile {
    /// The file's version now.
    pub file_version: String,
    /// The changed file's version in the workspace, which its next change
    /// names; `None` for a removal.
    pub version: Option<String>,
    /// The workspace in the saved file. The shell uses it in place of the
    /// one it had.
    pub workspace: Arc<OpenWorkspace>,
}

impl fmt::Debug for SavedFile {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SavedFile")
            .field("file_version", &self.file_version)
            .field("version", &self.version)
            .finish_non_exhaustive()
    }
}

/// Why a file was not saved. Unless the error says otherwise, the file on
/// disk is as it was.
#[derive(Debug, uniffi::Error)]
pub enum FileSaveError {
    /// The file opens read-only, and is never rewritten.
    ReadOnly {
        /// Each reason once.
        reasons: Vec<ReadOnlyReason>,
    },
    /// The change was based on a version of its file that the opened file
    /// no longer holds, such as after another change of it. Check it again.
    Edit {
        /// The file in the workspace.
        path: String,
        /// What happened.
        kind: ConflictKind,
    },
    /// The new file would be refused when opened.
    Invalid {
        /// Why: one problem.
        problems: Vec<Problem>,
    },
    /// The new file would open read-only.
    WouldBeReadOnly {
        /// Each reason once.
        reasons: Vec<ReadOnlyReason>,
    },
    /// The file on disk is not the version that was opened. Nothing was
    /// overwritten, unless `conflict.written` is true.
    Conflict {
        /// What is known about the other version.
        conflict: FileConflict,
    },
    /// Another copy of Leyline is saving this file.
    Locked,
    /// The volume cannot replace the file in one step. Nothing was
    /// replaced; offer [`OpenFile::save_copy`].
    NoExchange,
    /// The file is a link, has more than one hard link, is read-only or
    /// locked, or is not a regular file.
    Unsafe {
        /// What it is.
        kind: UnsafeKind,
    },
    /// The disk is full.
    NoSpace,
    /// The new file did not read back as written.
    ReadBack,
    /// No backup could be kept, so nothing was replaced.
    Backup {
        /// What the system said.
        message: String,
    },
    /// The store is in the file's folder or inside it, or the file is in
    /// the store, such as a backup that was opened.
    StoreInside,
    /// The volume is read-only, or the folder does not let Leyline make a
    /// file in it. Nothing was replaced; offer [`OpenFile::save_copy`].
    ReadOnlyFolder,
    /// The new file would be larger than the limit for a `.leyline` file:
    /// Leyline stores its entries without compression.
    TooLarge {
        /// Its size, in bytes.
        size: u64,
        /// The limit, in bytes.
        limit: u64,
    },
    /// Any other error from the system.
    Other {
        /// What the system said.
        message: String,
    },
}

impl fmt::Display for FileSaveError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for FileSaveError {}

/// The file on disk changed since it was opened (`leyline_core::FileConflict`).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FileConflict {
    /// `Changed`, or `Removed` if no file is at the path now.
    pub kind: ConflictKind,
    /// The version on disk now, if it could be read. With `written`, the
    /// new version.
    pub current_version: Option<String>,
    /// The file on disk is a version that this run of Leyline opened or
    /// replaced at this path earlier: a sync tool or a person probably put
    /// an older version back. Never a version another copy saved. Taking its
    /// differences would undo saved work; the shell must say so.
    pub restored_older: bool,
    /// The differences between the opened version, this one and the one on
    /// disk, if that one opens.
    pub comparison: Option<FileComparison>,
    /// A temporary file kept after a rare race, with a third version.
    pub kept_file: Option<String>,
    /// The new version was written after all, and the other one is in
    /// `kept_file`.
    pub written: bool,
}

/// Three versions compared by object and field, and notes by section.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FileComparison {
    /// Whether the opened version was known. Without it every difference
    /// needs a choice.
    pub with_base: bool,
    /// Whether any difference needs a person's choice.
    pub needs_choice: bool,
    /// Each place that differs.
    pub differences: Vec<FileDifference>,
}

/// One place that differs.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FileDifference {
    /// Where.
    pub place: DifferencePlace,
    /// Which side changed it, or why it needs a choice.
    pub outcome: DifferenceOutcome,
}

/// Where a difference is (`leyline_core::DiffPlace`).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum DifferencePlace {
    /// A whole object: added, deleted, or compared whole.
    Object {
        /// Its id.
        id: String,
    },
    /// One top-level field of an object; `(file)` is its path.
    Field {
        /// The object's id.
        id: String,
        /// The field.
        field: String,
    },
    /// A whole note.
    Note {
        /// Its path.
        path: String,
    },
    /// One section of a note, by its heading line (`""` before the first).
    Section {
        /// The note's path.
        path: String,
        /// The heading line.
        heading: String,
    },
    /// Any other file, by its bytes.
    File {
        /// Its path.
        path: String,
    },
}

/// Which side changed a place (`leyline_core::ChangedBy`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum DifferenceOutcome {
    /// Only this computer's version.
    Mine,
    /// Only the version on disk.
    Theirs,
    /// Both, in the same way.
    Both,
    /// Both changed it differently: a person chooses.
    ChangedOnBoth,
    /// One version deleted it and the other changed it: a person chooses.
    DeletedAndChanged,
    /// No base is known: a person chooses.
    NoBase,
}

/// Opens the `.leyline` file at `path`, with its bases and backups in the
/// store at `store_path` (local state, outside the file's folder), keeping
/// `backups` backups. It records the opened version as the base and cleans
/// up after a save that did not finish ([`OpenFile::leftovers`]). Reads
/// files, so the shell calls it off its main thread.
///
/// # Errors
///
/// See [`FileOpenError`].
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn open_file(
    path: String,
    store_path: String,
    backups: u32,
    limits: WorkspaceLimits,
) -> Result<Arc<OpenFile>, FileOpenError> {
    let limits: core::Limits = (&limits).into();
    let store = SaveStore::open(Path::new(&store_path), backups as usize).map_err(|e| {
        FileOpenError::Store {
            message: e.to_string(),
        }
    })?;
    let mut file = SingleFile::open(Path::new(&path), &limits).map_err(|e| match e {
        core::ArchiveError::Refused(problem) => FileOpenError::Refused {
            problems: vec![convert::problem(&problem)],
        },
        other @ core::ArchiveError::Io(_) => FileOpenError::Other {
            message: other.to_string(),
        },
    })?;
    share_history(&mut file);
    // A file in the store is one of its own: it gets no base of its own
    // there, and the store's files are not cleaned up as its leftovers.
    let in_store = file.in_store(&store);
    if !in_store {
        // A base that cannot be kept only means that leftovers of a save
        // that did not finish are compared with one version less.
        let _ = store.keep_base(file.path(), file.source().bytes());
    }
    let leftovers = in_store
        .then(Vec::new)
        .map_or_else(|| file.clean_leftovers(&store, &limits), Ok)
        .unwrap_or_default()
        .into_iter()
        .map(|l| FileLeftover {
            path: l.path.display().to_string(),
            version: l.version.map(|v| v.to_string()),
            removed: l.removed,
        })
        .collect();
    Ok(Arc::new(OpenFile {
        path,
        file: Mutex::new(file),
        store,
        limits,
        leftovers,
        in_store,
    }))
}

// UniFFI passes owned values across the boundary, so arguments are owned.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl OpenFile {
    /// The path the file was opened at.
    #[must_use]
    pub fn path(&self) -> String {
        self.path.clone()
    }

    /// The file's version as opened or last saved.
    #[must_use]
    pub fn version(&self) -> String {
        self.lock().version().to_string()
    }

    /// The workspace in the file as opened or last saved.
    #[must_use]
    pub fn workspace(self: Arc<Self>) -> Arc<OpenWorkspace> {
        let workspace = self.lock().workspace(&self.limits);
        self.wrap(workspace)
    }

    /// Files that a save which did not finish left next to the file, found
    /// when it was opened.
    #[must_use]
    pub fn leftovers(&self) -> Vec<FileLeftover> {
        self.leftovers.clone()
    }

    /// What the core can tell about the file's volume, and whether a save
    /// could replace the file. Reads the file system, so the shell calls it
    /// off its main thread.
    #[must_use]
    pub fn volume(&self) -> FileVolume {
        let (volume, writable) = {
            let file = self.lock();
            (file.volume(), file.check_writable())
        };
        let blocked = match writable {
            Ok(()) => None,
            Err(core::SaveError::Unsafe(kind)) => Some(WriteBlock::Unsafe {
                kind: unsafe_kind(kind),
            }),
            Err(_) => Some(WriteBlock::ReadOnlyFolder),
        };
        FileVolume {
            kind: match volume.kind {
                core::VolumeKind::Local => VolumeKind::Local,
                core::VolumeKind::Network => VolumeKind::Network,
                core::VolumeKind::Synced => VolumeKind::Synced,
                _ => VolumeKind::Unknown,
            },
            file_system: volume.file_system,
            exchange: match volume.exchange {
                core::Exchange::Yes => ExchangeSupport::Yes,
                core::Exchange::No => ExchangeSupport::No,
                _ => ExchangeSupport::Unknown,
            },
            blocked,
        }
    }

    /// Checks a note to save, as [`OpenWorkspace::save_note`] does in a
    /// folder. `base_version` is the document's `version`, or `None` for a
    /// new note.
    ///
    /// # Errors
    ///
    /// See [`NoteWriteError`]. Nothing is written.
    pub fn note_change(
        &self,
        path: String,
        text: String,
        base_version: Option<String>,
        accept_suspected_secrets: bool,
    ) -> Result<Arc<PendingChange>, NoteWriteError> {
        self.writable()
            .map_err(|refusal| NoteWriteError::NotWritable { refusal })?;
        let base = base(base_version).ok_or(NoteWriteError::BadVersion)?;
        let change = NoteChange {
            path: &path,
            text: &text,
            base,
            secrets: secrets(accept_suspected_secrets),
        };
        let inner = self.lock().note_change(&change, &self.limits)?;
        Ok(PendingChange::one(inner))
    }

    /// Checks the removal of the note in `path`, which must still be
    /// `base_version`. A file has no Trash: the shell asks first, and the
    /// removed note stays in the local backups until they are pruned.
    ///
    /// # Errors
    ///
    /// See [`NoteWriteError`]. Nothing is written.
    pub fn note_removal(
        &self,
        path: String,
        base_version: String,
    ) -> Result<Arc<PendingChange>, NoteWriteError> {
        self.writable()
            .map_err(|refusal| NoteWriteError::NotWritable { refusal })?;
        let base = Version::parse(&base_version).ok_or(NoteWriteError::BadVersion)?;
        let inner = self.lock().note_removal(&path, base, &self.limits)?;
        Ok(PendingChange::one(inner))
    }

    /// Checks a space to save at `path`, as [`OpenWorkspace::save_space`]
    /// does in a folder.
    ///
    /// # Errors
    ///
    /// See [`ObjectWriteError`]. Nothing is written.
    pub fn space_change(
        &self,
        path: String,
        form: SpaceForm,
        base_version: Option<String>,
        accept_suspected_secrets: bool,
    ) -> Result<Arc<PendingChange>, ObjectWriteError> {
        let form = core_space(&form)?;
        self.object_change(
            &path,
            ObjectForm::Space(&form),
            base_version,
            accept_suspected_secrets,
        )
    }

    /// Checks a location to save at `path`, as
    /// [`OpenWorkspace::save_location`] does in a folder.
    ///
    /// # Errors
    ///
    /// See [`ObjectWriteError`]. Nothing is written.
    pub fn location_change(
        &self,
        path: String,
        form: SpaceForm,
        base_version: Option<String>,
        accept_suspected_secrets: bool,
    ) -> Result<Arc<PendingChange>, ObjectWriteError> {
        let form = core_location(&form)?;
        self.object_change(
            &path,
            ObjectForm::Location(&form),
            base_version,
            accept_suspected_secrets,
        )
    }

    /// The deletion planned in `deletion`, as one change of this file: the
    /// files that go are removed and the files whose references are cleared
    /// are changed, in one save. A file has no Trash, so what goes is gone
    /// for good after the save; `deletion` keeps it for Undo.
    ///
    /// # Errors
    ///
    /// See [`ObjectWriteError`]: `Conflict` if a file changed since the
    /// plan. Nothing is written.
    pub fn deletion_change(
        &self,
        deletion: Arc<Deletion>,
    ) -> Result<Arc<PendingChange>, ObjectWriteError> {
        self.writable()
            .map_err(|refusal| ObjectWriteError::NotWritable { refusal })?;
        let changes = self.lock().deletion_change(deletion.plan(), &self.limits)?;
        PendingChange::many(changes).ok_or(ObjectWriteError::Other {
            message: "the deletion changes nothing".to_owned(),
        })
    }

    /// The change that undoes `deletion` in this file: the files that went
    /// come back, and changed files get their old text if they still have
    /// the text the deletion wrote.
    ///
    /// # Errors
    ///
    /// See [`ObjectWriteError`]: `Conflict` if a file is at a path that
    /// the deletion emptied, or a changed file changed again.
    pub fn restore_change(
        &self,
        deletion: Arc<Deletion>,
    ) -> Result<Arc<PendingChange>, ObjectWriteError> {
        self.writable()
            .map_err(|refusal| ObjectWriteError::NotWritable { refusal })?;
        let changes = self.lock().restore_change(deletion.plan(), &self.limits)?;
        PendingChange::many(changes).ok_or(ObjectWriteError::Other {
            message: "the deletion changed nothing".to_owned(),
        })
    }

    /// Checks a resource to save at `path`, as
    /// [`OpenWorkspace::save_resource`] does in a folder.
    ///
    /// # Errors
    ///
    /// See [`ObjectWriteError`]. Nothing is written.
    pub fn resource_change(
        &self,
        path: String,
        form: ResourceForm,
        base_version: Option<String>,
        accept_suspected_secrets: bool,
    ) -> Result<Arc<PendingChange>, ObjectWriteError> {
        let form = core_resource(&form);
        self.object_change(
            &path,
            ObjectForm::Resource(&form),
            base_version,
            accept_suspected_secrets,
        )
    }

    /// Checks a procedure to save at `path`, as
    /// [`OpenWorkspace::save_procedure`] does in a folder: its front matter
    /// from `form`, its text from `text`, or both.
    ///
    /// # Errors
    ///
    /// See [`ObjectWriteError`]. Nothing is written.
    pub fn procedure_change(
        &self,
        path: String,
        form: Option<ProcedureForm>,
        text: Option<String>,
        base_version: Option<String>,
        accept_suspected_secrets: bool,
    ) -> Result<Arc<PendingChange>, ObjectWriteError> {
        self.writable()
            .map_err(|refusal| ObjectWriteError::NotWritable { refusal })?;
        let base = base(base_version).ok_or(ObjectWriteError::BadVersion)?;
        let form = form.as_ref().map(core_procedure);
        let change = core::ProcedureChange {
            path: &path,
            form: form.as_ref(),
            text: text.as_deref(),
            base,
            secrets: secrets(accept_suspected_secrets),
        };
        let inner = self.lock().procedure_change(&change, &self.limits)?;
        Ok(PendingChange::one(inner))
    }

    /// Saves `change` in place: a new archive, a lock, a check that the
    /// file is still the version that was opened, a backup and an exchange
    /// in one step.
    ///
    /// # Errors
    ///
    /// See [`FileSaveError`]. `NoExchange` means that only
    /// [`OpenFile::save_copy`] can save it; `Conflict` carries the
    /// comparison, and nothing was overwritten.
    pub fn save(self: Arc<Self>, change: Arc<PendingChange>) -> Result<SavedFile, FileSaveError> {
        let (saved, workspace) = {
            let mut file = self.lock();
            let saved = file
                .save(&change.edits(), &self.store, &self.limits)
                .map_err(save_error)?;
            share_history(&mut file);
            (saved, file.workspace(&self.limits))
        };
        Ok(SavedFile {
            file_version: saved.version.to_string(),
            version: change.inner.version.map(|v| v.to_string()),
            workspace: self.wrap(workspace),
        })
    }

    /// Saves `change` as a new file at `to`, which must not exist, and
    /// gives its version. The opened file does not change; the shell can
    /// open the copy.
    ///
    /// # Errors
    ///
    /// See [`FileSaveError`]; `Edit` with `Exists` if a file is at `to`.
    pub fn save_copy(
        &self,
        change: Arc<PendingChange>,
        to: String,
    ) -> Result<String, FileSaveError> {
        self.copy(&change.edits(), &to)
    }

    /// Saves the file as it was opened as a new file at `to`, which must
    /// not exist: for a file that opens read-only because it is in the
    /// store ([`ReadOnlyReason::InStore`]), so that the copy can be opened
    /// and changed.
    ///
    /// # Errors
    ///
    /// As [`OpenFile::save_copy`].
    pub fn save_whole_copy(&self, to: String) -> Result<String, FileSaveError> {
        self.copy(&[], &to)
    }

    /// The folder that holds this file's backups and base, on this
    /// computer, and the backups in it, the newest first. For a file in the
    /// store, the folder it is in.
    #[must_use]
    pub fn backups(&self) -> FileBackups {
        let file = self.lock();
        let folder = if self.in_store {
            file.path()
                .parent()
                .map_or_else(PathBuf::new, Path::to_path_buf)
        } else {
            self.store.folder_of(file.path())
        };
        let backups = if self.in_store {
            Vec::new()
        } else {
            self.store
                .backups(file.path())
                .unwrap_or_default()
                .into_iter()
                .map(|b| b.path.display().to_string())
                .collect()
        };
        FileBackups {
            folder: folder.display().to_string(),
            backups,
        }
    }

    /// Whether the file is in Leyline's store of bases and backups, such
    /// as a backup that a person opened. It opens read-only
    /// ([`ReadOnlyReason::InStore`]).
    #[must_use]
    pub fn in_store(&self) -> bool {
        self.in_store
    }

    /// The drafts of this file in `drafts`, by a key made from its path and
    /// its workspace's id.
    ///
    /// # Errors
    ///
    /// `InsideWorkspace` if the drafts folder is the file's folder or
    /// inside it.
    pub fn drafts(&self, drafts: Arc<DraftFolder>) -> Result<Arc<NoteDrafts>, DraftFailure> {
        let file = self.lock();
        let workspace = file.workspace(&self.limits);
        let id = workspace.identity().map(|(id, _)| id.as_str().to_owned());
        let inner = drafts.inner.for_file(&file, id.as_deref())?;
        Ok(Arc::new(NoteDrafts { inner }))
    }
}

impl OpenFile {
    /// Saves a copy with `edits` at `to`. A copy in the store is refused
    /// (`StoreInside`), where pruning could remove it.
    fn copy(&self, edits: &[core::FileEdit<'_>], to: &str) -> Result<String, FileSaveError> {
        let to = Path::new(to);
        let parent = match to.parent() {
            Some(p) if !p.as_os_str().is_empty() => p,
            _ => Path::new("."),
        };
        if self.store.holds_folder(parent).unwrap_or(false) {
            return Err(FileSaveError::StoreInside);
        }
        self.lock()
            .save_copy(edits, to, &self.limits)
            .map(|v| v.to_string())
            .map_err(save_error)
    }

    /// Refuses a change of a file in the store before it is checked. Other
    /// reasons are the core's, which each check gives.
    pub(crate) fn writable(&self) -> Result<(), WriteRefusal> {
        if self.in_store {
            return Err(WriteRefusal::ReadOnly {
                reasons: vec![ReadOnlyReason::InStore],
            });
        }
        Ok(())
    }

    pub(crate) fn lock(&self) -> MutexGuard<'_, SingleFile> {
        // A panic while the lock was held leaves the file as the last save
        // left it, which is still a consistent state.
        self.file
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    fn wrap(self: Arc<Self>, workspace: core::Workspace) -> Arc<OpenWorkspace> {
        let editable = !self.in_store && workspace.writable_as_file().is_ok();
        Arc::new(OpenWorkspace {
            view: view::View::new(self.path.clone(), workspace, editable, None),
            folder: None,
            limits: self.limits.clone(),
            file: Some(self),
            change: std::sync::Mutex::new(None),
        })
    }

    /// Plans a deletion in this file, for [`OpenWorkspace::plan_deletion`].
    pub(crate) fn plan_deletion(
        &self,
        target: core::DeleteTarget<'_>,
    ) -> Result<core::DeletionPlan, ObjectWriteError> {
        self.writable()
            .map_err(|refusal| ObjectWriteError::NotWritable { refusal })?;
        Ok(self.lock().plan_deletion(target, &self.limits)?)
    }

    fn object_change(
        &self,
        path: &str,
        form: ObjectForm<'_>,
        base_version: Option<String>,
        accept_suspected_secrets: bool,
    ) -> Result<Arc<PendingChange>, ObjectWriteError> {
        self.writable()
            .map_err(|refusal| ObjectWriteError::NotWritable { refusal })?;
        let base = base(base_version).ok_or(ObjectWriteError::BadVersion)?;
        let change = ObjectChange {
            path,
            form,
            base,
            secrets: secrets(accept_suspected_secrets),
        };
        let inner = self.lock().object_change(&change, &self.limits)?;
        Ok(PendingChange::one(inner))
    }
}

/// Why a workspace read from a file cannot be changed, if it cannot.
pub(crate) fn file_refusal(file: &OpenFile, workspace: &core::Workspace) -> Option<WriteRefusal> {
    let refusal = workspace
        .writable_as_file()
        .err()
        .map(|reason| convert::refusal(&reason));
    if !file.in_store {
        return refusal;
    }
    let mut reasons = match refusal {
        Some(WriteRefusal::ReadOnly { reasons }) => reasons,
        _ => Vec::new(),
    };
    reasons.push(ReadOnlyReason::InStore);
    Some(WriteRefusal::ReadOnly { reasons })
}

fn base(version: Option<String>) -> Option<Base> {
    match version {
        None => Some(Base::New),
        Some(text) => Version::parse(&text).map(Base::Read),
    }
}

fn secrets(accept: bool) -> SecretCheck {
    if accept {
        SecretCheck::Accepted
    } else {
        SecretCheck::Look
    }
}

fn reasons(reasons: Vec<core::ReadOnly>) -> Vec<ReadOnlyReason> {
    match convert::refusal(&core::NotWritable::ReadOnly(reasons)) {
        WriteRefusal::ReadOnly { reasons } => reasons,
        _ => Vec::new(),
    }
}

fn conflict_kind(kind: core::ConflictKind) -> ConflictKind {
    match kind {
        core::ConflictKind::Changed => ConflictKind::Changed,
        core::ConflictKind::Removed => ConflictKind::Removed,
        core::ConflictKind::Exists => ConflictKind::Exists,
        _ => ConflictKind::SimilarName,
    }
}

fn unsafe_kind(kind: core::Unsafe) -> UnsafeKind {
    match kind {
        core::Unsafe::Link => UnsafeKind::Link,
        core::Unsafe::HardLink => UnsafeKind::HardLink,
        core::Unsafe::NotAFolder => UnsafeKind::NotAFolder,
        core::Unsafe::ReadOnlyFile => UnsafeKind::ReadOnlyFile,
        core::Unsafe::Locked => UnsafeKind::Locked,
        _ => UnsafeKind::SpecialFile,
    }
}

fn save_error(error: core::SaveError) -> FileSaveError {
    match error {
        core::SaveError::ReadOnly(r) => FileSaveError::ReadOnly {
            reasons: reasons(r),
        },
        core::SaveError::Edit { path, kind } => FileSaveError::Edit {
            path,
            kind: conflict_kind(kind),
        },
        core::SaveError::Invalid(problem) => FileSaveError::Invalid {
            problems: vec![convert::problem(&problem)],
        },
        core::SaveError::WouldBeReadOnly(r) => FileSaveError::WouldBeReadOnly {
            reasons: reasons(r),
        },
        core::SaveError::Conflict(conflict) => FileSaveError::Conflict {
            conflict: FileConflict {
                kind: conflict_kind(conflict.kind),
                current_version: conflict.current.map(|v| v.to_string()),
                restored_older: conflict.restored_older,
                comparison: conflict.comparison.as_ref().map(comparison),
                kept_file: conflict.kept.map(|p| p.display().to_string()),
                written: conflict.written,
            },
        },
        core::SaveError::Locked => FileSaveError::Locked,
        core::SaveError::NoExchange => FileSaveError::NoExchange,
        core::SaveError::Unsafe(kind) => FileSaveError::Unsafe {
            kind: unsafe_kind(kind),
        },
        core::SaveError::NoSpace => FileSaveError::NoSpace,
        core::SaveError::ReadBack => FileSaveError::ReadBack,
        core::SaveError::Backup(e) => FileSaveError::Backup {
            message: e.to_string(),
        },
        core::SaveError::StoreInside => FileSaveError::StoreInside,
        core::SaveError::ReadOnlyFolder => FileSaveError::ReadOnlyFolder,
        core::SaveError::TooLarge { size, limit } => FileSaveError::TooLarge { size, limit },
        other => FileSaveError::Other {
            message: other.to_string(),
        },
    }
}

fn comparison(comparison: &core::Comparison) -> FileComparison {
    FileComparison {
        with_base: comparison.with_base,
        needs_choice: comparison.needs_choice(),
        differences: comparison
            .differences
            .iter()
            .map(|d| FileDifference {
                place: match &d.place {
                    core::DiffPlace::Object { id } => DifferencePlace::Object { id: id.clone() },
                    core::DiffPlace::Field { id, field } => DifferencePlace::Field {
                        id: id.clone(),
                        field: field.clone(),
                    },
                    core::DiffPlace::Note { path } => DifferencePlace::Note { path: path.clone() },
                    core::DiffPlace::Section { path, heading } => DifferencePlace::Section {
                        path: path.clone(),
                        heading: heading.clone(),
                    },
                    core::DiffPlace::File { path } => DifferencePlace::File { path: path.clone() },
                    // `DiffPlace` is non-exhaustive; a place added later is
                    // shown as a file to compare by hand.
                    other => DifferencePlace::File {
                        path: format!("{other:?}"),
                    },
                },
                outcome: match d.outcome {
                    core::ChangedBy::Mine => DifferenceOutcome::Mine,
                    core::ChangedBy::Theirs => DifferenceOutcome::Theirs,
                    core::ChangedBy::Both => DifferenceOutcome::Both,
                    core::ChangedBy::Conflict(core::ChoiceNeeded::Both) => {
                        DifferenceOutcome::ChangedOnBoth
                    }
                    core::ChangedBy::Conflict(core::ChoiceNeeded::DeletedAndChanged) => {
                        DifferenceOutcome::DeletedAndChanged
                    }
                    // Anything else needs a choice too.
                    _ => DifferenceOutcome::NoBase,
                },
            })
            .collect(),
    }
}

#[uniffi::export]
impl OpenWorkspace {
    /// The `.leyline` file that this workspace was read from, through which
    /// it is changed and saved; `None` for a folder.
    #[must_use]
    pub fn file(&self) -> Option<Arc<OpenFile>> {
        self.file.clone()
    }
}
