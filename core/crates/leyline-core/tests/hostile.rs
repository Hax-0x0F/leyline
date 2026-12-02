//! Broken and hostile workspaces, built in a temporary folder when the test
//! runs, so the repository never holds files that its own linters reject.

use std::fs;
use std::path::Path;

use leyline_core::{Code, Limits, Workspace};
use tempfile::TempDir;

const WORKSPACE: &str = "schema: leyline/v0\nkind: workspace\nid: dddddddd-0000-4000-8000-000000000001\nname: Hostile\n";
const SPACE: &str =
    "schema: leyline/v0\nkind: space\nid: dddddddd-0000-4000-8000-000000000002\nname: Lab\n";

/// A workspace with one space, `lab`.
fn workspace() -> TempDir {
    let dir = tempfile::tempdir().expect("temp dir");
    write(dir.path(), "leyline.yml", WORKSPACE.as_bytes());
    write(dir.path(), "spaces/lab/space.yml", SPACE.as_bytes());
    dir
}

fn write(root: &Path, path: &str, bytes: &[u8]) {
    let full = root.join(path);
    fs::create_dir_all(full.parent().expect("parent")).expect("mkdir");
    fs::write(full, bytes).expect("write");
}

fn resource(id: u32) -> String {
    format!(
        "schema: leyline/v0\nkind: resource\nid: dddddddd-0000-4000-8000-{id:012x}\nname: r{id}\ntype: device\n"
    )
}

fn codes_with(root: &Path, limits: &Limits) -> Vec<(String, Code)> {
    let workspace = Workspace::open(root, limits).expect("open");
    workspace
        .check()
        .problems
        .into_iter()
        .map(|p| (p.file.unwrap_or_default(), p.code))
        .collect()
}

fn codes(root: &Path) -> Vec<(String, Code)> {
    codes_with(root, &Limits::default())
}

fn one(path: &str, code: Code) -> Vec<(String, Code)> {
    vec![(path.to_owned(), code)]
}

#[test]
fn bad_yaml() {
    let cases: &[(&str, &str, Code)] = &[
        (
            "syntax.yml",
            "schema: leyline/v0\nkind: [resource\n",
            Code::YamlSyntax,
        ),
        ("empty.yml", "", Code::YamlEmpty),
        ("list.yml", "- a\n- b\n", Code::NotAMapping),
        (
            "duplicate.yml",
            "schema: leyline/v0\nkind: resource\nkind: route\n",
            Code::YamlDuplicateKey,
        ),
        ("tag.yml", "schema: !!str leyline/v0\n", Code::YamlTag),
        (
            "documents.yml",
            "schema: leyline/v0\n---\nschema: leyline/v0\n",
            Code::YamlMultipleDocuments,
        ),
        ("no-schema.yml", "kind: resource\n", Code::SchemaMissing),
        ("no-kind.yml", "schema: leyline/v0\n", Code::KindMissing),
        (
            "odd-kind.yml",
            "schema: leyline/v0\nkind: printer\n",
            Code::UnknownKind,
        ),
        (
            "odd-schema.yml",
            "schema: something-else\nkind: resource\n",
            Code::InvalidValue,
        ),
    ];
    for (name, text, code) in cases {
        let dir = workspace();
        let path = format!("spaces/lab/resources/{name}");
        write(dir.path(), &path, text.as_bytes());
        assert_eq!(codes(dir.path()), one(&path, *code), "{name}");
    }
}

#[test]
fn yaml_bombs_are_refused_before_they_grow() {
    let dir = workspace();
    let mut bomb = String::from("schema: leyline/v0\na: &a [x, x, x, x, x, x, x, x, x, x]\n");
    for level in 1..10 {
        let previous = (b'a' + level - 1) as char;
        let name = (b'a' + level) as char;
        let alias = format!("*{previous}");
        let line = format!("{name}: &{name} [{}]\n", [alias.as_str(); 5].join(", "));
        bomb.push_str(&line);
    }
    write(dir.path(), "spaces/lab/resources/bomb.yml", bomb.as_bytes());
    for (name, depth) in [("deep.yml", 100), ("deeper.yml", 5000)] {
        let deep = format!(
            "schema: leyline/v0\nkind: resource\nx: {}{}\n",
            "[".repeat(depth),
            "]".repeat(depth)
        );
        write(
            dir.path(),
            &format!("spaces/lab/resources/{name}"),
            deep.as_bytes(),
        );
    }
    assert_eq!(
        codes(dir.path()),
        vec![
            ("spaces/lab/resources/bomb.yml".to_owned(), Code::YamlAlias),
            (
                "spaces/lab/resources/deep.yml".to_owned(),
                Code::YamlTooDeep
            ),
            (
                "spaces/lab/resources/deeper.yml".to_owned(),
                Code::YamlTooDeep
            ),
        ]
    );
}

#[test]
fn huge_and_binary_files() {
    let dir = workspace();
    let mut huge = resource(3).into_bytes();
    huge.extend(std::iter::repeat_n(b'#', 2 * 1024 * 1024));
    write(dir.path(), "spaces/lab/resources/huge.yml", &huge);
    write(
        dir.path(),
        "spaces/lab/notes/binary.md",
        &[0xff, 0xfe, 0x00, 0x41],
    );
    assert_eq!(
        codes(dir.path()),
        vec![
            ("spaces/lab/notes/binary.md".to_owned(), Code::NotUtf8),
            (
                "spaces/lab/resources/huge.yml".to_owned(),
                Code::FileTooLarge
            ),
        ]
    );
}

