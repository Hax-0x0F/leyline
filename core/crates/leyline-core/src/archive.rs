//! Reading a `.leyline` file: a ZIP archive with the same layout as a
//! workspace folder (ADR 0015).
//!
//! The archive is untrusted. [`ArchiveSource::from_bytes`] checks all of it
//! before any of its content can be used, and refuses it as a whole if any
//! check fails. It never extracts anything to disk: each entry is inflated
//! in memory, one at a time, once to check it and again when the walk reads
//! it.
//!
//! Only a strict subset of ZIP is accepted, so that every reader sees the
//! same files:
//!
//! - one end record, at the end of the file; no data before the first entry, between entries, or after the end;
//! - a central directory that agrees with every local header, and entries that do not overlap;
//! - stored and deflate entries only; no encryption, no archives split across files;
//! - only regular files and folders, with safe UTF-8 names that are unique even when case and Unicode form are ignored;
//! - sizes, entry count, path length and compression ratio within [`Limits`]. Sizes in the archive are never trusted: each entry is inflated into a buffer one byte larger than its recorded size, which is itself within the limit, and its real size and CRC-32 must match.
//!
//! ZIP64 is read, because a large workspace can have more than 65 535 files.

use std::collections::BTreeMap;
use std::collections::btree_map::Entry as MapEntry;
use std::fs::File;
use std::io::{self, Read};
use std::path::Path;

use miniz_oxide::inflate::TINFLStatus;
use miniz_oxide::inflate::core::{DecompressorOxide, decompress, inflate_flags};
use rustix::fs::{Mode, OFlags};

use crate::diagnostic::{Code, Diagnostic};
use crate::limits::{Limits, RATIO_FROM_SIZE};
use crate::source::{Entry, EntryKind, ReadError, Source, SourceKind};

const LOCAL_SIG: u32 = 0x0403_4b50;
const CENTRAL_SIG: u32 = 0x0201_4b50;
const END_SIG: u32 = 0x0605_4b50;
const ZIP64_END_SIG: u32 = 0x0606_4b50;
const ZIP64_LOCATOR_SIG: u32 = 0x0706_4b50;
const DESCRIPTOR_SIG: u32 = 0x0807_4b50;

const LOCAL_LEN: usize = 30;
const CENTRAL_LEN: usize = 46;
const END_LEN: usize = 22;
const LOCATOR_LEN: usize = 20;
const ZIP64_END_LEN: usize = 56;
/// The size field of a ZIP64 end record without extensible data.
const ZIP64_END_SIZE: u64 = 44;
const MAX_COMMENT: usize = 0xFFFF;

const ZIP64_EXTRA: u16 = 0x0001;
const STRONG_ENCRYPTION_EXTRA: u16 = 0x0017;
const AES_EXTRA: u16 = 0x9901;
const UNICODE_PATH_EXTRA: u16 = 0x7075;
/// The `ASi` Unix field: a mode and a link target.
const UNIX_EXTRA: u16 = 0x756e;
/// PKWARE Unix: a link or hard link target.
const PKWARE_UNIX_EXTRA: u16 = 0x000d;

const FLAG_ENCRYPTED: u16 = 1;
const FLAG_DESCRIPTOR: u16 = 1 << 3;
const FLAG_STRONG_ENCRYPTION: u16 = 1 << 6;
const FLAG_UTF8: u16 = 1 << 11;
const FLAG_MASKED_HEADER: u16 = 1 << 13;
/// Bits 1 and 2 only describe how hard a deflate writer tried.
const FLAGS_KNOWN: u16 = 0b110 | FLAG_DESCRIPTOR | FLAG_UTF8;

const METHOD_STORED: u16 = 0;
const METHOD_DEFLATE: u16 = 8;
const METHOD_AES: u16 = 99;

const MODE_TYPE: u32 = 0o170_000;
const MODE_FILE: u32 = 0o100_000;
const MODE_FOLDER: u32 = 0o040_000;
const MODE_LINK: u32 = 0o120_000;
const DOS_FOLDER: u32 = 0x10;
const DOS_REPARSE_POINT: u32 = 0x400;

/// Why an archive could not be used.
#[derive(Debug)]
pub enum ArchiveError {
    /// The file could not be opened or read.
    Io(io::Error),
    /// The archive was refused as a whole. Nothing in it was used. The
    /// diagnostic has one of the `archive-*` codes
    /// ([`Code::refuses_archive`]), and names the entry when the problem is
    /// in one.
    Refused(Box<Diagnostic>),
}

impl std::fmt::Display for ArchiveError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ArchiveError::Io(error) => error.fmt(f),
            ArchiveError::Refused(diagnostic) => f.write_str(&diagnostic.message),
        }
    }
}

impl std::error::Error for ArchiveError {}

/// A `.leyline` file, checked and held in memory.
///
/// It reads the file once, so later changes to the file on disk do not
/// change what is read. It lists folders and inflates one entry at a time.
pub struct ArchiveSource {
    bytes: Vec<u8>,
    tree: Node,
}

impl std::fmt::Debug for ArchiveSource {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ArchiveSource")
            .field("bytes", &self.bytes.len())
            .field("names", &(self.tree.count() - 1))
            .finish()
    }
}

/// Where a checked file entry is in the archive.
#[derive(Clone, Copy, Debug)]
struct Stored {
    data: usize,
    compressed: usize,
    size: u64,
    crc: u32,
    deflate: bool,
}

impl ArchiveSource {
    /// Reads the `.leyline` file at `path` and checks all of it. A link
    /// given as the path itself is followed, because the user chose it. It
    /// must be a regular file.
    ///
    /// # Errors
    ///
    /// [`ArchiveError::Io`] if the file cannot be read or is not a regular
    /// file, and [`ArchiveError::Refused`] if it is larger than
    /// [`Limits::max_archive_size`] or fails a check.
    pub fn open(path: &Path, limits: &Limits) -> Result<ArchiveSource, ArchiveError> {
        // O_NONBLOCK, so that opening a pipe does not wait for a writer.
        let fd = rustix::fs::open(
            path,
            OFlags::RDONLY | OFlags::NONBLOCK | OFlags::CLOEXEC,
            Mode::empty(),
        )
        .map_err(|e| ArchiveError::Io(e.into()))?;
        let file = File::from(fd);
        let metadata = file.metadata().map_err(ArchiveError::Io)?;
        if !metadata.is_file() {
            return Err(ArchiveError::Io(io::Error::new(
                io::ErrorKind::InvalidInput,
                "not a regular file",
            )));
        }
        if metadata.len() > limits.max_archive_size {
            return Err(too_large(limits));
        }
        let mut bytes = Vec::new();
        file.take(limits.max_archive_size.saturating_add(1))
            .read_to_end(&mut bytes)
            .map_err(ArchiveError::Io)?;
        ArchiveSource::from_bytes(bytes, limits)
    }

