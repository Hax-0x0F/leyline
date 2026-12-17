//! Saving a `.leyline` file (ADR 0015, Saving and Conflicts).
//!
//! [`SingleFile`] is a `.leyline` file opened for editing. A save rewrites
//! the whole archive:
//!
//! 1. The edits are applied to the files that were opened, each checked
//!    against the version it was based on. The new archive is written in
//!    memory and read back with the same checks as opening; it must not be
//!    refused or open read-only.
//! 2. It is written to a private temporary file next to the original, synced
//!    to the disk, and read back from it.
//! 3. The original is opened, an advisory lock (`flock`) is taken on it for
//!    other copies of Leyline, and its SHA-256 must still be the version
//!    that was opened. Other programs and sync tools may ignore the lock.
//! 4. The original's bytes are kept as a backup in a [`SaveStore`].
//! 5. The temporary file and the original are exchanged in one step
//!    (`renameatx_np` with `RENAME_SWAP` on macOS, `renameat2` with
//!    `RENAME_EXCHANGE` on Linux), and the file that was replaced is read
//!    again. If it is not the version that was opened, another program wrote
//!    in the meantime: the two are exchanged back and the save is a
//!    [`FileConflict`]. Otherwise the replaced file is removed.
//! 6. Where the file system cannot exchange, nothing is replaced
//!    ([`SaveError::NoExchange`]); [`SingleFile::save_copy`] saves a copy
//!    instead.
//!
//! A conflict carries the version on disk now and a [`Comparison`] of the
//! base, this version and that one. Nothing is overwritten silently. What
//! these steps cannot rule out is in `core/docs/single-file.md`.
//!
//! Notes, spaces and resources become [`FileEdit`]s through the checks of
//! a folder write in [`edit`]: [`SingleFile::note_change`],
//! [`SingleFile::note_removal`] and [`SingleFile::object_change`]. Opening
//! and saving are on for local volumes since prototype 12 items 1 to 3
//! passed (ADR 0015); [`SingleFile::volume`] says what kind of volume the
//! file is on.

use std::collections::BTreeMap;
use std::fs::File;
use std::io::{self, Read, Write as _};
use std::os::fd::OwnedFd;
use std::os::unix::fs::FileExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use rustix::fs::{AtFlags, FileType, FlockOperation, Mode, OFlags, RenameFlags};
use rustix::io::Errno;

use crate::archive::{ArchiveError, ArchiveSource};
use crate::diagnostic::{Code, Diagnostic};
use crate::limits::Limits;
use crate::source::Source;
use crate::workspace::{ReadOnly, Workspace};
use crate::write::{Base, ConflictKind, Unsafe, Version};

pub(crate) mod compare;
mod edit;
mod store;
mod volume;
pub(crate) mod zip;

pub use compare::{ChangedBy, ChoiceNeeded, Comparison, DiffPlace, Difference, compare_versions};
pub use edit::FileChange;
pub use store::{Backup, DEFAULT_BACKUPS, SaveStore};
pub use volume::{Exchange, Volume, VolumeKind};

/// The end of a temporary file's name, after `.<file name>.`.
const TEMP_SUFFIX: &str = ".leyline-tmp";

/// Most earlier versions that an open file remembers.
const MAX_EARLIER: usize = 256;

/// One change to a file in a `.leyline` file.
#[derive(Clone, Copy, Debug)]
pub enum FileEdit<'a> {
    /// Writes a file: a new one ([`Base::New`]) or one that had the version
    /// that the change was based on ([`Base::Read`]).
    Put {
        /// The path in the workspace.
        path: &'a str,
        /// The new bytes.
        bytes: &'a [u8],
        /// What the change was based on.
        base: Base,
    },
    /// Removes a file that had this version.
    Remove {
        /// The path in the workspace.
        path: &'a str,
        /// The version that was read.
        base: Version,
    },
}

/// A `.leyline` file opened for editing.
#[derive(Debug)]
pub struct SingleFile {
    /// The folder that holds the file, opened when the file was.
    dir: OwnedFd,
    /// The path, with its folder's real path, which names the file in a
    /// [`SaveStore`].
    path: PathBuf,
    name: String,
    source: ArchiveSource,
    version: Version,
    /// The path was a symbolic link. Reading follows it; saving does not.
    linked: bool,
    /// The versions that this open file started from or replaced, oldest
    /// first, without the one it holds now. Only these are older versions
    /// put back: another copy of Leyline shares the store, so a base or a
    /// backup there may be a newer version that the other copy saved.
    earlier: Vec<Version>,
}

/// A successful save.
#[derive(Debug)]
pub struct SavedFile {
    /// The version now on disk.
    pub version: Version,
    /// The backup of the version it replaced.
    pub backup: Backup,
}

/// A save that was refused because the file is not the version that was
/// opened. Nothing was overwritten, except in one rare race that
/// [`FileConflict::written`] marks.
#[derive(Debug)]
pub struct FileConflict {
    /// What happened: [`ConflictKind::Changed`] or [`ConflictKind::Removed`].
    pub kind: ConflictKind,
    /// The version at the path now, if a file could be read there. When
    /// `written` is true, this is the new version.
    pub current: Option<Version>,
    /// That file's bytes, if it could be read within the size limit.
    pub other: Option<Vec<u8>>,
    /// The file on disk is a version that this open file started from or
    /// replaced ([`SingleFile::earlier`]). A sync tool or a person probably
    /// restored an older version, and taking its changes would undo saved
    /// work. A version that another copy of Leyline saved is never marked,
    /// though the store they share may hold it
    /// (`docs/findings/single-file.md#an-older-version-that-a-sync-tool-restores-looks-like-a-change-made-elsewhere`).
    pub restored_older: bool,
    /// The differences between the version that was opened, the new one and
    /// the one on disk, when that one opens. Saving the new one needs a
    /// person's choice for each difference that [`Comparison::needs_choice`]
    /// reports, and their review of the rest.
    pub comparison: Option<Comparison>,
    /// A temporary file that holds a third version that appeared during the
    /// save, kept and never deleted. `None` in every ordinary conflict.
    pub kept: Option<PathBuf>,
    /// The new version was written after all: another program changed the
    /// file between the check and the exchange, and the exchange back failed.
    /// The other version is then in `kept`.
    pub written: bool,
}

