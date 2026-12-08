//! `.leyline` files (ADR 0015): valid archives made from the fixtures give
//! the same result as the folders, and hostile archives are refused as a
//! whole before any of their content is used. Every archive is built from
//! bytes when the test runs.

mod zipkit;

use std::path::PathBuf;

use leyline_core::model::Object;
use leyline_core::{
    ArchiveError, ArchiveSource, Code, Entry, EntryKind, Limits, ReadError, ReadOnly, Source,
    SourceKind, Workspace,
};
use zipkit::{DOS, Descriptor, FOLDER_MODE, Item, OSX, Zip};

const FIXTURES: [&str; 5] = [
    "valid-workspace",
    "broken-workspace",
    "inheritance",
    "inheritance-broken",
    "inheritance-check",
];

fn fixture_path(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures")
        .join(name)
}

fn items(name: &str) -> Vec<Item> {
    zipkit::from_folder(&fixture_path(name), false)
}

fn open(bytes: Vec<u8>) -> Workspace {
    Workspace::read_archive(bytes, &Limits::default())
}

/// The one problem of a refused archive, with its code and entry.
fn refused_with(bytes: Vec<u8>, limits: &Limits) -> (Code, Option<String>, String) {
    let workspace = Workspace::read_archive(bytes, limits);
    let report = workspace.check();
    assert!(report.refused(), "not refused: {:#?}", report.problems);
    assert!(report.read_only());
    assert!(!report.passed());
    assert!(workspace.documents().is_empty());
    assert_eq!(report.problems.len(), 1, "{:#?}", report.problems);
    let problem = &report.problems[0];
    assert!(problem.code.refuses_archive());
    (problem.code, problem.file.clone(), problem.message.clone())
}

fn refused(bytes: Vec<u8>) -> (Code, Option<String>, String) {
    refused_with(bytes, &Limits::default())
}

fn refusal(bytes: Vec<u8>) -> Code {
    refused(bytes).0
}

/// A small valid workspace, for hostile changes.
fn base() -> Vec<Item> {
    vec![
        Item::file(
            "leyline.yml",
            b"schema: leyline/v0\nkind: workspace\nid: dddddddd-0000-4000-8000-000000000001\nname: Archive\n",
        ),
        Item::file(
            "spaces/lab/space.yml",
            b"schema: leyline/v0\nkind: space\nid: dddddddd-0000-4000-8000-000000000002\nname: Lab\n",
        ),
        Item::file("spaces/lab/notes/plan.md", b"# Plan\n\nRouter at 192.0.2.1.\n"),
    ]
}

fn with(extra: Item) -> Vec<u8> {
    let mut items = base();
    items.push(extra);
    Zip::new(items).build()
}

// ---------------------------------------------------------------------------
// Valid archives
// ---------------------------------------------------------------------------

/// Compares a workspace read from an archive with the same folder.
fn assert_same(folder: &Workspace, archive: &Workspace, what: &str) {
    let paths =
        |w: &Workspace| -> Vec<String> { w.documents().iter().map(|d| d.path.clone()).collect() };
    assert_eq!(paths(folder), paths(archive), "{what}: documents");
    let (a, b) = (folder.check(), archive.check());
    assert_eq!(b.source, SourceKind::Archive);
    assert_eq!(a.source, SourceKind::Folder);
    let key = |r: &leyline_core::Report| -> Vec<_> {
        r.problems
            .iter()
            .map(|p| {
                let message = if p.code == Code::UnknownFile {
                    String::new()
                } else {
                    p.message.clone()
                };
                (
                    p.code,
                    p.file.clone(),
                    p.line,
                    p.column,
                    p.pointer.clone(),
                    message,
                )
            })
            .collect()
    };
    assert_eq!(key(&a), key(&b), "{what}: problems");
    assert_eq!((a.files, a.objects, a.notes), (b.files, b.objects, b.notes));
    let unknown = b.problems.iter().any(|p| p.code == Code::UnknownFile);
    assert_eq!(b.read_only(), a.read_only() || unknown, "{what}: read-only");
    assert!(!b.refused());
    assert_eq!(folder.identity(), archive.identity());
    for query in ["router", "192.0.2", "lab", "ssh", "zzz-no-match"] {
        assert_eq!(
            folder.search(query, 500),
            archive.search(query, 500),
            "{what}: search {query}"
        );
    }
    for document in folder.documents() {
        if let Some(Object::Resource(resource)) = document.object() {
            assert_eq!(
                folder.resolve_resource(&resource.id),
                archive.resolve_resource(&resource.id),
                "{what}: resolve {}",
                document.path
            );
        }
    }
}

#[test]
fn every_fixture_reads_the_same_as_its_folder() {
    for name in FIXTURES {
        let folder = Workspace::open(&fixture_path(name), &Limits::default()).expect("folder");
        let archive = open(Zip::new(items(name)).build());
        assert_same(&folder, &archive, name);
    }
}

#[test]
fn every_valid_form_of_zip_reads_the_same() {
    let folder =
        Workspace::open(&fixture_path("valid-workspace"), &Limits::default()).expect("folder");
    let variants: Vec<(&str, Zip)> = vec![
        ("stored", {
            let mut items = items("valid-workspace");
            for item in &mut items {
                item.method = 0;
            }
            Zip::new(items)
        }),
        (
            "folder entries",
            Zip::new(zipkit::from_folder(&fixture_path("valid-workspace"), true)),
        ),
        ("descriptor with signature", {
            let mut items = items("valid-workspace");
            for item in &mut items {
                item.descriptor = Descriptor::WithSignature;
            }
            Zip::new(items)
        }),
        ("descriptor without signature", {
            let mut items = items("valid-workspace");
            for item in &mut items {
                item.descriptor = Descriptor::WithoutSignature;
            }
            Zip::new(items)
        }),
        ("zip64", {
            let mut items = items("valid-workspace");
            for (index, item) in items.iter_mut().enumerate() {
                item.zip64 = true;
                if index % 2 == 0 {
                    item.descriptor = Descriptor::WithSignature;
                }
            }
            Zip {
                zip64_end: true,
                ..Zip::new(items)
            }
        }),
        ("DOS attributes, ASCII names without the UTF-8 flag", {
            let mut items = items("valid-workspace");
            for item in &mut items {
                item.version_made = DOS;
                item.external = 0x20;
                item.flags = 0;
            }
            Zip::new(items)
        }),
        ("Unix attributes without a type", {
            let mut items = items("valid-workspace");
            for item in &mut items {
                item.external = 0;
            }
            Zip::new(items)
        }),
        ("reversed order", {
            let mut items = items("valid-workspace");
            items.reverse();
            Zip::new(items)
        }),
    ];
    for (what, zip) in variants {
        assert_same(&folder, &open(zip.build()), what);
    }
}

#[test]
fn an_empty_file_and_an_empty_folder_are_allowed() {
    let workspace = open(with(Item::stored("spaces/lab/notes/empty.md", b"")));
    assert!(workspace.check().passed());
    let workspace = open(with(Item::folder("spaces/lab/notes/drafts/")));
    let report = workspace.check();
    assert!(report.problems.is_empty(), "{:#?}", report.problems);
    assert!(!report.read_only());
}

