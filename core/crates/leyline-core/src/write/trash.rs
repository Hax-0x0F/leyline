//! Moving a note to the system Trash (ADR 0018, decided on 2026-12-02).
//!
//! The Trash belongs to the platform: the macOS Trash, or the freedesktop
//! trash in GNOME and KDE, each with its own way to record where a file came
//! from. The core starts no programs and calls no platform API (ADR 0001),
//! so the shell does the move, between two checks of the core:
//!
//! 1. [`Workspace::check_for_trash`] checks the note as a delete does (the
//!    version that was read, git, a protected note), opens the note's file
//!    and keeps it open, and says where the note is now, by the folder
//!    handle that the workspace was read through.
//! 2. The shell moves that file to the Trash with the platform API, which
//!    on one volume is a rename.
//! 3. [`Workspace::after_trash`] looks at the file it kept open, never at the
//!    Trash itself, which the system may not let it read (macOS protects
//!    `~/.Trash`). The note was deleted only if that same file left its
//!    path, still has a name (so the move took it, not another program's
//!    delete), is no longer inside the workspace folder (so the move took
//!    it, not another program's rename, such as a sync tool's conflict copy
//!    or an editor's backup), and still has the version that was read.
//!    Where the file is now comes from the open file itself (`F_GETPATH` on
//!    macOS, `/proc/self/fd` on Linux), never from a listing of the Trash.
//!    A file that changed
//!    in the meantime has its text put back at its path as a new file that
//!    replaces nothing, and the delete is a conflict. If the move took
//!    another file, or the path is taken, nothing is put back and the error
//!    says to look in the Trash.
//!
//! So a change between the check and the move is never lost silently: its
//! text is put back, or it is in the Trash and the person is told.

use std::fs::File;
use std::io::{Read, Seek, SeekFrom, Write as _};
use std::os::fd::OwnedFd;
use std::path::PathBuf;

use rustix::fs::{AtFlags, FileType, Mode, OFlags};
use rustix::io::Errno;

use super::{
    Conflict, ConflictKind, Current, Folders, Temp, Version, WriteError, commit_new, git_check,
    markers_on_disk, may_replace, read_current, sync,
};
use crate::limits::Limits;
use crate::source::FolderSource;
use crate::workspace::Workspace;

/// A note that passed the checks before it is moved to the Trash. It keeps
/// the note's file and folder open until [`Workspace::after_trash`].
#[derive(Debug)]
pub struct TrashCheck {
    /// The note's path in the workspace.
    pub path: String,
    /// Where the note is on this computer now, found from the folder that
    /// the workspace was read through, so a renamed workspace folder is
    /// followed. The shell moves exactly this file to the Trash.
    pub location: PathBuf,
    base: Version,
    file: File,
    dir: OwnedFd,
    name: String,
    mode: Mode,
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
        let dir = folders.dir;
        let current = read_current(&dir, place.name, limits.max_file_size)?;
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
        may_replace(&dir, place.name, *mode, *locked)?;
        // Keep the file itself open: what is checked after the move is this
        // file, wherever it is then. It must still be the version read.
        let fd = rustix::fs::openat(
            &dir,
            place.name,
            OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC,
            Mode::empty(),
        )
        .map_err(|errno| match errno {
            Errno::LOOP => WriteError::Unsafe(super::Unsafe::Link),
            Errno::NOENT => WriteError::Conflict(Conflict::new(ConflictKind::Removed, None)),
            other => other.into(),
        })?;
        let stat = rustix::fs::fstat(&fd)?;
        if FileType::from_raw_mode(stat.st_mode) != FileType::RegularFile || stat.st_nlink != 1 {
            return Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Changed,
                None,
            )));
        }
        let mut file = File::from(fd);
        let opened = contents(&mut file, limits.max_file_size)?;
        if opened.as_deref().map(Version::of) != Some(base) {
            return Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Changed,
                opened.as_deref().map(Version::of),
            )));
        }
        let mut location = open_path(&dir)?;
        location.push(place.name);
        Ok(TrashCheck {
            path: path.to_owned(),
            location,
            base,
            file,
            name: place.name.to_owned(),
            dir,
            mode: *mode,
        })
    }

    /// Checks the note after the shell moved it to the Trash, from the file
    /// that [`Workspace::check_for_trash`] kept open, and reads the
    /// workspace again.
    ///
    /// # Errors
    ///
    /// - [`WriteError::Conflict`] with [`ConflictKind::Changed`]: the note
    ///   changed after the check. Its text was put back at its path; the
    ///   changed file is also in the Trash.
    /// - [`WriteError::LeftInTrash`]: what was moved is not the note that
    ///   was checked (another program replaced or removed it first), or it
    ///   changed and its path is taken now. Nothing was put back; whatever
    ///   was moved is in the Trash.
    /// - [`WriteError::NotTrashed`]: the file that was checked is still in
    ///   the workspace under another name, because another program renamed
    ///   it before the move. The note was not moved; the move may have taken
    ///   another file, which is then in the Trash.
    /// - [`WriteError::Io`] if the note is still at its path: it was not
    ///   moved.
    pub fn after_trash(
        &self,
        folder: &FolderSource,
        check: TrashCheck,
        limits: &Limits,
    ) -> Result<Workspace, WriteError> {
        let TrashCheck {
            base,
            mut file,
            dir,
            name,
            mode,
            ..
        } = check;
        let stat = rustix::fs::fstat(&file)?;
        let at_path = rustix::fs::statat(&dir, name.as_str(), AtFlags::SYMLINK_NOFOLLOW);
        if matches!(&at_path, Ok(s) if s.st_dev == stat.st_dev && s.st_ino == stat.st_ino) {
            return Err(WriteError::Io(std::io::Error::other(
                "the note was not moved to the Trash",
            )));
        }
        if stat.st_nlink == 0 {
            // The file that was checked has no name left: another program
            // removed or replaced it before the move, so the move took
            // another file, or nothing.
            return Err(WriteError::LeftInTrash { current: None });
        }
        // The file still has a name. If that name is inside the workspace,
        // another program renamed it before the move (a sync tool's conflict
        // copy, an editor's backup), and the move took whatever was at the
        // path then, or nothing.
        if let Some(now) = in_workspace(folder, &file)? {
            return Err(WriteError::NotTrashed {
                now: now.to_str().map(str::to_owned),
            });
        }
        let bytes = contents(&mut file, limits.max_file_size)?;
        let version = bytes.as_deref().map(Version::of);
        if version == Some(base) {
            let _ = rustix::fs::fsync(&dir);
            return Ok(Workspace::read(folder, limits));
        }
        // The note changed after the check: put its text back, unless the
        // path is taken. A file over the size limit is left in the Trash.
        let Some(bytes) = bytes else {
            return Err(WriteError::LeftInTrash { current: None });
        };
        match restore(&dir, &name, &bytes, mode, limits.max_file_size) {
            Ok(()) => Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Changed,
                version,
            ))),
            Err(_) => Err(WriteError::LeftInTrash { current: version }),
        }
    }
}