    /// Checks an archive that is already in memory, for example one that a
    /// sandboxed app read through a file picker.
    ///
    /// # Errors
    ///
    /// [`ArchiveError::Refused`], with the first problem found, if any check
    /// fails. Then nothing in the archive may be used.
    pub fn from_bytes(bytes: Vec<u8>, limits: &Limits) -> Result<ArchiveSource, ArchiveError> {
        if bytes.len() as u64 > limits.max_archive_size {
            return Err(too_large(limits));
        }
        if age_encrypted(&bytes) {
            return Err(ArchiveError::Refused(refuse(
                Code::ArchiveAgeEncrypted,
                None,
                "This file uses encryption that this version of Leyline cannot read.",
            )));
        }
        let tree = check(&bytes, limits).map_err(ArchiveError::Refused)?;
        Ok(ArchiveSource { bytes, tree })
    }

    /// Every file in the archive, each path spelled as in it, in the order
    /// of the folder tree. Folders are not listed.
    #[must_use]
    pub fn file_paths(&self) -> Vec<String> {
        let mut paths = Vec::new();
        // Iterative, so that a deep tree cannot overflow the stack.
        let mut stack = vec![(String::new(), &self.tree)];
        while let Some((path, node)) = stack.pop() {
            for child in node.children.values().rev() {
                let child_path = if path.is_empty() {
                    child.spelling.clone()
                } else {
                    format!("{path}/{}", child.spelling)
                };
                match child.shape {
                    Shape::File => paths.push(child_path),
                    Shape::Folder => stack.push((child_path, child)),
                }
            }
        }
        paths.sort_unstable();
        paths
    }

    /// The bytes of the archive, exactly as they were checked.
    #[must_use]
    pub fn bytes(&self) -> &[u8] {
        &self.bytes
    }
}

/// Whether the bytes start as an age file does: the binary header's first
/// line or the armored form's first line (age v1 specification, "Header"
/// and "ASCII armor"; ADR 0024). Any version counts, as ADR 0024 asks the
/// app to say that this version cannot read it.
fn age_encrypted(bytes: &[u8]) -> bool {
    bytes.starts_with(b"age-encryption.org/")
        || bytes.starts_with(b"-----BEGIN AGE ENCRYPTED FILE-----")
}

pub(crate) fn too_large(limits: &Limits) -> ArchiveError {
    ArchiveError::Refused(refuse(
        Code::ArchiveTooLarge,
        None,
        format!(
            "The file is larger than {} MiB, so it was not opened.",
            limits.max_archive_size / (1024 * 1024)
        ),
    ))
}

impl Source for ArchiveSource {
    fn list(&self, folder: &str) -> io::Result<Vec<Entry>> {
        let node = self
            .tree
            .find(folder)
            .filter(|n| n.shape == Shape::Folder)
            .ok_or_else(|| {
                io::Error::new(io::ErrorKind::NotFound, "no such folder in the archive")
            })?;
        Ok(node
            .children
            .values()
            .map(|child| Entry {
                name: child.spelling.clone(),
                kind: match child.shape {
                    Shape::File => EntryKind::File,
                    Shape::Folder => EntryKind::Folder,
                },
            })
            .collect())
    }

    fn read(&self, path: &str, limit: u64) -> Result<Vec<u8>, ReadError> {
        let stored = self
            .tree
            .find(path)
            .and_then(|n| n.stored.as_ref())
            .ok_or_else(|| {
                ReadError::Io(io::Error::new(
                    io::ErrorKind::NotFound,
                    "no such file in the archive",
                ))
            })?;
        if stored.size > limit {
            return Err(ReadError::TooLarge);
        }
        // The entry was checked when the archive was opened, and the bytes
        // have not changed since, so this fails only on a bug.
        inflate(&self.bytes, stored)
            .map_err(|d| ReadError::Io(io::Error::new(io::ErrorKind::InvalidData, d.message)))
    }

    fn kind(&self) -> SourceKind {
        SourceKind::Archive
    }
}

// ---------------------------------------------------------------------------
// Problems
// ---------------------------------------------------------------------------

fn hint(code: Code) -> &'static str {
    match code {
        Code::ArchiveTooLarge
        | Code::ArchiveTooManyEntries
        | Code::ArchiveFileTooLarge
        | Code::ArchiveUnpackedTooLarge => {
            "Check that this is a Leyline file. A workspace this large can be kept as a folder \
             or a git repository instead."
        }
        Code::ArchiveRatioTooHigh => {
            "Workspace files compress far less than this. The file may be a ZIP bomb; do not \
             open it with other tools either."
        }
        Code::ArchiveUnsafePath | Code::ArchiveLink | Code::ArchiveSpecialFile => {
            "A Leyline file holds only plain files with relative names. It may have been made \
             to write outside a folder when unpacked; do not unpack it with other tools."
        }
        Code::ArchiveNameNotUtf8 => {
            "Make the file again with a tool that writes UTF-8 names, or let Leyline convert \
             the folder."
        }
        Code::ArchiveDuplicateName => {
            "Each name must be unique, even when case and Unicode form are ignored. Rename \
             one of them in the folder it was made from, and make the file again."
        }
        Code::ArchiveEncrypted => {
            "Leyline files are not encrypted. Make the file again without a password."
        }
        Code::ArchiveAgeEncrypted => "Update Leyline, or open a copy that is not encrypted.",
        Code::ArchiveUnsupported => {
            "Make the file again with Leyline, or with a ZIP tool that uses only deflate or no \
             compression, in one file."
        }
        _ => {
            "The file is damaged, or it is not a Leyline file. Open a backup copy, or make the \
             file again from the workspace."
        }
    }
}

/// A refused archive. Boxed, because results carry it on every path.
type Refusal = Box<Diagnostic>;

fn refuse(code: Code, entry: Option<&str>, message: impl Into<String>) -> Refusal {
    let diagnostic = Diagnostic::new(code, message, hint(code));
    Box::new(match entry {
        Some(name) => diagnostic.in_file(name),
        None => diagnostic,
    })
}

