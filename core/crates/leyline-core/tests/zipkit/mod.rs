//! Builds ZIP archives byte by byte for tests: valid ones from the fixture
//! folders, and hostile ones with any field set to any value. Nothing here
//! is committed as a binary; every archive is made when a test runs.
//!
//! It follows the ZIP application note (APPNOTE.TXT, version 6.3.10) and
//! uses its own CRC-32, so a test does not check the reader's CRC-32 with
//! itself.

#![allow(dead_code)]

use std::path::Path;

pub const UTF8: u16 = 1 << 11;
pub const DESCRIPTOR: u16 = 1 << 3;
/// Made by Unix (3), version 2.0.
pub const UNIX: u16 = 0x0314;
/// Made by OS X (19), version 2.0.
pub const OSX: u16 = 0x1314;
pub const DOS: u16 = 20;
pub const FILE_MODE: u32 = 0o100_644 << 16;
pub const FOLDER_MODE: u32 = (0o040_755 << 16) | 0x10;

/// How an entry writes a data descriptor after its data.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Descriptor {
    None,
    WithSignature,
    WithoutSignature,
}

/// One entry. Every field that goes into the archive can be changed.
#[derive(Clone, Debug)]
pub struct Item {
    pub name: Vec<u8>,
    pub data: Vec<u8>,
    pub method: u16,
    pub flags: u16,
    pub version_made: u16,
    pub external: u32,
    pub descriptor: Descriptor,
    /// Write ZIP64 extra fields, with every size and the offset as markers.
    pub zip64: bool,
    pub central_extra: Vec<u8>,
    pub local_extra: Vec<u8>,
    /// Bytes written after this entry, before the next one.
    pub gap_after: Vec<u8>,
    // Values that replace the true ones, in both headers unless named.
    pub crc: Option<u32>,
    pub size: Option<u64>,
    pub compressed: Option<u64>,
    pub local_name: Option<Vec<u8>>,
    pub local_flags: Option<u16>,
    pub local_method: Option<u16>,
    pub local_crc: Option<u32>,
    /// The unpacked size in the local header of an entry with a data
    /// descriptor, which is otherwise zero.
    pub local_size: Option<u32>,
    /// The compressed size in the local header of an entry with a data
    /// descriptor, which is otherwise zero.
    pub local_compressed: Option<u32>,
    pub disk: Option<u16>,
    /// Replace the compressed bytes that are written.
    pub raw: Option<Vec<u8>>,
}

impl Item {
    /// A deflated file with a UTF-8 name and Unix attributes.
    pub fn file(name: &str, data: &[u8]) -> Item {
        Item {
            name: name.as_bytes().to_vec(),
            data: data.to_vec(),
            method: 8,
            flags: UTF8,
            version_made: UNIX,
            external: FILE_MODE,
            descriptor: Descriptor::None,
            zip64: false,
            central_extra: Vec::new(),
            local_extra: Vec::new(),
            gap_after: Vec::new(),
            crc: None,
            size: None,
            compressed: None,
            local_name: None,
            local_flags: None,
            local_method: None,
            local_crc: None,
            local_size: None,
            local_compressed: None,
            disk: None,
            raw: None,
        }
    }

    /// A file stored without compression.
    pub fn stored(name: &str, data: &[u8]) -> Item {
        Item {
            method: 0,
            ..Item::file(name, data)
        }
    }

    /// A folder entry; `name` ends with `/`.
    pub fn folder(name: &str) -> Item {
        Item {
            method: 0,
            external: FOLDER_MODE,
            ..Item::file(name, b"")
        }
    }

    /// An entry with a raw name, which need not be UTF-8.
    pub fn raw_name(name: &[u8], data: &[u8]) -> Item {
        Item {
            name: name.to_vec(),
            ..Item::file("x", data)
        }
    }

    fn compressed_bytes(&self) -> Vec<u8> {
        if let Some(raw) = &self.raw {
            return raw.clone();
        }
        match self.method {
            8 => miniz_oxide::deflate::compress_to_vec(&self.data, 6),
            _ => self.data.clone(),
        }
    }
}

