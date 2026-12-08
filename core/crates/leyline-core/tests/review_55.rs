//! Review of issue #55: cases where a save of a space or resource changes
//! more than the person changed, or refuses where it should not. Each test
//! states what ADR 0023 promises; a failing test is a finding.

use std::fs;
use std::path::Path;

use leyline_core::model::Object;
use leyline_core::{
    Base, FolderSource, Limits, ObjectChange, ObjectForm, ResourceForm, SavedObject, SecretCheck,
    Version, Workspace, WriteError,
};
use tempfile::TempDir;

const WORKSPACE: &str = "schema: leyline/v0\nkind: workspace\nid: dddddddd-0000-4000-8000-000000000001\nname: Objects\n";
const SPACE: &str =
    "schema: leyline/v0\nkind: space\nid: dddddddd-0000-4000-8000-000000000002\nname: Lab\n";
const PATH: &str = "spaces/lab/resources/r.yml";
const HEAD: &str = "schema: leyline/v0\nkind: resource\nid: dddddddd-0000-4000-8000-000000000010\nname: r\ntype: device\n";

fn dir_with(resource: &str) -> TempDir {
    let dir = tempfile::tempdir().expect("temp dir");
    put(dir.path(), "leyline.yml", WORKSPACE);
    put(dir.path(), "spaces/lab/space.yml", SPACE);
    put(dir.path(), PATH, resource);
    dir
}

fn put(root: &Path, path: &str, text: &str) {
    let full = root.join(path);
    fs::create_dir_all(full.parent().expect("parent")).expect("mkdir");
    fs::write(full, text).expect("write");
}

fn read(root: &Path, path: &str) -> String {
    fs::read_to_string(root.join(path)).expect("read")
}

fn edit(root: &Path, change: impl FnOnce(&mut ResourceForm)) -> Result<SavedObject, WriteError> {
    let folder = FolderSource::open(root).expect("open");
    let workspace = Workspace::read(&folder, &Limits::default());
    assert!(
        workspace.check().passed(),
        "{:?}",
        workspace.check().problems
    );
    let document = workspace.document(PATH).expect("document");
    let Some(Object::Resource(resource)) = document.object() else {
        panic!("not a resource");
    };
    let mut form = ResourceForm::of(resource);
    let version: Version = document.version;
    change(&mut form);
    workspace.save_object(
        &folder,
        &ObjectChange {
            path: PATH,
            form: ObjectForm::Resource(&form),
            base: Base::Read(version),
            secrets: SecretCheck::Look,
        },
        &Limits::default(),
    )
}

/// ADR 0023: "Only the text of the values that change is replaced." An
/// empty list written by hand is not a value the person changed.
#[test]
fn an_unrelated_save_keeps_an_empty_tag_list() {
    let text = format!("{HEAD}address: 192.0.2.1\ntags: []\n");
    let dir = dir_with(&text);
    edit(dir.path(), |f| f.address = Some("192.0.2.2".to_owned())).expect("saved");
    assert_eq!(
        read(dir.path(), PATH),
        text.replace("192.0.2.1", "192.0.2.2")
    );
}

/// ADR 0023: "A comment on a line of its own stays, also above a removed
/// item." A comment inside a removed access entry is lost.
#[test]
fn a_comment_on_its_own_line_inside_a_removed_entry_stays() {
    let text = format!(
        "{HEAD}access:\n  - id: ssh\n    protocol: ssh\n    # Port 22 is closed from the VPN; ask the owner.\n    port: 2222\n  - id: web\n    protocol: web\n    url: https://r.example.com/\n"
    );
    let dir = dir_with(&text);
    edit(dir.path(), |f| {
        f.access.remove(0);
    })
    .expect("saved");
    assert!(
        read(dir.path(), PATH).contains("# Port 22 is closed"),
        "{}",
        read(dir.path(), PATH)
    );
}