#[test]
fn the_source_lists_and_reads_like_a_folder() {
    let source = ArchiveSource::from_bytes(Zip::new(base()).build(), &Limits::default())
        .expect("valid archive");
    assert_eq!(source.kind(), SourceKind::Archive);
    let names: Vec<String> = source
        .list("")
        .expect("root")
        .into_iter()
        .map(|e| e.name)
        .collect();
    assert_eq!(names, ["leyline.yml", "spaces"]);
    assert!(source.list("spaces/lab/notes").is_ok());
    assert!(source.list("nothing").is_err());
    assert!(source.list("leyline.yml").is_err());
    let note = source.read("spaces/lab/notes/plan.md", 1024).expect("read");
    assert_eq!(note, b"# Plan\n\nRouter at 192.0.2.1.\n");
    assert!(matches!(
        source.read("spaces/lab/notes/plan.md", 4),
        Err(ReadError::TooLarge)
    ));
    assert!(matches!(source.read("spaces", 1024), Err(ReadError::Io(_))));
    assert!(matches!(
        source.read("missing.yml", 1024),
        Err(ReadError::Io(_))
    ));
}

// ---------------------------------------------------------------------------
// Unknown files and newer schemas open read-only
// ---------------------------------------------------------------------------

#[test]
fn an_unknown_file_opens_read_only() {
    for name in [
        "README.md",
        ".DS_Store",
        "spaces/lab/.DS_Store",
        ".git/config",
        "__MACOSX/._leyline.yml",
        "spaces/lab/resources/router.yaml",
    ] {
        let workspace = open(with(Item::file(name, b"anything")));
        let report = workspace.check();
        assert!(report.passed(), "{name}: {:#?}", report.problems);
        assert!(report.read_only(), "{name}");
        assert!(!report.refused());
        let unknown: Vec<_> = report
            .problems
            .iter()
            .filter(|p| p.code == Code::UnknownFile)
            .collect();
        assert_eq!(unknown.len(), 1, "{name}: {:#?}", report.problems);
        assert!(unknown[0].message.contains("read-only"), "{name}");
    }
    // The same file in a folder is only a warning, and `.DS_Store` is not
    // even that.
    let workspace = open(Zip::new(base()).build());
    assert!(!workspace.check().read_only());
}

#[test]
fn a_file_that_is_not_read_opens_read_only() {
    // Notes nested deeper than the limit are not read, so saving would lose
    // them.
    let limits = Limits {
        max_note_depth: 2,
        ..Limits::default()
    };
    let workspace = Workspace::read_archive(
        with(Item::file("spaces/lab/notes/a/b/c/deep.md", b"# Deep\n")),
        &limits,
    );
    let report = workspace.check();
    assert!(report.problems.iter().any(|p| p.code == Code::TooDeep));
    assert!(report.read_only());
    assert!(!report.refused());
    // Implied folders count toward the walk's limit too.
    let limits = Limits {
        max_entries: 4,
        ..Limits::default()
    };
    let report = Workspace::read_archive(Zip::new(base()).build(), &limits).check();
    assert!(report.problems.iter().any(|p| p.code == Code::TooManyFiles));
    assert!(report.read_only());
}

#[test]
fn a_newer_schema_opens_read_only() {
    let workspace = open(with(Item::file(
        "spaces/lab/resources/next.yml",
        b"schema: leyline/v9\nkind: resource\nid: dddddddd-0000-4000-8000-000000000003\nname: next\n",
    )));
    let report = workspace.check();
    assert!(report.read_only());
    assert!(!report.refused());
    assert!(
        report
            .problems
            .iter()
            .any(|p| p.code == Code::UnsupportedSchemaVersion)
    );
}

#[test]
fn a_nested_archive_is_an_unknown_file_and_is_never_unpacked() {
    // A ZIP bomb inside: zeros that would unpack to 1 MiB.
    let inner = Zip::new(vec![Item::file("bomb", &vec![0; 1024 * 1024])]).build();
    let workspace = open(with(Item::stored("spaces/lab/notes/inner.zip", &inner)));
    let report = workspace.check();
    assert!(!report.refused());
    assert!(report.read_only());
    assert!(
        report.problems.iter().any(|p| p.code == Code::UnknownFile
            && p.file.as_deref() == Some("spaces/lab/notes/inner.zip"))
    );
    assert!(
        workspace
            .documents()
            .iter()
            .all(|d| d.path != "spaces/lab/notes/inner.zip")
    );
}

// ---------------------------------------------------------------------------
// Zip bombs and limits
// ---------------------------------------------------------------------------

#[test]
fn a_high_compression_ratio_is_refused_above_one_mib() {
    // With the default file limit of 1 MiB the ratio never applies; a
    // platform that allows larger files gets it.
    let large = Limits {
        max_file_size: 4 * 1024 * 1024,
        ..Limits::default()
    };
    let bomb = || {
        with(Item::file(
            "spaces/lab/notes/zeros.md",
            &vec![b'a'; 2 * 1024 * 1024],
        ))
    };
    let (code, file, _) = refused_with(bomb(), &large);
    assert_eq!(code, Code::ArchiveRatioTooHigh);
    assert_eq!(file.as_deref(), Some("spaces/lab/notes/zeros.md"));
    // A higher ratio is allowed when the limit says so.
    let lenient = Limits {
        max_compression_ratio: 10_000,
        ..large
    };
    assert!(!Workspace::read_archive(bomb(), &lenient).check().refused());
}

#[test]
fn a_small_entry_that_compresses_well_is_allowed() {
    // A note with a long rule line: 4 006 bytes deflate to about 28.
    let mut note = b"# x\n\n".to_vec();
    note.extend(std::iter::repeat_n(b'-', 4000));
    let workspace = open(with(Item::file("spaces/lab/notes/rule.md", &note)));
    let report = workspace.check();
    assert!(!report.refused(), "{:#?}", report.problems);
    // Half a mebibyte of one letter is within the file limit too.
    let workspace = open(with(Item::file(
        "spaces/lab/notes/a.md",
        &vec![b'a'; 512 * 1024],
    )));
    assert!(!workspace.check().refused());
}

#[test]
fn a_size_that_lies_is_refused_while_inflating() {
    // The bomb says it unpacks to 100 bytes; it unpacks to 1 MiB. The reader
    // stops one byte after the recorded size.
    let mut bomb = Item::file("spaces/lab/notes/bomb.md", &vec![0; 1024 * 1024]);
    bomb.size = Some(100);
    let (code, file, message) = refused(with(bomb));
    assert_eq!(code, Code::ArchiveDamaged);
    assert_eq!(file.as_deref(), Some("spaces/lab/notes/bomb.md"));
    assert!(message.contains("different size"), "{message}");
    // A size larger than the data is refused too.
    let mut short = Item::file("spaces/lab/notes/short.md", b"# Short\n");
    short.size = Some(9);
    assert_eq!(refusal(with(short)), Code::ArchiveDamaged);
    // And so is a stored entry whose sizes disagree.
    let mut stored = Item::stored("spaces/lab/notes/stored.md", b"# Stored\n");
    stored.size = Some(4);
    assert_eq!(refusal(with(stored)), Code::ArchiveDamaged);
}