/// Why a `.leyline` file was not saved. Unless the error says otherwise, the
/// file on disk is as it was, and no temporary file is left.
#[derive(Debug)]
#[non_exhaustive]
pub enum SaveError {
    /// The file opens read-only, for these reasons, and is never rewritten.
    ReadOnly(Vec<ReadOnly>),
    /// An edit was based on a version that the opened file does not have.
    Edit {
        /// The path of the edit.
        path: String,
        /// [`ConflictKind::Changed`], [`ConflictKind::Removed`] or
        /// [`ConflictKind::Exists`].
        kind: ConflictKind,
    },
    /// The new archive would be refused when opened. The diagnostic says why.
    Invalid(Box<Diagnostic>),
    /// The new archive would open read-only, for these reasons.
    WouldBeReadOnly(Vec<ReadOnly>),
    /// The file on disk is not the version that was opened.
    Conflict(Box<FileConflict>),
    /// Another copy of Leyline is saving this file.
    Locked,
    /// The file system cannot exchange two files in one step, so the original
    /// was not replaced. [`SingleFile::save_copy`] saves a copy instead.
    NoExchange,
    /// The file is a link, has more than one hard link, is read-only or
    /// locked, or is not a regular file.
    Unsafe(Unsafe),
    /// The disk is full. Nothing was replaced.
    NoSpace,
    /// The temporary file did not read back as written. Nothing was replaced.
    ReadBack,
    /// The backup could not be kept, so nothing was replaced.
    Backup(io::Error),
    /// The store is the file's folder or inside it, where a sync tool would
    /// pick backups up; or the file is in the store, such as a backup that
    /// was opened, where a change saved in place would later be pruned.
    /// [`SingleFile::save_copy`] saves it elsewhere.
    StoreInside,
    /// The volume is read-only, such as a mounted disk image, or the folder
    /// does not let Leyline make a file in it. Nothing was replaced;
    /// [`SingleFile::save_copy`] can save elsewhere.
    ReadOnlyFolder,
    /// The new archive would be larger than the limit for a `.leyline`
    /// file. The writer stores entries without compression, so a file that
    /// another program compressed can open but not be saved as it grew.
    TooLarge {
        /// The new archive's size, in bytes.
        size: u64,
        /// The limit ([`Limits::max_archive_size`]).
        limit: u64,
    },
    /// An error from the system.
    Io(io::Error),
}

impl std::fmt::Display for SaveError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            SaveError::ReadOnly(_) => f.write_str("the file opens read-only"),
            SaveError::Edit { path, .. } => write!(f, "{path} changed since it was read"),
            SaveError::Invalid(d) => f.write_str(&d.message),
            SaveError::WouldBeReadOnly(_) => f.write_str("the new file would open read-only"),
            SaveError::Conflict(_) => f.write_str("the file changed since it was opened"),
            SaveError::Locked => f.write_str("another copy of Leyline is saving this file"),
            SaveError::NoExchange => {
                f.write_str("this file system cannot replace the file safely; save a copy")
            }
            SaveError::Unsafe(u) => write!(f, "the file cannot be replaced safely: {u:?}"),
            SaveError::NoSpace => f.write_str("the disk is full"),
            SaveError::ReadBack => f.write_str("the new file did not read back as written"),
            SaveError::Backup(e) => write!(f, "no backup could be kept: {e}"),
            SaveError::StoreInside => {
                f.write_str("the file and the folder of backups are one inside the other")
            }
            SaveError::ReadOnlyFolder => f.write_str("the volume or folder is read-only"),
            SaveError::TooLarge { size, limit } => {
                write!(
                    f,
                    "the new file would be {size} bytes, over the limit of {limit}"
                )
            }
            SaveError::Io(e) => e.fmt(f),
        }
    }
}

impl std::error::Error for SaveError {}

impl From<Errno> for SaveError {
    fn from(errno: Errno) -> SaveError {
        match errno {
            Errno::NOSPC | Errno::DQUOT => SaveError::NoSpace,
            Errno::ROFS => SaveError::ReadOnlyFolder,
            _ => SaveError::Io(errno.into()),
        }
    }
}

impl From<io::Error> for SaveError {
    fn from(error: io::Error) -> SaveError {
        match error.raw_os_error().map(Errno::from_raw_os_error) {
            Some(errno @ (Errno::NOSPC | Errno::DQUOT | Errno::ROFS)) => errno.into(),
            _ => SaveError::Io(error),
        }
    }
}

/// A file left next to a `.leyline` file by a save that did not finish.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Leftover {
    /// Its path.
    pub path: PathBuf,
    /// Its version, if it could be read.
    pub version: Option<Version>,
    /// Whether it was removed: only a file whose bytes are the file on disk
    /// now, a backup or the base, so nothing is lost.
    pub removed: bool,
}

/// The steps of a save, for tests that stop or interfere between them.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Step {
    /// The temporary file is written, synced and read back.
    Written,
    /// The original is open and locked; its version is not yet checked.
    Locked,
    /// The original was checked to be the version that was opened.
    Checked,
    /// The backup is kept.
    BackedUp,
    /// The files were exchanged; the replaced one is not yet checked.
    Exchanged,
    /// The replaced file is not the one that was opened; about to exchange
    /// back.
    ExchangeBack,
}

/// What a test hook wants after a step.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Flow {
    Continue,
    /// Stop here as a crash would: leave every file as it is.
    Crash,
}

fn crashed() -> SaveError {
    SaveError::Io(io::Error::new(
        io::ErrorKind::Interrupted,
        "stopped by a test",
    ))
}