fn damaged(entry: Option<&str>, message: impl Into<String>) -> Refusal {
    refuse(Code::ArchiveDamaged, entry, message)
}

fn truncated() -> Refusal {
    damaged(
        None,
        "The archive ends in the middle of a record. It may be truncated.",
    )
}

// ---------------------------------------------------------------------------
// Bytes
// ---------------------------------------------------------------------------

/// Reads little-endian numbers from a slice, never past its end.
fn take<const N: usize>(bytes: &[u8], at: usize) -> Option<[u8; N]> {
    bytes.get(at..at.checked_add(N)?)?.try_into().ok()
}

fn u16_at(bytes: &[u8], at: usize) -> Option<u16> {
    take(bytes, at).map(u16::from_le_bytes)
}

fn u32_at(bytes: &[u8], at: usize) -> Option<u32> {
    take(bytes, at).map(u32::from_le_bytes)
}

fn u64_at(bytes: &[u8], at: usize) -> Option<u64> {
    take(bytes, at).map(u64::from_le_bytes)
}

fn slice(bytes: &[u8], at: usize, len: usize) -> Option<&[u8]> {
    bytes.get(at..at.checked_add(len)?)
}

fn to_usize(n: u64) -> Option<usize> {
    usize::try_from(n).ok()
}

// ---------------------------------------------------------------------------
// The end of the archive
// ---------------------------------------------------------------------------

/// Where the central directory is, from the end record.
struct End {
    entries: u64,
    directory: usize,
    /// Where the central directory must stop: at the ZIP64 end record if
    /// there is one, else at the end record.
    stop: usize,
}

/// Finds the one end record that ends exactly at the end of the file.
fn find_end(bytes: &[u8]) -> Result<usize, Refusal> {
    if bytes.len() < END_LEN {
        return Err(damaged(None, "This is not a ZIP archive: it is too short."));
    }
    let last = bytes.len() - END_LEN;
    let first = last.saturating_sub(MAX_COMMENT);
    let mut found = None;
    let mut signatures = 0;
    for at in first..=last {
        if u32_at(bytes, at) != Some(END_SIG) {
            continue;
        }
        signatures += 1;
        let comment = u16_at(bytes, at + 20).map_or(0, usize::from);
        if at + END_LEN + comment == bytes.len() {
            if found.is_some() {
                return Err(damaged(
                    None,
                    "The archive has more than one possible end record, so readers could see \
                     different files.",
                ));
            }
            found = Some(at);
        }
    }
    match found {
        Some(at) if at + END_LEN < bytes.len() => Err(refuse(
            Code::ArchiveUnsupported,
            None,
            "The archive has a comment. A Leyline file has none, and a comment can hide a \
             second directory that other readers would use instead.",
        )),
        Some(at) => Ok(at),
        None if signatures > 0 => Err(damaged(None, "There is data after the end of the archive.")),
        None => Err(damaged(
            None,
            "This is not a ZIP archive: it has no end record.",
        )),
    }
}

fn read_end(bytes: &[u8], limits: &Limits) -> Result<End, Refusal> {
    let at = find_end(bytes)?;
    let field16 = |offset| u16_at(bytes, at + offset).ok_or_else(truncated);
    let field32 = |offset| u32_at(bytes, at + offset).ok_or_else(truncated);
    let disk = field16(4)?;
    let directory_disk = field16(6)?;
    let entries_here = field16(8)?;
    let entries = field16(10)?;
    let size = field32(12)?;
    let offset = field32(16)?;
    let zip64 = at >= LOCATOR_LEN && u32_at(bytes, at - LOCATOR_LEN) == Some(ZIP64_LOCATOR_SIG);
    let end = if zip64 {
        read_zip64_end(
            bytes,
            at - LOCATOR_LEN,
            [disk, directory_disk, entries_here, entries],
            size,
            offset,
        )?
    } else {
        if disk != 0 || directory_disk != 0 || entries_here != entries {
            return Err(refuse(
                Code::ArchiveUnsupported,
                None,
                "The archive is split across several files.",
            ));
        }
        if u64::from(offset) + u64::from(size) != at as u64 {
            return Err(damaged(
                None,
                "The central directory is not where the end record says, or there is data \
                 after it.",
            ));
        }
        End {
            entries: u64::from(entries),
            directory: to_usize(u64::from(offset)).ok_or_else(truncated)?,
            stop: at,
        }
    };
    if end.entries > limits.max_entries as u64 {
        return Err(refuse(
            Code::ArchiveTooManyEntries,
            None,
            format!(
                "The archive has more than {} entries, so it was not opened.",
                limits.max_entries
            ),
        ));
    }
    Ok(end)
}

fn read_zip64_end(
    bytes: &[u8],
    locator: usize,
    small: [u16; 4],
    small_size: u32,
    small_offset: u32,
) -> Result<End, Refusal> {
    let locator_disk = u32_at(bytes, locator + 4).ok_or_else(truncated)?;
    let record = u64_at(bytes, locator + 8).ok_or_else(truncated)?;
    let disks = u32_at(bytes, locator + 16).ok_or_else(truncated)?;
    if locator_disk != 0 || disks != 1 {
        return Err(refuse(
            Code::ArchiveUnsupported,
            None,
            "The archive is split across several files.",
        ));
    }
    let record = to_usize(record)
        .filter(|r| r.checked_add(ZIP64_END_LEN) == Some(locator))
        .ok_or_else(|| {
            damaged(
                None,
                "The ZIP64 end record is not where its locator says, or has data after it.",
            )
        })?;
    if u32_at(bytes, record) != Some(ZIP64_END_SIG) {
        return Err(damaged(None, "The ZIP64 end record has a wrong signature."));
    }
    let size = u64_at(bytes, record + 4).ok_or_else(truncated)?;
    let disk = u32_at(bytes, record + 16).ok_or_else(truncated)?;
    let directory_disk = u32_at(bytes, record + 20).ok_or_else(truncated)?;
    let entries_here = u64_at(bytes, record + 24).ok_or_else(truncated)?;
    let entries = u64_at(bytes, record + 32).ok_or_else(truncated)?;
    let directory_size = u64_at(bytes, record + 40).ok_or_else(truncated)?;
    let directory = u64_at(bytes, record + 48).ok_or_else(truncated)?;
    if size != ZIP64_END_SIZE {
        return Err(refuse(
            Code::ArchiveUnsupported,
            None,
            "The ZIP64 end record has extensible data, which Leyline does not read.",
        ));
    }
    if disk != 0 || directory_disk != 0 || entries_here != entries {
        return Err(refuse(
            Code::ArchiveUnsupported,
            None,
            "The archive is split across several files.",
        ));
    }
    // A value in the end record is either the ZIP64 marker or the same value.
    let agrees16 = |small: u16, big: u64| small == u16::MAX || u64::from(small) == big;
    let agrees32 = |small: u32, big: u64| small == u32::MAX || u64::from(small) == big;
    if !(small[0] == u16::MAX || small[0] == 0)
        || !(small[1] == u16::MAX || small[1] == 0)
        || !agrees16(small[2], entries_here)
        || !agrees16(small[3], entries)
        || !agrees32(small_size, directory_size)
        || !agrees32(small_offset, directory)
    {
        return Err(damaged(
            None,
            "The end record and the ZIP64 end record disagree.",
        ));
    }
    let directory = to_usize(directory).ok_or_else(truncated)?;
    if directory.checked_add(to_usize(directory_size).ok_or_else(truncated)?) != Some(record) {
        return Err(damaged(
            None,
            "The central directory is not where the end record says, or there is data after it.",
        ));
    }
    Ok(End {
        entries,
        directory,
        stop: record,
    })
}

