//! Private local storage for `.leyline` files (ADR 0015): the version last
//! opened or saved, which is the base for comparing a conflict, and backups.
//!
//! It lives in a folder that the shell chooses outside every workspace, such
//! as the app's folder in the user's Library, readable only by the user. A
//! folder that holds the `.leyline` file itself, or one above it, is refused,
//! because a sync tool would then pick the backups up with the file.
//!
//! Each `.leyline` file has its own folder, named by the SHA-256 of the file's
//! path. A moved or copied file has another path, so it starts without a base
//! and without backups: comparing then needs a choice for every change.

use std::fmt::Write as _;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::os::fd::OwnedFd;
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use rustix::fs::{Mode, OFlags};
use sha2::{Digest, Sha256};

use crate::write::Version;

/// The default number of backups kept for each file.
pub const DEFAULT_BACKUPS: usize = 5;

const BASE: &str = "base.leyline";
const PREFIX: &str = "backup-";
const SUFFIX: &str = ".leyline";
/// The end of the name of a file that [`SaveStore::put`] writes before it
/// renames it.
const TEMP_SUFFIX: &str = ".tmp";
/// How old a temporary file in the store must be before it counts as left
/// by a crash. A running save renames its own within moments; another copy
/// of Leyline may be in the middle of one.
const STALE_TEMP: Duration = Duration::from_hours(1);

/// Private local storage for the base and backups of `.leyline` files.
#[derive(Debug)]
pub struct SaveStore {
    root: PathBuf,
    keep: usize,
}

/// One backup: the version of a `.leyline` file just before a save replaced
/// it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Backup {
    /// Where the backup is.
    pub path: PathBuf,
    /// Its version.
    pub version: Version,
    /// When it was made.
    pub made: SystemTime,
}

static COUNTER: AtomicU64 = AtomicU64::new(0);

