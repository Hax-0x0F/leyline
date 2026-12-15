//! Writing notes in a folder workspace (ADR 0003, ADR 0018).
//!
//! A note is written to a private temporary file in its own folder, flushed
//! to disk, and then put in place in one step, so a note is never left half
//! written. A write names the [`Version`] of the file that the new text was
//! based on, and is refused with a [`Conflict`] if the file on disk is no
//! longer that version. The checks, and the race that remains between the
//! last check and the change, are described in `core/README.md`.
//!
//! Only notes are written: `spaces/<space>/notes/**/*.md`. A workspace that
//! opens read-only refuses every write ([`NotWritable`]). A `.leyline` file
//! is changed as a whole file, through [`crate::SingleFile`]. Writing never
//! runs git: each write says what it changed ([`SavedChange`]), and in a git
//! workspace the shell commits those paths through
//! `GitWorkspace::commit_save` (ADR 0029).

use std::fmt;
use std::fs::File;
use std::io::{self, Read, Write as _};
use std::os::fd::OwnedFd;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use rustix::fs::{AtFlags, FileType, Mode, OFlags, RenameFlags};
use rustix::io::Errno;
use sha2::{Digest, Sha256};

use crate::diagnostic::Diagnostic;
use crate::git::{GitOperation, conflict_markers};
use crate::layout::{Action, DirRole, Expected, decide};
use crate::limits::Limits;
use crate::reader::{collision_key, join};
use crate::secrets::{SuspectedSecret, suspected_secrets};
use crate::source::{FolderSource, Source, SourceKind, check_part};
use crate::workspace::{ReadOnly, Workspace};
use crate::yaml_edit::NotEditable;

/// The version of a file: the SHA-256 of its bytes, exactly as they are on
/// disk. Its text form is `sha256:` and 64 lowercase hexadecimal digits.
#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub struct Version([u8; 32]);

impl Version {
    /// The version of these bytes.
    #[must_use]
    pub fn of(bytes: &[u8]) -> Version {
        Version(Sha256::digest(bytes).into())
    }

    /// Reads the text form, as [`fmt::Display`] writes it. `None` for
    /// anything else.
    #[must_use]
    pub fn parse(text: &str) -> Option<Version> {
        let hex = text.strip_prefix("sha256:")?.as_bytes();
        if hex.len() != 64 {
            return None;
        }
        let mut bytes = [0u8; 32];
        for (byte, pair) in bytes.iter_mut().zip(hex.as_chunks::<2>().0) {
            *byte = (digit(pair[0])? << 4) | digit(pair[1])?;
        }
        Some(Version(bytes))
    }
}

fn digit(c: u8) -> Option<u8> {
    match c {
        b'0'..=b'9' => Some(c - b'0'),
        b'a'..=b'f' => Some(c - b'a' + 10),
        _ => None,
    }
}

impl fmt::Display for Version {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("sha256:")?;
        for byte in self.0 {
            write!(f, "{byte:02x}")?;
        }
        Ok(())
    }
}

impl fmt::Debug for Version {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        fmt::Display::fmt(self, f)
    }
}

/// What a write was based on.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Base {
    /// A new note: nothing may be at the path.
    New,
    /// The file at the path, as it was read: it must still be this version.
    Read(Version),
}

/// Whether to look for secrets before a save (ADR 0018).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SecretCheck {
    /// Look, and refuse the write with [`WriteError::SuspectedSecrets`] if
    /// anything looks like a secret.
    Look,
    /// The person has seen what was found and chose to save anyway. A shell
    /// passes this only after such a choice, which is never its default.
    Accepted,
}

/// A note to save.
#[derive(Clone, Copy, Debug)]
pub struct NoteChange<'a> {
    /// The path of the note, relative to the workspace, with `/` between
    /// parts: `spaces/<space>/notes/…/<name>.md`.
    pub path: &'a str,
    /// The whole new text.
    pub text: &'a str,
    /// What the text was based on.
    pub base: Base,
    /// Whether to look for secrets first.
    pub secrets: SecretCheck,
}

/// A note that was saved, and the workspace read again after the change.
#[derive(Debug)]
pub struct Saved {
    /// The note's path, exactly as its file and folders are named on disk.
    /// A new note whose name or folders differ only in case or Unicode form
    /// from what is there is refused, so this is the path that was asked for.
    pub path: String,
    /// The version of the note as it was written. The next save of the same
    /// text names it.
    pub version: Version,
    /// The workspace, read again from its folder after the write, so that
    /// documents, search and checks show the new text, and any other change
    /// on disk.
    pub workspace: Workspace,
}

/// Why nothing can be written in a workspace.
#[derive(Clone, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum NotWritable {
    /// A `.leyline` file, given to a write in a folder. It is changed as a
    /// whole file instead: [`crate::SingleFile::note_change`] and the other
    /// changes of a [`crate::SingleFile`] (ADR 0015).
    Archive,
    /// The workspace opens read-only, for these reasons.
    ReadOnly(Vec<ReadOnly>),
    /// The workspace was not read from a folder on this computer, for
    /// example from a source in memory.
    NotFromFolder,
    /// The [`FolderSource`] given is not the folder that the workspace was
    /// read from.
    OtherFolder,
}

impl fmt::Display for NotWritable {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            NotWritable::Archive => {
                f.write_str("a .leyline file is saved as a whole file, not through a folder")
            }
            NotWritable::ReadOnly(reasons) => write!(
                f,
                "the workspace opens read-only ({})",
                reasons
                    .iter()
                    .map(|r| r.as_str())
                    .collect::<Vec<_>>()
                    .join(", ")
            ),
            NotWritable::NotFromFolder => f.write_str("the workspace was not read from a folder"),
            NotWritable::OtherFolder => {
                f.write_str("the folder is not the one that the workspace was read from")
            }
        }
    }
}

/// Why a path cannot be a note.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum NotANote {
    /// Empty, longer than [`Limits::max_path_length`], or with an empty,
    /// `.` or `..` part, or a NUL.
    BadPath,
    /// Not `spaces/<space>/notes/…/<name>.md`, or a place that the layout
    /// does not read, such as a folder nested too deep.
    OutsideNotes,
    /// The space folder is not one of the workspace's spaces.
    NoSuchSpace,
    /// A new name with a control or invisible formatting character, a
    /// character that other systems do not allow in names (`\ : * ? " < > |`),
    /// a leading `.` or space, a trailing space, or more than 255 bytes.
    BadName,
}

impl fmt::Display for NotANote {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            NotANote::BadPath => "the path is empty, too long or not a plain relative path",
            NotANote::OutsideNotes => {
                "the path is not a note: notes are spaces/<space>/notes/…/<name>.md"
            }
            NotANote::NoSuchSpace => "the workspace has no such space",
            NotANote::BadName => {
                "the name has characters that are not allowed in a new note's name"
            }
        })
    }
}

/// What a conflict is.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum ConflictKind {
    /// The file is no longer the version that the text was based on.
    Changed,
    /// The file was removed, or its folder was.
    Removed,
    /// A new note was asked for, but a file is already at the path; or a
    /// new space was, and its folder is already there.
    Exists,
    /// A new note was asked for, but its folder has a name that differs
    /// only in case or Unicode form.
    SimilarName,
}