#[test]
fn too_many_entries_are_refused() {
    let limits = Limits {
        max_entries: 3,
        ..Limits::default()
    };
    let (code, _, _) = refused_with(with(Item::file("spaces/lab/notes/b.md", b"b")), &limits);
    assert_eq!(code, Code::ArchiveTooManyEntries);
    // An end record that claims 65 535 entries over a short directory.
    let zip = Zip {
        entries: Some(u64::from(u16::MAX)),
        ..Zip::new(base())
    };
    assert!(refused(zip.build()).2.contains("fewer entries"));
    // An end record that claims fewer entries than there are.
    let zip = Zip {
        entries: Some(1),
        ..Zip::new(base())
    };
    assert!(
        refused(zip.build())
            .2
            .contains("more data than its entries")
    );
}

#[test]
fn size_limits_are_refused() {
    let bytes = Zip::new(base()).build();
    let tiny = Limits {
        max_archive_size: 64,
        ..Limits::default()
    };
    assert_eq!(refused_with(bytes.clone(), &tiny).0, Code::ArchiveTooLarge);
    let small_file = Limits {
        max_file_size: 32,
        ..Limits::default()
    };
    assert_eq!(
        refused_with(bytes.clone(), &small_file).0,
        Code::ArchiveFileTooLarge
    );
    let small_total = Limits {
        max_total_size: 100,
        ..Limits::default()
    };
    assert_eq!(
        refused_with(bytes, &small_total).0,
        Code::ArchiveUnpackedTooLarge
    );
    // The default file limit, with stored data that compression cannot hide.
    let big = Item::stored("spaces/lab/notes/big.md", &vec![b'x'; 1024 * 1024 + 1]);
    assert_eq!(refusal(with(big)), Code::ArchiveFileTooLarge);
}

#[test]
fn a_long_path_is_refused() {
    let limits = Limits {
        max_path_length: 40,
        ..Limits::default()
    };
    let (code, _, _) = refused_with(
        with(Item::file(
            "spaces/lab/notes/a-very-long-note-name.md",
            b"x",
        )),
        &limits,
    );
    assert_eq!(code, Code::ArchivePathTooLong);
}

#[test]
fn many_deep_names_are_checked_quickly() {
    // 2 000 entries, each 1 000 bytes and 500 folders deep, in different
    // folders. Checking names costs time in proportion to their length, not
    // to their length times their depth.
    let mut items = base();
    for index in 0..2000 {
        let mut name = format!("deep{index:04}/");
        while name.len() < 990 {
            name.push_str("a/");
        }
        name.push_str("x.md");
        items.push(Item::stored(&name, b""));
    }
    let started = std::time::Instant::now();
    let workspace = open(Zip::new(items).build());
    let report = workspace.check();
    assert!(!report.refused(), "{:#?}", report.problems.first());
    // Each top-level folder is outside the layout and is not read.
    assert_eq!(
        report
            .problems
            .iter()
            .filter(|p| p.code == Code::UnknownFile)
            .count(),
        2000
    );
    // A generous bound, far above the time this takes, and far below the
    // minutes that a cost of length times depth would take.
    assert!(started.elapsed().as_secs() < 30, "{:?}", started.elapsed());
}

#[test]
fn overlapping_entries_are_refused() {
    // A non-recursive bomb: the first entry's data claims the bytes of the
    // entries after it, so the same bytes would be unpacked many times.
    let mut items = base();
    let first = miniz_oxide::deflate::compress_to_vec(&items[0].data, 6).len();
    items[0].compressed = Some(first as u64 + 40);
    let (code, file, message) = refused(Zip::new(items).build());
    assert_eq!(code, Code::ArchiveDamaged);
    assert!(message.contains("overlaps"), "{message}");
    assert_eq!(file.as_deref(), Some("spaces/lab/space.yml"));
    // Two entries whose central records point to the same local header.
    let bytes = Zip::new(base()).build();
    let mut patched = bytes.clone();
    let directory = find_all(&bytes, &0x0201_4b50u32.to_le_bytes());
    let first_offset = directory[0] + 42;
    let second_offset = directory[1] + 42;
    let value: [u8; 4] = patched[first_offset..first_offset + 4].try_into().unwrap();
    patched[second_offset..second_offset + 4].copy_from_slice(&value);
    assert!(refused(patched).2.contains("disagree about the name"));
}

#[test]
fn an_entry_that_reaches_into_the_central_directory_is_refused() {
    let mut items = base();
    let last = items.len() - 1;
    items[last].compressed = Some(4096);
    let (code, file, _) = refused(Zip::new(items).build());
    assert_eq!(code, Code::ArchiveDamaged);
    assert_eq!(file.as_deref(), Some("spaces/lab/notes/plan.md"));
}

// ---------------------------------------------------------------------------
// Names
// ---------------------------------------------------------------------------

#[test]
fn unsafe_paths_are_refused() {
    for name in [
        "../evil.yml",
        "spaces/../../evil.yml",
        "spaces/lab/./space2.yml",
        "/etc/leyline.yml",
        "spaces\\lab\\notes\\x.md",
        "C:/leyline.yml",
        "spaces//lab/notes/x.md",
        "spaces/lab/notes/new\nline.md",
        "spaces/lab/notes/esc\u{1b}[31m.md",
    ] {
        let (code, file, _) = refused(with(Item::file(name, b"x")));
        assert_eq!(code, Code::ArchiveUnsafePath, "{name:?}");
        assert_eq!(file.as_deref(), Some(name));
    }
    let mut second_name = Item::file("spaces/lab/notes/x.md", b"x");
    second_name.central_extra = vec![0x75, 0x70, 5, 0, 1, 0, 0, 0, 0];
    assert_eq!(refusal(with(second_name)), Code::ArchiveUnsafePath);
}

#[test]
fn names_that_are_not_utf8_are_refused() {
    // Invalid UTF-8 with the UTF-8 flag.
    let (code1, _, _) = refused(with(Item::raw_name(b"spaces/lab/notes/\xff.md", b"x")));
    assert_eq!(code1, Code::ArchiveNameNotUtf8);
    // A CP437 name without the flag, even if its bytes happen to be UTF-8.
    let mut item = Item::raw_name("spaces/lab/notes/plan-\u{e9}.md".as_bytes(), b"x");
    item.flags = 0;
    assert_eq!(refusal(with(item)), Code::ArchiveNameNotUtf8);
}

