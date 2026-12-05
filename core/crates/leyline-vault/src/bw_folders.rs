//! The `bw` folders that no mapped Vaultwarden account uses (ADR 0004: "a
//! folder that is no longer mapped stays until the person removes it").
//!
//! Leyline's own `bw` folder holds one folder for each Vaultwarden account,
//! named by a 64-character digest of its server and account
//! (`VaultwardenAccount::bw_folder` in the core). Before that, one `bw`
//! folder was shared by every account: its `home`, `tmp` and `data` folders
//! sit directly in Leyline's `bw` folder. Each can hold an encrypted vault
//! cache and `bw`'s login state.
//!
//! The caller says which account folders are in use and which belong to a
//! vault that is unlocked now; this module never decides that and never
//! runs `bw`. It lists the others with their size and last change, and
//! removes one on a person's request:
//!
//! - **Only inside Leyline's `bw` folder**, which is opened by descriptor;
//!   every step below it is relative to a descriptor, and no symbolic link
//!   is followed (`O_NOFOLLOW`, `AT_SYMLINK_NOFOLLOW`).
//! - **Only a plain folder tree owned by this user**: folders and regular
//!   files. A link, a device, a pipe, an item of another user, or a tree
//!   deeper than [`MAX_DEPTH`] is listed with its [`FolderProblem`] and
//!   never removed. The whole tree is checked before anything is removed.
//! - **Never a folder in use or of an unlocked vault**, checked again at
//!   removal. A name that is neither an account folder nor the earlier
//!   shared folder is not Leyline's and is left alone.
//! - **A failure part of the way** (a folder that cannot be written, for
//!   example) stops the removal: what was removed stays removed, the rest
//!   stays, and the folder is listed again.

use std::collections::BTreeSet;
use std::ffi::{CStr, CString};
use std::fmt;
use std::io;
use std::os::fd::{AsFd, OwnedFd};
use std::path::Path;
use std::time::{Duration, SystemTime};

use rustix::fs::{AtFlags, CWD, Dir, FileType, Mode, OFlags, Stat};

/// The folders of the earlier shared `bw` folder, directly in Leyline's.
pub const SHARED_PARTS: [&str; 3] = ["home", "tmp", "data"];

/// How deep a tree may go below an account folder. `bw` writes a few
/// levels; a deeper tree is not removed.
pub const MAX_DEPTH: usize = 32;

/// The name that the earlier shared folder is listed and removed by. It
/// cannot be an account folder's name, which is 64 hexadecimal characters.
pub const SHARED_NAME: &str = "shared";

/// Which `bw` folder.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum BwFolderName {
    /// One account's folder: 64 lowercase hexadecimal characters.
    Account(String),
    /// The earlier folder of every account: `home`, `tmp` and `data`.
    Shared,
}

impl BwFolderName {
    /// The folder that `name` names: an account digest, or
    /// [`SHARED_NAME`]. Anything else is not a `bw` folder of Leyline's.
    #[must_use]
    pub fn parse(name: &str) -> Option<BwFolderName> {
        if name == SHARED_NAME {
            return Some(BwFolderName::Shared);
        }
        let digest = name.len() == 64
            && name
                .bytes()
                .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b));
        digest.then(|| BwFolderName::Account(name.to_owned()))
    }

    /// The name as [`BwFolderName::parse`] reads it.
    #[must_use]
    pub fn as_str(&self) -> &str {
        match self {
            BwFolderName::Account(digest) => digest,
            BwFolderName::Shared => SHARED_NAME,
        }
    }

    /// The entries in Leyline's `bw` folder that make it up.
    fn parts(&self) -> Vec<&str> {
        match self {
            BwFolderName::Account(digest) => vec![digest.as_str()],
            BwFolderName::Shared => SHARED_PARTS.to_vec(),
        }
    }
}