/// A write that was refused because the file on disk is not what the
/// change was based on. Nothing was overwritten, except in one rare race
/// that [`Conflict::written`] marks: then the new text is in place, and the
/// other version is kept in [`Conflict::kept`].
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Conflict {
    /// What happened.
    pub kind: ConflictKind,
    /// The version at the note's path now, if there is a file that could be
    /// read. When `written` is true, this is the new text's version.
    pub current: Option<Version>,
    /// For [`ConflictKind::SimilarName`], the other name in the folder; for
    /// [`ConflictKind::Exists`] of a new space, its folder's name.
    pub other_name: Option<String>,
    /// Whether `other_name` is a folder on the note's path, rather than a
    /// note next to it.
    pub other_is_folder: bool,
    /// A file that the core could not put back in its place after a race,
    /// relative to the workspace. It holds another program's text and is
    /// kept, never deleted. `None` in every ordinary conflict.
    pub kept: Option<String>,
    /// Whether the new text was written after all. This happens only when
    /// another program changed the note between the check and the exchange,
    /// and the exchange back failed: the new text then stays at the path,
    /// and the other version is in `kept`. False in every other conflict.
    pub written: bool,
}

impl Conflict {
    pub(crate) fn new(kind: ConflictKind, current: Option<Version>) -> Conflict {
        Conflict {
            kind,
            current,
            other_name: None,
            other_is_folder: false,
            kept: None,
            written: false,
        }
    }
}

/// A file or folder on the path that the core never writes through.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum Unsafe {
    /// A symbolic link, at the note or in a folder on its path.
    Link,
    /// A file with more than one hard link.
    HardLink,
    /// A device, socket, pipe or other special file.
    SpecialFile,
    /// A file where the path needs a folder.
    NotAFolder,
    /// A note without write permission, such as one made read-only with
    /// `chmod a-w`. A rename would replace it, because only the folder's
    /// permission counts, so the core refuses as an editor warns.
    ReadOnlyFile,
    /// A locked note: the immutable or append-only flag (`chflags uchg` on
    /// macOS, `chattr +i` on Linux).
    Locked,
}

/// Why a note was not written. The file on disk is then as it was, and no
/// temporary file is left, in every case but one rare race: a
/// [`Conflict`] with [`Conflict::written`], where the new text is in place
/// and the other version is kept under the name in [`Conflict::kept`].
#[derive(Debug)]
#[non_exhaustive]
pub enum WriteError {
    /// Nothing can be written in this workspace.
    NotWritable(NotWritable),
    /// The path cannot be a note.
    NotANote(NotANote),
    /// The file on disk is not what the change was based on.
    Conflict(Conflict),
    /// The text looks like it holds secrets. Save with
    /// [`SecretCheck::Accepted`] only after the person chose to.
    SuspectedSecrets(Vec<SuspectedSecret>),
    /// The text is larger than [`Limits::max_file_size`], so Leyline could
    /// not read it back.
    TooLarge {
        /// The limit, in bytes.
        limit: u64,
    },
    /// A link or special file is in the way.
    Unsafe(Unsafe),
    /// The file on disk is not UTF-8 text, so it is not a note to replace.
    NotText,
    /// The disk or the user's quota is full.
    NoSpace,
    /// The workspace is in a git working tree where this operation is in
    /// progress: finish or abort it first (ADR 0003).
    GitOperation(GitOperation),
    /// In a git working tree, the note holds git conflict markers, on disk
    /// (`on_disk`) or in the new text, starting at `line` (from 1).
    ConflictMarkers {
        /// The line of the first `<<<<<<<`.
        line: u32,
        /// Whether the markers are in the file on disk, rather than in the
        /// new text.
        on_disk: bool,
    },
    /// A note was moved to the Trash, but what landed there is not the note
    /// that was checked, or not its version, and it could not be put back
    /// in its place. It stays in the Trash; nothing was deleted.
    LeftInTrash {
        /// The version of the file in the Trash, if it could be read.
        current: Option<Version>,
    },
    /// The note was not moved to the Trash: the file that was checked is
    /// still in the workspace under another name, because another program
    /// renamed it at the same moment (a sync tool's conflict copy, an
    /// editor's backup). The move may have taken another file, which is then
    /// in the Trash; nothing was deleted for good.
    NotTrashed {
        /// The checked note's path in the workspace now, if it is UTF-8.
        now: Option<String>,
    },
    /// The path cannot be a space or resource file.
    NotAnObject(NotAnObject),
    /// The change to a space or resource cannot be made in the app
    /// (ADR 0023).
    NotEditable(NotEditable),
    /// The new space or resource would not pass the checks: the errors in
    /// its file, as the check would report them.
    Invalid(Vec<Diagnostic>),
    /// A deletion would have to clear a reference in another file, at
    /// `path`, and that change cannot be made in the app (ADR 0023). The
    /// person can clear it by hand, then delete again.
    NotCleared {
        /// The file that names the deleted object.
        path: String,
        /// Why it cannot be changed here.
        reason: NotEditable,
    },
    /// Text fields of a space or resource look like they hold secrets.
    /// Save with [`SecretCheck::Accepted`] only after the person chose to.
    SuspectedSecretFields(Vec<SuspectedField>),
    /// Any other error from the system.
    Io(io::Error),
}

impl fmt::Display for WriteError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            WriteError::NotWritable(reason) => write!(f, "not written: {reason}"),
            WriteError::NotANote(reason) => write!(f, "not written: {reason}"),
            WriteError::Conflict(conflict) => write!(
                f,
                "not written: {}",
                match conflict.kind {
                    ConflictKind::Changed => "the note changed on disk since it was read",
                    ConflictKind::Removed => "the note was removed on disk since it was read",
                    ConflictKind::Exists => "a file with this name already exists",
                    ConflictKind::SimilarName => {
                        "the folder has a name that differs only in case or Unicode form"
                    }
                }
            ),
            WriteError::SuspectedSecrets(found) => {
                write!(f, "not written: {} places look like secrets", found.len())
            }
            WriteError::TooLarge { limit } => write!(
                f,
                "not written: the text is larger than {} KiB",
                limit / 1024
            ),
            WriteError::Unsafe(kind) => write!(
                f,
                "not written: {}",
                match kind {
                    Unsafe::Link => "a symbolic link is in the way; links are never followed",
                    Unsafe::HardLink => "the file has more than one hard link",
                    Unsafe::SpecialFile => "a special file is in the way",
                    Unsafe::NotAFolder => "a file is where a folder should be",
                    Unsafe::ReadOnlyFile => "the note is read-only",
                    Unsafe::Locked => "the note is locked",
                }
            ),
            WriteError::NotText => f.write_str("not written: the file on disk is not UTF-8 text"),
            WriteError::NoSpace => f.write_str("not written: the disk is full"),
            WriteError::GitOperation(operation) => write!(
                f,
                "not written: a git {operation} is in progress; finish or abort it first"
            ),
            WriteError::ConflictMarkers { line, on_disk } => write!(
                f,
                "not written: {} git conflict markers from line {line}",
                if *on_disk {
                    "the note on disk holds"
                } else {
                    "the text holds"
                }
            ),
            WriteError::LeftInTrash { .. } => f.write_str(
                "not deleted: the file in the Trash changed or is another file; it was left there",
            ),
            WriteError::NotTrashed { .. } => f.write_str(
                "not deleted: another program renamed the note in the workspace; another file may be in the Trash",
            ),
            WriteError::NotAnObject(reason) => write!(f, "not written: {reason}"),
            WriteError::NotEditable(reason) => write!(f, "not written: {reason}"),
            WriteError::NotCleared { path, reason } => {
                write!(f, "not deleted: {path} names it and cannot be changed here: {reason}")
            }
            WriteError::Invalid(errors) => write!(
                f,
                "not written: the result would have {} errors; the first: {}",
                errors.len(),
                errors.first().map_or("", |e| e.message.as_str())
            ),
            WriteError::SuspectedSecretFields(found) => {
                write!(f, "not written: {} fields look like secrets", found.len())
            }
            WriteError::Io(error) => write!(f, "not written: {error}"),
        }
    }
}

