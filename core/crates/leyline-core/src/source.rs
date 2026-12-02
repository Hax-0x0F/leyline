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

    fn folder(&self, folder: &str) -> io::Result<OwnedFd> {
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

fn check_part(part: &str) -> io::Result<()> {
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