/// Why a folder is listed but never removed.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FolderProblem {
    /// It is, or holds, a symbolic link.
    Link,
    /// It is, or holds, something that is neither a folder nor a regular
    /// file, or it is a file where a folder belongs.
    NotPlain,
    /// It is, or holds, an item that another user owns.
    OtherOwner,
    /// It goes deeper than [`MAX_DEPTH`].
    TooDeep,
    /// Part of it could not be read.
    Unreadable,
}

/// One `bw` folder that no mapped account uses.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BwFolder {
    /// Which folder.
    pub name: BwFolderName,
    /// The size of its regular files, in bytes.
    pub bytes: u64,
    /// The latest change of anything in it.
    pub modified: Option<SystemTime>,
    /// Why it is never removed; `None` when it can be.
    pub problem: Option<FolderProblem>,
}

/// Why folders could not be listed, or one not removed.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FolderError {
    /// Leyline's `bw` folder is not a folder of this user, or a link.
    RootNotPlain,
    /// The name is neither an account folder nor the earlier shared one.
    NotABwFolder,
    /// A mapped account uses it.
    InUse,
    /// It belongs to a vault that is unlocked now.
    Unlocked,
    /// There is no such folder.
    Missing,
    /// It is not a plain folder tree of this user; nothing was removed.
    Refused(FolderProblem),
    /// A step failed; what was removed before it stays removed.
    Io(io::ErrorKind),
}

impl fmt::Display for FolderError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            FolderError::RootNotPlain => f.write_str("the bw folder is not a plain folder"),
            FolderError::NotABwFolder => f.write_str("not a bw folder"),
            FolderError::InUse => f.write_str("a mapped account uses the folder"),
            FolderError::Unlocked => f.write_str("the folder's vault is unlocked"),
            FolderError::Missing => f.write_str("no such folder"),
            FolderError::Refused(problem) => write!(f, "not removed: {problem:?}"),
            FolderError::Io(kind) => write!(f, "input or output failed: {kind}"),
        }
    }
}

impl std::error::Error for FolderError {}

fn io_error(e: rustix::io::Errno) -> FolderError {
    FolderError::Io(io::Error::from(e).kind())
}

fn uid() -> u32 {
    rustix::process::geteuid().as_raw()
}

/// Leyline's `bw` folder, by descriptor, or `None` if it does not exist.
fn open_root(root: &Path) -> Result<Option<OwnedFd>, FolderError> {
    let fd = match rustix::fs::openat(
        CWD,
        root,
        OFlags::RDONLY | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC,
        Mode::empty(),
    ) {
        Ok(fd) => fd,
        Err(rustix::io::Errno::NOENT) => return Ok(None),
        Err(rustix::io::Errno::LOOP | rustix::io::Errno::NOTDIR) => {
            return Err(FolderError::RootNotPlain);
        }
        Err(e) => return Err(io_error(e)),
    };
    let stat = rustix::fs::fstat(&fd).map_err(io_error)?;
    if FileType::from_raw_mode(stat.st_mode) != FileType::Directory || stat.st_uid != uid() {
        return Err(FolderError::RootNotPlain);
    }
    Ok(Some(fd))
}

fn stat_at(dir: impl AsFd, name: &CStr) -> rustix::io::Result<Stat> {
    rustix::fs::statat(dir, name, AtFlags::SYMLINK_NOFOLLOW)
}

/// Opens the folder `name` in `dir` without following a link, and checks
/// that it is still a folder of this user.
fn open_dir(dir: impl AsFd, name: &CStr) -> Result<OwnedFd, FolderProblem> {
    let fd = rustix::fs::openat(
        dir,
        name,
        OFlags::RDONLY | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC,
        Mode::empty(),
    )
    .map_err(|e| match e {
        rustix::io::Errno::LOOP => FolderProblem::Link,
        rustix::io::Errno::NOTDIR => FolderProblem::NotPlain,
        _ => FolderProblem::Unreadable,
    })?;
    let stat = rustix::fs::fstat(&fd).map_err(|_| FolderProblem::Unreadable)?;
    if FileType::from_raw_mode(stat.st_mode) != FileType::Directory {
        return Err(FolderProblem::NotPlain);
    }
    if stat.st_uid != uid() {
        return Err(FolderProblem::OtherOwner);
    }
    Ok(fd)
}