impl std::error::Error for WriteError {}

impl From<Errno> for WriteError {
    fn from(errno: Errno) -> WriteError {
        match errno {
            Errno::NOSPC | Errno::DQUOT => WriteError::NoSpace,
            other => WriteError::Io(other.into()),
        }
    }
}

impl From<io::Error> for WriteError {
    fn from(error: io::Error) -> WriteError {
        match error.raw_os_error().map(Errno::from_raw_os_error) {
            Some(Errno::NOSPC | Errno::DQUOT) => WriteError::NoSpace,
            _ => WriteError::Io(error),
        }
    }
}

/// How the line breaks of a text end.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Breaks {
    /// No line breaks, or some LF.
    Other,
    /// At least one, and every one is CR LF.
    CrLf,
}

fn breaks(bytes: &[u8]) -> Breaks {
    let mut any = false;
    for (i, &b) in bytes.iter().enumerate() {
        match b {
            b'\n' if i == 0 || bytes[i - 1] != b'\r' => return Breaks::Other,
            b'\n' => any = true,
            b'\r' if bytes.get(i + 1) != Some(&b'\n') => return Breaks::Other,
            _ => {}
        }
    }
    if any { Breaks::CrLf } else { Breaks::Other }
}

/// Every LF and CR LF in `text` as CR LF. A bare CR stays as it is.
fn to_crlf(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + text.len() / 32);
    let mut previous = '\0';
    for c in text.chars() {
        if c == '\n' && previous != '\r' {
            out.push('\r');
        }
        out.push(c);
        previous = c;
    }
    out
}

const BOM: &[u8] = b"\xef\xbb\xbf";

/// The text that an edit starts from, made from a file's bytes: without its
/// byte order mark, and with LF breaks if all of them were CR LF.
/// [`keep_form`] puts both back.
pub(crate) fn editable_text(bytes: &[u8]) -> String {
    let text = String::from_utf8_lossy(bytes);
    let text = text.strip_prefix('\u{feff}').unwrap_or(&text);
    if breaks(bytes) == Breaks::CrLf {
        text.replace("\r\n", "\n")
    } else {
        text.to_owned()
    }
}

/// The bytes of `text` written over a file that had `old` bytes: they keep
/// its byte order mark, and CR LF breaks if all of its breaks were CR LF.
///
/// # Errors
///
/// [`WriteError::TooLarge`] if they are larger than the file size limit.
pub(crate) fn keep_form(
    old: Option<&[u8]>,
    text: &str,
    limits: &Limits,
) -> Result<Vec<u8>, WriteError> {
    let keep_bom = old.is_some_and(|b| b.starts_with(BOM));
    let text = if old.is_some_and(|b| breaks(b) == Breaks::CrLf) {
        to_crlf(text)
    } else {
        text.to_owned()
    };
    let mut bytes = Vec::with_capacity(text.len() + BOM.len());
    if keep_bom && !text.starts_with('\u{feff}') {
        bytes.extend_from_slice(BOM);
    }
    bytes.extend_from_slice(text.as_bytes());
    if bytes.len() as u64 > limits.max_file_size {
        return Err(WriteError::TooLarge {
            limit: limits.max_file_size,
        });
    }
    Ok(bytes)
}

/// The place of a file to write, checked against the layout.
pub(crate) struct WritePlace<'a> {
    /// Every folder from the top folder down.
    pub(crate) folders: Vec<&'a str>,
    /// How many of `folders`, from the top, must be there already. A new
    /// file may make the others.
    pub(crate) fixed: usize,
    /// The index of a folder in `folders` that this write must make itself,
    /// such as a new space's: one that is there already is an `Exists`
    /// conflict.
    pub(crate) fresh: Option<usize>,
    /// The file's name.
    pub(crate) name: &'a str,
}

impl Workspace {
    /// Whether notes can be written in this workspace through `folder`, and
    /// why not. A `.leyline` file, a workspace that opens read-only for any
    /// reason that [`crate::Report::read_only_reasons`] gives, and a folder
    /// other than the one that was read, are refused.
    ///
    /// # Errors
    ///
    /// The reason, if nothing can be written.
    pub fn writable(&self, folder: &FolderSource) -> Result<(), NotWritable> {
        self.can_write()?;
        if folder.folder_id() != self.folder {
            return Err(NotWritable::OtherFolder);
        }
        Ok(())
    }

    /// The part of [`Workspace::writable`] that needs no folder: why notes
    /// cannot be written in this workspace through any folder.
    ///
    /// # Errors
    ///
    /// The reason, if nothing can be written.
    pub fn can_write(&self) -> Result<(), NotWritable> {
        if self.source_kind() == SourceKind::Archive {
            return Err(NotWritable::Archive);
        }
        let reasons = self.read_only_reasons();
        if !reasons.is_empty() {
            return Err(NotWritable::ReadOnly(reasons));
        }
        if self.folder.is_none() {
            return Err(NotWritable::NotFromFolder);
        }
        Ok(())
    }

    /// Saves a note, as described in the module documentation, and reads
    /// the workspace again.
    ///
    /// # Errors
    ///
    /// See [`WriteError`]. After an error, the file on disk is as it was.
    pub fn save_note(
        &self,
        folder: &FolderSource,
        change: &NoteChange<'_>,
        limits: &Limits,
    ) -> Result<Saved, WriteError> {
        let version = self.save_note_with(folder, change, limits, &mut |_| {})?;
        Ok(Saved {
            path: change.path.to_owned(),
            version,
            workspace: Workspace::read(folder, limits),
        })
    }

    /// Deletes a note that is still the version `base`, and reads the
    /// workspace again. Folders that become empty stay.
    ///
    /// # Errors
    ///
    /// See [`WriteError`]. After an error, the file on disk is as it was.
    pub fn delete_note(
        &self,
        folder: &FolderSource,
        path: &str,
        base: Version,
        limits: &Limits,
    ) -> Result<Workspace, WriteError> {
        self.delete_note_with(folder, path, base, limits, &mut |_| {})?;
        Ok(Workspace::read(folder, limits))
    }

