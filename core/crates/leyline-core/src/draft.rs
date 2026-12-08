//! Drafts: the unsaved text of notes, kept on this computer only (ADR 0018,
//! decided on 2026-12-02).
//!
//! A draft is local state ([ADR 0013]): it lives in a folder that the shell
//! chooses outside every workspace, such as the app's folder in the user's
//! Library, never in the workspace, where git or a sync tool would pick it
//! up. **The core never writes a draft to a workspace;** only the person's
//! Save does, through [`Workspace::save_note`].
//!
//! Each workspace has its own folder of drafts, named by a key made from the
//! workspace folder's path and the workspace id, and each note one file,
//! named by a hash of its path. A draft holds the note's path, the version
//! that editing started from, the time and the text.
//!
//! [ADR 0013]: ../../docs/adr/0013-repository-boundaries.md

use std::fs::File;
use std::io::{self, Read, Write as _};
use std::os::fd::OwnedFd;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use rustix::fs::{AtFlags, FileType, Mode, OFlags};
use rustix::io::Errno;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::single_file::SingleFile;
use crate::source::FolderSource;
use crate::write::Version;

/// The longest text that a draft keeps, in bytes: four times the default
/// note size limit, so text that is too large to save is still not lost.
pub const MAX_DRAFT_TEXT: usize = 4 * 1024 * 1024;

/// A draft file is JSON: text escaped as `\u00XX` takes six bytes.
const MAX_DRAFT_FILE: u64 = 6 * MAX_DRAFT_TEXT as u64 + 64 * 1024;

const FORMAT: &str = "leyline.draft/1";

/// The unsaved text of one note.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Draft {
    /// The note's path in the workspace.
    pub note: String,
    /// The version that editing started from, or `None` for a note that had
    /// no version, such as one that was not on disk.
    pub base: Option<Version>,
    /// When the draft was kept, in seconds since 1970 (UTC).
    pub saved: u64,
    /// The text.
    pub text: String,
}

/// Why a draft was not kept.
#[derive(Debug)]
#[non_exhaustive]
pub enum DraftError {
    /// The drafts folder is the workspace folder or inside it, where git or
    /// a sync tool would pick drafts up.
    InsideWorkspace,
    /// The text is longer than [`MAX_DRAFT_TEXT`].
    TooLarge,
    /// The note path is empty, too long or holds a NUL.
    BadNote,
    /// An error from the system.
    Io(io::Error),
}

impl std::fmt::Display for DraftError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            DraftError::InsideWorkspace => {
                f.write_str("the drafts folder is inside the workspace, so drafts are not kept")
            }
            DraftError::TooLarge => f.write_str("the text is too large for a draft"),
            DraftError::BadNote => f.write_str("not a note path"),
            DraftError::Io(error) => write!(f, "{error}"),
        }
    }
}

impl std::error::Error for DraftError {}

impl From<io::Error> for DraftError {
    fn from(error: io::Error) -> Self {
        DraftError::Io(error)
    }
}

impl From<Errno> for DraftError {
    fn from(errno: Errno) -> Self {
        DraftError::Io(errno.into())
    }
}

/// The folder of drafts on this computer.
#[derive(Debug)]
pub struct Drafts {
    root: OwnedFd,
}

/// The drafts of one workspace.
#[derive(Debug)]
pub struct WorkspaceDrafts {
    root: OwnedFd,
    key: String,
}

/// The file in the drafts folder that the JSON is kept in.
#[derive(Serialize, Deserialize)]
struct Stored {
    format: String,
    note: String,
    base: Option<String>,
    saved: u64,
    text: String,
}

static COUNTER: AtomicU64 = AtomicU64::new(0);

fn hex(bytes: &[u8]) -> String {
    use std::fmt::Write as _;
    bytes.iter().fold(String::new(), |mut out, b| {
        let _ = write!(out, "{b:02x}");
        out
    })
}

fn private_dir() -> Mode {
    Mode::RWXU
}

impl Drafts {
    /// Opens the drafts folder at `path`, and makes it, readable only by
    /// this user, if it is missing. A link given as the path is followed,
    /// because the shell chose it.
    ///
    /// # Errors
    ///
    /// If the folder cannot be made or opened.
    pub fn open(path: &Path) -> io::Result<Drafts> {
        std::fs::create_dir_all(path)?;
        let root = rustix::fs::open(
            path,
            OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
            Mode::empty(),
        )?;
        rustix::fs::fchmod(&root, private_dir())?;
        Ok(Drafts { root })
    }