#[test]
fn duplicate_and_colliding_names_are_refused() {
    let cases: [(&str, &str); 6] = [
        ("spaces/lab/notes/plan.md", "exact"),
        ("spaces/lab/notes/Plan.md", "case"),
        ("Spaces/lab/notes/other.md", "case of a folder"),
        ("spaces/lab/notes/plan.md/inner.md", "file and folder"),
        ("spaces/lab/space.yml/", "file and folder entry"),
        ("spaces/LAB/notes/other.md", "case of a space"),
    ];
    for (name, what) in cases {
        let item = if name.ends_with('/') {
            Item::folder(name)
        } else {
            Item::file(name, b"x")
        };
        let (code, file, _) = refused(with(item));
        assert_eq!(code, Code::ArchiveDuplicateName, "{what}");
        assert_eq!(file.as_deref(), Some(name.trim_end_matches('/')), "{what}");
    }
    // NFC and NFD forms of the same name.
    let mut items = base();
    items.push(Item::file("spaces/lab/notes/plan-\u{e9}.md", b"x"));
    items.push(Item::file("spaces/lab/notes/plan-e\u{301}.md", b"y"));
    assert_eq!(refusal(Zip::new(items).build()), Code::ArchiveDuplicateName);
    // The same folder entry twice.
    let mut items = base();
    items.push(Item::folder("spaces/lab/notes/"));
    items.push(Item::folder("spaces/lab/notes/"));
    assert_eq!(refusal(Zip::new(items).build()), Code::ArchiveDuplicateName);
}

// ---------------------------------------------------------------------------
// Entry types and encryption
// ---------------------------------------------------------------------------

#[test]
fn links_and_special_files_are_refused() {
    let mut link = Item::stored("spaces/lab/notes/link.md", b"/etc/passwd");
    link.external = 0o120_777 << 16;
    assert_eq!(refusal(with(link)), Code::ArchiveLink);
    let mut osx_link = Item::stored("spaces/lab/notes/link.md", b"../../../x");
    osx_link.external = 0o120_777 << 16;
    osx_link.version_made = OSX;
    assert_eq!(refusal(with(osx_link)), Code::ArchiveLink);
    let mut reparse = Item::stored("spaces/lab/notes/link.md", b"x");
    reparse.version_made = DOS;
    reparse.external = 0x400;
    assert_eq!(refusal(with(reparse)), Code::ArchiveLink);
    for mode in [0o010_644, 0o020_644, 0o060_644, 0o140_644] {
        let mut special = Item::stored("spaces/lab/notes/device.md", b"");
        special.external = mode << 16;
        assert_eq!(refusal(with(special)), Code::ArchiveSpecialFile, "{mode:o}");
    }
    // A folder by its attributes whose name is a file's, and the reverse
    // with content.
    let mut folder = Item::stored("spaces/lab/notes/x.md", b"");
    folder.external = FOLDER_MODE;
    assert_eq!(refusal(with(folder)), Code::ArchiveDamaged);
    let mut with_content = Item::folder("spaces/lab/notes/full/");
    with_content.data = b"data".to_vec();
    assert_eq!(refusal(with(with_content)), Code::ArchiveDamaged);
}

#[test]
fn encrypted_entries_are_refused() {
    let mut traditional = Item::file("spaces/lab/notes/secret.md", b"x");
    traditional.flags |= 1;
    assert_eq!(refusal(with(traditional)), Code::ArchiveEncrypted);
    let mut strong = Item::file("spaces/lab/notes/secret.md", b"x");
    strong.flags |= 1 | (1 << 6);
    assert_eq!(refusal(with(strong)), Code::ArchiveEncrypted);
    let mut aes = Item::stored("spaces/lab/notes/secret.md", b"x");
    aes.method = 99;
    aes.central_extra = vec![0x01, 0x99, 7, 0, 2, 0, b'A', b'E', 3, 8, 0];
    assert_eq!(refusal(with(aes)), Code::ArchiveEncrypted);
    let mut aes_method_only = Item::stored("spaces/lab/notes/secret.md", b"x");
    aes_method_only.method = 99;
    assert_eq!(refusal(with(aes_method_only)), Code::ArchiveEncrypted);
}

#[test]
fn unsupported_features_are_refused() {
    let mut bzip2 = Item::stored("spaces/lab/notes/x.md", b"x");
    bzip2.method = 12;
    assert_eq!(refusal(with(bzip2)), Code::ArchiveUnsupported);
    let mut patched = Item::file("spaces/lab/notes/x.md", b"x");
    patched.flags |= 1 << 5;
    assert_eq!(refusal(with(patched)), Code::ArchiveUnsupported);
    let split = Zip {
        disk: Some(1),
        ..Zip::new(base())
    };
    assert_eq!(refusal(split.build()), Code::ArchiveUnsupported);
    let mut other_disk = Item::file("spaces/lab/notes/x.md", b"x");
    other_disk.disk = Some(2);
    assert_eq!(refusal(with(other_disk)), Code::ArchiveUnsupported);
}

// ---------------------------------------------------------------------------
// Damaged archives and parts that disagree
// ---------------------------------------------------------------------------

#[test]
fn every_truncation_is_refused() {
    let bytes = Zip::new(base()).build();
    for len in 0..bytes.len() {
        let (code, _, _) = refused(bytes[..len].to_vec());
        assert_eq!(code, Code::ArchiveDamaged, "cut at {len}");
    }
}

#[test]
fn damaged_data_is_refused() {
    // Every single byte of compressed data, changed.
    let item = Item::file(
        "spaces/lab/notes/plan.md",
        b"# Plan\n\nRouter at 192.0.2.1.\n",
    );
    let body = miniz_oxide::deflate::compress_to_vec(&item.data, 6);
    for index in 0..body.len() {
        let mut changed = item.clone();
        let mut raw = body.clone();
        raw[index] ^= 0x55;
        changed.raw = Some(raw);
        let mut items = base();
        items[2] = changed;
        assert_eq!(
            refusal(Zip::new(items).build()),
            Code::ArchiveDamaged,
            "{index}"
        );
    }
    // A wrong CRC-32, and data after the end of the deflate stream.
    let mut wrong_crc = Item::file("spaces/lab/notes/x.md", b"x");
    wrong_crc.crc = Some(1);
    assert_eq!(refusal(with(wrong_crc)), Code::ArchiveDamaged);
    let mut trailing = Item::file("spaces/lab/notes/x.md", b"x");
    let mut raw = miniz_oxide::deflate::compress_to_vec(b"x", 6);
    raw.extend_from_slice(b"hidden");
    trailing.raw = Some(raw);
    let (code1, _, message) = refused(with(trailing));
    assert_eq!(code1, Code::ArchiveDamaged);
    assert!(message.contains("after the end"), "{message}");
}