    /// A path for a new note called `title` in the notes folder `folder`
    /// (`spaces/<space>/notes` or a folder below it), that no file read from
    /// the workspace has. The name is the title, with characters that names
    /// cannot have replaced by `-`, and ` 2`, ` 3` and so on added if it is
    /// taken. `None` if `folder` is not a notes folder of this workspace.
    /// Writing can still find the name taken on disk, and then refuses.
    #[must_use]
    pub fn suggest_note_path(&self, folder: &str, title: &str, limits: &Limits) -> Option<String> {
        // The folder must be one where a new note may go.
        self.note_path(&join(folder, "n.md"), limits, true).ok()?;
        let stem = clean_name(title);
        let taken: Vec<String> = self
            .documents()
            .iter()
            .filter_map(|d| {
                let (dir, name) = d.path.rsplit_once('/')?;
                (dir == folder).then(|| collision_key(name))
            })
            .collect();
        let room = limits
            .max_path_length
            .saturating_sub(folder.len() + 1)
            .min(255);
        let name = free_name(&stem, ".md", &taken, room)?;
        let path = join(folder, &name);
        self.note_path(&path, limits, true).is_ok().then_some(path)
    }

    pub(crate) fn read_only_reasons(&self) -> Vec<ReadOnly> {
        // Only problems of single files make a workspace read-only, so the
        // checks of the whole workspace are not needed here.
        let report = crate::workspace::Report {
            problems: self.problems().to_vec(),
            unreadable: self
                .documents()
                .iter()
                .filter(|d| matches!(d.content, crate::Content::Unreadable))
                .count(),
            source: self.source_kind(),
            ..crate::workspace::Report::default()
        };
        report.read_only_reasons()
    }

    /// Checks `path` against the layout, exactly as reading decides what a
    /// file is. A new note's folders and name follow stricter rules.
    pub(crate) fn note_path<'a>(
        &self,
        path: &'a str,
        limits: &Limits,
        new: bool,
    ) -> Result<WritePlace<'a>, NotANote> {
        if path.is_empty() || path.len() > limits.max_path_length {
            return Err(NotANote::BadPath);
        }
        let parts: Vec<&str> = path.split('/').collect();
        if parts.iter().any(|p| p.is_empty() || check_part(p).is_err()) {
            return Err(NotANote::BadPath);
        }
        let [first, space, notes, below @ ..] = parts.as_slice() else {
            return Err(NotANote::OutsideNotes);
        };
        let Some((name, folders)) = below.split_last() else {
            return Err(NotANote::OutsideNotes);
        };
        let mut role = DirRole::Root;
        for part in [*first, *space, *notes].iter().chain(folders) {
            match decide(&role, part, true, limits) {
                Action::Descend(next) => role = next,
                _ => return Err(NotANote::OutsideNotes),
            }
        }
        match decide(&role, name, false, limits) {
            Action::Read(place) if place.expected == Expected::Note => {}
            _ => return Err(NotANote::OutsideNotes),
        }
        if !self.spaces().any(|s| s == *space) {
            return Err(NotANote::NoSuchSpace);
        }
        if new && !below.iter().all(|p| good_new_name(p)) {
            return Err(NotANote::BadName);
        }
        let mut all = vec![*first, *space, *notes];
        all.extend(folders.iter().copied());
        Ok(WritePlace {
            folders: all,
            // The space must exist; folders below it are made for a new note.
            fixed: 2,
            fresh: None,
            name,
        })
    }

    pub(crate) fn save_note_with(
        &self,
        folder: &FolderSource,
        change: &NoteChange<'_>,
        limits: &Limits,
        hook: &mut dyn FnMut(Step),
    ) -> Result<Version, WriteError> {
        self.writable(folder).map_err(WriteError::NotWritable)?;
        let in_git = git_check(folder)?;
        let new = change.base == Base::New;
        let place = self
            .note_path(change.path, limits, new)
            .map_err(WriteError::NotANote)?;
        // A text over the limit is refused before the look for secrets,
        // which would take long on a very large text.
        if change.text.len() as u64 > limits.max_file_size {
            return Err(WriteError::TooLarge {
                limit: limits.max_file_size,
            });
        }
        if in_git && let Some(line) = conflict_markers(change.text) {
            return Err(WriteError::ConflictMarkers {
                line,
                on_disk: false,
            });
        }
        if change.secrets == SecretCheck::Look {
            let found = suspected_secrets(change.text);
            if !found.is_empty() {
                return Err(WriteError::SuspectedSecrets(found));
            }
        }
        let mut dir = Folders::open(folder, &place, new)?;
        let result = write_in(
            &dir,
            place.name,
            change.base,
            &mut NewText::Text(change.text),
            limits,
            in_git,
            hook,
        );
        match result {
            Ok(_) => dir.sync_created(),
            Err(_) => dir.remove_created(),
        }
        result
    }

    pub(crate) fn delete_note_with(
        &self,
        folder: &FolderSource,
        path: &str,
        base: Version,
        limits: &Limits,
        hook: &mut dyn FnMut(Step),
    ) -> Result<(), WriteError> {
        self.writable(folder).map_err(WriteError::NotWritable)?;
        let in_git = git_check(folder)?;
        let place = self
            .note_path(path, limits, false)
            .map_err(WriteError::NotANote)?;
        let dir = Folders::open(folder, &place, false)?;
        delete_in(&dir, place.name, base, limits, in_git, hook)
    }
}

/// Refuses a write while a git operation is in progress, and says whether
/// the folder is in a git working tree, where conflict markers are refused
/// too. The git directory is read again for each write.
pub(crate) fn git_check(folder: &FolderSource) -> Result<bool, WriteError> {
    let state = crate::git::state(folder);
    match state.operation {
        Some(operation) => Err(WriteError::GitOperation(operation)),
        None => Ok(state.in_tree),
    }
}

/// Refuses a note on disk that holds conflict markers, in a git working
/// tree.
pub(crate) fn markers_on_disk(bytes: &[u8], in_git: bool) -> Result<(), WriteError> {
    if !in_git {
        return Ok(());
    }
    match conflict_markers(&String::from_utf8_lossy(bytes)) {
        Some(line) => Err(WriteError::ConflictMarkers {
            line,
            on_disk: true,
        }),
        None => Ok(()),
    }
}

/// Whether a new file or folder may have this name. Names are for people,
/// so most characters are allowed, but none that hide text, that other
/// systems refuse, or that make a hidden file.
pub(crate) fn good_new_name(name: &str) -> bool {
    // Windows refuses a name, and a folder, whose part before the first dot
    // is a device name, and one that ends in a dot or a space before its
    // extension.
    let stem = name
        .strip_suffix(".md")
        .or_else(|| name.strip_suffix(".yml"))
        .unwrap_or(name);
    let device = name.split('.').next().unwrap_or(name).trim_end();
    name.len() <= 255
        && !name.starts_with(['.', ' '])
        && !stem.ends_with(['.', ' '])
        && !RESERVED.iter().any(|r| r.eq_ignore_ascii_case(device))
        && !name
            .chars()
            .any(|c| c.is_control() || invisible(c) || "\\:*?\"<>|".contains(c))
}

/// Device names that Windows reserves, in any case and with any extension.
const RESERVED: [&str; 22] = [
    "CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8",
    "COM9", "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
];