    /// The drafts of the workspace read through `folder`, which the person
    /// opened at `path`, with the id from its `leyline.yml`.
    ///
    /// # Errors
    ///
    /// [`DraftError::InsideWorkspace`] if the drafts folder is the workspace
    /// folder or inside it, so a draft can never end up in the workspace.
    pub fn for_workspace(
        &self,
        folder: &FolderSource,
        path: &Path,
        id: Option<&str>,
    ) -> Result<WorkspaceDrafts, DraftError> {
        if inside(&self.root, folder.root())? {
            return Err(DraftError::InsideWorkspace);
        }
        self.keyed(path, id)
    }

    /// The drafts of the workspace in the `.leyline` file `file`, with the
    /// id from its `leyline.yml`. They are kept by the file's path, as
    /// [`SingleFile::path`] gives it.
    ///
    /// # Errors
    ///
    /// [`DraftError::InsideWorkspace`] if the drafts folder is the file's
    /// folder or inside it, where a sync tool that copies the file would
    /// pick drafts up too, as the backups of a save would be.
    pub fn for_file(
        &self,
        file: &SingleFile,
        id: Option<&str>,
    ) -> Result<WorkspaceDrafts, DraftError> {
        if inside(&self.root, file.folder())? {
            return Err(DraftError::InsideWorkspace);
        }
        self.keyed(file.path(), id)
    }

    fn keyed(&self, path: &Path, id: Option<&str>) -> Result<WorkspaceDrafts, DraftError> {
        let mut hash = Sha256::new();
        hash.update(FORMAT.as_bytes());
        hash.update([0]);
        hash.update(path.as_os_str().as_bytes());
        hash.update([0]);
        hash.update(id.unwrap_or("").as_bytes());
        Ok(WorkspaceDrafts {
            root: rustix::io::dup(&self.root)?,
            key: hex(&hash.finalize()),
        })
    }
}

/// Whether the folder `dir` is the folder `workspace` or below it: the
/// folders above `dir`, and `dir` itself, are compared with it by device
/// and inode.
fn inside(dir: &OwnedFd, workspace: &OwnedFd) -> Result<bool, DraftError> {
    let workspace = rustix::fs::fstat(workspace)?;
    let mut current = rustix::io::dup(dir)?;
    let mut stat = rustix::fs::fstat(&current)?;
    for _ in 0..4096 {
        if stat.st_dev == workspace.st_dev && stat.st_ino == workspace.st_ino {
            return Ok(true);
        }
        let parent = rustix::fs::openat(
            &current,
            "..",
            OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
            Mode::empty(),
        )?;
        let above = rustix::fs::fstat(&parent)?;
        if above.st_dev == stat.st_dev && above.st_ino == stat.st_ino {
            return Ok(false);
        }
        current = parent;
        stat = above;
    }
    Ok(false)
}

impl WorkspaceDrafts {
    /// The key of the workspace: the name of its folder of drafts.
    #[must_use]
    pub fn key(&self) -> &str {
        &self.key
    }

    fn file_name(note: &str) -> String {
        format!("{}.json", hex(&Sha256::digest(note.as_bytes())))
    }

    fn folder(&self, create: bool) -> Result<Option<OwnedFd>, DraftError> {
        if create {
            match rustix::fs::mkdirat(&self.root, self.key.as_str(), private_dir()) {
                Ok(()) | Err(Errno::EXIST) => {}
                Err(errno) => return Err(errno.into()),
            }
        }
        match rustix::fs::openat(
            &self.root,
            self.key.as_str(),
            OFlags::RDONLY | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC,
            Mode::empty(),
        ) {
            Ok(fd) => Ok(Some(fd)),
            Err(Errno::NOENT) if !create => Ok(None),
            Err(errno) => Err(errno.into()),
        }
    }

    /// Keeps `text` as the draft of `note`, based on `base`, in place of an
    /// older one. The file is written in full before it replaces the old
    /// one, and is readable only by this user.
    ///
    /// # Errors
    ///
    /// [`DraftError::TooLarge`], [`DraftError::BadNote`], or an error from
    /// the system.
    pub fn save(&self, note: &str, base: Option<Version>, text: &str) -> Result<(), DraftError> {
        check_note(note)?;
        if text.len() > MAX_DRAFT_TEXT {
            return Err(DraftError::TooLarge);
        }
        let stored = Stored {
            format: FORMAT.to_owned(),
            note: note.to_owned(),
            base: base.map(|v| v.to_string()),
            saved: SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map_or(0, |d| d.as_secs()),
            text: text.to_owned(),
        };
        let bytes = serde_json::to_vec(&stored).map_err(io::Error::other)?;
        let Some(dir) = self.folder(true)? else {
            return Err(DraftError::Io(Errno::NOENT.into()));
        };
        let n = COUNTER.fetch_add(1, Ordering::Relaxed);
        let temp = format!(".draft-{}-{n}.tmp", std::process::id());
        let fd = rustix::fs::openat(
            &dir,
            temp.as_str(),
            OFlags::RDWR | OFlags::CREATE | OFlags::EXCL | OFlags::NOFOLLOW | OFlags::CLOEXEC,
            Mode::RUSR | Mode::WUSR,
        )?;
        let mut file = File::from(fd);
        let written = file
            .write_all(&bytes)
            .and_then(|()| file.sync_all())
            .map_err(DraftError::from)
            .and_then(|()| {
                rustix::fs::renameat(&dir, temp.as_str(), &dir, Self::file_name(note).as_str())
                    .map_err(DraftError::from)
            });
        if written.is_err() {
            let _ = rustix::fs::unlinkat(&dir, temp.as_str(), AtFlags::empty());
        }
        written?;
        let _ = rustix::fs::fsync(&dir);
        Ok(())
    }