/// The whole content of an open file, from its start, or `None` if it is
/// larger than `limit`.
pub(super) fn contents(file: &mut File, limit: u64) -> Result<Option<Vec<u8>>, WriteError> {
    file.seek(SeekFrom::Start(0))?;
    let mut bytes = Vec::new();
    file.take(limit.saturating_add(1)).read_to_end(&mut bytes)?;
    Ok((bytes.len() as u64 <= limit).then_some(bytes))
}

/// Writes `bytes` as a new file `name` in `dir`, with `mode`, without
/// replacing a file that is there.
fn restore(
    dir: &OwnedFd,
    name: &str,
    bytes: &[u8],
    mode: Mode,
    limit: u64,
) -> Result<(), WriteError> {
    let (mut temp, mut file) = Temp::create(dir, Mode::RUSR | Mode::WUSR)?;
    rustix::fs::fchmod(&file, mode)?;
    file.write_all(bytes)?;
    sync(&file)?;
    drop(file);
    commit_new(dir, &mut temp, name, limit)?;
    let _ = rustix::fs::fsync(dir);
    Ok(())
}

/// The path in the workspace of an open file that still has a name, or
/// `None` if it is outside the workspace folder now. Both paths come from
/// open handles, so a renamed workspace folder is followed.
pub(super) fn in_workspace(
    folder: &FolderSource,
    file: impl std::os::fd::AsFd,
) -> Result<Option<PathBuf>, WriteError> {
    let root = open_path(folder.root())?;
    let now = open_path(file)?;
    Ok(now.strip_prefix(&root).ok().map(PathBuf::from))
}

/// The path of an open file or folder on this computer now.
#[cfg(target_vendor = "apple")]
pub(crate) fn open_path(fd: impl std::os::fd::AsFd) -> Result<PathBuf, WriteError> {
    use std::ffi::OsStr;
    use std::os::unix::ffi::OsStrExt;
    let path = rustix::fs::getpath(fd)?;
    Ok(PathBuf::from(OsStr::from_bytes(path.as_bytes())))
}

/// The path of an open file or folder on this computer now.
#[cfg(not(target_vendor = "apple"))]
pub(crate) fn open_path(fd: impl std::os::fd::AsFd) -> Result<PathBuf, WriteError> {
    use std::os::fd::AsRawFd;
    Ok(std::fs::read_link(format!(
        "/proc/self/fd/{}",
        fd.as_fd().as_raw_fd()
    ))?)
}