/// Characters that change how text is shown without being seen: bidirectional
/// controls, zero-width characters and the like.
fn invisible(c: char) -> bool {
    matches!(
        c,
        '\u{00ad}'
            | '\u{061c}'
            | '\u{115f}'
            | '\u{1160}'
            | '\u{180e}'
            | '\u{200b}'..='\u{200f}'
            | '\u{202a}'..='\u{202e}'
            | '\u{2028}'
            | '\u{2029}'
            | '\u{2060}'..='\u{206f}'
            | '\u{3164}'
            | '\u{feff}'
            | '\u{fff9}'..='\u{fffb}'
    )
}

/// A file name from a title: characters that a new name may not have become
/// `-`, white space is joined, and leading dots and spaces are removed. A
/// name that a sync tool's conflict copy would have gets a `-` in place of
/// the space in `conflicted copy` or the dot before `sync-conflict-`, so the
/// note is read as a note (ADR 0003).
fn clean_name(title: &str) -> String {
    let name = clean_name_of(title, "Note", ".md");
    if crate::conflict_copy::conflict_copy(&format!("{name}.md")).is_none() {
        return name;
    }
    // ASCII lower case keeps every byte's place, and the space replaced is
    // ASCII, so the name stays UTF-8.
    let lower = name.to_ascii_lowercase();
    let mut bytes = name.into_bytes();
    for (at, _) in lower.match_indices("conflicted copy") {
        bytes[at + "conflicted".len()] = b'-';
    }
    String::from_utf8_lossy(&bytes).replace(".sync-conflict-", "-sync-conflict-")
}

/// A name from `stem` and `extension` that is not in `taken` (by
/// [`collision_key`]) and fits in `room` bytes: the stem, or the stem with
/// ` 2`, ` 3` and so on, shortened to fit.
pub(crate) fn free_name(
    stem: &str,
    extension: &str,
    taken: &[String],
    room: usize,
) -> Option<String> {
    for n in 1..=1000u32 {
        let suffix = if n == 1 {
            extension.to_owned()
        } else {
            format!(" {n}{extension}")
        };
        let mut stem = stem;
        while !stem.is_empty() && stem.len() + suffix.len() > room {
            let mut cut = stem.len() - 1;
            while !stem.is_char_boundary(cut) {
                cut -= 1;
            }
            stem = stem[..cut].trim_end();
        }
        if stem.is_empty() {
            return None;
        }
        let name = format!("{stem}{suffix}");
        if !taken.contains(&collision_key(&name)) {
            return Some(name);
        }
    }
    None
}

/// A name from a title, as for a note: `fallback` if nothing is left, and a
/// word added to a device name that Windows reserves. `extension` is the
/// one the name will get, and is removed from the end of the title.
pub(crate) fn clean_name_of(title: &str, fallback: &str, extension: &str) -> String {
    let replaced: String = title
        .chars()
        .map(|c| {
            if c.is_control() || invisible(c) || "/\\:*?\"<>|".contains(c) {
                '-'
            } else {
                c
            }
        })
        .collect();
    let joined = replaced.split_whitespace().collect::<Vec<_>>().join(" ");
    let trimmed = joined.trim_start_matches(['.', ' ', '-']).trim_end();
    let without_md = if extension.is_empty() {
        trimmed
    } else {
        trimmed.strip_suffix(extension).unwrap_or(trimmed)
    }
    .trim_end_matches(['.', ' ']);
    if without_md.is_empty() {
        fallback.to_owned()
    } else if !good_new_name(&format!("{without_md}{extension}")) {
        // A device name that Windows reserves, such as `CON`.
        format!("{without_md} {}", fallback.to_lowercase())
    } else {
        without_md.to_owned()
    }
}

/// Points in a write just before a step, where tests change the disk to
/// check the races.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Step {
    /// The temporary file is written and synced; the note is not yet in
    /// place.
    Commit,
    /// A changed note was put in place, but the file it replaced is not the
    /// version the change was based on: they are about to be exchanged back.
    ExchangeBack,
    /// A note to delete was checked; it is about to be moved out of its
    /// place.
    Move,
    /// A deleted note is out of its place; it is not yet removed.
    Remove,
}

/// The folder of a note, opened from the top folder without following a
/// link, with the folders that a new note needed.
pub(crate) struct Folders {
    dir: OwnedFd,
    /// Folders made for a new note, each with the folder that holds it, in
    /// the order they were made.
    created: Vec<(OwnedFd, String)>,
    /// Relative path of `dir`, for a file that has to be kept.
    rel: String,
}

impl Folders {
    pub(crate) fn open(
        folder: &FolderSource,
        place: &WritePlace<'_>,
        new: bool,
    ) -> Result<Folders, WriteError> {
        let mut current = rustix::io::dup(folder.root()).map_err(WriteError::from)?;
        let mut created = Vec::new();
        let mut rel = String::new();
        for (index, part) in place.folders.iter().enumerate() {
            // Folders after the fixed ones are made for a new file.
            let may_create = new && index >= place.fixed;
            // A new note's folders must not differ from a folder that is
            // there only in case or Unicode form: one system would make a
            // second folder, another would use the existing one under a
            // name that is not the note's path.
            if may_create && let Err(error) = similar_name(&current, part, true) {
                remove(&mut created);
                return Err(error);
            }
            let fresh = may_create && place.fresh == Some(index);
            let next = match open_dir(&current, part) {
                Ok(_) if fresh => {
                    remove(&mut created);
                    return Err(folder_exists(part));
                }
                Ok(fd) => fd,
                Err(Errno::NOENT) if may_create => {
                    // A folder that another program made in the meantime is
                    // used, but never removed after a failure.
                    let made = match rustix::fs::mkdirat(
                        &current,
                        *part,
                        Mode::RWXU | Mode::RWXG | Mode::RWXO,
                    ) {
                        Ok(()) => true,
                        Err(Errno::EXIST) if fresh => {
                            remove(&mut created);
                            return Err(folder_exists(part));
                        }
                        Err(Errno::EXIST) => false,
                        Err(errno) => {
                            remove(&mut created);
                            return Err(errno.into());
                        }
                    };
                    match (open_dir(&current, part), rustix::io::dup(&current)) {
                        (Ok(fd), Ok(parent)) => {
                            if made {
                                created.push((parent, (*part).to_owned()));
                            }
                            fd
                        }
                        (Ok(_), Err(errno)) => {
                            if made {
                                let _ = rustix::fs::unlinkat(&current, *part, AtFlags::REMOVEDIR);
                            }
                            remove(&mut created);
                            return Err(errno.into());
                        }
                        (Err(errno), _) => {
                            remove(&mut created);
                            return Err(dir_error(&current, part, errno));
                        }
                    }
                }
                Err(errno) => {
                    remove(&mut created);
                    return Err(dir_error(&current, part, errno));
                }
            };
            current = next;
            rel = join(&rel, part);
        }
        Ok(Folders {
            dir: current,
            created,
            rel,
        })
    }

    pub(crate) fn remove_created(&mut self) {
        remove(&mut self.created);
    }

    /// Makes the new folders themselves durable, as syncing the note's
    /// folder does for the note. Best effort, as there.
    pub(crate) fn sync_created(&self) {
        for (parent, _) in &self.created {
            let _ = rustix::fs::fsync(parent);
        }
    }
}