// ---------------------------------------------------------------------------
// Central directory
// ---------------------------------------------------------------------------

/// One entry of the central directory, with ZIP64 values applied.
struct Central<'a> {
    name: &'a [u8],
    flags: u16,
    method: u16,
    crc: u32,
    compressed: u64,
    size: u64,
    local: u64,
    external: u32,
}

fn read_directory<'a>(bytes: &'a [u8], end: &End) -> Result<Vec<Central<'a>>, Refusal> {
    let directory_size = end.stop.checked_sub(end.directory).ok_or_else(|| {
        damaged(
            None,
            "The central directory is not where the end record says.",
        )
    })?;
    // Without ZIP64 the end record gives the size too; it must match.
    let directory = slice(bytes, end.directory, directory_size).ok_or_else(truncated)?;
    let capacity = to_usize(end.entries)
        .unwrap_or(0)
        .min(directory.len() / CENTRAL_LEN);
    let mut entries = Vec::with_capacity(capacity);
    let mut at = 0;
    for _ in 0..end.entries {
        if u32_at(directory, at) != Some(CENTRAL_SIG) {
            return Err(damaged(
                None,
                "The central directory has fewer entries than the end record says, or a \
                 damaged entry.",
            ));
        }
        let field16 = |offset| u16_at(directory, at + offset).ok_or_else(truncated);
        let field32 = |offset| u32_at(directory, at + offset).ok_or_else(truncated);
        let flags = field16(8)?;
        let method = field16(10)?;
        let crc = field32(16)?;
        let compressed = field32(20)?;
        let size = field32(24)?;
        let name_len = usize::from(field16(28)?);
        let extra_len = usize::from(field16(30)?);
        let comment_len = usize::from(field16(32)?);
        let disk = field16(34)?;
        let external = field32(38)?;
        let local = field32(42)?;
        let name = slice(directory, at + CENTRAL_LEN, name_len).ok_or_else(truncated)?;
        let extra =
            slice(directory, at + CENTRAL_LEN + name_len, extra_len).ok_or_else(truncated)?;
        let shown = String::from_utf8_lossy(name);
        let fields = extra_fields(extra, &shown)?;
        let zip64 = fields.get(&ZIP64_EXTRA).copied();
        let [size, compressed, local, disk] =
            apply_zip64(zip64, size, compressed, local, disk, &shown)?;
        if disk != 0 {
            return Err(refuse(
                Code::ArchiveUnsupported,
                Some(&shown),
                "The entry starts in another file of a split archive.",
            ));
        }
        entries.push(Central {
            name,
            flags,
            method,
            crc,
            compressed,
            size,
            local,
            external,
        });
        at += CENTRAL_LEN + name_len + extra_len + comment_len;
    }
    if at != directory.len() {
        return Err(damaged(
            None,
            "The central directory has more data than its entries, or entries that the end \
             record does not count.",
        ));
    }
    Ok(entries)
}

/// Splits extra fields into a map by id. Each id may appear once, and the
/// fields must fill the area exactly.
fn extra_fields<'a>(extra: &'a [u8], entry: &str) -> Result<BTreeMap<u16, &'a [u8]>, Refusal> {
    let mut fields = BTreeMap::new();
    let mut at = 0;
    while at < extra.len() {
        let (Some(id), Some(len)) = (u16_at(extra, at), u16_at(extra, at + 2)) else {
            return Err(damaged(
                Some(entry),
                "An extra field of the entry is cut short.",
            ));
        };
        let data = slice(extra, at + 4, usize::from(len))
            .ok_or_else(|| damaged(Some(entry), "An extra field of the entry is cut short."))?;
        if fields.insert(id, data).is_some() {
            return Err(damaged(
                Some(entry),
                "The entry has the same extra field twice.",
            ));
        }
        at += 4 + usize::from(len);
    }
    if fields.contains_key(&UNICODE_PATH_EXTRA) {
        return Err(refuse(
            Code::ArchiveUnsafePath,
            Some(entry),
            "The entry has a second name in an Info-ZIP Unicode path field, so readers could \
             see different names.",
        ));
    }
    if fields.contains_key(&UNIX_EXTRA) || fields.contains_key(&PKWARE_UNIX_EXTRA) {
        return Err(refuse(
            Code::ArchiveUnsupported,
            Some(entry),
            "The entry has a Unix extra field, which can give a file mode or a link target \
             that other readers would use.",
        ));
    }
    if fields.contains_key(&STRONG_ENCRYPTION_EXTRA) || fields.contains_key(&AES_EXTRA) {
        return Err(refuse(
            Code::ArchiveEncrypted,
            Some(entry),
            "The entry is encrypted.",
        ));
    }
    Ok(fields)
}

