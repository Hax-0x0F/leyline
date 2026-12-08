//! Property tests of `ArchiveSource::from_bytes` (ADR 0015, prototype 12):
//! random archives, built from random entries with hostile names, modes,
//! flags and layouts, are either refused as a whole or give exactly the
//! files that were put in, each with a safe and unique name.
//!
//! This is the bounded run that `cargo test` does on every CI job. The
//! coverage-guided fuzz target is in `fuzz/`, which needs a nightly Rust.
//! `LEYLINE_PROPERTY_ROUNDS` sets the number of rounds for a longer local run,
//! and `LEYLINE_PROPERTY_SEED` the seed, which a failure prints.

mod zipkit;

use std::collections::BTreeMap;

use leyline_core::{ArchiveError, ArchiveSource, Limits, Source, Workspace};
use unicode_normalization::UnicodeNormalization;
use zipkit::{DOS, Descriptor, FILE_MODE, FOLDER_MODE, Item, OSX, UNIX, UTF8, Zip};

/// xorshift64: small, and the same on every platform.
struct Random(u64);

impl Random {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }

    fn below(&mut self, n: usize) -> usize {
        usize::try_from(self.next() % n as u64).expect("fits")
    }

    fn one_in(&mut self, n: usize) -> bool {
        self.below(n) == 0
    }

    fn pick<'a, T>(&mut self, items: &'a [T]) -> &'a T {
        &items[self.below(items.len())]
    }
}

/// Parts of names: valid ones, and ones that a reader must refuse alone or
/// together (twins in case or Unicode form, links to other places).
const PARTS: [&str; 22] = [
    "leyline.yml",
    "spaces",
    "lab",
    "Lab",
    "notes",
    "space.yml",
    "a.md",
    "A.md",
    "\u{e9}cole.md",
    "e\u{301}cole.md",
    "resources",
    "r.yml",
    "..",
    ".",
    "",
    "x\\y",
    "C:",
    "nul\u{0}",
    "tab\t",
    "\u{202e}gnp.md",
    ".git",
    "deep",
];

const MODES: [u32; 7] = [
    FILE_MODE,
    FILE_MODE,
    FILE_MODE,
    FOLDER_MODE,
    0o120_777 << 16,
    0o020_644 << 16,
    0,
];

fn random_name(random: &mut Random) -> Vec<u8> {
    let mut name = String::new();
    if random.one_in(30) {
        name.push('/');
    }
    let parts = 1 + random.below(4);
    for index in 0..parts {
        if index > 0 {
            name.push('/');
        }
        name.push_str(random.pick(&PARTS));
    }
    if random.one_in(8) {
        name.push('/');
    }
    name.into_bytes()
}

fn random_data(random: &mut Random) -> Vec<u8> {
    match random.below(4) {
        0 => Vec::new(),
        1 => b"schema: leyline/v0\nkind: space\nid: dddddddd-0000-4000-8000-000000000002\nname: Lab\n"
            .to_vec(),
        2 => "# Note\n\nRouter at 192.0.2.1.\n".repeat(1 + random.below(50)).into_bytes(),
        _ => (0..random.below(300))
            .map(|_| u8::try_from(random.next() & 0xFF).expect("byte"))
            .collect(),
    }
}

fn random_item(random: &mut Random) -> Item {
    let mut item = Item::file("x", b"");
    item.name = random_name(random);
    item.data = random_data(random);
    if item.name.ends_with(b"/") {
        item.data.clear();
        item.method = 0;
        item.external = FOLDER_MODE;
    } else {
        item.method = *random.pick(&[0, 8, 8, 12]);
        item.external = *random.pick(&MODES);
    }
    item.version_made = *random.pick(&[UNIX, UNIX, OSX, DOS, 0x0A14]);
    item.flags = *random.pick(&[UTF8, UTF8, UTF8, 0, UTF8 | 1, UTF8 | (1 << 6)]);
    item.descriptor = *random.pick(&[
        Descriptor::None,
        Descriptor::None,
        Descriptor::WithSignature,
        Descriptor::WithoutSignature,
    ]);
    item.zip64 = random.one_in(4);
    if random.one_in(40) {
        item.crc = Some(u32::try_from(random.next() & 0xFFFF_FFFF).expect("u32"));
    }
    if random.one_in(40) {
        item.gap_after = b"gap".to_vec();
    }
    if random.one_in(40) {
        item.central_extra = vec![0x75, 0x70, 1, 0, 1];
    }
    item
}