impl SingleFile {
    /// Opens the `.leyline` file at `path` and checks all of it, as
    /// [`ArchiveSource::open`] does. A link given as the path is followed for
    /// reading, but such a file cannot be saved.
    ///
    /// # Errors
    ///
    /// As [`ArchiveSource::open`].
    pub fn open(path: &Path, limits: &Limits) -> Result<SingleFile, ArchiveError> {
        let parent = match path.parent() {
            Some(p) if !p.as_os_str().is_empty() => p,
            _ => Path::new("."),
        };
        let name = path
            .file_name()
            .and_then(|n| n.to_str())
            .ok_or_else(|| {
                ArchiveError::Io(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "the file name is not UTF-8",
                ))
            })?
            .to_owned();
        let dir = rustix::fs::open(
            parent,
            OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
            Mode::empty(),
        )
        .map_err(|e| ArchiveError::Io(e.into()))?;
        let linked = rustix::fs::statat(&dir, name.as_str(), AtFlags::SYMLINK_NOFOLLOW)
            .is_ok_and(|s| FileType::from_raw_mode(s.st_mode) == FileType::Symlink);
        let fd = rustix::fs::openat(
            &dir,
            name.as_str(),
            OFlags::RDONLY | OFlags::NONBLOCK | OFlags::CLOEXEC,
            Mode::empty(),
        )
        .map_err(|e| ArchiveError::Io(e.into()))?;
        let bytes = read_regular(fd, limits.max_archive_size).map_err(ArchiveError::Io)?;
        let Some(bytes) = bytes else {
            return Err(crate::archive::too_large(limits));
        };
        let version = Version::of(&bytes);
        let source = ArchiveSource::from_bytes(bytes, limits)?;
        // The folder's real path names the file in a store, so that the
        // same file opened by another spelling of its path has one base.
        let real =
            std::fs::canonicalize(parent).map_or_else(|_| path.to_path_buf(), |p| p.join(&name));
        Ok(SingleFile {
            dir,
            path: real,
            name,
            source,
            version,
            linked,
            earlier: Vec::new(),
        })
    }

    /// The versions that this file started from or replaced before the one
    /// it holds now, oldest first. A shell that opens the same path again,
    /// such as after a conflict, gives them to [`SingleFile::remember`].
    #[must_use]
    pub fn earlier(&self) -> &[Version] {
        &self.earlier
    }

    /// Adds versions that an earlier opening of the same path started from
    /// or replaced, so that a conflict still knows them as older versions.
    /// The version it holds now is never one of them.
    pub fn remember(&mut self, versions: &[Version]) {
        for &version in versions {
            if version != self.version && !self.earlier.contains(&version) {
                self.earlier.push(version);
            }
        }
        let extra = self.earlier.len().saturating_sub(MAX_EARLIER);
        self.earlier.drain(..extra);
    }

    /// The archive as it was opened or last saved.
    #[must_use]
    pub fn source(&self) -> &ArchiveSource {
        &self.source
    }

    /// The workspace in it.
    #[must_use]
    pub fn workspace(&self, limits: &Limits) -> Workspace {
        Workspace::read(&self.source, limits)
    }

    /// The version that was opened or last saved.
    #[must_use]
    pub fn version(&self) -> Version {
        self.version
    }

    /// The path that the file was opened at, with its folder's real path.
    #[must_use]
    pub fn path(&self) -> &Path {
        &self.path
    }

    /// What kind of volume the file is on, as far as the core can tell.
    /// Reads the file system's details and looks for a sync tool's marker in
    /// the folders above, so the shell calls it off its main thread.
    #[must_use]
    pub fn volume(&self) -> Volume {
        volume::of(&self.dir, &self.path)
    }

    /// Whether a save could replace the file, as far as can be told without
    /// one: the volume and the folder allow writing, and the file is not a
    /// link, a file with more than one hard link, read-only or locked. The
    /// shell says so when the file opens; a save checks again. Reads the
    /// file system, so the shell calls it off its main thread.
    ///
    /// # Errors
    ///
    /// The [`SaveError`] that a save would give: [`SaveError::ReadOnlyFolder`]
    /// or [`SaveError::Unsafe`].
    pub fn check_writable(&self) -> Result<(), SaveError> {
        if self.linked {
            return Err(SaveError::Unsafe(Unsafe::Link));
        }
        if rustix::fs::fstatvfs(&self.dir)
            .is_ok_and(|v| v.f_flag.contains(rustix::fs::StatVfsMountFlags::RDONLY))
        {
            return Err(SaveError::ReadOnlyFolder);
        }
        if let Err(Errno::ACCESS | Errno::PERM | Errno::ROFS) = rustix::fs::accessat(
            &self.dir,
            ".",
            rustix::fs::Access::WRITE_OK,
            AtFlags::EACCESS,
        ) {
            return Err(SaveError::ReadOnlyFolder);
        }
        // Gone or unreadable: a save says what it finds.
        let Ok(stat) = rustix::fs::statat(&self.dir, self.name.as_str(), AtFlags::SYMLINK_NOFOLLOW)
        else {
            return Ok(());
        };
        if FileType::from_raw_mode(stat.st_mode) != FileType::RegularFile {
            return Err(SaveError::Unsafe(Unsafe::SpecialFile));
        }
        if stat.st_nlink > 1 {
            return Err(SaveError::Unsafe(Unsafe::HardLink));
        }
        may_replace(&self.dir, &self.name, &stat)
    }

    /// Whether the file is in `store`, such as a backup that a person
    /// opened. It is never saved in place ([`SaveError::StoreInside`]); the
    /// shell opens it read-only and offers [`SingleFile::save_copy`].
    #[must_use]
    pub fn in_store(&self, store: &SaveStore) -> bool {
        store.holds(&self.dir).unwrap_or(false)
    }

    /// The folder that holds the file, opened when the file was.
    pub(crate) fn folder(&self) -> &OwnedFd {
        &self.dir
    }

    /// Saves the edits ([module docs](self)). On success the file is the new
    /// version, the store holds it as the base, and this value reads it.
    ///
    /// # Errors
    ///
    /// See [`SaveError`]. After every error but [`FileConflict::written`],
    /// the file on disk is as it was.
    pub fn save(
        &mut self,
        edits: &[FileEdit<'_>],
        store: &SaveStore,
        limits: &Limits,
    ) -> Result<SavedFile, SaveError> {
        self.save_with(edits, store, limits, &mut |_| Flow::Continue)
    }

    /// The archive with the edits applied, checked as opening checks it.
    fn build(
        &self,
        edits: &[FileEdit<'_>],
        limits: &Limits,
    ) -> Result<(Vec<u8>, ArchiveSource), SaveError> {
        let reasons = self.workspace(limits).check().read_only_reasons();
        if !reasons.is_empty() {
            return Err(SaveError::ReadOnly(reasons));
        }
        let mut files = BTreeMap::new();
        for path in self.source.file_paths() {
            let bytes = self
                .source
                .read(&path, u64::MAX)
                .map_err(|_| SaveError::ReadBack)?;
            files.insert(path, bytes);
        }
        for edit in edits {
            let (path, base) = match *edit {
                FileEdit::Put { path, base, .. } => (path, base),
                FileEdit::Remove { path, base } => (path, Base::Read(base)),
            };
            let now = files.get(path).map(|b| Version::of(b));
            let refused = |kind| SaveError::Edit {
                path: path.to_owned(),
                kind,
            };
            match (base, now) {
                (Base::New, Some(_)) => return Err(refused(ConflictKind::Exists)),
                (Base::Read(_), None) => return Err(refused(ConflictKind::Removed)),
                (Base::Read(v), Some(n)) if v != n => return Err(refused(ConflictKind::Changed)),
                _ => {}
            }
            match *edit {
                FileEdit::Put { path, bytes, .. } => {
                    files.insert(path.to_owned(), bytes.to_vec());
                }
                FileEdit::Remove { path, .. } => {
                    files.remove(path);
                }
            }
        }
        let bytes = zip::write(&files).map_err(|zip::ZipError::PathTooLong(path)| {
            SaveError::Invalid(Box::new(
                Diagnostic::new(
                    Code::ArchivePathTooLong,
                    crate::message::text::archive_path_too_long(),
                    crate::message::text::archive_path_too_long_fix(),
                )
                .in_file(path),
            ))
        })?;
        // Checked before the reader's own check, whose message is about a
        // damaged file rather than its size.
        let size = bytes.len() as u64;
        if size > limits.max_archive_size {
            return Err(SaveError::TooLarge {
                size,
                limit: limits.max_archive_size,
            });
        }
        let source = match ArchiveSource::from_bytes(bytes.clone(), limits) {
            Ok(source) => source,
            Err(ArchiveError::Refused(problem)) => return Err(SaveError::Invalid(problem)),
            Err(ArchiveError::Io(error)) => return Err(SaveError::Io(error)),
        };
        let reasons = Workspace::read(&source, limits).check().read_only_reasons();
        if !reasons.is_empty() {
            return Err(SaveError::WouldBeReadOnly(reasons));
        }
        Ok((bytes, source))
    }

    pub(crate) fn save_with(
        &mut self,
        edits: &[FileEdit<'_>],
        store: &SaveStore,
        limits: &Limits,
        hook: &mut dyn FnMut(Step) -> Flow,
    ) -> Result<SavedFile, SaveError> {
        if self.linked {
            return Err(SaveError::Unsafe(Unsafe::Link));
        }
        if store.inside(&self.dir)? || store.holds(&self.dir)? {
            return Err(SaveError::StoreInside);
        }
        let (bytes, source) = self.build(edits, limits)?;
        match self.replace(&bytes, store, limits, hook) {
            Ok(backup) => {
                // A base that cannot be kept only means that a later conflict
                // is compared without one, which asks about every change.
                let _ = store.keep_base(&self.path, &bytes);
                let replaced = self.version;
                self.source = source;
                self.version = Version::of(&bytes);
                self.remember(&[replaced]);
                Ok(SavedFile {
                    version: self.version,
                    backup,
                })
            }
            Err(SaveError::Conflict(mut conflict)) => {
                self.explain(&mut conflict, &source, limits);
                Err(SaveError::Conflict(conflict))
            }
            Err(error) => Err(error),
        }
    }

    /// Steps 1 to 5 of a save: puts `bytes` in place of the original.
    fn replace(
        &self,
        bytes: &[u8],
        store: &SaveStore,
        limits: &Limits,
        hook: &mut dyn FnMut(Step) -> Flow,
    ) -> Result<Backup, SaveError> {
        let written = Version::of(bytes);
        let dir = &self.dir;
        let name = self.name.as_str();

        // 1. A private temporary file next to the original, with its
        // permission bits.
        let stat = match rustix::fs::statat(dir, name, AtFlags::SYMLINK_NOFOLLOW) {
            Ok(stat) => stat,
            Err(Errno::NOENT) => return Err(Self::conflict(None)),
            Err(errno) => return Err(errno.into()),
        };
        let mode = Mode::from_raw_mode(stat.st_mode) & (Mode::RWXU | Mode::RWXG | Mode::RWXO);
        let mut temp = Temp::create(dir, name, mode)?;
        temp.write(bytes)?;
        if hook(Step::Written) == Flow::Crash {
            temp.forget();
            return Err(crashed());
        }

        // 2. Lock and check the original.
        let (original, theirs) = match self.lock(limits)? {
            Locked::File(fd, bytes) => (fd, bytes),
            Locked::Missing => return Err(Self::conflict(None)),
        };
        if hook(Step::Locked) == Flow::Crash {
            temp.forget();
            return Err(crashed());
        }
        let Some(theirs) = theirs.filter(|b| Version::of(b) == self.version) else {
            drop(original);
            return Err(Self::conflict(Some(read_at(dir, name, limits)?)));
        };
        if hook(Step::Checked) == Flow::Crash {
            temp.forget();
            return Err(crashed());
        }

        // 3. Keep a backup.
        let backup = store
            .keep_backup(&self.path, &theirs)
            .map_err(SaveError::Backup)?;
        if hook(Step::BackedUp) == Flow::Crash {
            temp.forget();
            return Err(crashed());
        }

        // 4. Exchange, and check what was replaced.
        match rename_with(dir, &temp.name, name, RenameFlags::EXCHANGE) {
            Ok(()) => {}
            Err(Errno::NOENT) => return Err(Self::conflict(None)),
            Err(errno) if unsupported(errno) => return Err(SaveError::NoExchange),
            Err(errno) => return Err(errno.into()),
        }
        if hook(Step::Exchanged) == Flow::Crash {
            temp.forget();
            return Err(crashed());
        }
        let replaced = read_at(dir, &temp.name, limits);
        let replaced_version = match &replaced {
            Ok(At::File(Some(b))) => Some(Version::of(b)),
            _ => None,
        };
        if replaced_version != Some(self.version) {
            if hook(Step::ExchangeBack) == Flow::Crash {
                temp.forget();
                return Err(crashed());
            }
            return Err(self.exchange_back(temp, &replaced, written, limits));
        }
        drop(temp);
        drop(original);
        let _ = rustix::fs::fsync(dir);
        Ok(backup)
    }

    /// Opens the original and takes the lock. The path must still name the
    /// locked file afterwards; another save may have replaced it meanwhile.
    fn lock(&self, limits: &Limits) -> Result<Locked, SaveError> {
        let name = self.name.as_str();
        for _ in 0..3 {
            let fd = match rustix::fs::openat(
                &self.dir,
                name,
                OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC,
                Mode::empty(),
            ) {
                Ok(fd) => fd,
                Err(Errno::NOENT) => return Ok(Locked::Missing),
                Err(Errno::LOOP) => return Err(SaveError::Unsafe(Unsafe::Link)),
                Err(errno) => return Err(errno.into()),
            };
            let stat = rustix::fs::fstat(&fd)?;
            if FileType::from_raw_mode(stat.st_mode) != FileType::RegularFile {
                return Err(SaveError::Unsafe(Unsafe::SpecialFile));
            }
            if stat.st_nlink > 1 {
                return Err(SaveError::Unsafe(Unsafe::HardLink));
            }
            may_replace(&self.dir, name, &stat)?;
            match rustix::fs::flock(&fd, FlockOperation::NonBlockingLockExclusive) {
                Ok(()) => {}
                Err(Errno::WOULDBLOCK) => return Err(SaveError::Locked),
                // A file system without locks: go on, as other programs may
                // ignore the lock anyway.
                Err(errno) if unsupported(errno) => {}
                Err(errno) => return Err(errno.into()),
            }
            let file = Flocked::new(File::from(fd));
            match rustix::fs::statat(&self.dir, name, AtFlags::SYMLINK_NOFOLLOW) {
                Ok(now) if now.st_dev == stat.st_dev && now.st_ino == stat.st_ino => {
                    let mut bytes = Vec::new();
                    (&file.0)
                        .take(limits.max_archive_size.saturating_add(1))
                        .read_to_end(&mut bytes)?;
                    let bytes = (bytes.len() as u64 <= limits.max_archive_size).then_some(bytes);
                    return Ok(Locked::File(file, bytes));
                }
                Ok(_) => {}
                Err(Errno::NOENT) => return Ok(Locked::Missing),
                Err(errno) => return Err(errno.into()),
            }
        }
        // The path kept changing while it was locked.
        Err(Self::conflict(Some(read_at(&self.dir, name, limits)?)))
    }

    /// A conflict with what is at the path now.
    fn conflict(now: Option<At>) -> SaveError {
        let other = match now {
            Some(At::File(bytes)) => Some(bytes),
            _ => None,
        };
        let kind = if other.is_some() {
            ConflictKind::Changed
        } else {
            ConflictKind::Removed
        };
        let other = other.flatten();
        SaveError::Conflict(Box::new(FileConflict {
            kind,
            current: other.as_deref().map(Version::of),
            other,
            restored_older: false,
            comparison: None,
            kept: None,
            written: false,
        }))
    }

    /// Fills in what a conflict can say about the other version: whether it
    /// is one that this open file started from or replaced, and the
    /// comparison.
    fn explain(&self, conflict: &mut FileConflict, mine: &ArchiveSource, limits: &Limits) {
        let Some(other) = &conflict.other else { return };
        conflict.restored_older = self.earlier.contains(&Version::of(other));
        if let Ok(theirs) = ArchiveSource::from_bytes(other.clone(), limits) {
            conflict.comparison = Some(compare_versions(Some(&self.source), mine, &theirs, limits));
        }
    }

    /// After an exchange that replaced a file that is not the one opened:
    /// exchange back, so the other version is in place again.
    fn exchange_back(
        &self,
        mut temp: Temp<'_>,
        replaced: &Result<At, SaveError>,
        written: Version,
        limits: &Limits,
    ) -> SaveError {
        let dir = &self.dir;
        let other = match replaced {
            Ok(At::File(bytes)) => bytes.clone(),
            _ => None,
        };
        let mut conflict = FileConflict {
            kind: ConflictKind::Changed,
            current: other.as_deref().map(Version::of),
            other,
            restored_older: false,
            comparison: None,
            kept: None,
            written: false,
        };
        let kept = self
            .path
            .parent()
            .unwrap_or(Path::new("."))
            .join(&temp.name);
        if rename_with(dir, &temp.name, &self.name, RenameFlags::EXCHANGE).is_err() {
            temp.forget();
            conflict.kept = Some(kept);
            conflict.written = true;
            conflict.current = Some(written);
            return SaveError::Conflict(Box::new(conflict));
        }
        // The temporary name should hold the new version again. If a third
        // version came in the meantime, keep it rather than delete it.
        match read_at(dir, &temp.name, limits) {
            Ok(At::File(Some(b))) if Version::of(&b) == written => {
                if let Err(SaveError::Unsafe(u)) = replaced {
                    return SaveError::Unsafe(*u);
                }
            }
            Ok(At::Missing) => temp.forget(),
            _ => {
                temp.forget();
                conflict.kept = Some(kept);
            }
        }
        SaveError::Conflict(Box::new(conflict))
    }

    /// Saves the edits as a new file at `to`, which must not exist. For a
    /// file system that cannot exchange, and for a conflict that the person
    /// wants to keep apart. The opened file does not change.
    ///
    /// # Errors
    ///
    /// As [`SingleFile::save`]; [`ConflictKind::Exists`] in a
    /// [`SaveError::Edit`] if a file is at `to`.
    pub fn save_copy(
        &self,
        edits: &[FileEdit<'_>],
        to: &Path,
        limits: &Limits,
    ) -> Result<Version, SaveError> {
        let (bytes, _) = self.build(edits, limits)?;
        let parent = match to.parent() {
            Some(p) if !p.as_os_str().is_empty() => p,
            _ => Path::new("."),
        };
        let name = to
            .file_name()
            .and_then(|n| n.to_str())
            .ok_or_else(|| SaveError::Io(io::ErrorKind::InvalidInput.into()))?;
        let dir = rustix::fs::open(
            parent,
            OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
            Mode::empty(),
        )?;
        let exists = || SaveError::Edit {
            path: to.display().to_string(),
            kind: ConflictKind::Exists,
        };
        let mut temp = Temp::create(&dir, name, Mode::from_raw_mode(0o666))?;
        temp.write(&bytes)?;
        match rename_with(&dir, &temp.name, name, RenameFlags::NOREPLACE) {
            Ok(()) => temp.forget(),
            Err(Errno::EXIST) => return Err(exists()),
            Err(errno) if unsupported(errno) => {
                // A hard link refuses to replace too, where renames with
                // flags are missing.
                match link_at(&dir, &temp.name, name) {
                    Ok(()) => {}
                    Err(Errno::EXIST) => return Err(exists()),
                    // exFAT on macOS has neither: write the copy in place,
                    // made with an exclusive create so that it still never
                    // replaces a file. A reader can see it half written,
                    // which a rename avoids, so this comes last.
                    // docs/findings/single-file.md#exfat-has-no-rename-without-replace-and-no-hard-links
                    Err(errno) if unsupported(errno) => write_new(&dir, name, &bytes, exists)?,
                    Err(errno) => return Err(errno.into()),
                }
            }
            Err(errno) => return Err(errno.into()),
        }
        let _ = rustix::fs::fsync(&dir);
        Ok(Version::of(&bytes))
    }

    /// Looks at the temporary files that a save which did not finish left
    /// next to the file, and removes only those whose bytes are the file on
    /// disk now, a backup or the base, each read under a lock just before it
    /// is removed. Every other one is kept for a person, and listed. A file
    /// that a running save holds locked, or that is gone, is left out; one
    /// that cannot be opened or locked for another reason, such as too many
    /// open files, is kept and listed without a version.
    ///
    /// # Errors
    ///
    /// If the folder cannot be read.
    pub fn clean_leftovers(&self, store: &SaveStore, limits: &Limits) -> io::Result<Vec<Leftover>> {
        let prefix = format!(".{}.", self.name);
        let mut known: Vec<Version> = vec![self.version];
        if let Ok(At::File(Some(now))) = read_at(&self.dir, &self.name, limits) {
            known.push(Version::of(&now));
        }
        if let Ok(Some(base)) = store.base(&self.path, limits.max_archive_size) {
            known.push(Version::of(&base));
        }
        known.extend(store.backups(&self.path)?.iter().map(|b| b.version));
        let folder = self.path.parent().unwrap_or(Path::new("."));
        let mut out = Vec::new();
        let entries = rustix::fs::Dir::read_from(&self.dir)?;
        for entry in entries {
            let entry = entry?;
            let Ok(name) = entry.file_name().to_str() else {
                continue;
            };
            if !is_temp_of(name, &prefix) {
                continue;
            }
            let (fd, version) = match self.unused(name, limits) {
                Found::Skip => continue,
                Found::Unreadable => (None, None),
                Found::Open(fd, version) => (Some(fd), version),
            };
            let removed = fd.is_some()
                && version.is_some_and(|v| known.contains(&v))
                && rustix::fs::unlinkat(&self.dir, name, AtFlags::empty()).is_ok();
            drop(fd);
            out.push(Leftover {
                path: folder.join(name),
                version,
                removed,
            });
        }
        out.sort_by(|a, b| a.path.cmp(&b.path));
        Ok(out)
    }
}

impl SingleFile {
    /// Opens a leftover and locks it, with its version.
    fn unused(&self, name: &str, limits: &Limits) -> Found {
        #[cfg(test)]
        if let Some(errno) = tests::FAIL_OPEN.with(std::cell::Cell::take) {
            return Self::unopened(errno);
        }
        let fd = match rustix::fs::openat(
            &self.dir,
            name,
            OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC,
            Mode::empty(),
        ) {
            Ok(fd) => fd,
            Err(errno) => return Self::unopened(errno),
        };
        match rustix::fs::flock(&fd, FlockOperation::NonBlockingLockExclusive) {
            Ok(()) => {}
            Err(errno) if unsupported(errno) => {}
            Err(errno) => return Self::unopened(errno),
        }
        let file = Flocked::new(File::from(fd));
        let version = match file.0.try_clone() {
            Ok(copy) => match read_regular(copy.into(), limits.max_archive_size) {
                Ok(Some(bytes)) => Some(Version::of(&bytes)),
                _ => None,
            },
            Err(_) => None,
        };
        Found::Open(file, version)
    }

    /// What an error when opening or locking a leftover means. Only a lock
    /// that a running save holds, and a file that is gone, are skipped: any
    /// other error, such as too many open files, would otherwise hide a
    /// leftover. docs/findings/single-file.md#a-started-program-keeps-a-closed-files-lock-for-a-moment
    fn unopened(errno: Errno) -> Found {
        match errno {
            Errno::WOULDBLOCK | Errno::NOENT => Found::Skip,
            _ => Found::Unreadable,
        }
    }
}

/// Whether `name` is a temporary file that [`Temp::create`] names for the
/// file whose prefix is `.<file name>.`: then `<pid>-<hex>-<n>` and the
/// suffix. A neighbour such as `<file name>.old.leyline` has temporary files
/// with the same start, which are not this file's.
fn is_temp_of(name: &str, prefix: &str) -> bool {
    let Some(middle) = name
        .strip_prefix(prefix)
        .and_then(|rest| rest.strip_suffix(TEMP_SUFFIX))
    else {
        return false;
    };
    let parts: Vec<&str> = middle.split('-').collect();
    let digits = |s: &str, hex: bool| {
        !s.is_empty()
            && s.chars().all(|c| {
                if hex {
                    c.is_ascii_hexdigit()
                } else {
                    c.is_ascii_digit()
                }
            })
    };
    matches!(parts.as_slice(), [pid, nanos, n] if digits(pid, false) && digits(nanos, true) && digits(n, false))
}

/// A leftover, as cleaning up finds it.
enum Found {
    /// A running save holds it, or it is gone.
    Skip,
    /// It could not be opened or locked: kept, and listed without a version.
    Unreadable,
    /// Open and locked, with its version if it could be read.
    Open(Flocked, Option<Version>),
}

enum Locked {
    File(Flocked, Option<Vec<u8>>),
    Missing,
}

/// A file at a name.
enum At {
    Missing,
    /// Its bytes, or `None` if it is larger than the limit.
    File(Option<Vec<u8>>),
}

/// Reads a regular file at most `limit` bytes long; `None` if it is longer.
fn read_regular(fd: OwnedFd, limit: u64) -> io::Result<Option<Vec<u8>>> {
    let file = File::from(fd);
    if !file.metadata()?.is_file() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "not a regular file",
        ));
    }
    let mut bytes = Vec::new();
    (&file)
        .take(limit.saturating_add(1))
        .read_to_end(&mut bytes)?;
    Ok((bytes.len() as u64 <= limit).then_some(bytes))
}