    /// The draft of `note`, if one is kept and can be read.
    #[must_use]
    pub fn load(&self, note: &str) -> Option<Draft> {
        check_note(note).ok()?;
        let dir = self.folder(false).ok()??;
        read_draft(&dir, &Self::file_name(note)).filter(|d| d.note == note)
    }

    /// Every draft of the workspace that can be read, by note path. A file
    /// that is damaged, too large, a link, or kept under a name that is not
    /// its note's, is skipped.
    #[must_use]
    pub fn list(&self) -> Vec<Draft> {
        let Ok(Some(dir)) = self.folder(false) else {
            return Vec::new();
        };
        let Ok(listing) = rustix::fs::Dir::read_from(&dir) else {
            return Vec::new();
        };
        let mut drafts: Vec<Draft> = listing
            .filter_map(Result::ok)
            .filter_map(|entry| {
                let name = std::str::from_utf8(entry.file_name().to_bytes()).ok()?;
                let draft = read_draft(&dir, name)?;
                (Self::file_name(&draft.note) == name).then_some(draft)
            })
            .collect();
        drafts.sort_by(|a, b| a.note.cmp(&b.note));
        drafts
    }

    /// Removes the draft of `note`, if there is one, and the workspace's
    /// folder of drafts when it is empty.
    ///
    /// # Errors
    ///
    /// An error from the system other than a missing draft.
    pub fn remove(&self, note: &str) -> Result<(), DraftError> {
        check_note(note)?;
        let Some(dir) = self.folder(false)? else {
            return Ok(());
        };
        match rustix::fs::unlinkat(&dir, Self::file_name(note).as_str(), AtFlags::empty()) {
            Ok(()) | Err(Errno::NOENT) => {}
            Err(errno) => return Err(errno.into()),
        }
        let _ = rustix::fs::fsync(&dir);
        // Only an empty folder is removed.
        let _ = rustix::fs::unlinkat(&self.root, self.key.as_str(), AtFlags::REMOVEDIR);
        Ok(())
    }
}

fn check_note(note: &str) -> Result<(), DraftError> {
    if note.is_empty() || note.len() > 4096 || note.contains('\0') {
        return Err(DraftError::BadNote);
    }
    Ok(())
}

/// Reads one draft file: a regular file with one link, never through a
/// link, within the size limit, in the current format.
fn read_draft(dir: &OwnedFd, name: &str) -> Option<Draft> {
    let json = Path::new(name)
        .extension()
        .is_some_and(|ext| ext.eq_ignore_ascii_case("json"));
    if !json || name.starts_with('.') {
        return None;
    }
    let fd = rustix::fs::openat(
        dir,
        name,
        OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC,
        Mode::empty(),
    )
    .ok()?;
    let stat = rustix::fs::fstat(&fd).ok()?;
    if FileType::from_raw_mode(stat.st_mode) != FileType::RegularFile || stat.st_nlink != 1 {
        return None;
    }
    let mut bytes = Vec::new();
    File::from(fd)
        .take(MAX_DRAFT_FILE + 1)
        .read_to_end(&mut bytes)
        .ok()?;
    if bytes.len() as u64 > MAX_DRAFT_FILE {
        return None;
    }
    let stored: Stored = serde_json::from_slice(&bytes).ok()?;
    if stored.format != FORMAT || check_note(&stored.note).is_err() {
        return None;
    }
    if stored.text.len() > MAX_DRAFT_TEXT {
        return None;
    }
    let base = match stored.base {
        None => None,
        Some(text) => Some(Version::parse(&text)?),
    };
    Some(Draft {
        note: stored.note,
        base,
        saved: stored.saved,
        text: stored.text,
    })
}