/// What a reader must have refused, from the entries alone. This is the
/// oracle: written from the rules in ADR 0015, not from the reader's code.
fn must_refuse(items: &[Item]) -> Option<String> {
    // Every name and implied folder: its spelling, whether it is a folder,
    // and whether an entry names it.
    let mut seen: BTreeMap<String, (String, bool, bool)> = BTreeMap::new();
    for item in items {
        let Ok(name) = std::str::from_utf8(&item.name) else {
            return Some("a name that is not UTF-8".into());
        };
        if item.flags & UTF8 == 0 && !name.is_ascii() {
            return Some(format!("a name not marked as UTF-8 {name:?}"));
        }
        let folder = name.ends_with('/');
        let path = name.strip_suffix('/').unwrap_or(name);
        let parts: Vec<&str> = path.split('/').collect();
        if path.starts_with('/')
            || path.contains('\\')
            || path.chars().any(char::is_control)
            || parts
                .iter()
                .any(|part| part.is_empty() || *part == "." || *part == "..")
            || parts[0].len() == 2 && parts[0].ends_with(':')
        {
            return Some(format!("unsafe name {name:?}"));
        }
        if item.flags & 1 != 0 || item.flags & (1 << 6) != 0 {
            return Some(format!("encrypted {name:?}"));
        }
        // A Unix mode counts whatever the host, as other readers use it.
        let kind = (item.external >> 16) & 0o170_000;
        if kind == 0o120_000 {
            return Some(format!("a link {name:?}"));
        }
        if kind != 0 && kind != 0o100_000 && kind != 0o040_000 {
            return Some(format!("a special file {name:?}"));
        }
        let folder_attribute = kind == 0o040_000 || item.external & 0x10 != 0;
        if folder != folder_attribute && !(folder && kind == 0) || folder && kind == 0o100_000 {
            return Some(format!("attributes that disagree with {name:?}"));
        }
        if item.method != 0 && item.method != 8 {
            return Some(format!("method {} in {name:?}", item.method));
        }
        if item.method == 0 && item.descriptor != Descriptor::None && !item.data.is_empty() {
            return Some(format!("a stored entry with a descriptor {name:?}"));
        }
        if item.crc.is_some() || !item.gap_after.is_empty() || !item.central_extra.is_empty() {
            return Some(format!("damaged {name:?}"));
        }
        // Every folder on the path, then the entry itself.
        for depth in 1..=parts.len() {
            let spelling = parts[..depth].join("/");
            let key: String = spelling.nfc().collect::<String>().to_lowercase();
            let last = depth == parts.len();
            let is_folder = !last || folder;
            match seen.get_mut(&key) {
                None => {
                    seen.insert(key, (spelling, is_folder, last));
                }
                Some((was, was_folder, explicit)) => {
                    if *was != spelling || !*was_folder || !is_folder || (last && *explicit) {
                        return Some(format!("duplicate {name:?}"));
                    }
                    *explicit |= last;
                }
            }
        }
    }
    None
}

fn rounds() -> u64 {
    std::env::var("LEYLINE_PROPERTY_ROUNDS")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(1500)
}

fn seed() -> u64 {
    std::env::var("LEYLINE_PROPERTY_SEED")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(0x9e37_79b9_7f4a_7c15)
}

#[test]
fn random_archives_are_refused_or_read_exactly() {
    let limits = Limits {
        max_entries: 32,
        ..Limits::default()
    };
    let mut random = Random(seed());
    let (mut accepted, mut refused) = (0, 0);
    for round in 0..rounds() {
        let count = random.below(8);
        let items: Vec<Item> = (0..count).map(|_| random_item(&mut random)).collect();
        let zip = Zip {
            zip64_end: random.one_in(5),
            ..Zip::new(items.clone())
        };
        let bytes = zip.build();
        let expected = must_refuse(&items);
        match ArchiveSource::from_bytes(bytes.clone(), &limits) {
            Err(ArchiveError::Refused(problem)) => {
                assert!(problem.code.refuses_archive(), "round {round}");
                assert!(
                    expected.is_some(),
                    "round {round}: refused ({}: {}) but the oracle accepts {:?}",
                    problem.code,
                    problem.message,
                    items
                        .iter()
                        .map(|i| String::from_utf8_lossy(&i.name))
                        .collect::<Vec<_>>()
                );
                assert!(
                    Workspace::read_archive(bytes, &limits)
                        .documents()
                        .is_empty()
                );
                refused += 1;
            }
            Err(ArchiveError::Io(error)) => panic!("round {round}: {error}"),
            Ok(source) => {
                assert!(
                    expected.is_none(),
                    "round {round}: accepted, but must refuse: {}",
                    expected.unwrap_or_default()
                );
                for item in items.iter().filter(|i| !i.name.ends_with(b"/")) {
                    let name = std::str::from_utf8(&item.name).expect("checked");
                    assert_eq!(
                        source.read(name, limits.max_file_size).expect("reads"),
                        item.data,
                        "round {round}: {name}"
                    );
                }
                accepted += 1;
            }
        }
    }
    // The generator must reach both outcomes, or the test checks little.
    assert!(accepted > rounds() / 20, "only {accepted} accepted");
    assert!(refused > rounds() / 20, "only {refused} refused");
}

/// Mutations of valid archives that the reader accepted: a changed byte
/// either is refused, or still gives only files with safe names.
#[test]
fn mutated_valid_archives_keep_safe_names() {
    let limits = Limits::default();
    let mut random = Random(seed() ^ 0x5555);
    let mut valid = Vec::new();
    while valid.len() < 20 {
        let items: Vec<Item> = (0..=random.below(6))
            .map(|_| random_item(&mut random))
            .collect();
        if must_refuse(&items).is_none() {
            valid.push(Zip::new(items).build());
        }
    }
    for round in 0..rounds() {
        let mut bytes = random.pick(&valid).clone();
        for _ in 0..=random.below(4) {
            let at = random.below(bytes.len());
            bytes[at] = u8::try_from(random.next() & 0xFF).expect("byte");
        }
        if let Ok(source) = ArchiveSource::from_bytes(bytes, &limits) {
            let mut stack = vec![String::new()];
            while let Some(folder) = stack.pop() {
                for entry in source.list(&folder).expect("a listed folder") {
                    let name = &entry.name;
                    assert!(
                        !name.is_empty()
                            && name != "."
                            && name != ".."
                            && !name.contains(['/', '\\'])
                            && !name.chars().any(char::is_control),
                        "round {round}: {name:?}"
                    );
                    if entry.kind == leyline_core::EntryKind::Folder {
                        stack.push(if folder.is_empty() {
                            name.clone()
                        } else {
                            format!("{folder}/{name}")
                        });
                    }
                }
            }
        }
    }
}