/// Reads the file at `name` without following a link.
fn read_at(dir: &OwnedFd, name: &str, limits: &Limits) -> Result<At, SaveError> {
    match rustix::fs::openat(
        dir,
        name,
        OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC,
        Mode::empty(),
    ) {
        Ok(fd) => match read_regular(fd, limits.max_archive_size) {
            Ok(bytes) => Ok(At::File(bytes)),
            Err(e) if e.kind() == io::ErrorKind::InvalidInput => {
                Err(SaveError::Unsafe(Unsafe::SpecialFile))
            }
            Err(e) => Err(e.into()),
        },
        Err(Errno::NOENT) => Ok(At::Missing),
        Err(Errno::LOOP) => Err(SaveError::Unsafe(Unsafe::Link)),
        Err(errno) => Err(errno.into()),
    }
}

/// Refuses to replace a file that is read-only or locked: an exchange needs
/// only the folder's write permission, so it would replace such a file
/// silently.
fn may_replace(dir: &OwnedFd, name: &str, stat: &rustix::fs::Stat) -> Result<(), SaveError> {
    #[cfg(target_vendor = "apple")]
    {
        // UF_IMMUTABLE, UF_APPEND, SF_IMMUTABLE and SF_APPEND.
        const LOCKS: u32 = 0x2 | 0x4 | 0x0002_0000 | 0x0004_0000;
        if stat.st_flags & LOCKS != 0 {
            return Err(SaveError::Unsafe(Unsafe::Locked));
        }
    }
    if !Mode::from_raw_mode(stat.st_mode).contains(Mode::WUSR) {
        return Err(SaveError::Unsafe(Unsafe::ReadOnlyFile));
    }
    match rustix::fs::accessat(dir, name, rustix::fs::Access::WRITE_OK, AtFlags::EACCESS) {
        Err(Errno::ROFS) => Err(SaveError::ReadOnlyFolder),
        Err(Errno::ACCESS) => Err(SaveError::Unsafe(Unsafe::ReadOnlyFile)),
        Err(Errno::PERM) => Err(SaveError::Unsafe(Unsafe::Locked)),
        _ => Ok(()),
    }
}