impl SaveStore {
    /// Opens or makes the store at `root`, readable only by the user
    /// (`0700`), keeping at most `keep` backups of each file. `keep` is a
    /// local setting that the shell shows; at least one backup is always
    /// kept, because saving needs it.
    ///
    /// # Errors
    ///
    /// If the folder cannot be made or opened, or is a link.
    pub fn open(root: &Path, keep: usize) -> io::Result<SaveStore> {
        match fs::DirBuilder::new().mode(0o700).create(root) {
            Ok(()) => {}
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {}
            Err(e) => return Err(e),
        }
        let meta = fs::symlink_metadata(root)?;
        if !meta.is_dir() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "the store is not a folder",
            ));
        }
        fs::set_permissions(root, std::os::unix::fs::PermissionsExt::from_mode(0o700))?;
        Ok(SaveStore {
            root: root.to_path_buf(),
            keep: keep.max(1),
        })
    }

    /// Where the base and backups of the `.leyline` file at `file` (its
    /// [`SingleFile::path`](super::SingleFile::path)) are kept, for a shell
    /// that shows them. The folder may not exist yet.
    #[must_use]
    pub fn folder_of(&self, file: &Path) -> PathBuf {
        let digest = <Sha256 as Digest>::digest(file.as_os_str().as_encoded_bytes());
        let name = digest.iter().fold(String::new(), |mut name, b| {
            let _ = write!(name, "{b:02x}");
            name
        });
        self.root.join(name)
    }

    /// The folder of one `.leyline` file, by its path, made if needed.
    fn folder(&self, file: &Path) -> io::Result<PathBuf> {
        let folder = self.folder_of(file);
        match fs::DirBuilder::new().mode(0o700).create(&folder) {
            Ok(()) => Ok(folder),
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {
                if fs::symlink_metadata(&folder)?.is_dir() {
                    Ok(folder)
                } else {
                    Err(io::Error::new(
                        io::ErrorKind::InvalidData,
                        "a store entry is not a folder",
                    ))
                }
            }
            Err(e) => Err(e),
        }
    }

    /// Whether the store is the folder `dir` or inside it, by device and
    /// inode up to the top of the file system.
    pub(crate) fn inside(&self, dir: &OwnedFd) -> io::Result<bool> {
        let target = rustix::fs::fstat(dir)?;
        let mut here = rustix::fs::open(
            &self.root,
            OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
            Mode::empty(),
        )?;
        loop {
            let stat = rustix::fs::fstat(&here)?;
            if stat.st_dev == target.st_dev && stat.st_ino == target.st_ino {
                return Ok(true);
            }
            let parent = rustix::fs::openat(
                &here,
                "..",
                OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
                Mode::empty(),
            )?;
            let up = rustix::fs::fstat(&parent)?;
            if up.st_dev == stat.st_dev && up.st_ino == stat.st_ino {
                return Ok(false);
            }
            here = parent;
        }
    }

    /// Whether the folder `dir` is the store or inside it, by device and
    /// inode up to the top of the file system. A `.leyline` file there is
    /// one of the store's own, such as a backup that a person opened: saving
    /// it in place would leave a change where the store prunes.
    pub(crate) fn holds(&self, dir: &OwnedFd) -> io::Result<bool> {
        let root = rustix::fs::stat(&self.root)?;
        let mut here = rustix::fs::openat(
            dir,
            ".",
            OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
            Mode::empty(),
        )?;
        loop {
            let stat = rustix::fs::fstat(&here)?;
            if stat.st_dev == root.st_dev && stat.st_ino == root.st_ino {
                return Ok(true);
            }
            let parent = rustix::fs::openat(
                &here,
                "..",
                OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
                Mode::empty(),
            )?;
            let up = rustix::fs::fstat(&parent)?;
            if up.st_dev == stat.st_dev && up.st_ino == stat.st_ino {
                return Ok(false);
            }
            here = parent;
        }
    }

    /// Whether the folder at `dir` is the store or inside it, for a path
    /// that is not open yet, such as where a copy goes.
    ///
    /// # Errors
    ///
    /// If the folder cannot be opened.
    pub fn holds_folder(&self, dir: &Path) -> io::Result<bool> {
        let fd = rustix::fs::open(
            dir,
            OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
            Mode::empty(),
        )?;
        self.holds(&fd)
    }

    /// Writes a private file in the folder in one step: a temporary file,
    /// synced, then renamed.
    fn put(folder: &Path, name: &str, bytes: &[u8]) -> io::Result<PathBuf> {
        let n = COUNTER.fetch_add(1, Ordering::Relaxed);
        let temp = folder.join(format!(".{}-{n}{TEMP_SUFFIX}", std::process::id()));
        let result = (|| {
            let mut file = OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .custom_flags(libc_nofollow())
                .open(&temp)?;
            file.write_all(bytes)?;
            file.sync_all()?;
            let path = folder.join(name);
            fs::rename(&temp, &path)?;
            Ok(path)
        })();
        if result.is_err() {
            let _ = fs::remove_file(&temp);
        }
        result
    }

    /// Keeps `bytes` as the base of the file at `file`: the version that was
    /// last opened or saved there.
    ///
    /// # Errors
    ///
    /// If the store cannot be written.
    pub fn keep_base(&self, file: &Path, bytes: &[u8]) -> io::Result<()> {
        let folder = self.folder(file)?;
        Self::put(&folder, BASE, bytes).map(|_| ())
    }

    /// The base of the file at `file`, if one was kept and is at most `limit`
    /// bytes.
    ///
    /// # Errors
    ///
    /// If the store cannot be read.
    pub fn base(&self, file: &Path, limit: u64) -> io::Result<Option<Vec<u8>>> {
        let path = self.folder(file)?.join(BASE);
        let file = match OpenOptions::new()
            .read(true)
            .custom_flags(libc_nofollow())
            .open(path)
        {
            Ok(file) => file,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(e),
        };
        if !file.metadata()?.is_file() {
            return Ok(None);
        }
        let mut bytes = Vec::new();
        file.take(limit.saturating_add(1)).read_to_end(&mut bytes)?;
        Ok((bytes.len() as u64 <= limit).then_some(bytes))
    }

    /// Keeps a backup of the file at `file`, then removes the oldest beyond
    /// the limit. The new backup is never removed.
    pub(crate) fn keep_backup(&self, file: &Path, bytes: &[u8]) -> io::Result<Backup> {
        let folder = self.folder(file)?;
        let made = SystemTime::now();
        let nanos = made
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos();
        let version = Version::of(bytes);
        let hex = version.to_string();
        let hex = hex.strip_prefix("sha256:").unwrap_or(&hex);
        let name = format!("{PREFIX}{nanos:020}-{hex}{SUFFIX}");
        let path = Self::put(&folder, &name, bytes)?;
        Self::remove_stale(&folder);
        let backups = self.backups(file)?;
        for old in backups.iter().skip(self.keep) {
            // Only a backup that still has the version its name says: one
            // that was changed since, by a person or a program, is kept.
            if old.path != path
                && self
                    .read_backup(old, u64::MAX)
                    .is_ok_and(|bytes| bytes.is_some())
            {
                let _ = fs::remove_file(&old.path);
            }
        }
        Ok(Backup {
            path,
            version,
            made,
        })
    }

    /// Removes the store's own temporary files in `folder` that a crash
    /// left: named `.<pid>-<n>.tmp` and older than [`STALE_TEMP`]. They only
    /// ever hold a copy of a base or backup, so nothing is lost.
    fn remove_stale(folder: &Path) {
        let Ok(entries) = fs::read_dir(folder) else {
            return;
        };
        let now = SystemTime::now();
        for entry in entries.flatten() {
            let name = entry.file_name();
            let Some(name) = name.to_str() else { continue };
            let Some(middle) = name
                .strip_prefix('.')
                .and_then(|n| n.strip_suffix(TEMP_SUFFIX))
            else {
                continue;
            };
            let Some((pid, n)) = middle.split_once('-') else {
                continue;
            };
            if pid.parse::<u32>().is_err() || n.parse::<u64>().is_err() {
                continue;
            }
            let stale = entry
                .metadata()
                .and_then(|m| m.modified())
                .is_ok_and(|t| now.duration_since(t).is_ok_and(|age| age > STALE_TEMP));
            if stale && entry.file_type().is_ok_and(|t| t.is_file()) {
                let _ = fs::remove_file(entry.path());
            }
        }
    }

    /// The backups of the file at `file`, the newest first.
    ///
    /// # Errors
    ///
    /// If the store cannot be read.
    pub fn backups(&self, file: &Path) -> io::Result<Vec<Backup>> {
        let folder = self.folder(file)?;
        let mut backups = Vec::new();
        for entry in fs::read_dir(&folder)? {
            let entry = entry?;
            let name = entry.file_name();
            let Some(name) = name.to_str() else { continue };
            let Some(rest) = name
                .strip_prefix(PREFIX)
                .and_then(|r| r.strip_suffix(SUFFIX))
            else {
                continue;
            };
            let Some((nanos, hex)) = rest.split_once('-') else {
                continue;
            };
            let (Ok(nanos), Some(version)) = (
                nanos.parse::<u64>(),
                Version::parse(&format!("sha256:{hex}")),
            ) else {
                continue;
            };
            backups.push(Backup {
                path: entry.path(),
                version,
                made: UNIX_EPOCH + Duration::from_nanos(nanos),
            });
        }
        backups.sort_by(|a, b| b.made.cmp(&a.made).then(b.path.cmp(&a.path)));
        Ok(backups)
    }

    /// Reads a backup that [`SaveStore::backups`] listed, if it still has its
    /// version.
    ///
    /// # Errors
    ///
    /// If it cannot be read.
    pub fn read_backup(&self, backup: &Backup, limit: u64) -> io::Result<Option<Vec<u8>>> {
        let file = OpenOptions::new()
            .read(true)
            .custom_flags(libc_nofollow())
            .open(&backup.path)?;
        let mut bytes = Vec::new();
        File::take(file, limit.saturating_add(1)).read_to_end(&mut bytes)?;
        Ok((bytes.len() as u64 <= limit && Version::of(&bytes) == backup.version).then_some(bytes))
    }
}

/// `O_NOFOLLOW` for [`OpenOptionsExt::custom_flags`].
fn libc_nofollow() -> i32 {
    i32::try_from(OFlags::NOFOLLOW.bits()).unwrap_or(0)
}