#[test]
fn local_headers_that_disagree_are_refused() {
    let mut name = Item::file("spaces/lab/notes/x.md", b"x");
    name.local_name = Some(b"spaces/lab/notes/y.md".to_vec());
    assert!(refused(with(name)).2.contains("name"));
    let mut flags = Item::file("spaces/lab/notes/x.md", b"x");
    flags.local_flags = Some(0);
    assert!(refused(with(flags)).2.contains("flags"));
    let mut method = Item::file("spaces/lab/notes/x.md", b"x");
    method.local_method = Some(0);
    assert!(refused(with(method)).2.contains("method"));
    let mut crc = Item::file("spaces/lab/notes/x.md", b"x");
    crc.local_crc = Some(7);
    assert!(refused(with(crc)).2.contains("checksum"));
    // With a data descriptor, a local value may be zero, as Info-ZIP
    // writes it, but a value that is written must match.
    let mut partly_known = Item::file("spaces/lab/notes/x.md", b"x");
    partly_known.descriptor = Descriptor::WithSignature;
    partly_known.local_size = Some(1);
    assert!(!open(with(partly_known)).check().refused());
    let mut wrong_size = Item::file("spaces/lab/notes/x.md", b"x");
    wrong_size.descriptor = Descriptor::WithSignature;
    wrong_size.local_size = Some(5);
    assert!(refused(with(wrong_size)).2.contains("sizes"));
    let mut wrong_crc = Item::file("spaces/lab/notes/x.md", b"x");
    wrong_crc.descriptor = Descriptor::WithoutSignature;
    wrong_crc.local_crc = Some(7);
    assert!(refused(with(wrong_crc)).2.contains("checksum"));
    // A data descriptor that disagrees with the central directory.
    let mut descriptor = Item::file("spaces/lab/notes/x.md", b"x");
    descriptor.descriptor = Descriptor::WithSignature;
    descriptor.raw = Some(miniz_oxide::deflate::compress_to_vec(b"x", 6));
    let mut bytes = with(descriptor);
    let at = find_all(&bytes, &0x0807_4b50u32.to_le_bytes())[0];
    bytes[at + 4] ^= 1;
    assert!(refused(bytes).2.contains("descriptor"));
    // A ZIP64 field of the wrong length.
    let mut zip64 = Item::file("spaces/lab/notes/x.md", b"x");
    zip64.local_extra = vec![1, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0];
    assert_eq!(refusal(with(zip64)), Code::ArchiveDamaged);
    // A local header that is missing where the directory points.
    let bytes = Zip::new(base()).build();
    let mut patched = bytes.clone();
    patched[0] = b'X';
    assert!(refused(patched).2.contains("no local header"));
}

#[test]
fn data_before_between_or_after_the_archive_is_refused() {
    // Before, with offsets that count it, as in a self-extracting archive.
    let before = Zip {
        prefix: b"#!/bin/sh\necho hello\n".to_vec(),
        ..Zip::new(base())
    };
    assert!(refused(before.build()).2.contains("before the first entry"));
    // Before, with offsets that do not count it.
    let mut shifted = b"junk".to_vec();
    shifted.extend_from_slice(&Zip::new(base()).build());
    assert_eq!(refusal(shifted), Code::ArchiveDamaged);
    // Between two entries.
    let mut items = base();
    items[0].gap_after = b"hidden".to_vec();
    assert!(
        refused(Zip::new(items).build())
            .2
            .contains("between two entries")
    );
    // Between the last entry and the central directory.
    let mut items = base();
    items[2].gap_after = b"hidden".to_vec();
    assert!(refused(Zip::new(items).build()).2.contains("last entry"));
    // After the end record.
    let mut after = Zip::new(base()).build();
    after.extend_from_slice(b"appended");
    assert!(refused(after).2.contains("after the end of the archive"));
    // Not a ZIP archive at all.
    assert!(
        refused(b"schema: leyline/v0\n".repeat(4))
            .2
            .contains("not a ZIP")
    );
}

#[test]
fn an_ambiguous_end_record_is_refused() {
    // The comment holds a second end record that also ends at the end of
    // the file, so two readers could read two different archives.
    let mut fake = 0x0605_4b50u32.to_le_bytes().to_vec();
    fake.extend_from_slice(&[0; 18]);
    let zip = Zip {
        comment: fake,
        ..Zip::new(base())
    };
    assert!(refused(zip.build()).2.contains("more than one"));
}

#[test]
fn a_central_directory_that_disagrees_with_the_end_record_is_refused() {
    let bytes = Zip::new(base()).build();
    let end = bytes.len() - 22;
    // Directory size one byte too small.
    let mut patched = bytes.clone();
    let size = u32::from_le_bytes(patched[end + 12..end + 16].try_into().unwrap());
    patched[end + 12..end + 16].copy_from_slice(&(size - 1).to_le_bytes());
    assert_eq!(refusal(patched), Code::ArchiveDamaged);
    // A ZIP64 end record whose values disagree with the end record.
    let zip = Zip {
        zip64_end: true,
        ..Zip::new(base())
    };
    let mut bytes = zip.build();
    let end = bytes.len() - 22;
    bytes[end + 10..end + 12].copy_from_slice(&2u16.to_le_bytes());
    assert_eq!(refusal(bytes), Code::ArchiveDamaged);
}

/// An archive with ZIP64 end records and fields, and where they are.
struct Zip64 {
    bytes: Vec<u8>,
    /// The ZIP64 end record, its locator and the end record.
    record: usize,
    locator: usize,
    end: usize,
}

fn zip64() -> Zip64 {
    let mut items = base();
    for item in &mut items {
        item.zip64 = true;
    }
    let bytes = Zip {
        zip64_end: true,
        ..Zip::new(items)
    }
    .build();
    let end = bytes.len() - 22;
    Zip64 {
        record: end - 20 - 56,
        locator: end - 20,
        end,
        bytes,
    }
}

/// Bytes to write at offsets of an archive.
type Patches = Vec<(usize, Vec<u8>)>;

fn put(bytes: &mut [u8], at: usize, value: &[u8]) {
    bytes[at..at + value.len()].copy_from_slice(value);
}

#[test]
fn zip64_end_records_that_disagree_are_refused() {
    let valid = zip64();
    assert!(!open(valid.bytes.clone()).check().refused());
    let (record, locator, end) = (valid.record, valid.locator, valid.end);
    let read64 = |at: usize| u64::from_le_bytes(valid.bytes[at..at + 8].try_into().unwrap());
    let low32 = |v: u64| u32::try_from(v).unwrap().to_le_bytes().to_vec();
    // An end record with real values instead of markers, which agree with
    // the ZIP64 end record, is allowed.
    let mut exact = valid.bytes.clone();
    put(&mut exact, end + 8, &[3, 0, 3, 0]);
    put(&mut exact, end + 12, &low32(read64(record + 40)));
    put(&mut exact, end + 16, &low32(read64(record + 48)));
    assert!(!open(exact).check().refused());

    let max = u64::MAX.to_le_bytes().to_vec();
    let n64 = |v: u64| v.to_le_bytes().to_vec();
    let n32 = |v: u32| v.to_le_bytes().to_vec();
    let (damaged, unsupported) = (Code::ArchiveDamaged, Code::ArchiveUnsupported);
    #[rustfmt::skip]
    let cases: Vec<(&str, Patches, Code)> = vec![
        // The locator.
        ("locator offset past the end", vec![(locator + 8, max.clone())], damaged),
        ("locator offset one byte off", vec![(locator + 8, n64(record as u64 + 1))], damaged),
        ("locator offset to the start", vec![(locator + 8, n64(0))], damaged),
        ("locator with two disks", vec![(locator + 16, n32(2))], unsupported),
        ("locator on another disk", vec![(locator + 4, n32(1))], unsupported),
        // The ZIP64 end record.
        ("record signature", vec![(record, n32(0))], damaged),
        ("record with extensible data", vec![(record + 4, n64(52))], unsupported),
        ("record size smaller than the fields", vec![(record + 4, n64(0))], unsupported),
        ("record on another disk", vec![(record + 16, n32(1))], unsupported),
        ("entries here differ from all", vec![(record + 24, n64(2))], unsupported),
        ("too many entries", vec![(record + 24, max.clone()), (record + 32, max.clone())], Code::ArchiveTooManyEntries),
        ("one entry more than written", vec![(record + 24, n64(4)), (record + 32, n64(4))], damaged),
        ("one entry fewer than written", vec![(record + 24, n64(2)), (record + 32, n64(2))], damaged),
        ("directory size overflows", vec![(record + 40, max.clone())], damaged),
        ("directory offset overflows", vec![(record + 48, max.clone())], damaged),
        ("directory offset one byte off", vec![(record + 48, n64(read64(record + 48) + 1))], damaged),
        // The end record must agree with the ZIP64 end record.
        ("end record with another entry count", vec![(end + 10, vec![7, 0])], damaged),
        ("end record with another directory size", vec![(end + 12, n32(7))], damaged),
        ("end record with a disk number", vec![(end + 4, vec![1, 0])], damaged),
    ];
    for (what, patches, code) in cases {
        let mut bytes = valid.bytes.clone();
        for (at, value) in patches {
            put(&mut bytes, at, &value);
        }
        assert_eq!(refused(bytes).0, code, "{what}");
    }
}