/// An open file that holds an advisory lock (`flock`), unlocked before it
/// is closed. The lock is held by the open file, which a process that the
/// app starts, such as `git`, shares for a moment, close-on-exec or not.
/// Closing alone would leave the file locked until that program starts, and
/// a save or a clean-up meanwhile would take it for a running save.
/// docs/findings/single-file.md#a-started-program-keeps-a-closed-files-lock-for-a-moment
struct Flocked(File);

impl Flocked {
    fn new(file: File) -> Flocked {
        #[cfg(test)]
        tests::COPIES.with_borrow_mut(|copies| {
            if let Some(copies) = copies {
                // As a process started at this moment: the same open file.
                copies.push(file.try_clone().expect("copy"));
            }
        });
        Flocked(file)
    }
}

impl Drop for Flocked {
    fn drop(&mut self) {
        // The result is ignored: the file is closed next, which frees the
        // lock once no started program shares the open file.
        let _ = rustix::fs::flock(&self.0, FlockOperation::Unlock);
    }
}

static COUNTER: AtomicU64 = AtomicU64::new(0);

/// A private temporary file next to the `.leyline` file, named
/// `.<file name>.<pid>-<time>-<n>.leyline-tmp`. It is removed when dropped,
/// unless it was put in place or kept.
struct Temp<'a> {
    dir: &'a OwnedFd,
    name: String,
    file: Option<Flocked>,
    armed: bool,
}