/// A folder that a write must make itself is there already, even if
/// nothing in it was read.
fn folder_exists(name: &str) -> WriteError {
    WriteError::Conflict(Conflict {
        kind: ConflictKind::Exists,
        current: None,
        other_name: Some(name.to_owned()),
        other_is_folder: true,
        kept: None,
        written: false,
    })
}

/// Removes folders that a failed write made, newest first. A folder that is
/// no longer empty stays.
fn remove(created: &mut Vec<(OwnedFd, String)>) {
    while let Some((parent, name)) = created.pop() {
        let _ = rustix::fs::unlinkat(&parent, name.as_str(), AtFlags::REMOVEDIR);
    }
}

fn open_dir(parent: &OwnedFd, name: &str) -> Result<OwnedFd, Errno> {
    rustix::fs::openat(
        parent,
        name,
        OFlags::RDONLY | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC,
        Mode::empty(),
    )
}

/// Why a folder on a note's path could not be opened. Some systems say
/// "not a folder" for a link opened without following it, so a link is
/// told apart by looking at the entry itself.
fn dir_error(parent: &OwnedFd, name: &str, errno: Errno) -> WriteError {
    match errno {
        Errno::LOOP => WriteError::Unsafe(Unsafe::Link),
        Errno::NOTDIR => match rustix::fs::statat(parent, name, AtFlags::SYMLINK_NOFOLLOW) {
            Ok(stat) if FileType::from_raw_mode(stat.st_mode) == FileType::Symlink => {
                WriteError::Unsafe(Unsafe::Link)
            }
            _ => WriteError::Unsafe(Unsafe::NotAFolder),
        },
        // The note's folder, or its space, was removed since it was read.
        Errno::NOENT => WriteError::Conflict(Conflict::new(ConflictKind::Removed, None)),
        other => other.into(),
    }
}

/// The file at a note's path.
enum Current {
    Missing,
    File {
        /// The bytes, or `None` if the file is larger than the limit.
        bytes: Option<Vec<u8>>,
        mode: Mode,
        gid: u32,
        /// The immutable or append-only flag is set (macOS); Linux reports
        /// it through the access check instead.
        locked: bool,
    },
}

impl Current {
    fn version(&self) -> Option<Version> {
        match self {
            Current::File {
                bytes: Some(bytes), ..
            } => Some(Version::of(bytes)),
            _ => None,
        }
    }
}

/// Reads the file `name` in `dir` as reading a workspace does: never through
/// a link, only a regular file with one link, at most `limit` bytes.
fn read_current(dir: &OwnedFd, name: &str, limit: u64) -> Result<Current, WriteError> {
    let fd = match rustix::fs::openat(
        dir,
        name,
        OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC,
        Mode::empty(),
    ) {
        Ok(fd) => fd,
        Err(Errno::NOENT) => return Ok(Current::Missing),
        Err(Errno::LOOP) => return Err(WriteError::Unsafe(Unsafe::Link)),
        // A socket or device can refuse to be opened at all: say what it is.
        Err(errno) => {
            return Err(
                match rustix::fs::statat(dir, name, AtFlags::SYMLINK_NOFOLLOW)
                    .map(|stat| FileType::from_raw_mode(stat.st_mode))
                {
                    Ok(FileType::Symlink) => WriteError::Unsafe(Unsafe::Link),
                    Ok(FileType::RegularFile) | Err(_) => errno.into(),
                    Ok(_) => WriteError::Unsafe(Unsafe::SpecialFile),
                },
            );
        }
    };
    let stat = rustix::fs::fstat(&fd)?;
    match FileType::from_raw_mode(stat.st_mode) {
        FileType::RegularFile => {}
        FileType::Symlink => return Err(WriteError::Unsafe(Unsafe::Link)),
        _ => return Err(WriteError::Unsafe(Unsafe::SpecialFile)),
    }
    if stat.st_nlink > 1 {
        return Err(WriteError::Unsafe(Unsafe::HardLink));
    }
    let mode = Mode::from_raw_mode(stat.st_mode) & (Mode::RWXU | Mode::RWXG | Mode::RWXO);
    let gid = stat.st_gid;
    #[cfg(target_vendor = "apple")]
    let locked = {
        // UF_IMMUTABLE, UF_APPEND, SF_IMMUTABLE and SF_APPEND.
        const LOCKS: u32 = 0x2 | 0x4 | 0x0002_0000 | 0x0004_0000;
        stat.st_flags & LOCKS != 0
    };
    #[cfg(not(target_vendor = "apple"))]
    let locked = false;
    let mut bytes = Vec::new();
    File::from(fd)
        .take(limit.saturating_add(1))
        .read_to_end(&mut bytes)?;
    let bytes = (bytes.len() as u64 <= limit).then_some(bytes);
    Ok(Current::File {
        bytes,
        mode,
        gid,
        locked,
    })
}

/// Refuses to replace or delete a note that is read-only or locked. A rename
/// needs only the folder's write permission, so without this a note made
/// read-only would be replaced silently. The file owner's write bit is checked
/// first, so it counts also for a user who could write anyway, such as
/// root.
fn may_replace(dir: &OwnedFd, name: &str, mode: Mode, locked: bool) -> Result<(), WriteError> {
    if locked {
        return Err(WriteError::Unsafe(Unsafe::Locked));
    }
    if !mode.contains(Mode::WUSR) {
        return Err(WriteError::Unsafe(Unsafe::ReadOnlyFile));
    }
    match rustix::fs::accessat(dir, name, rustix::fs::Access::WRITE_OK, AtFlags::EACCESS) {
        Err(Errno::ACCESS | Errno::ROFS) => Err(WriteError::Unsafe(Unsafe::ReadOnlyFile)),
        // Linux says "not permitted" for an immutable file.
        Err(Errno::PERM) => Err(WriteError::Unsafe(Unsafe::Locked)),
        // Any other answer does not say that the file is protected; the
        // write itself reports a real failure.
        _ => Ok(()),
    }
}

/// A private temporary file in the note's folder. It is removed when it is
/// dropped, unless it was put in place or kept.
struct Temp<'a> {
    dir: &'a OwnedFd,
    name: String,
    armed: bool,
}

static COUNTER: AtomicU64 = AtomicU64::new(0);