#[test]
fn links_are_never_followed() {
    let outside = tempfile::tempdir().expect("temp dir");
    write(outside.path(), "secret.yml", resource(9).as_bytes());
    write(outside.path(), "resources/r.yml", resource(10).as_bytes());
    let dir = workspace();
    let resources = dir.path().join("spaces/lab/resources");
    fs::create_dir_all(&resources).expect("mkdir");
    std::os::unix::fs::symlink(outside.path().join("secret.yml"), resources.join("out.yml"))
        .expect("link");
    std::os::unix::fs::symlink("../space.yml", resources.join("in.yml")).expect("link");
    std::os::unix::fs::symlink(
        outside.path().join("resources"),
        dir.path().join("spaces/lab/events"),
    )
    .expect("link");
    let workspace = Workspace::open(dir.path(), &Limits::default()).expect("open");
    let report = workspace.check();
    let found: Vec<(&str, Code)> = report
        .problems
        .iter()
        .map(|p| (p.file.as_deref().unwrap_or_default(), p.code))
        .collect();
    assert_eq!(
        found,
        vec![
            ("spaces/lab/events", Code::LinkNotFollowed),
            ("spaces/lab/resources/in.yml", Code::LinkNotFollowed),
            ("spaces/lab/resources/out.yml", Code::LinkNotFollowed),
        ]
    );
    assert!(report.problems[0].message.contains("outside"));
    assert!(!report.problems[1].message.contains("outside"));
    // Nothing from outside was read.
    assert_eq!(workspace.documents().len(), 2);
}

#[test]
fn hard_links_and_special_files_are_not_read() {
    let outside = tempfile::tempdir().expect("temp dir");
    write(outside.path(), "other.yml", resource(4).as_bytes());
    let dir = workspace();
    let resources = dir.path().join("spaces/lab/resources");
    fs::create_dir_all(&resources).expect("mkdir");
    fs::hard_link(
        outside.path().join("other.yml"),
        resources.join("linked.yml"),
    )
    .expect("hard link");
    let _socket = std::os::unix::net::UnixListener::bind(resources.join("s.yml")).expect("socket");
    assert_eq!(
        codes(dir.path()),
        vec![
            ("spaces/lab/resources/linked.yml".to_owned(), Code::HardLink),
            ("spaces/lab/resources/s.yml".to_owned(), Code::SpecialFile),
        ]
    );
}

#[test]
fn limits_stop_reading() {
    let dir = workspace();
    for id in 0..30 {
        write(
            dir.path(),
            &format!("spaces/lab/resources/r{id:02}.yml"),
            resource(100 + id).as_bytes(),
        );
    }
    let few = Limits {
        max_entries: 10,
        ..Limits::default()
    };
    let found = codes_with(dir.path(), &few);
    assert_eq!(
        found
            .iter()
            .filter(|(_, c)| *c == Code::TooManyFiles)
            .count(),
        1,
        "{found:?}"
    );

    let small = Limits {
        max_total_size: 1000,
        ..Limits::default()
    };
    let found = codes_with(dir.path(), &small);
    assert_eq!(
        found
            .iter()
            .filter(|(_, c)| *c == Code::WorkspaceTooLarge)
            .count(),
        1,
        "{found:?}"
    );

    let short = Limits {
        max_path_length: 25,
        ..Limits::default()
    };
    let found = codes_with(dir.path(), &short);
    assert_eq!(
        found
            .iter()
            .filter(|(_, c)| *c == Code::PathTooLong)
            .count(),
        30,
        "{found:?}"
    );
}

#[test]
fn deep_note_folders() {
    let dir = workspace();
    write(
        dir.path(),
        "spaces/lab/notes/a/b/c/d/e/note.md",
        b"# Deep\n",
    );
    let limits = Limits {
        max_note_depth: 3,
        ..Limits::default()
    };
    assert_eq!(
        codes_with(dir.path(), &limits),
        one("spaces/lab/notes/a/b/c", Code::TooDeep)
    );
}

#[test]
fn layout_problems() {
    let dir = tempfile::tempdir().expect("temp dir");
    write(
        dir.path(),
        "spaces/lab/resources/r.yaml",
        resource(5).as_bytes(),
    );
    write(
        dir.path(),
        "spaces/lab/procedures/plain.md",
        b"# No front matter\n",
    );
    write(dir.path(), "spaces/lab/space.yml", SPACE.as_bytes());
    fs::create_dir_all(dir.path().join(".git")).expect("mkdir");
    write(dir.path(), ".git/config", b"[core]\n");
    let found = codes(dir.path());
    assert_eq!(
        found,
        vec![
            (String::new(), Code::WorkspaceFileMissing),
            (
                "spaces/lab/procedures/plain.md".to_owned(),
                Code::FrontMatterMissing
            ),
            ("spaces/lab/resources/r.yaml".to_owned(), Code::UnknownFile),
        ]
    );
}

#[test]
fn a_missing_folder_is_an_error() {
    let dir = tempfile::tempdir().expect("temp dir");
    assert!(Workspace::open(&dir.path().join("missing"), &Limits::default()).is_err());
    write(dir.path(), "file.yml", WORKSPACE.as_bytes());
    assert!(Workspace::open(&dir.path().join("file.yml"), &Limits::default()).is_err());
}

/// macOS writes `._name` next to `name` on FAT, exFAT and some network
/// shares. Next to an existing file it is skipped; alone it is still read.
#[test]
fn apple_double_files_next_to_a_file_are_skipped() {
    let dir = workspace();
    write(dir.path(), "spaces/lab/notes/a.md", b"# A\n");
    write(
        dir.path(),
        "spaces/lab/notes/._a.md",
        b"\x00\x05\x16\x07\xff",
    );
    write(
        dir.path(),
        "spaces/lab/notes/._b.md",
        b"\x00\x05\x16\x07\xff",
    );
    assert_eq!(
        codes(dir.path()),
        one("spaces/lab/notes/._b.md", Code::NotUtf8)
    );
}