impl<'a> Temp<'a> {
    fn create(dir: &'a OwnedFd, of: &str, mode: Mode) -> Result<Temp<'a>, SaveError> {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| d.subsec_nanos());
        for _ in 0..16 {
            let n = COUNTER.fetch_add(1, Ordering::Relaxed);
            let name = format!(".{of}.{}-{nanos:08x}-{n}{TEMP_SUFFIX}", std::process::id());
            match rustix::fs::openat(
                dir,
                name.as_str(),
                OFlags::RDWR | OFlags::CREATE | OFlags::EXCL | OFlags::NOFOLLOW | OFlags::CLOEXEC,
                mode,
            ) {
                Ok(fd) => {
                    // Locked while the save runs, so that cleaning up after
                    // a crash, in another copy of Leyline, leaves it alone.
                    // After the exchange this name holds the original, which
                    // the save has locked as well.
                    // docs/findings/single-file.md#cleaning-up-after-a-crash-can-meet-another-copys-running-save
                    match rustix::fs::flock(&fd, FlockOperation::NonBlockingLockExclusive) {
                        Ok(()) => {}
                        Err(errno) if unsupported(errno) => {}
                        Err(errno) => {
                            let _ = rustix::fs::unlinkat(dir, name.as_str(), AtFlags::empty());
                            return Err(errno.into());
                        }
                    }
                    return Ok(Temp {
                        dir,
                        name,
                        file: Some(Flocked::new(File::from(fd))),
                        armed: true,
                    });
                }
                Err(Errno::EXIST) => {}
                // The folder does not let Leyline make a file in it.
                Err(Errno::ACCESS | Errno::PERM) => return Err(SaveError::ReadOnlyFolder),
                Err(errno) => return Err(errno.into()),
            }
        }
        Err(SaveError::Io(io::Error::new(
            io::ErrorKind::AlreadyExists,
            "no free name for a temporary file",
        )))
    }