/// Takes the values that are marked as ZIP64 from the ZIP64 extra field,
/// which must hold exactly those values, in order.
fn apply_zip64(
    field: Option<&[u8]>,
    size: u32,
    compressed: u32,
    local: u32,
    disk: u16,
    entry: &str,
) -> Result<[u64; 4], Refusal> {
    let wrong = || {
        damaged(
            Some(entry),
            "The ZIP64 field of the entry does not match the values it should replace.",
        )
    };
    let needed = usize::from(size == u32::MAX) * 8
        + usize::from(compressed == u32::MAX) * 8
        + usize::from(local == u32::MAX) * 8
        + usize::from(disk == u16::MAX) * 4;
    let data = field.unwrap_or_default();
    if data.len() != needed {
        return Err(wrong());
    }
    let mut at = 0;
    let mut next = |small: u64, marker: bool, width: usize| -> Result<u64, Refusal> {
        if !marker {
            return Ok(small);
        }
        let value = if width == 8 {
            u64_at(data, at)
        } else {
            u32_at(data, at).map(u64::from)
        };
        at += width;
        value.ok_or_else(wrong)
    };
    Ok([
        next(u64::from(size), size == u32::MAX, 8)?,
        next(u64::from(compressed), compressed == u32::MAX, 8)?,
        next(u64::from(local), local == u32::MAX, 8)?,
        next(u64::from(disk), disk == u16::MAX, 4)?,
    ])
}

// ---------------------------------------------------------------------------
// Entries
// ---------------------------------------------------------------------------

/// What an entry is, from its name and attributes.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Shape {
    File,
    Folder,
}

/// Checks flags and method, and says whether the entry is deflated.
fn check_method(entry: &Central<'_>, name: &str) -> Result<bool, Refusal> {
    if entry.flags & (FLAG_ENCRYPTED | FLAG_STRONG_ENCRYPTION | FLAG_MASKED_HEADER) != 0
        || entry.method == METHOD_AES
    {
        return Err(refuse(
            Code::ArchiveEncrypted,
            Some(name),
            "The entry is encrypted.",
        ));
    }
    if entry.flags & !FLAGS_KNOWN != 0 {
        return Err(refuse(
            Code::ArchiveUnsupported,
            Some(name),
            format!(
                "The entry uses general purpose flags {:#06x}, which Leyline does not read.",
                entry.flags & !FLAGS_KNOWN
            ),
        ));
    }
    match entry.method {
        METHOD_STORED => Ok(false),
        METHOD_DEFLATE => Ok(true),
        method => Err(refuse(
            Code::ArchiveUnsupported,
            Some(name),
            format!(
                "The entry uses compression method {method}. Leyline reads only stored and \
                 deflate entries."
            ),
        )),
    }
}

/// Decodes the name. It must be UTF-8: marked as UTF-8, or plain ASCII,
/// which every ZIP name encoding shares.
fn decode_name(entry: &Central<'_>) -> Result<String, Refusal> {
    let shown = String::from_utf8_lossy(entry.name).into_owned();
    if entry.flags & FLAG_UTF8 == 0 && !entry.name.is_ascii() {
        return Err(refuse(
            Code::ArchiveNameNotUtf8,
            Some(&shown),
            "The entry name is not marked as UTF-8, so its encoding is unknown.",
        ));
    }
    String::from_utf8(entry.name.to_vec()).map_err(|_| {
        refuse(
            Code::ArchiveNameNotUtf8,
            Some(&shown),
            "The entry name is not valid UTF-8.",
        )
    })
}

/// Checks that a name is a safe relative path, and says whether it names a
/// folder (a trailing `/`). Returns the path without that `/`.
fn check_name(name: &str, limits: &Limits) -> Result<(String, bool), Refusal> {
    let unsafe_path = |message: &str| refuse(Code::ArchiveUnsafePath, Some(name), message);
    if name.len() > limits.max_path_length {
        return Err(refuse(
            Code::ArchivePathTooLong,
            Some(name),
            format!(
                "The entry name is longer than {} bytes.",
                limits.max_path_length
            ),
        ));
    }
    if name.is_empty() {
        return Err(unsafe_path("An entry has an empty name."));
    }
    if name.starts_with('/') {
        return Err(unsafe_path("The entry name is an absolute path."));
    }
    if name.contains('\\') {
        return Err(unsafe_path(
            "The entry name has a backslash, which some systems read as a folder separator.",
        ));
    }
    if name.chars().any(char::is_control) {
        return Err(unsafe_path("The entry name has a control character."));
    }
    let (path, folder) = match name.strip_suffix('/') {
        Some(path) => (path, true),
        None => (name, false),
    };
    for (index, part) in path.split('/').enumerate() {
        match part {
            "" => return Err(unsafe_path("The entry name has an empty part.")),
            "." | ".." => {
                return Err(unsafe_path(
                    "The entry name has a `.` or `..` part, which could lead outside the folder.",
                ));
            }
            _ if index == 0 && is_drive(part) => {
                return Err(unsafe_path(
                    "The entry name starts with a drive letter, as an absolute path.",
                ));
            }
            _ => {}
        }
    }
    Ok((path.to_owned(), folder))
}

fn is_drive(part: &str) -> bool {
    let bytes = part.as_bytes();
    bytes.len() == 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':'
}

/// Decides from the attributes whether the entry is a file or a folder, and
/// refuses links and special files.
fn check_shape(entry: &Central<'_>, name: &str, folder_name: bool) -> Result<Shape, Refusal> {
    let dos = entry.external & 0xFFFF;
    if dos & DOS_REPARSE_POINT != 0 {
        return Err(refuse(
            Code::ArchiveLink,
            Some(name),
            "The entry is a link (a reparse point).",
        ));
    }
    let mut folder_attribute = dos & DOS_FOLDER != 0;
    let mut file_attribute = false;
    // A Unix mode, whatever the host says: other readers use it from any
    // host. Zero means no mode, and then the name decides.
    match (entry.external >> 16) & MODE_TYPE {
        0 => {}
        MODE_FILE => file_attribute = true,
        MODE_FOLDER => folder_attribute = true,
        MODE_LINK => {
            return Err(refuse(
                Code::ArchiveLink,
                Some(name),
                "The entry is a symbolic link.",
            ));
        }
        _ => {
            return Err(refuse(
                Code::ArchiveSpecialFile,
                Some(name),
                "The entry is a device, pipe, socket or other special file.",
            ));
        }
    }
    match (folder_name, folder_attribute, file_attribute) {
        (_, true, true) => Err(damaged(
            Some(name),
            "The entry's attributes say it is both a file and a folder.",
        )),
        (true, _, true) => Err(damaged(
            Some(name),
            "The entry's attributes say it is a file, but its name ends with `/`.",
        )),
        (false, true, _) => Err(damaged(
            Some(name),
            "The entry's attributes say it is a folder, but its name does not end with `/`.",
        )),
        (true, _, false) => Ok(Shape::Folder),
        (false, false, _) => Ok(Shape::File),
    }
}