/// An archive.
#[derive(Clone, Debug, Default)]
pub struct Zip {
    pub items: Vec<Item>,
    /// Bytes before the first entry; offsets count them.
    pub prefix: Vec<u8>,
    pub comment: Vec<u8>,
    /// Write a ZIP64 end record and locator, with markers in the end record.
    pub zip64_end: bool,
    /// Replace the entry count in the end records.
    pub entries: Option<u64>,
    /// Replace the disk numbers in the end record.
    pub disk: Option<u16>,
}

fn put16(out: &mut Vec<u8>, v: u16) {
    out.extend_from_slice(&v.to_le_bytes());
}
fn put32(out: &mut Vec<u8>, v: u32) {
    out.extend_from_slice(&v.to_le_bytes());
}
fn put64(out: &mut Vec<u8>, v: u64) {
    out.extend_from_slice(&v.to_le_bytes());
}
fn small(v: u64) -> u32 {
    u32::try_from(v).expect("fits in 32 bits")
}
fn len16(v: usize) -> u16 {
    u16::try_from(v).expect("fits in 16 bits")
}

/// CRC-32 (ISO-HDLC), bit by bit.
pub fn crc32(data: &[u8]) -> u32 {
    let mut crc = !0u32;
    for &byte in data {
        crc ^= u32::from(byte);
        for _ in 0..8 {
            let mask = (crc & 1).wrapping_neg();
            crc = (crc >> 1) ^ (0xEDB8_8320 & mask);
        }
    }
    !crc
}

impl Zip {
    pub fn new(items: Vec<Item>) -> Zip {
        Zip {
            items,
            ..Zip::default()
        }
    }

    pub fn build(&self) -> Vec<u8> {
        let mut out = self.prefix.clone();
        let mut central = Vec::new();
        for item in &self.items {
            let values = Values::of(item, out.len() as u64);
            write_local(item, &values, &mut out);
            write_central(item, &values, &mut central);
        }
        let directory = out.len() as u64;
        out.extend_from_slice(&central);
        self.write_end(&mut out, directory, central.len() as u64);
        out
    }

    fn write_end(&self, out: &mut Vec<u8>, directory: u64, directory_size: u64) {
        let entries = self.entries.unwrap_or(self.items.len() as u64);
        let disk = self.disk.unwrap_or(0);
        if self.zip64_end {
            let record = out.len() as u64;
            put32(out, 0x0606_4b50);
            put64(out, 44);
            put16(out, 45);
            put16(out, 45);
            put32(out, u32::from(disk));
            put32(out, u32::from(disk));
            put64(out, entries);
            put64(out, entries);
            put64(out, directory_size);
            put64(out, directory);
            put32(out, 0x0706_4b50);
            put32(out, 0);
            put64(out, record);
            put32(out, 1);
        }
        put32(out, 0x0605_4b50);
        put16(out, disk);
        put16(out, disk);
        if self.zip64_end {
            put16(out, u16::MAX);
            put16(out, u16::MAX);
            put32(out, u32::MAX);
            put32(out, u32::MAX);
        } else {
            let entries = u16::try_from(entries).expect("entries");
            put16(out, entries);
            put16(out, entries);
            put32(out, small(directory_size));
            put32(out, small(directory));
        }
        put16(out, len16(self.comment.len()));
        out.extend_from_slice(&self.comment);
    }
}

/// The values of one entry, with any replacements applied.
struct Values {
    offset: u64,
    body: Vec<u8>,
    crc: u32,
    size: u64,
    compressed: u64,
    flags: u16,
    descriptor: bool,
}

impl Values {
    fn of(item: &Item, offset: u64) -> Values {
        let body = item.compressed_bytes();
        let descriptor = item.descriptor != Descriptor::None;
        Values {
            offset,
            crc: item.crc.unwrap_or_else(|| crc32(&item.data)),
            size: item.size.unwrap_or(item.data.len() as u64),
            compressed: item.compressed.unwrap_or(body.len() as u64),
            flags: item.flags | if descriptor { DESCRIPTOR } else { 0 },
            descriptor,
            body,
        }
    }
}