    /// Writes, syncs and reads back the bytes.
    fn write(&mut self, bytes: &[u8]) -> Result<(), SaveError> {
        let file = &mut self.file.as_mut().ok_or(SaveError::ReadBack)?.0;
        #[cfg(test)]
        if let Some(errno) = tests::FAIL_WRITE.with(std::cell::Cell::take) {
            return Err(errno.into());
        }
        file.write_all(bytes)?;
        sync(file)?;
        let mut back = vec![0; bytes.len()];
        file.read_exact_at(&mut back, 0)?;
        let mut more = [0u8; 1];
        if back != bytes || file.read_at(&mut more, bytes.len() as u64)? != 0 {
            return Err(SaveError::ReadBack);
        }
        Ok(())
    }

    /// Keep the file: it is in place, or a test stopped the save.
    fn forget(&mut self) {
        self.armed = false;
    }
}

impl Drop for Temp<'_> {
    fn drop(&mut self) {
        if self.armed {
            let _ = rustix::fs::unlinkat(self.dir, self.name.as_str(), AtFlags::empty());
        }
    }
}

/// Flushes a file to the disk; `F_FULLFSYNC` on macOS, where `fsync` stops at
/// the drive's cache.
fn sync(file: &File) -> Result<(), SaveError> {
    #[cfg(target_vendor = "apple")]
    if rustix::fs::fcntl_fullfsync(file).is_ok() {
        return Ok(());
    }
    rustix::fs::fsync(file).map_err(SaveError::from)
}