/// A secret-looking value in a field that the form does not show, such as
/// `facts`, blocks every save of the resource, and the shell can only name
/// a field that is not in the form.
#[test]
fn a_suspect_in_a_field_the_form_does_not_show_does_not_block_other_changes() {
    let text = format!("{HEAD}address: 192.0.2.1\nfacts:\n  banner: \"password: Xk7#mP2q\"\n");
    let dir = dir_with(&text);
    match edit(dir.path(), |f| f.address = Some("192.0.2.2".to_owned())) {
        Ok(_) => {}
        Err(WriteError::SuspectedSecretFields(found)) => {
            panic!("blocked by fields the person did not change: {found:?}")
        }
        Err(other) => panic!("{other:?}"),
    }
}

/// A file with mixed line breaks (mostly CR LF) stays CR LF after an edit
/// adds lines.
#[test]
fn added_lines_follow_the_files_breaks_when_mixed() {
    let text = format!("{HEAD}address: 192.0.2.1\n").replace('\n', "\r\n") + "tags: [a]\n";
    let dir = dir_with(&text);
    edit(dir.path(), |f| f.platform = Some("routeros".to_owned())).expect("saved");
    let after = read(dir.path(), PATH);
    let lf_only = after.matches('\n').count() - after.matches("\r\n").count();
    assert!(lf_only <= 1, "{after:?}");
}