/// A name in the archive: a file, or a folder that is listed or implied by
/// a longer name. Children are keyed by [`collision_key`] of one part, so
/// adding a path costs time in proportion to its length, however deep it is.
struct Node {
    spelling: String,
    shape: Shape,
    explicit: bool,
    stored: Option<Stored>,
    children: BTreeMap<String, Node>,
}

impl Node {
    fn root() -> Node {
        Node {
            spelling: String::new(),
            shape: Shape::Folder,
            explicit: true,
            stored: None,
            children: BTreeMap::new(),
        }
    }

    /// Adds a checked path, and refuses a name that is already there, also
    /// in another case or Unicode form, or as a file and a folder.
    /// Folders implied by several names are one folder.
    fn add(&mut self, path: &str, shape: Shape) -> Result<(), Refusal> {
        let duplicate = |message: String| refuse(Code::ArchiveDuplicateName, Some(path), message);
        let mut node = self;
        let mut start = 0;
        let mut parts = path.split('/').peekable();
        while let Some(part) = parts.next() {
            let last = parts.peek().is_none();
            let here = if last { shape } else { Shape::Folder };
            let prefix = &path[..start + part.len()];
            node = match node.children.entry(crate::reader::collision_key(part)) {
                MapEntry::Vacant(slot) => slot.insert(Node {
                    spelling: part.to_owned(),
                    shape: here,
                    explicit: last,
                    stored: None,
                    children: BTreeMap::new(),
                }),
                MapEntry::Occupied(slot) => {
                    let existing = slot.into_mut();
                    if existing.spelling != part {
                        return Err(duplicate(format!(
                            "`{}{}` and `{prefix}` differ only in case or Unicode form. On \
                             systems that ignore case, only one of them can exist.",
                            &path[..start],
                            existing.spelling
                        )));
                    }
                    if existing.shape != here {
                        return Err(duplicate(format!(
                            "`{prefix}` is both a file and a folder."
                        )));
                    }
                    if last {
                        if shape == Shape::File || existing.explicit {
                            return Err(duplicate(format!(
                                "`{prefix}` is in the archive more than once."
                            )));
                        }
                        existing.explicit = true;
                    }
                    existing
                }
            };
            start += part.len() + 1;
        }
        Ok(())
    }

    /// The node at a path, spelled exactly as in the archive. `""` is the
    /// top level.
    fn find(&self, path: &str) -> Option<&Node> {
        let mut node = self;
        for part in path.split('/').filter(|p| !p.is_empty()) {
            node = node
                .children
                .get(&crate::reader::collision_key(part))
                .filter(|n| n.spelling == part)?;
        }
        Some(node)
    }

    fn find_mut(&mut self, path: &str) -> Option<&mut Node> {
        let mut node = self;
        for part in path.split('/').filter(|p| !p.is_empty()) {
            node = node
                .children
                .get_mut(&crate::reader::collision_key(part))
                .filter(|n| n.spelling == part)?;
        }
        Some(node)
    }

    fn count(&self) -> usize {
        // Iterative, so that a deep tree cannot overflow the stack.
        let mut count = 0;
        let mut stack = vec![self];
        while let Some(node) = stack.pop() {
            count += 1;
            stack.extend(node.children.values());
        }
        count
    }
}

impl Drop for Node {
    // Iterative, so that a deep tree cannot overflow the stack. A name is at
    // most 65 535 bytes, so a tree is at most about 32 000 folders deep.
    fn drop(&mut self) {
        let mut stack: Vec<Node> = std::mem::take(&mut self.children).into_values().collect();
        while let Some(mut node) = stack.pop() {
            stack.extend(std::mem::take(&mut node.children).into_values());
        }
    }
}

/// A checked entry, before its local header is read.
struct Checked<'a> {
    central: Central<'a>,
    path: String,
    shape: Shape,
    deflate: bool,
}

fn check_entry<'a>(
    central: Central<'a>,
    limits: &Limits,
    names: &mut Node,
    total: &mut u64,
) -> Result<Checked<'a>, Refusal> {
    let raw_name = decode_name(&central)?;
    let deflate = check_method(&central, &raw_name)?;
    let (path, folder_name) = check_name(&raw_name, limits)?;
    let shape = check_shape(&central, &raw_name, folder_name)?;
    if shape == Shape::Folder && central.size != 0 {
        return Err(damaged(Some(&raw_name), "A folder entry has content."));
    }
    if central.size > limits.max_file_size {
        return Err(refuse(
            Code::ArchiveFileTooLarge,
            Some(&raw_name),
            format!(
                "The entry unpacks to more than {} KiB.",
                limits.max_file_size / 1024
            ),
        ));
    }
    *total = total.saturating_add(central.size);
    if *total > limits.max_total_size {
        return Err(refuse(
            Code::ArchiveUnpackedTooLarge,
            Some(&raw_name),
            format!(
                "The entries unpack to more than {} MiB.",
                limits.max_total_size / (1024 * 1024)
            ),
        ));
    }
    if !deflate && central.compressed != central.size {
        return Err(damaged(
            Some(&raw_name),
            "A stored entry has different compressed and unpacked sizes.",
        ));
    }
    if central.size > RATIO_FROM_SIZE
        && central.size
            > central
                .compressed
                .saturating_mul(limits.max_compression_ratio)
    {
        return Err(refuse(
            Code::ArchiveRatioTooHigh,
            Some(&raw_name),
            format!(
                "The entry unpacks to more than {} times its compressed size.",
                limits.max_compression_ratio
            ),
        ));
    }
    names.add(&path, shape)?;
    Ok(Checked {
        central,
        path,
        shape,
        deflate,
    })
}

// ---------------------------------------------------------------------------
// Local headers
// ---------------------------------------------------------------------------