/// A rename with flags in one folder. Tests can make it act as on a file
/// system that has no such renames.
fn rename_with(dir: &OwnedFd, from: &str, to: &str, flags: RenameFlags) -> Result<(), Errno> {
    #[cfg(test)]
    if tests::NO_FLAGS.with(std::cell::Cell::get) {
        return Err(Errno::NOTSUP);
    }
    rustix::fs::renameat_with(dir, from, dir, to, flags)
}

/// A hard link, which never replaces a file; fails as on a file system
/// without hard links in tests.
fn link_at(dir: &OwnedFd, from: &str, to: &str) -> Result<(), Errno> {
    #[cfg(test)]
    if tests::NO_LINKS.with(std::cell::Cell::get) {
        return Err(Errno::NOTSUP);
    }
    rustix::fs::linkat(dir, from, dir, to, AtFlags::empty())
}

/// Makes a file that must not exist yet and writes the bytes to the disk;
/// `exists` if a file is there. If the write fails, removes the file again,
/// but only if the name still holds the file that this call made.
fn write_new(
    dir: &OwnedFd,
    name: &str,
    bytes: &[u8],
    exists: impl FnOnce() -> SaveError,
) -> Result<(), SaveError> {
    let fd = match rustix::fs::openat(
        dir,
        name,
        OFlags::RDWR | OFlags::CREATE | OFlags::EXCL | OFlags::NOFOLLOW | OFlags::CLOEXEC,
        Mode::from_raw_mode(0o666),
    ) {
        Ok(fd) => fd,
        Err(Errno::EXIST) => return Err(exists()),
        Err(Errno::ACCESS | Errno::PERM) => return Err(SaveError::ReadOnlyFolder),
        Err(errno) => return Err(errno.into()),
    };
    let mut file = File::from(fd);
    let written = (|| {
        #[cfg(test)]
        if let Some(errno) = tests::FAIL_COPY.with(std::cell::Cell::take) {
            return Err(errno.into());
        }
        file.write_all(bytes)?;
        sync(&file)
    })();
    if written.is_err() {
        let ours = rustix::fs::fstat(&file).ok();
        let there = rustix::fs::statat(dir, name, AtFlags::SYMLINK_NOFOLLOW).ok();
        if let (Some(a), Some(b)) = (ours, there)
            && (a.st_dev, a.st_ino) == (b.st_dev, b.st_ino)
        {
            let _ = rustix::fs::unlinkat(dir, name, AtFlags::empty());
        }
    }
    written
}

fn unsupported(errno: Errno) -> bool {
    matches!(errno, Errno::INVAL | Errno::NOTSUP | Errno::NOSYS) || errno == Errno::OPNOTSUPP
}

#[cfg(test)]
mod tests;