/// The names in a folder, without `.` and `..`.
fn names(dir: impl AsFd) -> rustix::io::Result<Vec<CString>> {
    let mut found = Vec::new();
    for entry in Dir::read_from(dir)? {
        let name = entry?.file_name().to_owned();
        if name.as_bytes() != b"." && name.as_bytes() != b".." {
            found.push(name);
        }
    }
    Ok(found)
}

fn mtime(stat: &Stat) -> Option<SystemTime> {
    let secs = u64::try_from(stat.st_mtime).ok()?;
    let nanos = u32::try_from(stat.st_mtime_nsec).unwrap_or(0);
    SystemTime::UNIX_EPOCH.checked_add(Duration::new(secs, nanos))
}

/// What a walk of one tree found.
#[derive(Default)]
struct Tally {
    bytes: u64,
    modified: Option<SystemTime>,
}

impl Tally {
    fn add(&mut self, stat: &Stat) {
        self.modified = self.modified.max(mtime(stat));
    }
}

/// Checks the entry `name` in `dir` and everything below it: a folder or
/// regular file of this user, no link, at most [`MAX_DEPTH`] deep.
fn walk(dir: &OwnedFd, name: &CStr, depth: usize, tally: &mut Tally) -> Result<(), FolderProblem> {
    let stat = stat_at(dir, name).map_err(|_| FolderProblem::Unreadable)?;
    match FileType::from_raw_mode(stat.st_mode) {
        FileType::Symlink => return Err(FolderProblem::Link),
        FileType::RegularFile | FileType::Directory => {}
        _ => return Err(FolderProblem::NotPlain),
    }
    if stat.st_uid != uid() {
        return Err(FolderProblem::OtherOwner);
    }
    tally.add(&stat);
    if FileType::from_raw_mode(stat.st_mode) == FileType::RegularFile {
        tally.bytes = tally
            .bytes
            .saturating_add(u64::try_from(stat.st_size).unwrap_or(0));
        return Ok(());
    }
    if depth >= MAX_DEPTH {
        return Err(FolderProblem::TooDeep);
    }
    let fd = open_dir(dir, name)?;
    for child in names(&fd).map_err(|_| FolderProblem::Unreadable)? {
        walk(&fd, &child, depth + 1, tally)?;
    }
    Ok(())
}

/// Checks one `bw` folder's parts that exist, each a folder at the top.
/// `None` if none of them exists.
fn survey(root: &OwnedFd, name: &BwFolderName) -> Option<BwFolder> {
    let mut tally = Tally::default();
    let mut problem = None;
    let mut found = false;
    for part in name.parts() {
        let part = CString::new(part).ok()?;
        let stat = match stat_at(root, &part) {
            Ok(stat) => stat,
            Err(rustix::io::Errno::NOENT) => continue,
            Err(_) => {
                found = true;
                problem = problem.or(Some(FolderProblem::Unreadable));
                continue;
            }
        };
        found = true;
        let kind = FileType::from_raw_mode(stat.st_mode);
        let result = if kind == FileType::Directory {
            walk(root, &part, 0, &mut tally)
        } else if kind == FileType::Symlink {
            Err(FolderProblem::Link)
        } else {
            Err(FolderProblem::NotPlain)
        };
        if let Err(p) = result {
            problem = problem.or(Some(p));
        }
    }
    found.then_some(BwFolder {
        name: name.clone(),
        bytes: tally.bytes,
        modified: tally.modified,
        problem,
    })
}