/// Exploration: prints what happens to hand-written shapes. Not a finding
/// by itself; run with --nocapture --ignored.
#[test]
#[ignore = "exploration"]
#[allow(clippy::all, clippy::pedantic)]
fn explore_shapes() {
    use leyline_core::AccessForm;
    use leyline_core::model::Protocol;
    let long = "x".repeat(100_000);
    let cases: Vec<(&str, String, Box<dyn Fn(&mut ResourceForm)>)> = vec![
        (
            "4-space list, add port",
            format!("{HEAD}access:\n    - id: ssh\n      protocol: ssh\n"),
            Box::new(|f| f.access[0].port = Some(2222)),
        ),
        (
            "unindented list, add entry",
            format!("{HEAD}access:\n- id: ssh\n  protocol: ssh\ntags: [a]\n"),
            Box::new(|f| f.access.push(AccessForm::new(Protocol::Ssh))),
        ),
        (
            "quoted key",
            format!("{HEAD}\"address\": 192.0.2.1\n"),
            Box::new(|f| f.address = Some("192.0.2.2".into())),
        ),
        (
            "space before colon",
            format!("{HEAD}address : 192.0.2.1\n"),
            Box::new(|f| f.address = Some("192.0.2.2".into())),
        ),
        (
            "doc markers, add field",
            format!("---\n{HEAD}address: 192.0.2.1\n...\n"),
            Box::new(|f| f.platform = Some("routeros".into())),
        ),
        (
            "trailing comments, add field",
            format!("{HEAD}address: 192.0.2.1\n# end\n# of file\n"),
            Box::new(|f| f.platform = Some("routeros".into())),
        ),
        (
            "item on next line",
            format!("{HEAD}access:\n  -\n    id: ssh\n    protocol: ssh\n"),
            Box::new(|f| f.access[0].port = Some(2222)),
        ),
        (
            "flow item + comment, add port",
            format!("{HEAD}access:\n  - {{id: ssh, protocol: ssh}}  # main\n"),
            Box::new(|f| f.access[0].port = Some(2222)),
        ),
        (
            "tab before comment",
            format!("{HEAD}address: 192.0.2.1\t# x\n"),
            Box::new(|f| f.address = Some("192.0.2.2".into())),
        ),
        (
            "long line",
            format!("{HEAD}model: {long}\n"),
            Box::new(|f| f.address = Some("192.0.2.2".into())),
        ),
        (
            "emoji name",
            format!("{HEAD}model: \"żółw 🐢 e\u{301}\"  # x\n"),
            Box::new(|f| f.model = Some("🐢🐢".into())),
        ),
        (
            "empty flow tags + comment",
            format!("{HEAD}tags: [] # none\n"),
            Box::new(|f| f.tags = vec!["a".into()]),
        ),
        (
            "no final newline, comment",
            format!("{HEAD}tags: [a] # x"),
            Box::new(|f| f.platform = Some("routeros".into())),
        ),
        (
            "remove only entry, comment after",
            format!("{HEAD}access:\n  - id: ssh\n    protocol: ssh\n  # trailing\ntags: [a]\n"),
            Box::new(|f| {
                f.access.clear();
            }),
        ),
        (
            "remove first field of item",
            format!("{HEAD}access:\n  - label: x\n    id: ssh\n    protocol: ssh\n"),
            Box::new(|f| f.access[0].label = None),
        ),
        (
            "plain multi-line description-like",
            format!("{HEAD}model: one\n  two\naddress: 192.0.2.1\n"),
            Box::new(|f| f.model = Some("three".into())),
        ),
        (
            "login flow -> personal",
            format!(
                "{HEAD}access:\n  - id: ssh\n    protocol: ssh\n    login: {{account: shared, user: a}}\n"
            ),
            Box::new(|f| {
                f.access[0].login = Some(leyline_core::model::Login::Personal {
                    slot: "admin".into(),
                    method: None,
                })
            }),
        ),
        (
            "login block -> remove user",
            format!(
                "{HEAD}access:\n  - id: ssh\n    protocol: ssh\n    login:\n      account: shared\n      user: a  # who\n      # the key\n      key: {{provider: local, slot: k}}\n"
            ),
            Box::new(|f| {
                if let Some(leyline_core::model::Login::Shared { user, .. }) =
                    &mut f.access[0].login
                {
                    *user = None;
                }
            }),
        ),
        (
            "tags block w/ comments, remove middle",
            format!("{HEAD}tags:\n  - a\n  # about b\n  - b # bee\n  - c\n"),
            Box::new(|f| {
                f.tags.remove(1);
            }),
        ),
        (
            "dup tags, add one",
            format!("{HEAD}tags: [a, a]\n"),
            Box::new(|f| f.tags.push("b".into())),
        ),
        (
            "address plain -> 'yes'",
            format!("{HEAD}address: 192.0.2.1\n"),
            Box::new(|f| f.address = Some("yes".into())),
        ),
        (
            "name with leading #",
            format!("{HEAD}address: 192.0.2.1\n"),
            Box::new(|f| f.name = "#1 router: core".into()),
        ),
        (
            "name with newline",
            format!("{HEAD}address: 192.0.2.1\n"),
            Box::new(|f| f.name = "a\nb".into()),
        ),
        (
            "single quoted name newline",
            format!("{HEAD}").replace("name: r", "name: 'r'"),
            Box::new(|f| f.name = "a\nb".into()),
        ),
        (
            "indent-0 nested map",
            format!(
                "{HEAD}access:\n  - id: ssh\n    protocol: ssh\n    login:\n        account: personal\n        slot: a\n"
            ),
            Box::new(|f| {
                f.access[0].login = Some(leyline_core::model::Login::Personal {
                    slot: "b".into(),
                    method: Some(leyline_core::model::LoginMethod::Key),
                })
            }),
        ),
    ];
    for (name, text, change) in cases {
        let dir = dir_with(&text);
        let folder = FolderSource::open(dir.path()).expect("open");
        let workspace = Workspace::read(&folder, &Limits::default());
        if !workspace.check().passed() {
            println!(
                "== {name}: SETUP INVALID {:?}",
                workspace
                    .check()
                    .problems
                    .iter()
                    .map(|p| &p.message)
                    .collect::<Vec<_>>()
            );
            continue;
        }
        let result = edit(dir.path(), |f| change(f));
        let after = read(dir.path(), PATH);
        let shown = if after.len() > 400 {
            format!("{}…", &after[..400])
        } else {
            after.clone()
        };
        match result {
            Ok(_) => println!("== {name}: OK\n{shown}"),
            Err(e) => println!("== {name}: ERR {e:?}"),
        }
    }
}
