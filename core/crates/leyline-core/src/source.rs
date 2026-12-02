//! Where workspace files come from.
//!
//! The core decides what to read and checks it; a [`Source`] only lists
//! folders and reads files. [`FolderSource`] reads a folder on disk. A
//! platform can supply its own source instead, for example a sandboxed app
//! that gets files through a picker. [`crate::ArchiveSource`] reads a
//! `.leyline` file. The core never starts external programs.

use std::fs::File;
use std::io::{self, Read};
use std::os::fd::OwnedFd;
use std::os::unix::fs::MetadataExt;
use std::path::Path;

use rustix::fs::{AtFlags, Dir, FileType, Mode, OFlags};

/// One entry of a folder.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Entry {
    /// The name, without any folder. For a name that is not valid UTF-8,
    /// this is a lossy copy and `kind` is [`EntryKind::InvalidName`].
    pub name: String,
    /// What the entry is. A source never follows links to find out.
    pub kind: EntryKind,
}

/// What a folder entry is.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum EntryKind {
    /// A regular file.
    File,
    /// A folder.
    Folder,
    /// A symbolic link, with its target as text if the source can read it.
    Link {
        /// The target, as written in the link. It is never followed.
        target: Option<String>,
    },
    /// A device, socket, pipe or anything else.
    Other,
    /// A name that is not valid UTF-8.
    InvalidName,
}

/// Why a file was not read.
#[derive(Debug)]
pub enum ReadError {
    /// It is, or became, a symbolic link.
    Link,
    /// It is not a regular file.
    NotRegular,
    /// It has more than one hard link, so it may be a file from elsewhere.
    HardLink,
    /// It is larger than the limit given to [`Source::read`].
    TooLarge,
    /// The system could not read it.
    Io(io::Error),
}

/// How a workspace is stored. It decides what a file outside the layout
/// means (`docs/data-model.md`, "Files outside the layout").
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum SourceKind {
    /// A folder or a git working tree. Saving changes only Leyline's own
    /// files, so an unknown file is only a warning.
    #[default]
    Folder,
    /// A `.leyline` file. Saving rewrites the whole archive and could lose
    /// an unknown file, so the workspace opens read-only.
    Archive,
}

/// Lists folders and reads files of one workspace.
///
/// Paths are relative to the workspace, with `/` between parts and no `.`
/// or `..` parts; `""` is the top level. The core only asks for paths that
/// came from earlier listings.
pub trait Source {
    /// Lists one folder, in any order.
    ///
    /// # Errors
    ///
    /// Any error from the underlying storage.
    fn list(&self, folder: &str) -> io::Result<Vec<Entry>>;

    /// Reads one regular file. It returns at most `limit + 1` bytes, or
    /// [`ReadError::TooLarge`], so the caller can tell that a file is over
    /// the limit without reading all of it.
    ///
    /// # Errors
    ///
    /// See [`ReadError`].
    fn read(&self, path: &str, limit: u64) -> Result<Vec<u8>, ReadError>;

    /// How the workspace is stored. A source that is not a folder says so.
    fn kind(&self) -> SourceKind {
        SourceKind::Folder
    }

    /// The folder on this computer that the files come from, if they come
    /// from one. Only a workspace read from a folder can be written, and
    /// only through a [`FolderSource`] for the same folder.
    fn folder_id(&self) -> Option<FolderId> {
        None
    }

    /// Where the git repository is whose working tree holds the workspace:
    /// a `.git` folder or file in the workspace folder, or in a folder above
    /// it on the same file system. A link named `.git` does not count.
    fn git_repository(&self) -> Option<GitRepository> {
        None
    }
}

/// Where the `.git` of a workspace in a git working tree is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum GitRepository {
    /// At the workspace's own top level: the workspace is the repository.
    AtTop,
    /// In a folder above the workspace. The repository may ignore the
    /// workspace's folder, which may also be shared in another way, so a
    /// note may reach people without a commit.
    Above,
}

/// Identifies a folder on this computer, by its device and inode, while it
/// exists. It does not change when the folder is renamed or moved.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct FolderId {
    device: i128,
    inode: u64,
}

/// A workspace folder on a local or mounted file system.
///
/// It works from a handle to the top folder and opens every part of a path
/// with `O_NOFOLLOW`, so it never follows a symbolic link, even one that
/// replaces a file or folder while the workspace is read.
#[derive(Debug)]
pub struct FolderSource {
    root: OwnedFd,
}

impl FolderSource {
    /// Opens the folder at `path`. A link given as the path itself is
    /// followed, because the user chose it.
    ///
    /// # Errors
    ///
    /// If the path is not a folder or cannot be opened.
    pub fn open(path: &Path) -> io::Result<FolderSource> {
        let root = rustix::fs::open(
            path,
            OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
            Mode::empty(),
        )?;
        Ok(FolderSource { root })
    }

    /// Another handle to the same folder, for example to keep one for
    /// writing after a workspace was read.
    ///
    /// # Errors
    ///
    /// If the system has no file descriptors left.
    pub fn try_clone(&self) -> io::Result<FolderSource> {
        Ok(FolderSource {
            root: rustix::io::dup(&self.root)?,
        })
    }