impl<'a> Temp<'a> {
    fn create(dir: &'a OwnedFd, mode: Mode) -> Result<(Temp<'a>, File), WriteError> {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| d.subsec_nanos());
        for _ in 0..16 {
            let n = COUNTER.fetch_add(1, Ordering::Relaxed);
            let name = format!(".leyline-{}-{nanos:08x}-{n}.tmp", std::process::id());
            match rustix::fs::openat(
                dir,
                name.as_str(),
                OFlags::RDWR | OFlags::CREATE | OFlags::EXCL | OFlags::NOFOLLOW | OFlags::CLOEXEC,
                mode,
            ) {
                Ok(fd) => {
                    return Ok((
                        Temp {
                            dir,
                            name,
                            armed: true,
                        },
                        File::from(fd),
                    ));
                }
                Err(Errno::EXIST) => {}
                Err(errno) => return Err(errno.into()),
            }
        }
        Err(WriteError::Io(io::Error::new(
            io::ErrorKind::AlreadyExists,
            "no free name for a temporary file",
        )))
    }

    /// The file is now in place, or gone: nothing to remove.
    fn disarm(&mut self) {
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

/// Flushes a file's data and metadata to the disk. On macOS `fsync` only
/// reaches the drive's cache, so `F_FULLFSYNC` is used where the file system
/// supports it.
fn sync(fd: &File) -> Result<(), WriteError> {
    #[cfg(target_vendor = "apple")]
    if rustix::fs::fcntl_fullfsync(fd).is_ok() {
        return Ok(());
    }
    rustix::fs::fsync(fd).map_err(WriteError::from)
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

/// Errors that mean the file system cannot do an atomic exchange or a rename
/// that refuses to replace.
fn unsupported(errno: Errno) -> bool {
    matches!(errno, Errno::INVAL | Errno::NOTSUP | Errno::NOSYS) || errno == Errno::OPNOTSUPP
}

/// The new text of a file.
pub(crate) enum NewText<'a> {
    /// This text.
    Text(&'a str),
    /// Made from the text on disk, once it was checked to be the version
    /// the change was based on: without its byte order mark, and with LF
    /// breaks if all of them were CR LF. The byte order mark and CR LF
    /// breaks are put back as for any text. Only for a file that is there.
    Edit(&'a mut dyn FnMut(&str) -> Result<String, WriteError>),
    /// Exactly these bytes, which already have the form they should have:
    /// bytes that the core wrote or read before, put back by Undo.
    Exact(&'a [u8]),
}

pub(crate) fn write_in(
    folders: &Folders,
    name: &str,
    base: Base,
    new: &mut NewText<'_>,
    limits: &Limits,
    in_git: bool,
    hook: &mut dyn FnMut(Step),
) -> Result<Version, WriteError> {
    let dir = &folders.dir;
    // What is on disk now, against what the change was based on.
    let current = read_current(dir, name, limits.max_file_size)?;
    let mut edited = None;
    let (old, mode, gid) = match (base, &current) {
        (Base::New, Current::Missing) => {
            similar_name(dir, name, false)?;
            (None, None, None)
        }
        (Base::New, Current::File { .. }) => {
            return Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Exists,
                current.version(),
            )));
        }
        (Base::Read(_), Current::Missing) => {
            return Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Removed,
                None,
            )));
        }
        (
            Base::Read(base),
            Current::File {
                bytes,
                mode,
                gid,
                locked,
            },
        ) => {
            let Some(bytes) = bytes.as_ref().filter(|b| Version::of(b) == base) else {
                return Err(WriteError::Conflict(Conflict::new(
                    ConflictKind::Changed,
                    current.version(),
                )));
            };
            if std::str::from_utf8(bytes).is_err() {
                return Err(WriteError::NotText);
            }
            markers_on_disk(bytes, in_git)?;
            may_replace(dir, name, *mode, *locked)?;
            edited = edit_current(bytes, new, in_git)?;
            (Some(bytes.as_slice()), Some(*mode), Some(*gid))
        }
    };
    let bytes = match (new, &edited) {
        (_, Some(text)) => keep_form(old, text, limits)?,
        (NewText::Text(text), None) => keep_form(old, text, limits)?,
        (NewText::Exact(bytes), None) => {
            if bytes.len() as u64 > limits.max_file_size {
                return Err(WriteError::TooLarge {
                    limit: limits.max_file_size,
                });
            }
            if in_git && let Some(line) = conflict_markers(&String::from_utf8_lossy(bytes)) {
                return Err(WriteError::ConflictMarkers {
                    line,
                    on_disk: false,
                });
            }
            bytes.to_vec()
        }
        (NewText::Edit(_), None) => return Err(io::Error::other("no file to edit").into()),
    };
    let written = Version::of(&bytes);

    // A new note gets the usual permissions for new files (0666 less the
    // umask). A replaced note keeps its permission bits and, where the
    // system allows it, its group.
    let (mut temp, mut file) = Temp::create(
        dir,
        if mode.is_some() {
            Mode::RUSR | Mode::WUSR
        } else {
            Mode::from_raw_mode(0o666)
        },
    )?;
    if let Some(mode) = mode {
        rustix::fs::fchmod(&file, mode)?;
    }
    if let Some(gid) = gid {
        let own = rustix::fs::fstat(&file)?.st_gid;
        if own != gid {
            // Only groups that this user belongs to are allowed; otherwise the new file
            // keeps the folder's group, which the README documents.
            let _ = rustix::fs::fchown(&file, None, Some(rustix::fs::Gid::from_raw(gid)));
        }
    }
    file.write_all(&bytes)?;
    sync(&file)?;
    drop(file);
    hook(Step::Commit);

    match base {
        Base::New => commit_new(dir, &mut temp, name, limits.max_file_size)?,
        Base::Read(base) => {
            commit_replace(folders, &mut temp, name, [base, written], limits, hook)?;
        }
    }
    // The change is in place. Syncing the folder makes the rename itself
    // durable. Some file systems cannot sync a folder; the note is written
    // either way, so this is not an error.
    let _ = rustix::fs::fsync(dir);
    Ok(written)
}

/// The text that an edit makes from the file on disk, which was checked to
/// be the version the change was based on and UTF-8. `None` for a given
/// text.
fn edit_current(
    bytes: &[u8],
    new: &mut NewText<'_>,
    in_git: bool,
) -> Result<Option<String>, WriteError> {
    let NewText::Edit(edit) = new else {
        return Ok(None);
    };
    let made = edit(&editable_text(bytes))?;
    if in_git && let Some(line) = conflict_markers(&made) {
        return Err(WriteError::ConflictMarkers {
            line,
            on_disk: false,
        });
    }
    Ok(Some(made))
}

/// Refuses a new name if the folder has one that differs only in case or
/// Unicode form, which some systems and copies would treat as the same file.
fn similar_name(dir: &OwnedFd, name: &str, folder: bool) -> Result<(), WriteError> {
    let key = collision_key(name);
    let listing = rustix::fs::Dir::read_from(dir)?;
    for entry in listing {
        let entry = entry?;
        let Ok(other) = std::str::from_utf8(entry.file_name().to_bytes()) else {
            continue;
        };
        if other != name && other != "." && other != ".." && collision_key(other) == key {
            return Err(WriteError::Conflict(Conflict {
                kind: ConflictKind::SimilarName,
                current: None,
                other_name: Some(other.to_owned()),
                other_is_folder: folder,
                kept: None,
                written: false,
            }));
        }
    }
    Ok(())
}

/// Puts a new note in place with a rename that refuses to replace a file,
/// so a file that appeared since the check is never overwritten. Where the
/// file system cannot do that, the path is checked again just before a
/// plain rename.
fn commit_new(
    dir: &OwnedFd,
    temp: &mut Temp<'_>,
    name: &str,
    limit: u64,
) -> Result<(), WriteError> {
    match rename_with(dir, temp.name.as_str(), name, RenameFlags::NOREPLACE) {
        Ok(()) => {
            temp.disarm();
            Ok(())
        }
        Err(Errno::EXIST) => Err(exists_now(dir, name, limit)),
        Err(errno) if unsupported(errno) => {
            match rustix::fs::statat(dir, name, AtFlags::SYMLINK_NOFOLLOW) {
                Err(Errno::NOENT) => {}
                Ok(_) => return Err(exists_now(dir, name, limit)),
                Err(errno) => return Err(errno.into()),
            }
            rustix::fs::renameat(dir, temp.name.as_str(), dir, name)?;
            temp.disarm();
            Ok(())
        }
        Err(errno) => Err(errno.into()),
    }
}