fn write_local(item: &Item, v: &Values, out: &mut Vec<u8>) {
    put32(out, 0x0403_4b50);
    put16(out, if item.zip64 { 45 } else { 20 });
    put16(out, item.local_flags.unwrap_or(v.flags));
    put16(out, item.local_method.unwrap_or(item.method));
    put32(out, 0); // time and date
    let mut extra = Vec::new();
    if item.zip64 {
        put16(&mut extra, 1);
        put16(&mut extra, 16);
        put64(&mut extra, if v.descriptor { 0 } else { v.size });
        put64(&mut extra, if v.descriptor { 0 } else { v.compressed });
    }
    extra.extend_from_slice(&item.local_extra);
    if v.descriptor {
        put32(out, item.local_crc.unwrap_or(0));
        let marker = if item.zip64 { u32::MAX } else { 0 };
        put32(out, item.local_compressed.unwrap_or(marker));
        put32(out, item.local_size.unwrap_or(marker));
    } else {
        put32(out, item.local_crc.unwrap_or(v.crc));
        if item.zip64 {
            put32(out, u32::MAX);
            put32(out, u32::MAX);
        } else {
            put32(out, small(v.compressed));
            put32(out, small(v.size));
        }
    }
    let name = item.local_name.as_ref().unwrap_or(&item.name);
    put16(out, len16(name.len()));
    put16(out, len16(extra.len()));
    out.extend_from_slice(name);
    out.extend_from_slice(&extra);
    out.extend_from_slice(&v.body);
    if item.descriptor == Descriptor::WithSignature {
        put32(out, 0x0807_4b50);
    }
    if v.descriptor {
        put32(out, v.crc);
        if item.zip64 {
            put64(out, v.compressed);
            put64(out, v.size);
        } else {
            put32(out, small(v.compressed));
            put32(out, small(v.size));
        }
    }
    out.extend_from_slice(&item.gap_after);
}

fn write_central(item: &Item, v: &Values, central: &mut Vec<u8>) {
    let mut extra = Vec::new();
    if item.zip64 {
        put16(&mut extra, 1);
        put16(&mut extra, 24);
        put64(&mut extra, v.size);
        put64(&mut extra, v.compressed);
        put64(&mut extra, v.offset);
    }
    extra.extend_from_slice(&item.central_extra);
    put32(central, 0x0201_4b50);
    put16(central, item.version_made);
    put16(central, if item.zip64 { 45 } else { 20 });
    put16(central, v.flags);
    put16(central, item.method);
    put32(central, 0);
    put32(central, v.crc);
    if item.zip64 {
        put32(central, u32::MAX);
        put32(central, u32::MAX);
    } else {
        put32(central, small(v.compressed));
        put32(central, small(v.size));
    }
    put16(central, len16(item.name.len()));
    put16(central, len16(extra.len()));
    put16(central, 0); // comment
    put16(central, item.disk.unwrap_or(0));
    put16(central, 0); // internal attributes
    put32(central, item.external);
    put32(
        central,
        if item.zip64 {
            u32::MAX
        } else {
            small(v.offset)
        },
    );
    central.extend_from_slice(&item.name);
    central.extend_from_slice(&extra);
}

/// Every file under `root`, as deflated items in path order, and with
/// folder entries if `folders` is set.
pub fn from_folder(root: &Path, folders: bool) -> Vec<Item> {
    let mut items = Vec::new();
    walk(root, "", folders, &mut items);
    items
}

fn walk(dir: &Path, prefix: &str, folders: bool, items: &mut Vec<Item>) {
    let mut entries: Vec<_> = std::fs::read_dir(dir)
        .expect("read fixture folder")
        .map(|e| e.expect("entry"))
        .collect();
    entries.sort_by_key(std::fs::DirEntry::file_name);
    for entry in entries {
        let name = entry.file_name().into_string().expect("UTF-8 fixture name");
        let path = format!("{prefix}{name}");
        let kind = entry.file_type().expect("file type");
        if kind.is_dir() {
            if folders {
                items.push(Item::folder(&format!("{path}/")));
            }
            walk(&entry.path(), &format!("{path}/"), folders, items);
        } else {
            assert!(kind.is_file(), "fixtures hold only files and folders");
            let data = std::fs::read(entry.path()).expect("read fixture");
            items.push(Item::file(&path, &data));
        }
    }
}
