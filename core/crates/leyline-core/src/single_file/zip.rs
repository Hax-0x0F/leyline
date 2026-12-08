//! Writes a `.leyline` file: the strict subset of ZIP that
//! [`ArchiveSource`](crate::ArchiveSource) reads, and nothing else.
//!
//! - **Stored entries only.** A workspace is small text, so compression saves
//!   little, and stored data changes only where a file changed, which helps
//!   sync tools that copy only the changed blocks of a file. It also needs no
//!   deflate writer in the core.
//! - Only files, in byte order of their paths; folders are implied by them.
//! - UTF-8 names with the UTF-8 flag, Unix file mode `0644`, no extra fields
//!   except ZIP64 where a value needs it, no comment, no data descriptors.
//! - A fixed date (1980-01-01), so the same files always give the same bytes.
//!
//! The application note is PKWARE's APPNOTE.TXT, version 6.3.10.

use std::collections::BTreeMap;

const LOCAL_SIG: u32 = 0x0403_4b50;
const CENTRAL_SIG: u32 = 0x0201_4b50;
const END_SIG: u32 = 0x0605_4b50;
const ZIP64_END_SIG: u32 = 0x0606_4b50;
const ZIP64_LOCATOR_SIG: u32 = 0x0706_4b50;
/// Made by Unix (3), specification 2.0.
const MADE_BY: u16 = 0x0314;
const NEEDED: u16 = 20;
const NEEDED_ZIP64: u16 = 45;
const FLAG_UTF8: u16 = 1 << 11;
/// 1980-01-01 in MS-DOS date form.
const DOS_DATE: u16 = (1 << 5) | 1;
const FILE_MODE: u32 = 0o100_644 << 16;

fn put16(out: &mut Vec<u8>, value: u16) {
    out.extend_from_slice(&value.to_le_bytes());
}

fn put32(out: &mut Vec<u8>, value: u32) {
    out.extend_from_slice(&value.to_le_bytes());
}

fn put64(out: &mut Vec<u8>, value: u64) {
    out.extend_from_slice(&value.to_le_bytes());
}

/// A 32-bit field, or the ZIP64 marker when the value does not fit.
fn small(value: u64) -> (u32, bool) {
    match u32::try_from(value) {
        Ok(v) if v != u32::MAX => (v, false),
        _ => (u32::MAX, true),
    }
}

/// Why files could not be written as a `.leyline` file.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum ZipError {
    /// A path is longer than ZIP can store (65 535 bytes).
    PathTooLong(String),
}

/// Writes one entry's local header and data to `out`, and its central
/// header to `central`.
fn entry(
    out: &mut Vec<u8>,
    central: &mut Vec<u8>,
    path: &str,
    data: &[u8],
) -> Result<(), ZipError> {
    let name_len = u16::try_from(path.len()).map_err(|_| ZipError::PathTooLong(path.to_owned()))?;
    let offset = out.len() as u64;
    let crc = crc32fast::hash(data);
    let length = data.len() as u64;
    let (size32, size_marked) = small(length);
    let (offset32, offset_marked) = small(offset);

    // Local header: both sizes, or both markers and a ZIP64 field.
    put32(out, LOCAL_SIG);
    put16(out, if size_marked { NEEDED_ZIP64 } else { NEEDED });
    put16(out, FLAG_UTF8);
    put16(out, 0); // stored
    put16(out, 0); // time
    put16(out, DOS_DATE);
    put32(out, crc);
    put32(out, size32);
    put32(out, size32);
    put16(out, name_len);
    put16(out, if size_marked { 20 } else { 0 });
    out.extend_from_slice(path.as_bytes());
    if size_marked {
        put16(out, 1);
        put16(out, 16);
        put64(out, length);
        put64(out, length);
    }
    out.extend_from_slice(data);

    // Central header: exactly the marked values in its ZIP64 field, in
    // the order size, compressed size, offset.
    let mut extra = Vec::new();
    if size_marked {
        put64(&mut extra, length);
        put64(&mut extra, length);
    }
    if offset_marked {
        put64(&mut extra, offset);
    }
    let zip64 = !extra.is_empty();
    put32(central, CENTRAL_SIG);
    put16(central, MADE_BY);
    put16(central, if zip64 { NEEDED_ZIP64 } else { NEEDED });
    put16(central, FLAG_UTF8);
    put16(central, 0);
    put16(central, 0);
    put16(central, DOS_DATE);
    put32(central, crc);
    put32(central, size32);
    put32(central, size32);
    put16(central, name_len);
    put16(
        central,
        if zip64 {
            u16::try_from(4 + extra.len()).unwrap_or(u16::MAX)
        } else {
            0
        },
    );
    put16(central, 0); // comment
    put16(central, 0); // disk
    put16(central, 0); // internal attributes
    put32(central, FILE_MODE);
    put32(central, offset32);
    central.extend_from_slice(path.as_bytes());
    if zip64 {
        put16(central, 1);
        put16(central, u16::try_from(extra.len()).unwrap_or(u16::MAX));
        central.extend_from_slice(&extra);
    }
    Ok(())
}

