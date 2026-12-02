//! Whole workspaces from the synthetic fixtures, search, and a source that a
//! platform could supply instead of a folder.

use std::collections::BTreeMap;
use std::io;
use std::path::PathBuf;

use leyline_core::model::{Kind, Object};
use leyline_core::{Code, Entry, EntryKind, Limits, ReadError, Severity, Source, Workspace};

fn fixture(name: &str) -> Workspace {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures")
        .join(name);
    Workspace::open(&path, &Limits::default()).expect("open fixture")
}

#[test]
fn valid_workspace_has_no_problems() {
    let workspace = fixture("valid-workspace");
    let report = workspace.check();
    assert!(report.problems.is_empty(), "{:#?}", report.problems);
    assert_eq!((report.files, report.objects, report.notes), (22, 20, 2));
    let (id, name) = workspace.identity().expect("identity");
    assert_eq!(id.as_str(), "aaaaaaaa-0000-4000-8000-000000000001");
    assert_eq!(name, "Fixture workspace");
    // Every object file has a typed object.
    for document in workspace.documents() {
        if document.object_file().is_some() {
            assert!(document.object().is_some(), "{}", document.path);
        }
    }
    let router = workspace
        .documents()
        .iter()
        .find_map(|d| match d.object() {
            Some(Object::Resource(r)) if r.name == "router01" => Some((d, r)),
            _ => None,
        })
        .expect("router01");
    assert_eq!(router.0.space.as_deref(), Some("lab"));
    assert_eq!(router.1.access.len(), 3);
}

#[test]
fn broken_workspace_reports_each_problem_once() {
    let report = fixture("broken-workspace").check();
    let mut found: Vec<(String, &str)> = report
        .problems
        .iter()
        .map(|p| (p.file.clone().unwrap_or_default(), p.code.as_str()))
        .collect();
    found.sort();
    let mut expected: Vec<(String, &str)> = [
        ("README.txt", "unknown-file"),
        ("procedures/loop-1.md", "extends-cycle"),
        ("spaces/a/procedures/extends-space.md", "extends-not-shared"),
        (
            "spaces/a/procedures/no-sections.md",
            "procedure-missing-section",
        ),
        ("spaces/a/resources/actually-network.yml", "wrong-kind"),
        ("spaces/a/resources/cycle-1.yml", "parent-cycle"),
        ("spaces/a/resources/dup-1.yml", "duplicate-id"),
        ("spaces/a/resources/dup-2.yml", "duplicate-id"),
        ("spaces/a/resources/extra-field.yml", "unknown-field"),
        (
            "spaces/a/resources/kerberos-ip.yml",
            "kerberos-needs-host-name",
        ),
        (
            "spaces/a/resources/link-same-space.yml",
            "same-space-reference",
        ),
        ("spaces/a/resources/missing-parent.yml", "missing-reference"),
        ("spaces/a/resources/newer.yml", "unsupported-schema-version"),
        (
            "spaces/a/resources/parent-in-b.yml",
            "reference-outside-space",
        ),
        (
            "spaces/a/resources/route-is-space.yml",
            "wrong-reference-kind",
        ),
        ("spaces/a/routes/any-outer.yml", "nested-any-route"),
        ("spaces/a/routes/jump-not-ssh.yml", "jump-access-not-ssh"),
        ("spaces/a/routes/jump-unknown-access.yml", "unknown-access"),
        ("spaces/a/routes/loop.yml", "route-cycle"),
        ("spaces/c", "space-file-missing"),
    ]
    .into_iter()
    .map(|(f, c)| (f.to_owned(), c))
    .collect();
    expected.sort();
    assert_eq!(found, expected, "{:#?}", report.problems);
    assert!(report.read_only());
    assert_eq!(report.warnings(), 2);
    for problem in &report.problems {
        assert!(
            !problem.message.is_empty() && !problem.hint.is_empty(),
            "{problem:?}"
        );
    }
}

#[test]
fn newer_schema_is_kept_without_loss() {
    let workspace = fixture("broken-workspace");
    let document = workspace
        .documents()
        .iter()
        .find(|d| d.path == "spaces/a/resources/newer.yml")
        .expect("newer.yml");
    let file = document.object_file().expect("object file");
    assert!(file.object.is_none());
    assert_eq!(
        file.version,
        leyline_core::SchemaVersion::Unsupported("leyline/v1".to_owned())
    );
    assert_eq!(file.raw["colour"], "blue");
    assert_eq!(file.raw["name"], "newer");
}