#[test]
fn zip64_records_that_are_missing_are_refused() {
    // A ZIP64 locator without a ZIP64 end record before it, and an end record
    // that says 65 535 entries without any ZIP64 record.
    let plain = Zip::new(base()).build();
    let end = plain.len() - 22;
    let mut no_record = plain[..end].to_vec();
    no_record.extend_from_slice(&0x0706_4b50u32.to_le_bytes());
    no_record.extend_from_slice(&0u32.to_le_bytes());
    no_record.extend_from_slice(&0u64.to_le_bytes());
    no_record.extend_from_slice(&1u32.to_le_bytes());
    no_record.extend_from_slice(&plain[end..]);
    assert_eq!(refusal(no_record), Code::ArchiveDamaged);
    let mut markers = plain.clone();
    put(&mut markers, end + 8, &u16::MAX.to_le_bytes());
    put(&mut markers, end + 10, &u16::MAX.to_le_bytes());
    assert_eq!(refusal(markers), Code::ArchiveDamaged);
}

#[test]
fn zip64_fields_of_entries_that_disagree_are_refused() {
    let valid = zip64();
    let patched = |at: usize, value: &[u8]| {
        let mut bytes = valid.bytes.clone();
        put(&mut bytes, at, value);
        bytes
    };
    // ZIP64 fields of entries. The central field holds size, compressed
    // size and offset, in that order.
    let field = [1u8, 0, 24, 0];
    let central_fields = find_all(&valid.bytes, &field);
    assert_eq!(central_fields.len(), 3);
    let first = central_fields[0] + 4;
    let cases: Vec<(&str, Vec<u8>, Code)> = vec![
        (
            "offset past the end",
            patched(first + 16, &u64::MAX.to_le_bytes()),
            Code::ArchiveDamaged,
        ),
        (
            "offset to the second entry",
            patched(
                first + 16,
                &{
                    let at = central_fields[1] + 20;
                    u64::from_le_bytes(valid.bytes[at..at + 8].try_into().unwrap())
                }
                .to_le_bytes(),
            ),
            Code::ArchiveDamaged,
        ),
        (
            "size of u64::MAX",
            patched(first, &u64::MAX.to_le_bytes()),
            Code::ArchiveFileTooLarge,
        ),
        (
            "size one byte larger",
            patched(
                first,
                &{ u64::from_le_bytes(valid.bytes[first..first + 8].try_into().unwrap()) + 1 }
                    .to_le_bytes(),
            ),
            Code::ArchiveDamaged,
        ),
        (
            "compressed size of u64::MAX",
            patched(first + 8, &u64::MAX.to_le_bytes()),
            Code::ArchiveDamaged,
        ),
    ];
    for (what, bytes, code) in cases {
        assert_eq!(refused(bytes).0, code, "{what}");
    }

    // A ZIP64 field that is longer than its markers need, a field without
    // markers, and a disk number taken from the field.
    let mut long = Item::file("spaces/lab/notes/x.md", b"x");
    long.central_extra = vec![1, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0];
    assert_eq!(refusal(with(long)), Code::ArchiveDamaged);
    let mut too_long = Item::file("spaces/lab/notes/x.md", b"x");
    too_long.zip64 = true;
    let mut bytes = with(too_long);
    let at = *find_all(&bytes, &field).last().unwrap();
    put(&mut bytes, at + 2, &28u16.to_le_bytes());
    assert_eq!(refusal(bytes), Code::ArchiveDamaged);
    let mut disk = Item::file("spaces/lab/notes/x.md", b"x");
    disk.zip64 = true;
    disk.disk = Some(u16::MAX);
    let mut extra = vec![1u8, 0, 4, 0];
    extra.extend_from_slice(&1u32.to_le_bytes());
    disk.central_extra = extra;
    // Two ZIP64 fields in one entry are refused before the disk is read.
    assert_eq!(refusal(with(disk)), Code::ArchiveDamaged);

    // A ZIP64 data descriptor (20 bytes) after an entry whose local header
    // has no ZIP64 field, so its descriptor must be 12 bytes.
    let mut wide = Item::file("spaces/lab/notes/x.md", b"x");
    wide.descriptor = Descriptor::WithSignature;
    wide.zip64 = true;
    let mut bytes = with(wide);
    let local = find_all(&bytes, b"spaces/lab/notes/x.md")[0];
    // Rename the local ZIP64 field to an unknown id, so the local header
    // reads as having none.
    put(&mut bytes, local + 21, &0xcafeu16.to_le_bytes());
    assert_eq!(refusal(bytes), Code::ArchiveDamaged);
}

#[test]
fn mutated_archives_never_panic_and_never_leak_content() {
    // Fuzzing in miniature: change bytes of a valid archive at random, with
    // a fixed seed so a failure can be repeated.
    let valid = Zip::new(items("valid-workspace")).build();
    let mut state = 0x2545_f491_4f6c_dd1d_u64;
    let mut next = move || {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        state
    };
    for round in 0..3000 {
        let mut bytes = valid.clone();
        let changes = 1 + next() % 8;
        for _ in 0..changes {
            let at = usize::try_from(next() % bytes.len() as u64).unwrap();
            match next() % 4 {
                0 => bytes[at] ^= 1 << (next() % 8),
                1 => bytes[at] = 0xFF,
                2 => bytes[at] = 0,
                _ => {
                    bytes.truncate(at.max(1));
                }
            }
        }
        let workspace = open(bytes);
        let report = workspace.check();
        if report.refused() {
            assert!(workspace.documents().is_empty(), "round {round}");
            assert_eq!(report.problems.len(), 1, "round {round}");
        }
    }
}

// ---------------------------------------------------------------------------
// Opening a file on disk
// ---------------------------------------------------------------------------

#[test]
fn open_archive_reads_a_file_and_extracts_nothing() {
    let dir = tempfile::tempdir().expect("temp dir");
    let path = dir.path().join("work.leyline");
    std::fs::write(&path, Zip::new(items("valid-workspace")).build()).expect("write");
    let workspace = Workspace::open_archive(&path, &Limits::default()).expect("open");
    assert_eq!(workspace.check().problems, []);
    assert_eq!(workspace.source_kind(), SourceKind::Archive);
    let left: Vec<_> = std::fs::read_dir(dir.path())
        .expect("list")
        .map(|e| e.expect("entry").file_name())
        .collect();
    assert_eq!(left, ["work.leyline"]);
}