    /// The handle to the top folder.
    pub(crate) fn root(&self) -> &OwnedFd {
        &self.root
    }

    pub(crate) fn folder(&self, folder: &str) -> io::Result<OwnedFd> {
        let mut current = rustix::io::dup(&self.root)?;
        for part in folder.split('/').filter(|p| !p.is_empty()) {
            check_part(part)?;
            current = rustix::fs::openat(
                &current,
                part,
                OFlags::RDONLY | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC,
                Mode::empty(),
            )?;
        }
        Ok(current)
    }
}

pub(crate) fn check_part(part: &str) -> io::Result<()> {
    if part == "." || part == ".." || part.contains('\0') {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "invalid path part",
        ));
    }
    Ok(())
}

fn split(path: &str) -> (&str, &str) {
    path.rsplit_once('/').unwrap_or(("", path))
}

impl Source for FolderSource {
    fn folder_id(&self) -> Option<FolderId> {
        let stat = rustix::fs::fstat(&self.root).ok()?;
        Some(FolderId {
            device: i128::from(stat.st_dev),
            inode: stat.st_ino,
        })
    }

    fn git_repository(&self) -> Option<GitRepository> {
        // Like git, look in the folder and then in each folder above it,
        // and stop at the top of the file system or where another file
        // system is mounted.
        let has_git = |dir: &OwnedFd| {
            rustix::fs::statat(dir, ".git", AtFlags::SYMLINK_NOFOLLOW).is_ok_and(|stat| {
                matches!(
                    FileType::from_raw_mode(stat.st_mode),
                    FileType::Directory | FileType::RegularFile
                )
            })
        };
        let mut dir = rustix::io::dup(&self.root).ok()?;
        let mut stat = rustix::fs::fstat(&dir).ok()?;
        // The limit only bounds a loop on a broken file system.
        for level in 0..4096 {
            if has_git(&dir) {
                return Some(if level == 0 {
                    GitRepository::AtTop
                } else {
                    GitRepository::Above
                });
            }
            let Ok(parent) = rustix::fs::openat(
                &dir,
                "..",
                OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
                Mode::empty(),
            ) else {
                return None;
            };
            let above = rustix::fs::fstat(&parent).ok()?;
            let top = above.st_dev == stat.st_dev && above.st_ino == stat.st_ino;
            if top || above.st_dev != stat.st_dev {
                return None;
            }
            dir = parent;
            stat = above;
        }
        None
    }

    fn list(&self, folder: &str) -> io::Result<Vec<Entry>> {
        let fd = self.folder(folder)?;
        let mut entries = Vec::new();
        for entry in Dir::read_from(&fd)? {
            let entry = entry?;
            let raw = entry.file_name().to_bytes();
            if raw == b"." || raw == b".." {
                continue;
            }
            let Ok(name) = std::str::from_utf8(raw) else {
                entries.push(Entry {
                    name: String::from_utf8_lossy(raw).into_owned(),
                    kind: EntryKind::InvalidName,
                });
                continue;
            };
            let kind = match rustix::fs::statat(&fd, name, AtFlags::SYMLINK_NOFOLLOW) {
                Ok(stat) => match FileType::from_raw_mode(stat.st_mode) {
                    FileType::RegularFile => EntryKind::File,
                    FileType::Directory => EntryKind::Folder,
                    FileType::Symlink => EntryKind::Link {
                        target: rustix::fs::readlinkat(&fd, name, Vec::new())
                            .ok()
                            .map(|t| t.to_string_lossy().into_owned()),
                    },
                    _ => EntryKind::Other,
                },
                // It disappeared or cannot be inspected; reading it will say why.
                Err(_) => EntryKind::Other,
            };
            entries.push(Entry {
                name: name.to_owned(),
                kind,
            });
        }
        Ok(entries)
    }

    fn read(&self, path: &str, limit: u64) -> Result<Vec<u8>, ReadError> {
        let (folder, name) = split(path);
        check_part(name).map_err(ReadError::Io)?;
        let dir = self.folder(folder).map_err(ReadError::Io)?;
        let fd = match rustix::fs::openat(
            &dir,
            name,
            OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC,
            Mode::empty(),
        ) {
            Ok(fd) => fd,
            Err(rustix::io::Errno::LOOP) => return Err(ReadError::Link),
            Err(error) => return Err(ReadError::Io(error.into())),
        };
        let file = File::from(fd);
        let metadata = file.metadata().map_err(ReadError::Io)?;
        if !metadata.is_file() {
            return Err(ReadError::NotRegular);
        }
        if metadata.nlink() > 1 {
            return Err(ReadError::HardLink);
        }
        if metadata.len() > limit {
            return Err(ReadError::TooLarge);
        }
        let mut bytes = Vec::new();
        file.take(limit.saturating_add(1))
            .read_to_end(&mut bytes)
            .map_err(ReadError::Io)?;
        Ok(bytes)
    }
}
