//! Renaming or moving a note in the workspace (ADR 0018, links).
//!
//! The note is moved with one rename that never replaces a file, after the
//! same checks as a delete at its old path and a new note at its new path:
//! the version that was read, git, a protected note, and the rules for new
//! names. The links that point to it are fixed afterwards by ordinary saves
//! ([`crate::links`]), never by this step.

use std::os::fd::OwnedFd;

use rustix::fs::{AtFlags, RenameFlags};
use rustix::io::Errno;

use super::{
    Conflict, ConflictKind, Current, Folders, Version, WriteError, WritePlace, exists_now,
    git_check, markers_on_disk, may_replace, read_current, similar_name, unsupported,
};
use crate::limits::Limits;
use crate::reader::join;
use crate::source::FolderSource;
use crate::workspace::Workspace;

/// A rename between two folders that never replaces a file. Tests can make
/// it act as on a file system that has no such renames.
fn rename_between(from_dir: &OwnedFd, from: &str, to_dir: &OwnedFd, to: &str) -> Result<(), Errno> {
    #[cfg(test)]
    if super::tests::NO_FLAGS.with(std::cell::Cell::get) {
        return Err(Errno::NOTSUP);
    }
    rustix::fs::renameat_with(from_dir, from, to_dir, to, RenameFlags::NOREPLACE)
}

impl Workspace {
    /// Moves the note at `from`, still the version `base`, to the new path
    /// `to`, which follows the rules for a new note's name. Its folders are
    /// made if they are missing. Nothing else is changed: the links to the
    /// note are fixed by saves after it.
    ///
    /// # Errors
    ///
    /// As for a save at `to` and a delete at `from`. `Conflict` with
    /// `Exists` or `SimilarName` if `to` or a similar name is taken. After
    /// an error, the note is where it was, except in one race: if another
    /// program changed it during the move and it could not be moved back,
    /// the `Conflict` has `kept` set to its new path.
    pub(crate) fn move_note_file(
        &self,
        folder: &FolderSource,
        from: &str,
        to: &str,
        base: Version,
        limits: &Limits,
    ) -> Result<(), WriteError> {
        self.writable(folder).map_err(WriteError::NotWritable)?;
        let in_git = git_check(folder)?;
        let source = self
            .note_path(from, limits, false)
            .map_err(WriteError::NotANote)?;
        let target = self
            .note_path(to, limits, true)
            .map_err(WriteError::NotANote)?;
        move_file(folder, &source, &target, base, limits, in_git)
    }
}

/// Moves the file at `source`, still the version `base`, to `target`,
/// whose missing folders are made, with the checks of a note's move.
pub(crate) fn move_file(
    folder: &FolderSource,
    source: &WritePlace<'_>,
    target: &WritePlace<'_>,
    base: Version,
    limits: &Limits,
    in_git: bool,
) -> Result<(), WriteError> {
    let from_dir = Folders::open(folder, source, false)?;
    let mut to_dir = Folders::open(folder, target, true)?;
    let result = move_in(
        &from_dir,
        source.name,
        &to_dir,
        target.name,
        base,
        limits,
        in_git,
    );
    match result {
        Ok(()) => to_dir.sync_created(),
        Err(_) => to_dir.remove_created(),
    }
    result
}

fn move_in(
    from: &Folders,
    from_name: &str,
    to: &Folders,
    to_name: &str,
    base: Version,
    limits: &Limits,
    in_git: bool,
) -> Result<(), WriteError> {
    let limit = limits.max_file_size;
    let current = read_current(&from.dir, from_name, limit)?;
    let Current::File {
        bytes: Some(bytes),
        mode,
        locked,
        ..
    } = &current
    else {
        let kind = if matches!(current, Current::Missing) {
            ConflictKind::Removed
        } else {
            ConflictKind::Changed
        };
        return Err(WriteError::Conflict(Conflict::new(kind, None)));
    };
    if Version::of(bytes) != base {
        return Err(WriteError::Conflict(Conflict::new(
            ConflictKind::Changed,
            current.version(),
        )));
    }
    if std::str::from_utf8(bytes).is_err() {
        return Err(WriteError::NotText);
    }
    markers_on_disk(bytes, in_git)?;
    may_replace(&from.dir, from_name, *mode, *locked)?;
    similar_name(&to.dir, to_name, false)?;
    match rename_between(&from.dir, from_name, &to.dir, to_name) {
        Ok(()) => {}
        Err(Errno::EXIST) => return Err(exists_now(&to.dir, to_name, limit)),
        Err(Errno::NOENT) => {
            return Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Removed,
                None,
            )));
        }
        Err(errno) if unsupported(errno) => {
            // Without a rename that refuses to replace, the new path is
            // checked once more just before a plain rename.
            match rustix::fs::statat(&to.dir, to_name, AtFlags::SYMLINK_NOFOLLOW) {
                Err(Errno::NOENT) => {}
                Ok(_) => return Err(exists_now(&to.dir, to_name, limit)),
                Err(errno) => return Err(errno.into()),
            }
            rustix::fs::renameat(&from.dir, from_name, &to.dir, to_name)?;
        }
        Err(errno) => return Err(errno.into()),
    }
    // What was moved must be the version that was checked. If another
    // program changed the note in the meantime, it is moved back, so the
    // person sees the change at the path they know.
    let moved = read_current(&to.dir, to_name, limit);
    if matches!(&moved, Ok(c) if c.version() == Some(base)) {
        let _ = rustix::fs::fsync(&to.dir);
        let _ = rustix::fs::fsync(&from.dir);
        return Ok(());
    }
    let mut conflict = Conflict::new(
        ConflictKind::Changed,
        moved.as_ref().ok().and_then(Current::version),
    );
    let back = match rename_between(&to.dir, to_name, &from.dir, from_name) {
        Ok(()) => true,
        Err(errno) if unsupported(errno) => {
            matches!(
                rustix::fs::statat(&from.dir, from_name, AtFlags::SYMLINK_NOFOLLOW),
                Err(Errno::NOENT)
            ) && rustix::fs::renameat(&to.dir, to_name, &from.dir, from_name).is_ok()
        }
        Err(_) => false,
    };
    if !back {
        conflict.kept = Some(join(&to.rel, to_name));
    }
    Err(WriteError::Conflict(conflict))
}