/// The `bw` folders in `root`, Leyline's `bw` folder, that are neither in
/// `in_use` nor in `unlocked` (account folder names), with their size and
/// last change. The earlier shared folder is always listed if it exists.
/// An entry that is not a `bw` folder of Leyline's is left out. Account
/// folders come in name order, then the shared folder.
///
/// # Errors
///
/// [`FolderError::RootNotPlain`], or [`FolderError::Io`] if `root` cannot
/// be read. A missing `root` has no folders.
pub fn unused_bw_folders(
    root: &Path,
    in_use: &BTreeSet<String>,
    unlocked: &BTreeSet<String>,
) -> Result<Vec<BwFolder>, FolderError> {
    let Some(fd) = open_root(root)? else {
        return Ok(Vec::new());
    };
    let mut accounts = BTreeSet::new();
    let mut shared = false;
    for entry in names(&fd).map_err(io_error)? {
        let Ok(text) = entry.to_str() else { continue };
        if SHARED_PARTS.contains(&text) {
            shared = true;
        } else if let Some(name @ BwFolderName::Account(_)) = BwFolderName::parse(text)
            && !in_use.contains(text)
            && !unlocked.contains(text)
        {
            accounts.insert(name);
        }
    }
    if shared {
        accounts.insert(BwFolderName::Shared);
    }
    Ok(accounts.iter().filter_map(|n| survey(&fd, n)).collect())
}

/// Removes everything in the folder `dir`, then nothing else. Each entry
/// is checked again as it is removed, so a link that appeared since the
/// survey is never followed: it stops the removal.
fn empty_dir(dir: &OwnedFd, depth: usize) -> Result<(), FolderError> {
    if depth > MAX_DEPTH {
        return Err(FolderError::Refused(FolderProblem::TooDeep));
    }
    for name in names(dir).map_err(io_error)? {
        let stat = stat_at(dir, &name).map_err(io_error)?;
        if stat.st_uid != uid() {
            return Err(FolderError::Refused(FolderProblem::OtherOwner));
        }
        match FileType::from_raw_mode(stat.st_mode) {
            FileType::Directory => {
                let child = open_dir(dir, &name).map_err(FolderError::Refused)?;
                empty_dir(&child, depth + 1)?;
                drop(child);
                rustix::fs::unlinkat(dir, name.as_c_str(), AtFlags::REMOVEDIR).map_err(io_error)?;
            }
            FileType::RegularFile => {
                rustix::fs::unlinkat(dir, name.as_c_str(), AtFlags::empty()).map_err(io_error)?;
            }
            FileType::Symlink => return Err(FolderError::Refused(FolderProblem::Link)),
            _ => return Err(FolderError::Refused(FolderProblem::NotPlain)),
        }
    }
    Ok(())
}

/// Removes the `bw` folder `name` (an account digest or [`SHARED_NAME`])
/// from `root`, Leyline's `bw` folder, on a person's request. It is
/// refused if `in_use` or `unlocked` names it, and checked whole before
/// anything is removed.
///
/// # Errors
///
/// See [`FolderError`]. Only [`FolderError::Io`] can leave a folder
/// removed in part.
pub fn remove_bw_folder(
    root: &Path,
    name: &str,
    in_use: &BTreeSet<String>,
    unlocked: &BTreeSet<String>,
) -> Result<(), FolderError> {
    let folder = BwFolderName::parse(name).ok_or(FolderError::NotABwFolder)?;
    if unlocked.contains(name) {
        return Err(FolderError::Unlocked);
    }
    if in_use.contains(name) {
        return Err(FolderError::InUse);
    }
    let fd = open_root(root)?.ok_or(FolderError::Missing)?;
    let found = survey(&fd, &folder).ok_or(FolderError::Missing)?;
    if let Some(problem) = found.problem {
        return Err(FolderError::Refused(problem));
    }
    for part in folder.parts() {
        let part = CString::new(part).map_err(|_| FolderError::NotABwFolder)?;
        let dir = match open_dir(&fd, &part) {
            Ok(dir) => dir,
            // A part of the shared folder that is not there.
            Err(_) if matches!(stat_at(&fd, &part), Err(rustix::io::Errno::NOENT)) => continue,
            Err(problem) => return Err(FolderError::Refused(problem)),
        };
        empty_dir(&dir, 0)?;
        drop(dir);
        rustix::fs::unlinkat(&fd, part.as_c_str(), AtFlags::REMOVEDIR).map_err(io_error)?;
    }
    Ok(())
}
