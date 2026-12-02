//! Moving a note to the system Trash (ADR 0018, decided on 2026-12-02).
//!
//! The Trash belongs to the platform: the macOS Trash, or the freedesktop
//! trash in GNOME and KDE, each with its own way to record where a file came
//! from. The core starts no programs and calls no platform API (ADR 0001),
//! so the shell does the move, between two checks of the core:
//!
//! 1. [`Workspace::check_for_trash`] checks the note as a delete does (the
//!    version that was read, git, a protected note) and says where the note
//!    is now, by the folder handle that the workspace was read through, with
//!    its device and inode.
//! 2. The shell moves that file to the Trash with the platform API, which
//!    on one volume is a rename, and gets the place where it landed.
//! 3. [`Workspace::after_trash`] reads what landed in the Trash. Only the
//!    same file (device and inode) with the version that was read was
//!    deleted. A file that changed in the meantime is put back in its place
//!    with a rename that replaces nothing, and the delete is a conflict. A
//!    different file is never moved into the workspace: it stays in the
//!    Trash, and the error says so.
//!
//! So a change between the check and the move is never lost silently: it is
//! put back, or it is in the Trash and the person is told.

use std::ffi::OsStr;
use std::os::fd::OwnedFd;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};

use rustix::fs::{AtFlags, Mode, OFlags, RenameFlags};
use rustix::io::Errno;

use super::{
    Conflict, ConflictKind, Current, Folders, Version, WriteError, git_check, markers_on_disk,
    may_replace, read_current, unsupported,
};
use crate::limits::Limits;
use crate::source::FolderSource;
use crate::workspace::Workspace;

/// A note that passed the checks before it is moved to the Trash.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TrashCheck {
    /// The note's path in the workspace.
    pub path: String,
    /// Where the note is on this computer now, found from the folder that
    /// the workspace was read through, so a renamed workspace folder is
    /// followed. The shell moves exactly this file to the Trash.
    pub location: PathBuf,
    base: Version,
    device: i128,
    inode: u64,
}

impl Workspace {
    /// Checks the note at `path` before the shell moves it to the Trash: the
    /// workspace can be written, no git operation is in progress, the note
    /// is still the version `base`, holds no conflict markers in a git
    /// working tree, and is not read-only or locked.
    ///
    /// # Errors
    ///
    /// See [`WriteError`]. Nothing is changed.
    pub fn check_for_trash(
        &self,
        folder: &FolderSource,
        path: &str,
        base: Version,
        limits: &Limits,
    ) -> Result<TrashCheck, WriteError> {
        self.writable(folder).map_err(WriteError::NotWritable)?;
        let in_git = git_check(folder)?;
        let place = self
            .note_path(path, limits, false)
            .map_err(WriteError::NotANote)?;
        let folders = Folders::open(folder, &place, false)?;
        let dir = &folders.dir;
        let current = read_current(dir, place.name, limits.max_file_size)?;
        let Current::File {
            bytes,
            mode,
            locked,
            ..
        } = &current
        else {
            return Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Removed,
                None,
            )));
        };
        let Some(bytes) = bytes.as_ref().filter(|b| Version::of(b) == base) else {
            return Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Changed,
                current.version(),
            )));
        };
        markers_on_disk(bytes, in_git)?;
        may_replace(dir, place.name, *mode, *locked)?;
        // The file at the path now. If it was replaced since it was read,
        // `after_trash` finds another version in this file, or another file.
        let stat = rustix::fs::statat(dir, place.name, AtFlags::SYMLINK_NOFOLLOW)?;
        let mut location = folder_path(dir)?;
        location.push(place.name);
        Ok(TrashCheck {
            path: path.to_owned(),
            location,
            base,
            device: dev(stat.st_dev),
            inode: stat.st_ino,
        })
    }

    /// Checks what the shell moved to the Trash, at `trashed`, after
    /// [`Workspace::check_for_trash`] gave `check`, and reads the workspace
    /// again.
    ///
    /// # Errors
    ///
    /// - [`WriteError::Conflict`] with [`ConflictKind::Changed`]: the file
    ///   changed after the check; it was put back at its path.
    /// - [`WriteError::LeftInTrash`]: the file in the Trash is not the note
    ///   that was checked, or not its version, and was not put back: another
    ///   file is at the note's path now, or the file in the Trash is not the
    ///   one that was checked. It stays in the Trash.
    /// - Another [`WriteError`] if the file in the Trash cannot be read.
    pub fn after_trash(
        &self,
        folder: &FolderSource,
        check: &TrashCheck,
        trashed: &Path,
        limits: &Limits,
    ) -> Result<Workspace, WriteError> {
        let (Some(name), Some(parent)) = (trashed.file_name(), trashed.parent()) else {
            return Err(WriteError::Io(std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "not a file in the Trash",
            )));
        };
        let trash = rustix::fs::open(
            parent,
            OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
            Mode::empty(),
        )?;
        let name = name.as_bytes();
        let stat = rustix::fs::statat(&trash, name, AtFlags::SYMLINK_NOFOLLOW)?;
        let same_file = dev(stat.st_dev) == check.device && stat.st_ino == check.inode;
        // A link or special file is refused here as anywhere else.
        let current = read_current(&trash, &String::from_utf8_lossy(name), limits.max_file_size)
            .map(|c| c.version());
        let version = match current {
            Ok(version) => version,
            Err(_) if !same_file => return Err(WriteError::LeftInTrash { current: None }),
            Err(error) => return Err(error),
        };
        if same_file && version == Some(check.base) {
            return Ok(Workspace::read(folder, limits));
        }
        if !same_file {
            // Not the file that was checked: never move it into the
            // workspace.
            return Err(WriteError::LeftInTrash { current: version });
        }
        // The note that was checked, changed since: put it back.
        let place = self
            .note_path(&check.path, limits, false)
            .map_err(WriteError::NotANote)?;
        let put_back = Folders::open(folder, &place, false)
            .is_ok_and(|folders| put_back(&trash, name, &folders.dir, place.name));
        if put_back {
            Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Changed,
                version,
            )))
        } else {
            Err(WriteError::LeftInTrash { current: version })
        }
    }
}

/// Moves `name` from the Trash folder back to the note's folder, without
/// replacing a file that is there now.
fn put_back(trash: &OwnedFd, name: &[u8], dir: &OwnedFd, note: &str) -> bool {
    let name = OsStr::from_bytes(name);
    match rustix::fs::renameat_with(trash, name, dir, note, RenameFlags::NOREPLACE) {
        Ok(()) => true,
        Err(errno) if unsupported(errno) => {
            matches!(
                rustix::fs::statat(dir, note, AtFlags::SYMLINK_NOFOLLOW),
                Err(Errno::NOENT)
            ) && rustix::fs::renameat(trash, name, dir, note).is_ok()
        }
        Err(_) => false,
    }
}

// `st_dev` is signed on some systems and unsigned on others.
fn dev(device: impl Into<i128>) -> i128 {
    device.into()
}

/// The path of an open folder on this computer now.
#[cfg(target_vendor = "apple")]
fn folder_path(dir: &OwnedFd) -> Result<PathBuf, WriteError> {
    let path = rustix::fs::getpath(dir)?;
    Ok(PathBuf::from(OsStr::from_bytes(path.as_bytes())))
}

/// The path of an open folder on this computer now.
#[cfg(not(target_vendor = "apple"))]
fn folder_path(dir: &OwnedFd) -> Result<PathBuf, WriteError> {
    use std::os::fd::AsRawFd;
    Ok(std::fs::read_link(format!(
        "/proc/self/fd/{}",
        dir.as_raw_fd()
    ))?)
}