#[test]
fn open_archive_refuses_what_is_not_a_regular_file() {
    let dir = tempfile::tempdir().expect("temp dir");
    assert!(Workspace::open_archive(dir.path(), &Limits::default()).is_err());
    assert!(
        Workspace::open_archive(&dir.path().join("missing.leyline"), &Limits::default()).is_err()
    );
    let fifo = dir.path().join("pipe.leyline");
    let made = std::process::Command::new("mkfifo")
        .arg(&fifo)
        .status()
        .expect("run mkfifo");
    assert!(made.success());
    // It must not wait for a writer.
    let error = ArchiveSource::open(&fifo, &Limits::default()).expect_err("a pipe");
    assert!(matches!(error, ArchiveError::Io(_)));
}

#[test]
fn open_archive_checks_the_size_before_reading() {
    let dir = tempfile::tempdir().expect("temp dir");
    let path = dir.path().join("big.leyline");
    std::fs::write(&path, vec![0; 4096]).expect("write");
    let limits = Limits {
        max_archive_size: 1024,
        ..Limits::default()
    };
    let report = Workspace::open_archive(&path, &limits)
        .expect("open")
        .check();
    assert_eq!(report.problems[0].code, Code::ArchiveTooLarge);
    assert!(report.read_only());
}

#[test]
fn the_test_crc_matches_the_check_value() {
    assert_eq!(zipkit::crc32(b"123456789"), 0xCBF4_3926);
    // The valid archives above carry this CRC-32 and are accepted, so the
    // reader's CRC-32 agrees with it.
}

#[test]
fn archive_codes_are_exactly_the_refusals() {
    for code in Code::ALL {
        assert_eq!(
            code.as_str().starts_with("archive-"),
            code.refuses_archive(),
            "{code}"
        );
    }
}

// ---------------------------------------------------------------------------
// Findings of the independent review
// ---------------------------------------------------------------------------

#[test]
fn any_archive_comment_is_refused() {
    let zip = Zip {
        comment: b"made by a test".to_vec(),
        ..Zip::new(base())
    };
    assert_eq!(refusal(zip.build()), Code::ArchiveUnsupported);
    // A second central directory hidden in the comment, which readers that
    // take the last end record would read: `leyline.yml` renamed to
    // `../evil.yml`, and an end record that does not end at the end of the
    // file.
    let plain = Zip::new(base()).build();
    let end = plain.len() - 22;
    let size = u32::from_le_bytes(plain[end + 12..end + 16].try_into().unwrap()) as usize;
    let offset = u32::from_le_bytes(plain[end + 16..end + 20].try_into().unwrap()) as usize;
    let fake_directory: Vec<u8> = {
        let directory = &plain[offset..offset + size];
        let at = find_all(directory, b"leyline.yml")[0];
        let mut copy = directory.to_vec();
        copy[at..at + 11].copy_from_slice(b"../evil.yml");
        copy
    };
    let mut comment = fake_directory.clone();
    comment.extend_from_slice(&0x0605_4b50u32.to_le_bytes());
    comment.extend_from_slice(&[0, 0, 0, 0, 3, 0, 3, 0]);
    comment.extend_from_slice(&u32::try_from(size).unwrap().to_le_bytes());
    comment.extend_from_slice(&u32::try_from(plain.len()).unwrap().to_le_bytes());
    comment.extend_from_slice(&5u16.to_le_bytes());
    comment.push(b'!');
    let zip = Zip {
        comment,
        ..Zip::new(base())
    };
    let bytes = zip.build();
    assert_eq!(&bytes[..end], &plain[..end]);
    assert_eq!(refusal(bytes), Code::ArchiveUnsupported);
}

#[test]
fn a_stored_entry_with_a_descriptor_needs_its_real_size() {
    // A streaming reader cannot find the end of stored data, so it would
    // scan for a descriptor and could find one planted in the content.
    let mut planted = b"# Real\n\n".to_vec();
    planted.extend_from_slice(&0x0807_4b50u32.to_le_bytes());
    planted.extend_from_slice(&zipkit::crc32(b"# Real\n\n").to_le_bytes());
    planted.extend_from_slice(&8u32.to_le_bytes());
    planted.extend_from_slice(&8u32.to_le_bytes());
    planted.extend_from_slice(
        &Zip::new(vec![Item::stored("spaces/lab/notes/evil.md", b"# Evil\n")]).build(),
    );
    let mut smuggler = Item::stored("spaces/lab/notes/real.md", &planted);
    smuggler.descriptor = Descriptor::WithSignature;
    let (code, _, message) = refused(with(smuggler));
    assert_eq!(code, Code::ArchiveDamaged);
    assert!(message.contains("stored"), "{message}");
    // With the real sizes in the local header, as Info-ZIP writes stored
    // data to a pipe, it is fine.
    let mut honest = Item::stored("spaces/lab/notes/real.md", b"# Real\n");
    honest.descriptor = Descriptor::WithSignature;
    honest.local_compressed = Some(7);
    honest.local_size = Some(7);
    assert!(!open(with(honest)).check().refused());
}

#[test]
fn a_link_mode_is_refused_whatever_the_host() {
    for host in [0u16, 2, 5, 10, 16] {
        let mut link = Item::stored("spaces/lab/notes/link.md", b"../../../../etc/passwd");
        link.version_made = (host << 8) | 0x14;
        link.external = 0o120_777 << 16;
        assert_eq!(refusal(with(link)), Code::ArchiveLink, "host {host}");
        let mut pipe = Item::stored("spaces/lab/notes/pipe.md", b"");
        pipe.version_made = (host << 8) | 0x14;
        pipe.external = 0o010_644 << 16;
        assert_eq!(refusal(with(pipe)), Code::ArchiveSpecialFile, "host {host}");
    }
    // Unix extra fields that carry a mode or a link target.
    for id in [0x756e_u16, 0x000d] {
        let mut item = Item::stored("spaces/lab/notes/x.md", b"x");
        item.external = 0;
        let [low, high] = id.to_le_bytes();
        item.central_extra = vec![low, high, 4, 0, 0xff, 0xa1, 0, 0];
        assert_eq!(refusal(with(item)), Code::ArchiveUnsupported, "{id:#06x}");
    }
}

#[test]
fn a_file_that_cannot_be_decoded_makes_an_archive_read_only() {
    let binary = || Item::stored("spaces/lab/notes/bin.md", &[0xff, 0xfe, 0, 1]);
    let report = open(with(binary())).check();
    assert!(report.problems.iter().any(|p| p.code == Code::NotUtf8));
    assert!(!report.refused());
    assert!(report.read_only());
    assert_eq!(report.read_only_reasons(), [ReadOnly::NotRead]);
    let broken_yaml = Item::file("spaces/lab/resources/bad.yml", b"name: [unclosed\n");
    let report = open(with(broken_yaml)).check();
    assert!(report.read_only());
    // In a folder the same file is kept as it is, so it is not read-only.
    let memory = Memory::with_extra("spaces/lab/notes", "bin.md", &[0xff, 0xfe, 0, 1]);
    let report = Workspace::read(&memory, &Limits::default()).check();
    assert!(report.problems.iter().any(|p| p.code == Code::NotUtf8));
    assert!(!report.read_only());
    assert_eq!(report.read_only_reasons(), []);
}