/// The archive of these files, keyed by path.
pub(crate) fn write(files: &BTreeMap<String, Vec<u8>>) -> Result<Vec<u8>, ZipError> {
    let size: usize = files.iter().map(|(p, d)| 120 + 2 * p.len() + d.len()).sum();
    let mut out = Vec::with_capacity(size + 100);
    let mut central = Vec::new();
    for (path, data) in files {
        entry(&mut out, &mut central, path, data)?;
    }
    let directory = out.len() as u64;
    let directory_size = central.len() as u64;
    out.extend_from_slice(&central);
    let entries = files.len() as u64;
    let (directory32, directory_marked) = small(directory);
    let (size32, size_marked) = small(directory_size);
    let entries16 = u16::try_from(entries).ok().filter(|n| *n != u16::MAX);
    if directory_marked || size_marked || entries16.is_none() {
        let record = out.len() as u64;
        put32(&mut out, ZIP64_END_SIG);
        put64(&mut out, 44);
        put16(&mut out, MADE_BY);
        put16(&mut out, NEEDED_ZIP64);
        put32(&mut out, 0);
        put32(&mut out, 0);
        put64(&mut out, entries);
        put64(&mut out, entries);
        put64(&mut out, directory_size);
        put64(&mut out, directory);
        put32(&mut out, ZIP64_LOCATOR_SIG);
        put32(&mut out, 0);
        put64(&mut out, record);
        put32(&mut out, 1);
    }
    let entries16 = entries16.unwrap_or(u16::MAX);
    put32(&mut out, END_SIG);
    put16(&mut out, 0);
    put16(&mut out, 0);
    put16(&mut out, entries16);
    put16(&mut out, entries16);
    put32(&mut out, size32);
    put32(&mut out, directory32);
    put16(&mut out, 0);
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::archive::ArchiveSource;
    use crate::limits::Limits;
    use crate::source::Source;

    fn files(list: &[(&str, &[u8])]) -> BTreeMap<String, Vec<u8>> {
        list.iter()
            .map(|(p, d)| ((*p).to_owned(), d.to_vec()))
            .collect()
    }

    #[test]
    fn what_it_writes_reads_back() {
        let files = files(&[
            ("leyline.yml", b"schema: leyline/v0\n"),
            ("spaces/lab/notes/\u{e9}.md", "\u{e9}cole\n".as_bytes()),
            ("spaces/lab/notes/empty.md", b""),
        ]);
        let bytes = write(&files).expect("writes");
        let source = ArchiveSource::from_bytes(bytes.clone(), &Limits::default()).expect("reads");
        assert_eq!(
            source.file_paths(),
            files.keys().cloned().collect::<Vec<_>>()
        );
        for (path, data) in &files {
            assert_eq!(&source.read(path, u64::MAX).expect("read"), data);
        }
        // The same files give the same bytes.
        assert_eq!(write(&files).expect("writes"), bytes);
    }

    #[test]
    fn an_empty_archive_reads_back() {
        let bytes = write(&BTreeMap::new()).expect("writes");
        assert_eq!(bytes.len(), 22);
        let source = ArchiveSource::from_bytes(bytes, &Limits::default()).expect("reads");
        assert_eq!(source.file_paths(), Vec::<String>::new());
    }

    #[test]
    fn more_than_65_535_files_use_a_zip64_end_record() {
        let files: BTreeMap<String, Vec<u8>> = (0..70_000)
            .map(|n| (format!("spaces/s/notes/{n:05}.md"), Vec::new()))
            .collect();
        let bytes = write(&files).expect("writes");
        let end = bytes.len() - 22;
        assert_eq!(&bytes[end - 20..end - 16], &ZIP64_LOCATOR_SIG.to_le_bytes());
        let source = ArchiveSource::from_bytes(bytes, &Limits::default()).expect("reads");
        assert_eq!(source.file_paths().len(), 70_000);
    }

    #[test]
    fn a_path_longer_than_zip_allows_is_refused() {
        let long = "a".repeat(70_000);
        assert_eq!(
            write(&files(&[(long.as_str(), b"")])),
            Err(ZipError::PathTooLong(long))
        );
    }
}