fn exists_now(dir: &OwnedFd, name: &str, limit: u64) -> WriteError {
    match read_current(dir, name, limit) {
        Err(error @ WriteError::Unsafe(_)) => error,
        Ok(current) => WriteError::Conflict(Conflict::new(ConflictKind::Exists, current.version())),
        Err(_) => WriteError::Conflict(Conflict::new(ConflictKind::Exists, None)),
    }
}

/// Puts a changed note in place. Where the file system supports it, the new
/// file and the old one are exchanged in one step, and the file that was
/// replaced is checked: if it is not the version the change was based on,
/// another program changed it in the meantime, so the two are exchanged back
/// and the write is a conflict. Elsewhere, the file is checked again just
/// before a plain rename; a change in that short time is not detected.
fn commit_replace(
    folders: &Folders,
    temp: &mut Temp<'_>,
    name: &str,
    [base, written]: [Version; 2],
    limits: &Limits,
    hook: &mut dyn FnMut(Step),
) -> Result<(), WriteError> {
    let dir = &folders.dir;
    match rename_with(dir, temp.name.as_str(), name, RenameFlags::EXCHANGE) {
        Ok(()) => {}
        Err(Errno::NOENT) => {
            return Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Removed,
                None,
            )));
        }
        Err(errno) if unsupported(errno) => {
            let current = read_current(dir, name, limits.max_file_size)?;
            if current.version() != Some(base) {
                let kind = if matches!(current, Current::Missing) {
                    ConflictKind::Removed
                } else {
                    ConflictKind::Changed
                };
                return Err(WriteError::Conflict(Conflict::new(kind, current.version())));
            }
            rustix::fs::renameat(dir, temp.name.as_str(), dir, name)?;
            temp.disarm();
            return Ok(());
        }
        Err(errno) => return Err(errno.into()),
    }
    // The temporary name now holds the file that was replaced.
    let replaced = read_current(dir, &temp.name, limits.max_file_size);
    if matches!(&replaced, Ok(current) if current.version() == Some(base)) {
        // Exactly the version the change was based on: dropping `temp`
        // removes it.
        return Ok(());
    }
    let theirs = replaced.as_ref().ok().and_then(Current::version);
    let mut conflict = Conflict::new(ConflictKind::Changed, theirs);
    hook(Step::ExchangeBack);
    // Another program changed the note between the check and the exchange.
    // Exchange back, so that its version is in place again.
    if rename_with(dir, temp.name.as_str(), name, RenameFlags::EXCHANGE).is_err() {
        // The new text stays in place, and the other version could not be
        // put back: keep it under the temporary name, and say where, and
        // that the new text is what is at the path now.
        temp.disarm();
        conflict.kept = Some(join(&folders.rel, &temp.name));
        conflict.written = true;
        conflict.current = Some(written);
        return Err(WriteError::Conflict(conflict));
    }
    // The temporary name should hold the new text again. If a third change
    // came in the meantime, it holds that one: keep it rather than delete it.
    match read_current(dir, &temp.name, limits.max_file_size) {
        Ok(back) if back.version() == Some(written) => {
            // A link or special file that was swapped in is back in place,
            // and was never written through: refuse as a first check would.
            if let Err(error @ WriteError::Unsafe(_)) = replaced {
                return Err(error);
            }
        }
        Ok(Current::Missing) => temp.disarm(),
        _ => {
            temp.disarm();
            conflict.kept = Some(join(&folders.rel, &temp.name));
        }
    }
    Err(WriteError::Conflict(conflict))
}

fn delete_in(
    folders: &Folders,
    name: &str,
    base: Version,
    limits: &Limits,
    in_git: bool,
    hook: &mut dyn FnMut(Step),
) -> Result<(), WriteError> {
    let dir = &folders.dir;
    let current = read_current(dir, name, limits.max_file_size)?;
    if let Current::File {
        bytes: Some(bytes), ..
    } = &current
        && current.version() == Some(base)
    {
        markers_on_disk(bytes, in_git)?;
    }
    match &current {
        Current::Missing => {
            return Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Removed,
                None,
            )));
        }
        Current::File { .. } if current.version() != Some(base) => {
            return Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Changed,
                current.version(),
            )));
        }
        Current::File { mode, locked, .. } => may_replace(dir, name, *mode, *locked)?,
    }
    // Move the note out of its place in one step, then check what was
    // moved: only the version that was read is removed.
    let (mut temp, file) = Temp::create(dir, Mode::RUSR | Mode::WUSR)?;
    drop(file);
    hook(Step::Move);
    match rustix::fs::renameat(dir, name, dir, temp.name.as_str()) {
        Ok(()) => {}
        Err(Errno::NOENT) => {
            return Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Removed,
                None,
            )));
        }
        Err(errno) => return Err(errno.into()),
    }
    hook(Step::Remove);
    let moved = read_current(dir, &temp.name, limits.max_file_size);
    if matches!(&moved, Ok(c) if c.version() == Some(base)) {
        // The drop of `temp` removes it.
        let _ = rustix::fs::fsync(dir);
        return Ok(());
    }
    let theirs = moved.as_ref().ok().and_then(Current::version);
    // Another program changed it: put it back, unless something new is at
    // the path, and never delete it.
    temp.disarm();
    let mut conflict = Conflict::new(ConflictKind::Changed, theirs);
    let put_back = match rename_with(dir, temp.name.as_str(), name, RenameFlags::NOREPLACE) {
        Ok(()) => true,
        Err(errno) if unsupported(errno) => {
            matches!(
                rustix::fs::statat(dir, name, AtFlags::SYMLINK_NOFOLLOW),
                Err(Errno::NOENT)
            ) && rustix::fs::renameat(dir, temp.name.as_str(), dir, name).is_ok()
        }
        Err(_) => false,
    };
    if !put_back {
        conflict.kept = Some(join(&folders.rel, &temp.name));
    }
    Err(WriteError::Conflict(conflict))
}

mod change;
mod delete;
mod moving;
mod new_workspace;
mod object;
mod procedure;
mod trash;
pub use change::{SaveAction, SavedChange};
pub use delete::{
    ClearedField, ClearedReference, DeleteTarget, DeletionCheck, DeletionItem, DeletionPlan,
    RemovedBecause, RemovedFile,
};
#[cfg(feature = "git")]
pub(crate) use new_workspace::check as check_workspace_text;
pub use new_workspace::{
    CreatedWorkspace, NewWorkspaceFolder, create_file_workspace, create_workspace,
};
pub use object::{
    AccessForm, LocationForm, NotAnObject, ObjectChange, ObjectForm, ResourceForm, SavedObject,
    SpaceForm, SuspectedField,
};
pub use procedure::{
    PROCEDURE_SECTIONS, ProcedureChange, ProcedureForm, SavedProcedure, new_procedure_text,
};
pub use trash::TrashCheck;
#[cfg(feature = "git")]
pub(crate) use trash::open_path;

#[cfg(test)]
mod tests;