/// Checks the local header of an entry against the central directory, and
/// returns where its data is and where the entry ends.
fn check_local(
    bytes: &[u8],
    entry: &Checked<'_>,
    directory: usize,
) -> Result<(usize, usize, usize), Refusal> {
    let central = &entry.central;
    let name = entry.path.as_str();
    let disagree = |what: &str| {
        damaged(
            Some(name),
            format!("The local header and the central directory disagree about the {what}."),
        )
    };
    let start = to_usize(central.local)
        .filter(|s| s.checked_add(LOCAL_LEN).is_some_and(|e| e <= directory))
        .ok_or_else(|| {
            damaged(
                Some(name),
                "The entry's local header is not before the central directory.",
            )
        })?;
    // Everything below reads inside `..directory`, so no entry can use the
    // central directory or the end records as its data.
    let area = &bytes[..directory];
    if u32_at(area, start) != Some(LOCAL_SIG) {
        return Err(damaged(
            Some(name),
            "There is no local header where the central directory says.",
        ));
    }
    let field16 = |offset| u16_at(area, start + offset).ok_or_else(truncated);
    let field32 = |offset| u32_at(area, start + offset).ok_or_else(truncated);
    if field16(6)? != central.flags {
        return Err(disagree("flags"));
    }
    if field16(8)? != central.method {
        return Err(disagree("compression method"));
    }
    let crc = field32(14)?;
    let compressed = field32(18)?;
    let size = field32(22)?;
    let name_len = usize::from(field16(26)?);
    let extra_len = usize::from(field16(28)?);
    let local_name = slice(area, start + LOCAL_LEN, name_len).ok_or_else(truncated)?;
    if local_name != central.name {
        return Err(disagree("name"));
    }
    let extra = slice(area, start + LOCAL_LEN + name_len, extra_len).ok_or_else(truncated)?;
    let fields = extra_fields(extra, name)?;
    let zip64 = match fields.get(&ZIP64_EXTRA) {
        None => None,
        Some(data) if data.len() == 16 => Some((
            u64_at(data, 0).ok_or_else(truncated)?,
            u64_at(data, 8).ok_or_else(truncated)?,
        )),
        Some(_) => {
            return Err(damaged(
                Some(name),
                "The ZIP64 field of the local header has the wrong length.",
            ));
        }
    };
    let wide = |small: u32, index: usize| match zip64 {
        Some(values) if small == u32::MAX => {
            if index == 0 {
                values.0
            } else {
                values.1
            }
        }
        _ => u64::from(small),
    };
    let expected = (central.crc, central.compressed, central.size);
    let descriptor = central.flags & FLAG_DESCRIPTOR != 0;
    // With a data descriptor, a writer may not know a value when it writes
    // the local header, and writes zero instead. Info-ZIP, for example,
    // writes the size but not the checksum. A value it does write must match.
    let matches = |local: u64, expected: u64| local == expected || (descriptor && local == 0);
    if !matches(u64::from(crc), u64::from(expected.0))
        || !matches(wide(compressed, 1), expected.1)
        || !matches(wide(size, 0), expected.2)
    {
        return Err(disagree("checksum or sizes"));
    }
    // Stored data has no end of its own, so a streaming reader would scan
    // it for a descriptor, and could find one planted in the content.
    if descriptor && !entry.deflate && wide(compressed, 1) != expected.1 {
        return Err(damaged(
            Some(name),
            "A stored entry with a data descriptor does not give its real compressed size in \
             its local header, so streaming readers cannot find where it ends.",
        ));
    }
    let data = start + LOCAL_LEN + name_len + extra_len;
    let data_end = to_usize(central.compressed)
        .and_then(|c| data.checked_add(c))
        .filter(|e| *e <= directory)
        .ok_or_else(|| {
            damaged(
                Some(name),
                "The entry's data runs into the central directory or past the end of the file.",
            )
        })?;
    let end = if descriptor {
        data_end + check_descriptor(area, data_end, expected, zip64.is_some(), name)?
    } else {
        data_end
    };
    Ok((start, data, end))
}

/// Checks the data descriptor after the data, with or without its optional
/// signature, and returns its length.
fn check_descriptor(
    area: &[u8],
    at: usize,
    expected: (u32, u64, u64),
    zip64: bool,
    name: &str,
) -> Result<usize, Refusal> {
    let read = |from: usize| -> Option<(u32, u64, u64)> {
        let crc = u32_at(area, from)?;
        if zip64 {
            Some((crc, u64_at(area, from + 4)?, u64_at(area, from + 12)?))
        } else {
            Some((
                crc,
                u64::from(u32_at(area, from + 4)?),
                u64::from(u32_at(area, from + 8)?),
            ))
        }
    };
    let len = if zip64 { 20 } else { 12 };
    if u32_at(area, at) == Some(DESCRIPTOR_SIG) && read(at + 4) == Some(expected) {
        return Ok(4 + len);
    }
    if read(at) == Some(expected) {
        return Ok(len);
    }
    Err(damaged(
        Some(name),
        "The entry's data descriptor is missing, or disagrees with the central directory.",
    ))
}

// ---------------------------------------------------------------------------
// Data
// ---------------------------------------------------------------------------

/// Inflates one entry into memory. It never writes more than the recorded
/// size plus one byte, and checks the real size and the CRC-32.
fn inflate(bytes: &[u8], stored: &Stored) -> Result<Vec<u8>, Refusal> {
    let input = slice(bytes, stored.data, stored.compressed).ok_or_else(truncated)?;
    let size = to_usize(stored.size).ok_or_else(truncated)?;
    // A deflate entry needs a deflate stream, even an empty one (`03 00`).
    // With no bytes, Info-ZIP calls it invalid, and a streaming reader stops
    // listing at it, so it is refused as damaged.
    let out = if stored.deflate {
        // One byte more than recorded, so that more data is noticed.
        let mut out = vec![0; size + 1];
        let mut decompressor = Box::<DecompressorOxide>::default();
        let (status, consumed, written) = decompress(
            &mut decompressor,
            input,
            &mut out,
            0,
            inflate_flags::TINFL_FLAG_USING_NON_WRAPPING_OUTPUT_BUF,
        );
        match status {
            TINFLStatus::Done if written == size && consumed == input.len() => {}
            TINFLStatus::Done if consumed != input.len() => {
                return Err(damaged(
                    None,
                    "An entry has data after the end of its compressed stream.",
                ));
            }
            TINFLStatus::Done | TINFLStatus::HasMoreOutput => {
                return Err(damaged(
                    None,
                    "An entry unpacks to a different size than the archive records.",
                ));
            }
            _ => {
                return Err(damaged(None, "The compressed data of an entry is damaged."));
            }
        }
        out.truncate(size);
        out
    } else {
        input.to_vec()
    };
    if crc32fast::hash(&out) != stored.crc {
        return Err(damaged(
            None,
            "The checksum of an entry does not match its content.",
        ));
    }
    Ok(out)
}