#[test]
fn read_only_reasons_come_from_the_core() {
    let report = open(with(Item::file("README.md", b"x"))).check();
    assert_eq!(report.read_only_reasons(), [ReadOnly::NotRead]);
    let report = open(Zip::new(vec![Item::file("../x", b"x")]).build()).check();
    assert_eq!(report.read_only_reasons(), [ReadOnly::Refused]);
    let report = open(with(Item::file(
        "spaces/lab/resources/next.yml",
        b"schema: leyline/v9\nkind: resource\nid: dddddddd-0000-4000-8000-000000000003\nname: next\n",
    )))
    .check();
    assert_eq!(report.read_only_reasons(), [ReadOnly::NewerSchema]);
    assert_eq!(ReadOnly::NewerSchema.as_str(), "newer-schema");
    assert_eq!(ReadOnly::NotRead.as_str(), "not-read");
    assert_eq!(ReadOnly::Refused.as_str(), "refused");
}

#[test]
fn a_deflate_entry_with_no_bytes_is_refused() {
    // Info-ZIP calls it invalid, and a streaming reader stops listing at it,
    // so other readers would not see the same files. Writers store empty
    // files and folders, or write an empty deflate stream (`03 00`).
    let mut empty = Item::file("spaces/lab/notes/empty.md", b"");
    empty.raw = Some(Vec::new());
    assert_eq!(refusal(with(empty)), Code::ArchiveDamaged);
    let mut folder = Item::folder("spaces/lab/notes/drafts/");
    folder.method = 8;
    folder.raw = Some(Vec::new());
    assert_eq!(refusal(with(folder)), Code::ArchiveDamaged);
    // An empty deflate stream is fine.
    assert!(
        !open(with(Item::file("spaces/lab/notes/empty.md", b"")))
            .check()
            .refused()
    );
    // Zero bytes that claim content are damaged too.
    let mut claims = Item::file("spaces/lab/notes/claims.md", b"x");
    claims.raw = Some(Vec::new());
    assert_eq!(refusal(with(claims)), Code::ArchiveDamaged);
}

#[test]
fn names_collide_alike_in_an_archive_and_a_folder() {
    // `H` with a circumflex and a macron below, and the precomposed
    // lower-case `h` with a macron below plus a circumflex. They differ only
    // in case and Unicode form.
    let upper = "spaces/lab/notes/\u{124}\u{331}.md";
    let lower = "spaces/lab/notes/\u{1e96}\u{302}.md";
    let mut items = base();
    items.push(Item::file(upper, b"a"));
    items.push(Item::file(lower, b"b"));
    assert_eq!(refusal(Zip::new(items).build()), Code::ArchiveDuplicateName);
    let mut memory = Memory::with_extra("spaces/lab/notes", "\u{124}\u{331}.md", b"a");
    memory.add("spaces/lab/notes", "\u{1e96}\u{302}.md", b"b");
    let report = Workspace::read(&memory, &Limits::default()).check();
    let collisions = report
        .problems
        .iter()
        .filter(|p| p.code == Code::FileNameCollision)
        .count();
    assert_eq!(collisions, 2, "{:#?}", report.problems);
}

#[test]
fn a_file_mode_on_a_folder_name_is_refused() {
    let mut folder = Item::folder("spaces/lab/resources/");
    folder.external = 0o100_644 << 16;
    let (code, _, message) = refused(with(folder));
    assert_eq!(code, Code::ArchiveDamaged);
    assert!(message.contains("file"), "{message}");
}

#[test]
fn a_very_deep_name_does_not_overflow_the_stack() {
    // About 30 000 folders deep, the most a 16-bit name length allows.
    let mut name = "a/".repeat(30_000);
    name.push_str("x.md");
    let limits = Limits {
        max_path_length: 70_000,
        ..Limits::default()
    };
    let bytes = with(Item::stored(&name, b""));
    let report = Workspace::read_archive(bytes.clone(), &limits).check();
    assert!(!report.refused(), "{:#?}", report.problems.first());
    // The source holds the name tree; dropping it must not recurse once per
    // folder.
    let source = ArchiveSource::from_bytes(bytes, &limits).expect("valid archive");
    // `leyline.yml`, `spaces` and `a`.
    assert_eq!(source.list("").expect("root").len(), 3);
    drop(source);
}

/// A folder in memory: the base workspace, plus files.
struct Memory {
    files: std::collections::BTreeMap<String, Vec<u8>>,
}

impl Memory {
    fn with_extra(folder: &str, name: &str, data: &[u8]) -> Memory {
        let mut memory = Memory {
            files: base()
                .into_iter()
                .map(|i| (String::from_utf8(i.name).unwrap(), i.data))
                .collect(),
        };
        memory.add(folder, name, data);
        memory
    }

    fn add(&mut self, folder: &str, name: &str, data: &[u8]) {
        self.files.insert(format!("{folder}/{name}"), data.to_vec());
    }
}

impl Source for Memory {
    fn list(&self, folder: &str) -> std::io::Result<Vec<Entry>> {
        let prefix = if folder.is_empty() {
            String::new()
        } else {
            format!("{folder}/")
        };
        let mut entries: Vec<Entry> = Vec::new();
        for path in self.files.keys() {
            let Some(rest) = path.strip_prefix(&prefix) else {
                continue;
            };
            let (name, kind) = match rest.split_once('/') {
                Some((name, _)) => (name, EntryKind::Folder),
                None => (rest, EntryKind::File),
            };
            if !entries.iter().any(|e| e.name == name) {
                entries.push(Entry {
                    name: name.to_owned(),
                    kind,
                });
            }
        }
        Ok(entries)
    }

    fn read(&self, path: &str, limit: u64) -> Result<Vec<u8>, ReadError> {
        let data = self.files.get(path).ok_or(ReadError::NotRegular)?;
        if data.len() as u64 > limit {
            return Err(ReadError::TooLarge);
        }
        Ok(data.clone())
    }
}

fn find_all(haystack: &[u8], needle: &[u8]) -> Vec<usize> {
    haystack
        .windows(needle.len())
        .enumerate()
        .filter(|(_, w)| *w == needle)
        .map(|(i, _)| i)
        .collect()
}

#[test]
fn an_age_encrypted_file_is_refused_as_a_newer_format() {
    for start in [
        &b"age-encryption.org/v1\n-> scrypt abc 18\n"[..],
        b"-----BEGIN AGE ENCRYPTED FILE-----\nYWdl\n",
    ] {
        let (code, file, message) = refused(start.to_vec());
        assert_eq!(code, Code::ArchiveAgeEncrypted);
        assert!(code.refuses_archive());
        assert_eq!(file, None);
        assert!(message.contains("cannot read"), "{message}");
    }
}