#[test]
fn search_finds_names_ids_addresses_tags_and_text() {
    let workspace = fixture("valid-workspace");
    let fields = |query: &str| -> Vec<(String, String)> {
        workspace
            .search(query, 100)
            .matches
            .into_iter()
            .map(|m| (m.file, m.field))
            .collect()
    };
    assert!(fields("ROUTER01").contains(&(
        "spaces/lab/resources/router01.yml".to_owned(),
        "name".to_owned()
    )));
    assert_eq!(
        fields("192.0.2.1"),
        vec![(
            "spaces/lab/resources/router01.yml".to_owned(),
            "address".to_owned()
        )]
    );
    assert_eq!(
        fields("edge"),
        vec![(
            "spaces/lab/resources/router01.yml".to_owned(),
            "tags[1]".to_owned()
        )]
    );
    assert_eq!(
        fields("aaaaaaaa-0000-4000-8000-000000000031"),
        vec![(
            "spaces/hosting/resources/bastion.yml".to_owned(),
            "id".to_owned()
        )]
    );
    assert_eq!(
        fields("server01.example.com"),
        vec![(
            "spaces/lab/resources/server01.yml".to_owned(),
            "access[1].host".to_owned()
        )]
    );
    let note = workspace.search("uplink", 100);
    assert_eq!(note.matches.len(), 1);
    assert_eq!(note.matches[0].file, "spaces/lab/notes/router01.md");
    assert_eq!(note.matches[0].line, Some(3));
    assert_eq!(note.matches[0].kind.as_deref(), Some("note"));
    let procedure = workspace.search("last handshake", 100);
    assert_eq!(procedure.matches[0].kind.as_deref(), Some("procedure"));
    assert_eq!(procedure.matches[0].line, Some(20));
    assert_eq!(
        workspace.search("   ", 100),
        leyline_core::SearchResults::default()
    );
    let limited = workspace.search("e", 3);
    assert_eq!(limited.matches.len(), 3);
    assert!(limited.truncated);
}

#[test]
fn search_lines_point_at_fields() {
    let workspace = fixture("valid-workspace");
    let found = workspace.search("WebFig", 10);
    assert_eq!(found.matches.len(), 1);
    assert_eq!(found.matches[0].field, "access[2].label");
    assert_eq!(found.matches[0].line, Some(28));
}

/// A source in memory, as a sandboxed platform might supply.
struct Memory {
    files: BTreeMap<&'static str, &'static str>,
    extra: Vec<(&'static str, Entry)>,
}

impl Source for Memory {
    fn list(&self, folder: &str) -> io::Result<Vec<Entry>> {
        let prefix = if folder.is_empty() {
            String::new()
        } else {
            format!("{folder}/")
        };
        let mut names: BTreeMap<String, EntryKind> = BTreeMap::new();
        for path in self.files.keys() {
            if let Some(rest) = path.strip_prefix(&prefix) {
                match rest.split_once('/') {
                    Some((dir, _)) => names.insert(dir.to_owned(), EntryKind::Folder),
                    None => names.insert(rest.to_owned(), EntryKind::File),
                };
            }
        }
        let mut entries: Vec<Entry> = names
            .into_iter()
            .map(|(name, kind)| Entry { name, kind })
            .collect();
        entries.extend(
            self.extra
                .iter()
                .filter(|(f, _)| *f == folder)
                .map(|(_, e)| e.clone()),
        );
        Ok(entries)
    }

    fn read(&self, path: &str, limit: u64) -> Result<Vec<u8>, ReadError> {
        let text = self.files.get(path).ok_or(ReadError::NotRegular)?;
        if text.len() as u64 > limit {
            return Err(ReadError::TooLarge);
        }
        Ok(text.as_bytes().to_vec())
    }
}

const WORKSPACE: &str =
    "schema: leyline/v0\nkind: workspace\nid: cccccccc-0000-4000-8000-000000000001\nname: Memory\n";
const SPACE: &str =
    "schema: leyline/v0\nkind: space\nid: cccccccc-0000-4000-8000-000000000002\nname: Lab\n";

#[test]
fn a_platform_can_supply_its_own_source() {
    let source = Memory {
        files: [
            ("leyline.yml", WORKSPACE),
            ("spaces/lab/space.yml", SPACE),
            ("spaces/lab/notes/Plan.md", "# Plan\n"),
            ("spaces/lab/notes/plan.md", "# Plan\n"),
        ]
        .into(),
        extra: vec![
            (
                "spaces/lab/notes",
                Entry {
                    name: "bad\u{fffd}name.md".to_owned(),
                    kind: EntryKind::InvalidName,
                },
            ),
            (
                "spaces/lab",
                Entry {
                    name: "routes".to_owned(),
                    kind: EntryKind::Link {
                        target: Some("/elsewhere".to_owned()),
                    },
                },
            ),
        ],
    };
    let workspace = Workspace::read(&source, &Limits::default());
    let report = workspace.check();
    let codes: Vec<(Option<&str>, Code)> = report
        .problems
        .iter()
        .map(|p| (p.file.as_deref(), p.code))
        .collect();
    assert_eq!(
        codes,
        vec![
            (Some("spaces/lab/notes/Plan.md"), Code::FileNameCollision),
            (
                Some("spaces/lab/notes/bad\u{fffd}name.md"),
                Code::FileNameNotUtf8
            ),
            (Some("spaces/lab/notes/plan.md"), Code::FileNameCollision),
            (Some("spaces/lab/routes"), Code::LinkNotFollowed),
        ]
    );
    assert_eq!(report.problems[0].severity(), Severity::Warning);
    assert!(report.problems[3].message.contains("outside"));
    assert!(
        workspace
            .documents()
            .iter()
            .any(|d| d.object().map(Object::kind) == Some(Kind::Space))
    );
}