// ---------------------------------------------------------------------------
// The whole archive
// ---------------------------------------------------------------------------

fn check(bytes: &[u8], limits: &Limits) -> Result<Node, Refusal> {
    let end = read_end(bytes, limits)?;
    let directory = read_directory(bytes, &end)?;
    let mut tree = Node::root();
    let mut total = 0;
    let mut checked = Vec::with_capacity(directory.len());
    for central in directory {
        checked.push(check_entry(central, limits, &mut tree, &mut total)?);
    }
    // Every entry must be where the central directory says, and the entries
    // must fill the file from its start to the central directory, with no
    // gaps or overlaps.
    let mut spans = Vec::with_capacity(checked.len());
    for (index, entry) in checked.iter().enumerate() {
        let (start, data, end_at) = check_local(bytes, entry, end.directory)?;
        spans.push((start, end_at, index, data));
    }
    spans.sort_unstable();
    let mut covered = 0;
    for &(start, end_at, index, _) in &spans {
        let name = Some(checked[index].path.as_str());
        if start > covered {
            let message = if covered == 0 {
                "There is data before the first entry of the archive."
            } else {
                "There is data between two entries of the archive."
            };
            return Err(damaged(name, message));
        }
        if start < covered {
            return Err(damaged(name, "The entry overlaps another entry."));
        }
        covered = end_at;
    }
    if covered != end.directory {
        let message = if spans.is_empty() {
            "There is data before the central directory of an empty archive."
        } else {
            "There is data between the last entry and the central directory."
        };
        return Err(damaged(None, message));
    }
    // Inflate every entry once, in file order, before anything is used.
    for (_, _, index, data) in spans {
        let entry = &checked[index];
        let stored = Stored {
            data,
            compressed: to_usize(entry.central.compressed).ok_or_else(truncated)?,
            size: entry.central.size,
            crc: entry.central.crc,
            deflate: entry.deflate,
        };
        inflate(bytes, &stored).map_err(|d| Box::new(d.in_file(entry.path.clone())))?;
        if entry.shape == Shape::File {
            let node = tree
                .find_mut(&entry.path)
                .ok_or_else(|| damaged(Some(&entry.path), "The entry was lost while reading."))?;
            node.stored = Some(stored);
        }
    }
    Ok(tree)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names() {
        let limits = Limits::default();
        assert_eq!(
            check_name("spaces/lab/space.yml", &limits).unwrap(),
            ("spaces/lab/space.yml".to_owned(), false)
        );
        assert_eq!(
            check_name("spaces/", &limits).unwrap(),
            ("spaces".to_owned(), true)
        );
        for bad in [
            "/etc/passwd",
            "../x",
            "a/../b",
            "a/./b",
            "a//b",
            "a\\b",
            "C:/x",
            "c:",
            "a\nb",
            "a\u{7f}b",
            "",
            "/",
            "a//",
        ] {
            let error = check_name(bad, &limits).unwrap_err();
            assert_eq!(error.code, Code::ArchiveUnsafePath, "{bad:?}");
        }
        // A colon elsewhere is a plain character.
        assert!(check_name("spaces/lab/notes/a:b.md", &limits).is_ok());
        let long = "a".repeat(limits.max_path_length + 1);
        assert_eq!(
            check_name(&long, &limits).unwrap_err().code,
            Code::ArchivePathTooLong
        );
    }

    #[test]
    fn collisions() {
        let mut names = Node::root();
        names.add("spaces/lab/space.yml", Shape::File).unwrap();
        names.add("spaces/lab", Shape::Folder).unwrap();
        let duplicate = |names: &mut Node, path: &str, shape| {
            names.add(path, shape).unwrap_err().code == Code::ArchiveDuplicateName
        };
        assert!(duplicate(&mut names, "spaces/lab/space.yml", Shape::File));
        assert!(duplicate(&mut names, "spaces/lab/Space.yml", Shape::File));
        assert!(duplicate(&mut names, "Spaces/lab/other.yml", Shape::File));
        assert!(duplicate(&mut names, "spaces/lab/space.yml/x", Shape::File));
        assert!(duplicate(&mut names, "spaces/lab", Shape::File));
        assert!(duplicate(&mut names, "spaces/lab", Shape::Folder));
        let mut names = Node::root();
        names.add("notes/plan-\u{e9}.md", Shape::File).unwrap();
        assert!(duplicate(&mut names, "notes/plan-e\u{301}.md", Shape::File));
        assert!(duplicate(&mut names, "notes/PLAN-\u{c9}.md", Shape::File));
    }

    #[test]
    fn zip64_fields() {
        assert_eq!(apply_zip64(None, 1, 2, 3, 0, "x").unwrap(), [1, 2, 3, 0]);
        let mut data = Vec::new();
        data.extend_from_slice(&10u64.to_le_bytes());
        data.extend_from_slice(&30u64.to_le_bytes());
        assert_eq!(
            apply_zip64(Some(&data), u32::MAX, 2, u32::MAX, 0, "x").unwrap(),
            [10, 2, 30, 0]
        );
        // Too short, too long, or present when nothing needs it.
        assert!(apply_zip64(Some(&data[..8]), u32::MAX, 2, u32::MAX, 0, "x").is_err());
        assert!(apply_zip64(Some(&data), u32::MAX, 2, 3, 0, "x").is_err());
        assert!(apply_zip64(Some(&data), 1, 2, 3, 0, "x").is_err());
        assert!(apply_zip64(None, u32::MAX, 2, 3, 0, "x").is_err());
    }

    #[test]
    fn extra_field_layout() {
        assert!(extra_fields(&[], "x").unwrap().is_empty());
        // Cut short, and an id twice.
        assert!(extra_fields(&[1, 0, 4, 0, 0], "x").is_err());
        assert!(extra_fields(&[1, 0], "x").is_err());
        assert!(extra_fields(&[9, 9, 0, 0, 9, 9, 0, 0], "x").is_err());
        assert_eq!(
            extra_fields(&[0x75, 0x70, 0, 0], "x").unwrap_err().code,
            Code::ArchiveUnsafePath
        );
        assert_eq!(
            extra_fields(&[0x01, 0x99, 0, 0], "x").unwrap_err().code,
            Code::ArchiveEncrypted
        );
    }
}
