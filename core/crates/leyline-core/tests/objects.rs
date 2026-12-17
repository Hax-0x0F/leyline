//! Writing spaces and resources with their access entries
//! (`Workspace::save_object`, ADR 0023), on folders built when the test
//! runs. The minimal edit itself has unit tests in `src/yaml_edit.rs`.

use std::fs;
use std::path::Path;

use leyline_core::model::{
    Id, KeyRef, Link, Login, Object, Protocol, ProtocolDefaults, Relation, ResourceType, SecretRef,
    Status,
};
use leyline_core::{
    AccessForm, Base, Code, ConflictKind, FolderSource, Limits, NotAnObject, NotEditable,
    NotWritable, ObjectChange, ObjectForm, ReadOnly, ResourceForm, SavedObject, SecretCheck,
    SpaceForm, Version, Workspace, WriteError,
};
use tempfile::TempDir;

const WORKSPACE: &str = "schema: leyline/v0\nkind: workspace\nid: dddddddd-0000-4000-8000-000000000001\nname: Objects\n";
const SPACE: &str = "\
# The lab.
schema: leyline/v0
kind: space
id: dddddddd-0000-4000-8000-000000000002
name: Lab   # short
defaults:
  ssh:
    login: {account: personal, slot: admin}
";
const ROUTE: &str = "schema: leyline/v0\nkind: route\nid: dddddddd-0000-4000-8000-000000000003\nname: Direct\ntype: direct\n";
const RESOURCE_PATH: &str = "spaces/lab/resources/router01.yml";
const RESOURCE: &str = "\
# Edge router; see the notes.
schema: leyline/v0
kind: resource
id: dddddddd-0000-4000-8000-000000000010
name: router01
type: device
platform: routeros  # 7.x
address: 192.0.2.1
facts:
  firmware: \"7.24.7\"
access:
  - id: ssh
    protocol: ssh
    login:
      account: shared
      user: backup
      key: {provider: ssh-agent, fingerprint: \"SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\"}
  # The web panel.
  - id: panel
    label: 'Panel'
    protocol: web
    url: https://router01.example.com:8443/
    identity:
      tls_spki: [\"sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\"]
tags: [edge]
";

fn put(root: &Path, path: &str, bytes: &[u8]) {
    let full = root.join(path);
    fs::create_dir_all(full.parent().expect("parent")).expect("mkdir");
    fs::write(full, bytes).expect("write");
}

fn workspace_dir() -> TempDir {
    let dir = tempfile::tempdir().expect("temp dir");
    put(dir.path(), "leyline.yml", WORKSPACE.as_bytes());
    put(dir.path(), "spaces/lab/space.yml", SPACE.as_bytes());
    put(dir.path(), "spaces/lab/routes/direct.yml", ROUTE.as_bytes());
    put(dir.path(), RESOURCE_PATH, RESOURCE.as_bytes());
    dir
}

fn open(root: &Path) -> (FolderSource, Workspace) {
    let folder = FolderSource::open(root).expect("open");
    let workspace = Workspace::read(&folder, &Limits::default());
    assert!(
        workspace.check().passed(),
        "{:?}",
        workspace.check().problems
    );
    (folder, workspace)
}

fn read(root: &Path, path: &str) -> String {
    fs::read_to_string(root.join(path)).expect("read")
}

fn resource_form(workspace: &Workspace, path: &str) -> (ResourceForm, Version) {
    let document = workspace.document(path).expect("document");
    let Some(Object::Resource(resource)) = document.object() else {
        panic!("not a resource");
    };
    (ResourceForm::of(resource), document.version)
}

fn space_form(workspace: &Workspace, path: &str) -> (SpaceForm, Version) {
    let document = workspace.document(path).expect("document");
    let Some(Object::Space(space)) = document.object() else {
        panic!("not a space");
    };
    (SpaceForm::of(space), document.version)
}

fn save(
    root: &Path,
    path: &str,
    form: ObjectForm<'_>,
    base: Base,
) -> Result<SavedObject, WriteError> {
    let folder = FolderSource::open(root).expect("open");
    let workspace = Workspace::read(&folder, &Limits::default());
    workspace.save_object(
        &folder,
        &ObjectChange {
            path,
            form,
            base,
            secrets: SecretCheck::Look,
        },
        &Limits::default(),
    )
}

fn edit_resource(
    root: &Path,
    change: impl FnOnce(&mut ResourceForm),
) -> Result<SavedObject, WriteError> {
    let (_, workspace) = open(root);
    let (mut form, version) = resource_form(&workspace, RESOURCE_PATH);
    change(&mut form);
    save(
        root,
        RESOURCE_PATH,
        ObjectForm::Resource(&form),
        Base::Read(version),
    )
}

fn new_resource(name: &str) -> ResourceForm {
    ResourceForm {
        name: name.to_owned(),
        resource_type: ResourceType::Device,
        description: None,
        colour: None,
        category: None,
        platform: None,
        version: None,
        model: None,
        serial: None,
        status: Status::Active,
        location: None,
        parent: None,
        address: Some("192.0.2.30".to_owned()),
        tags: Vec::new(),
        access: vec![AccessForm {
            login: Some(Login::Personal {
                slot: "admin".to_owned(),
                method: None,
            }),
            ..AccessForm::new(Protocol::Ssh)
        }],
        links: Vec::new(),
    }
}

/// Temporary files left anywhere in the workspace.
fn no_leftovers(root: &Path) {
    let mut stack = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        for entry in fs::read_dir(&dir).expect("list") {
            let entry = entry.expect("entry");
            let name = entry.file_name().to_string_lossy().into_owned();
            assert!(!name.starts_with(".leyline-"), "left {name}");
            if entry.file_type().expect("type").is_dir() {
                stack.push(entry.path());
            }
        }
    }
}

fn is_uuid(text: &str) -> bool {
    text.len() == 36
        && text.char_indices().all(|(i, c)| {
            if [8, 13, 18, 23].contains(&i) {
                c == '-'
            } else {
                c.is_ascii_digit() || ('a'..='f').contains(&c)
            }
        })
}

#[test]
fn a_changed_resource_keeps_comments_key_order_and_quoting() {
    let dir = workspace_dir();
    let saved = edit_resource(dir.path(), |form| {
        form.name = "router02".to_owned();
        form.address = Some("192.0.2.2".to_owned());
        form.access[1].label = Some("Panel, new".to_owned());
        form.access[0].port = Some(2222);
    })
    .expect("saved");
    let expected = RESOURCE
        .replace("name: router01", "name: router02")
        .replace("address: 192.0.2.1", "address: 192.0.2.2")
        .replace("label: 'Panel'", "label: 'Panel, new'")
        .replace(
            "AAAAAAAAAAA\"}\n  # The web panel.",
            "AAAAAAAAAAA\"}\n    port: 2222\n  # The web panel.",
        );
    assert_eq!(read(dir.path(), RESOURCE_PATH), expected);
    assert_eq!(saved.version, Version::of(expected.as_bytes()));
    assert_eq!(saved.id.as_str(), "dddddddd-0000-4000-8000-000000000010");
    assert_eq!(saved.access, ["ssh", "panel"]);
    no_leftovers(dir.path());
}

#[test]
fn reading_after_a_write_gives_the_intended_object() {
    let dir = workspace_dir();
    let mut wanted = None;
    let saved = edit_resource(dir.path(), |form| {
        form.platform = None;
        form.tags = vec!["edge".to_owned(), "office".to_owned()];
        form.status = Status::Planned;
        form.access[0].login = Some(Login::Shared {
            user: Some("backup".to_owned()),
            secret: Some(SecretRef::Vaultwarden {
                item: Id("33333333-3333-4333-8333-333333333301".to_owned()),
                field: None,
            }),
            key: Some(KeyRef::Local {
                slot: "personal-key".to_owned(),
            }),
        });
        form.access.remove(1);
        form.access.push(AccessForm {
            route: Some(Id("dddddddd-0000-4000-8000-000000000003".to_owned())),
            emergency: true,
            login: Some(Login::Shared {
                user: Some("root".to_owned()),
                secret: None,
                key: None,
            }),
            ..AccessForm::new(Protocol::Ssh)
        });
        wanted = Some(form.clone());
    })
    .expect("saved");
    let mut wanted = wanted.expect("form");
    wanted.access[1].id = Some("ssh-2".to_owned());
    assert_eq!(saved.access, ["ssh", "ssh-2"]);
    assert!(saved.workspace.check().passed());
    let (read_back, version) = resource_form(&saved.workspace, RESOURCE_PATH);
    assert_eq!(read_back, wanted);
    assert_eq!(version, saved.version);
    // Fields that the form does not show stay as they were.
    let text = read(dir.path(), RESOURCE_PATH);
    assert!(text.contains("facts:\n  firmware: \"7.24.7\"\n"), "{text}");
    assert!(
        text.starts_with("# Edge router; see the notes.\n"),
        "{text}"
    );
    // A comment on its own line stays, even above a removed entry.
    assert!(
        text.contains("  # The web panel.\n  - id: ssh-2\n"),
        "{text}"
    );
}

#[test]
fn a_new_resource_has_new_ids_and_a_fixed_order() {
    let dir = workspace_dir();
    let (_, workspace) = open(dir.path());
    let path = workspace
        .suggest_resource_path("lab", "Switch 01", &Limits::default())
        .expect("path");
    assert_eq!(path, "spaces/lab/resources/Switch 01.yml");
    let form = new_resource("Switch 01");
    let saved = save(dir.path(), &path, ObjectForm::Resource(&form), Base::New).expect("saved");
    assert!(is_uuid(saved.id.as_str()), "{}", saved.id);
    assert_eq!(saved.access, ["ssh"]);
    assert_eq!(
        read(dir.path(), &path),
        format!(
            "schema: leyline/v0\nkind: resource\nid: {}\nname: Switch 01\ntype: device\n\
             address: 192.0.2.30\naccess:\n  - id: ssh\n    protocol: ssh\n    login:\n      \
             account: personal\n      slot: admin\n",
            saved.id
        )
    );
    assert!(saved.workspace.check().passed());

    // A second one gets another id, and the next free name.
    let again = saved
        .workspace
        .suggest_resource_path("lab", "Switch 01", &Limits::default())
        .expect("path");
    assert_eq!(again, "spaces/lab/resources/Switch 01 2.yml");
    let second = save(dir.path(), &again, ObjectForm::Resource(&form), Base::New).expect("saved");
    assert_ne!(second.id, saved.id);
}

#[test]
fn a_new_space_makes_its_folder_and_gets_a_new_id() {
    let dir = workspace_dir();
    let (_, workspace) = open(dir.path());
    let path = workspace
        .suggest_space_path("Lab", &Limits::default())
        .expect("path");
    assert_eq!(path, "spaces/Lab 2/space.yml");
    let form = SpaceForm {
        name: "Office".to_owned(),
        description: Some("The office: printers, the router and the NAS.".to_owned()),
        colour: None,
        tags: vec!["office".to_owned()],
        ..SpaceForm::default()
    };
    let saved = save(
        dir.path(),
        "spaces/office/space.yml",
        ObjectForm::Space(&form),
        Base::New,
    )
    .expect("saved");
    assert!(is_uuid(saved.id.as_str()));
    assert_eq!(
        read(dir.path(), "spaces/office/space.yml"),
        format!(
            "schema: leyline/v0\nkind: space\nid: {}\nname: Office\n\
             description: \"The office: printers, the router and the NAS.\"\ntags:\n  - office\n",
            saved.id
        )
    );
    let (read_back, _) = space_form(&saved.workspace, "spaces/office/space.yml");
    assert_eq!(read_back, form);
}

#[test]
fn a_changed_space_keeps_its_comments() {
    let dir = workspace_dir();
    let (_, workspace) = open(dir.path());
    let (mut form, version) = space_form(&workspace, "spaces/lab/space.yml");
    form.name = "Lab two".to_owned();
    form.defaults.ssh = Some(ProtocolDefaults {
        login: Some(Login::Personal {
            slot: "ops".to_owned(),
            method: None,
        }),
        port: Some(2222),
        route: None,
    });
    save(
        dir.path(),
        "spaces/lab/space.yml",
        ObjectForm::Space(&form),
        Base::Read(version),
    )
    .expect("saved");
    assert_eq!(
        read(dir.path(), "spaces/lab/space.yml"),
        SPACE
            .replace("name: Lab   #", "name: Lab two   #")
            .replace("slot: admin}\n", "slot: ops}\n    port: 2222\n")
    );
}

#[test]
fn a_byte_order_mark_and_cr_lf_breaks_are_kept() {
    let dir = workspace_dir();
    let mut bytes = b"\xef\xbb\xbf".to_vec();
    bytes.extend_from_slice(RESOURCE.replace('\n', "\r\n").as_bytes());
    put(dir.path(), RESOURCE_PATH, &bytes);
    edit_resource(dir.path(), |form| form.name = "router02".to_owned()).expect("saved");
    let mut expected = b"\xef\xbb\xbf".to_vec();
    expected.extend_from_slice(
        RESOURCE
            .replace("name: router01", "name: router02")
            .replace('\n', "\r\n")
            .as_bytes(),
    );
    assert_eq!(
        fs::read(dir.path().join(RESOURCE_PATH)).expect("read"),
        expected
    );
}

#[test]
fn a_changed_file_is_a_conflict_and_nothing_is_overwritten() {
    let dir = workspace_dir();
    let (_, workspace) = open(dir.path());
    let (mut form, version) = resource_form(&workspace, RESOURCE_PATH);
    form.name = "mine".to_owned();
    let theirs = RESOURCE.replace("router01", "theirs");
    put(dir.path(), RESOURCE_PATH, theirs.as_bytes());
    let folder = FolderSource::open(dir.path()).expect("open");
    let result = workspace.save_object(
        &folder,
        &ObjectChange {
            path: RESOURCE_PATH,
            form: ObjectForm::Resource(&form),
            base: Base::Read(version),
            secrets: SecretCheck::Look,
        },
        &Limits::default(),
    );
    match result {
        Err(WriteError::Conflict(conflict)) => {
            assert_eq!(conflict.kind, ConflictKind::Changed);
            assert_eq!(conflict.current, Some(Version::of(theirs.as_bytes())));
        }
        other => panic!("expected a conflict, got {other:?}"),
    }
    assert_eq!(read(dir.path(), RESOURCE_PATH), theirs);
    no_leftovers(dir.path());
}

#[test]
fn a_vanished_file_is_a_conflict() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let (form, version) = resource_form(&workspace, RESOURCE_PATH);
    fs::remove_file(dir.path().join(RESOURCE_PATH)).expect("remove");
    let result = workspace.save_object(
        &folder,
        &ObjectChange {
            path: RESOURCE_PATH,
            form: ObjectForm::Resource(&form),
            base: Base::Read(version),
            secrets: SecretCheck::Look,
        },
        &Limits::default(),
    );
    assert!(
        matches!(&result, Err(WriteError::Conflict(c)) if c.kind == ConflictKind::Removed),
        "{result:?}"
    );
    assert!(!dir.path().join(RESOURCE_PATH).exists());
}

#[test]
fn a_file_that_appeared_is_a_conflict() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let path = "spaces/lab/resources/new.yml";
    put(dir.path(), path, b"someone else's\n");
    let form = new_resource("new");
    let result = workspace.save_object(
        &folder,
        &ObjectChange {
            path,
            form: ObjectForm::Resource(&form),
            base: Base::New,
            secrets: SecretCheck::Look,
        },
        &Limits::default(),
    );
    assert!(
        matches!(&result, Err(WriteError::Conflict(c)) if c.kind == ConflictKind::Exists),
        "{result:?}"
    );
    assert_eq!(read(dir.path(), path), "someone else's\n");

    // A new space where one appeared, too.
    let space = SpaceForm {
        name: "Late".to_owned(),
        ..SpaceForm::default()
    };
    put(dir.path(), "spaces/late/space.yml", b"theirs\n");
    let result = workspace.save_object(
        &folder,
        &ObjectChange {
            path: "spaces/late/space.yml",
            form: ObjectForm::Space(&space),
            base: Base::New,
            secrets: SecretCheck::Look,
        },
        &Limits::default(),
    );
    assert!(
        matches!(&result, Err(WriteError::Conflict(c)) if c.kind == ConflictKind::Exists),
        "{result:?}"
    );
    no_leftovers(dir.path());
}

#[test]
fn a_form_from_another_version_than_the_workspace_read_is_a_conflict() {
    let dir = workspace_dir();
    let (_, workspace) = open(dir.path());
    let (form, _) = resource_form(&workspace, RESOURCE_PATH);
    let result = save(
        dir.path(),
        RESOURCE_PATH,
        ObjectForm::Resource(&form),
        Base::Read(Version::of(b"another version")),
    );
    assert!(
        matches!(&result, Err(WriteError::Conflict(c)) if c.kind == ConflictKind::Changed),
        "{result:?}"
    );
}

#[test]
fn a_read_only_workspace_and_a_leyline_file_refuse() {
    let dir = workspace_dir();
    put(
        dir.path(),
        "spaces/lab/resources/future.yml",
        b"schema: leyline/v0\nkind: resource\nid: dddddddd-0000-4000-8000-000000000099\nname: f\ntype: device\nfuture: 1\n",
    );
    let folder = FolderSource::open(dir.path()).expect("open");
    let workspace = Workspace::read(&folder, &Limits::default());
    let (form, version) = resource_form(&workspace, RESOURCE_PATH);
    let change = ObjectChange {
        path: RESOURCE_PATH,
        form: ObjectForm::Resource(&form),
        base: Base::Read(version),
        secrets: SecretCheck::Look,
    };
    let result = workspace.save_object(&folder, &change, &Limits::default());
    assert!(matches!(
        result,
        Err(WriteError::NotWritable(NotWritable::ReadOnly(reasons))) if reasons == [ReadOnly::NewerSchema]
    ));

    let archive = Workspace::read_archive(b"not a zip".to_vec(), &Limits::default());
    let result = archive.save_object(&folder, &change, &Limits::default());
    assert!(matches!(
        result,
        Err(WriteError::NotWritable(NotWritable::Archive))
    ));
    assert_eq!(read(dir.path(), RESOURCE_PATH), RESOURCE);
}

#[test]
fn a_generated_resource_is_refused() {
    let dir = workspace_dir();
    let generated = "spaces/lab/resources/vm.yml";
    put(
        dir.path(),
        generated,
        b"schema: leyline/v0\nkind: resource\nid: dddddddd-0000-4000-8000-000000000020\nname: vm01\ntype: device\nsource:\n  system: inventory\n  key: vm-01\n",
    );
    let (_, workspace) = open(dir.path());
    let (mut form, version) = resource_form(&workspace, generated);
    form.name = "renamed".to_owned();
    let result = save(
        dir.path(),
        generated,
        ObjectForm::Resource(&form),
        Base::Read(version),
    );
    assert!(
        matches!(result, Err(WriteError::NotEditable(NotEditable::Generated))),
        "{result:?}"
    );
    assert!(read(dir.path(), generated).contains("name: vm01\n"));
}

#[test]
fn an_invalid_result_is_refused_with_the_diagnostics() {
    let dir = workspace_dir();
    // A web entry needs a URL.
    let result = edit_resource(dir.path(), |form| form.access[1].url = None);
    match result {
        Err(WriteError::Invalid(errors)) => {
            assert!(
                errors.iter().any(|e| e.code == Code::MissingField),
                "{errors:?}"
            );
            assert!(
                errors
                    .iter()
                    .all(|e| e.file.as_deref() == Some(RESOURCE_PATH))
            );
        }
        other => panic!("expected the diagnostics, got {other:?}"),
    }
    // A route that no object has: a check of the whole workspace.
    let result = edit_resource(dir.path(), |form| {
        form.access[0].route = Some(Id("dddddddd-0000-4000-8000-0000000000ff".to_owned()));
    });
    assert!(
        matches!(&result, Err(WriteError::Invalid(e)) if e.iter().any(|e| e.code == Code::MissingReference)),
        "{result:?}"
    );
    // An empty name, and a new resource with a bad address.
    let result = edit_resource(dir.path(), |form| form.name = String::new());
    assert!(matches!(result, Err(WriteError::Invalid(_))), "{result:?}");
    let mut form = new_resource("bad");
    form.address = Some("-oProxyCommand=x".to_owned());
    let result = save(
        dir.path(),
        "spaces/lab/resources/bad.yml",
        ObjectForm::Resource(&form),
        Base::New,
    );
    assert!(matches!(result, Err(WriteError::Invalid(_))), "{result:?}");
    assert!(!dir.path().join("spaces/lab/resources/bad.yml").exists());
    assert_eq!(read(dir.path(), RESOURCE_PATH), RESOURCE);
    no_leftovers(dir.path());
}

#[test]
fn a_suspected_secret_waits_for_a_choice() {
    let dir = workspace_dir();
    let result = edit_resource(dir.path(), |form| {
        form.access[1].label = Some("admin password: Xk7#mP2q".to_owned());
    });
    match result {
        Err(WriteError::SuspectedSecretFields(found)) => {
            assert_eq!(found.len(), 1);
            assert_eq!(found[0].field, "/access/1/label");
            assert_eq!(found[0].line, 1);
            assert!(found[0].in_form);
        }
        other => panic!("expected suspected secrets, got {other:?}"),
    }
    assert_eq!(read(dir.path(), RESOURCE_PATH), RESOURCE);

    // The person chose to save anyway.
    let (_, workspace) = open(dir.path());
    let (mut form, version) = resource_form(&workspace, RESOURCE_PATH);
    form.access[1].label = Some("admin password: Xk7#mP2q".to_owned());
    let folder = FolderSource::open(dir.path()).expect("open");
    workspace
        .save_object(
            &folder,
            &ObjectChange {
                path: RESOURCE_PATH,
                form: ObjectForm::Resource(&form),
                base: Base::Read(version),
                secrets: SecretCheck::Accepted,
            },
            &Limits::default(),
        )
        .expect("saved");
    assert!(read(dir.path(), RESOURCE_PATH).contains("label: 'admin password: Xk7#mP2q'"));
}

#[test]
fn vault_references_raise_no_alarm() {
    let dir = workspace_dir();
    edit_resource(dir.path(), |form| {
        form.access[1].login = Some(Login::Shared {
            user: Some("operator".to_owned()),
            secret: Some(SecretRef::Keepass {
                database: "lab".to_owned(),
                entry: Id("22222222-2222-4222-8222-222222222201".to_owned()),
                field: Some("Password".to_owned()),
            }),
            key: None,
        });
    })
    .expect("saved");
}

#[test]
fn a_flow_value_over_several_lines_is_refused() {
    let dir = workspace_dir();
    put(
        dir.path(),
        RESOURCE_PATH,
        RESOURCE
            .replace(
                "key: {provider: ssh-agent, fingerprint:",
                "key: {provider: ssh-agent,\n        fingerprint:",
            )
            .as_bytes(),
    );
    let result = edit_resource(dir.path(), |form| {
        form.access[0].login = Some(Login::Personal {
            slot: "admin".to_owned(),
            method: None,
        });
    });
    // The login as a whole is a block mapping, so it changes field by field;
    // its key, written over two lines, is removed with its lines.
    result.expect("saved");
    let dir = workspace_dir();
    put(
        dir.path(),
        RESOURCE_PATH,
        RESOURCE
            .replace("tags: [edge]", "tags: [edge,\n  office]")
            .as_bytes(),
    );
    let result = edit_resource(dir.path(), |form| form.tags = vec!["core".to_owned()]);
    assert!(
        matches!(&result, Err(WriteError::NotEditable(NotEditable::FlowOverLines(f))) if f == "/tags"),
        "{result:?}"
    );
}

#[test]
fn an_unknown_access_entry_is_refused() {
    let dir = workspace_dir();
    let result = edit_resource(dir.path(), |form| {
        form.access[0].id = Some("gone".to_owned());
    });
    assert!(
        matches!(&result, Err(WriteError::NotEditable(NotEditable::NoSuchAccess(id))) if id == "gone"),
        "{result:?}"
    );
}

#[test]
fn only_spaces_and_resources_can_be_written() {
    let dir = workspace_dir();
    let form = new_resource("x");
    for (path, reason) in [
        ("spaces/lab/routes/x.yml", NotAnObject::OutsideLayout),
        ("leyline.yml", NotAnObject::OutsideLayout),
        ("spaces/lab/notes/x.md", NotAnObject::OutsideLayout),
        ("spaces/lab/resources/x.yaml", NotAnObject::OutsideLayout),
        ("spaces/none/resources/x.yml", NotAnObject::NoSuchSpace),
        ("spaces/lab/resources/../x.yml", NotAnObject::BadPath),
        ("spaces/lab/resources/con.yml", NotAnObject::BadName),
        ("spaces/lab/resources/a:b.yml", NotAnObject::BadName),
        ("spaces/lab/space.yml", NotAnObject::WrongKind),
    ] {
        let result = save(dir.path(), path, ObjectForm::Resource(&form), Base::New);
        assert!(
            matches!(&result, Err(WriteError::NotAnObject(r)) if *r == reason),
            "{path}: {result:?}"
        );
    }
    let space = SpaceForm {
        name: "x".to_owned(),
        ..SpaceForm::default()
    };
    let result = save(
        dir.path(),
        "spaces/.hidden/space.yml",
        ObjectForm::Space(&space),
        Base::New,
    );
    assert!(matches!(
        result,
        Err(WriteError::NotAnObject(NotAnObject::BadName))
    ));
    assert!(!dir.path().join("spaces/.hidden").exists());
}

/// ADR 0023: only the values that change are written. The form cannot
/// tell an empty list or mapping written by hand from a missing field, so a
/// save that does not change it keeps it.
#[test]
fn an_unrelated_save_keeps_empty_lists_and_mappings() {
    let dir = workspace_dir();
    let resource = "schema: leyline/v0\nkind: resource\nid: dddddddd-0000-4000-8000-000000000010\n\
                    name: r\ntype: device\naddress: 192.0.2.1\ntags: []\naccess: []\n";
    put(dir.path(), RESOURCE_PATH, resource.as_bytes());
    edit_resource(dir.path(), |form| {
        form.address = Some("192.0.2.2".to_owned());
    })
    .expect("saved");
    assert_eq!(
        read(dir.path(), RESOURCE_PATH),
        resource.replace("192.0.2.1", "192.0.2.2")
    );

    let space = "schema: leyline/v0\nkind: space\nid: dddddddd-0000-4000-8000-000000000002\n\
                 name: Lab\ntags: []\ndefaults: {}\n";
    put(dir.path(), "spaces/lab/space.yml", space.as_bytes());
    let (_, workspace) = open(dir.path());
    let (mut form, version) = space_form(&workspace, "spaces/lab/space.yml");
    form.name = "Lab two".to_owned();
    save(
        dir.path(),
        "spaces/lab/space.yml",
        ObjectForm::Space(&form),
        Base::Read(version),
    )
    .expect("saved");
    assert_eq!(
        read(dir.path(), "spaces/lab/space.yml"),
        space.replace("name: Lab", "name: Lab two")
    );
}

/// The secret check covers every text field, also one the form does not
/// show, such as a pasted banner in `facts`. The field is marked as not in
/// the form, so the person learns to fix it by hand in the file.
#[test]
fn a_suspect_in_a_field_the_form_does_not_show_asks_and_says_so() {
    let dir = workspace_dir();
    let resource = RESOURCE.replace(
        "  firmware: \"7.24.7\"\n",
        "  firmware: \"7.24.7\"\n  banner: \"password: Xk7#mP2q\"\n",
    );
    put(dir.path(), RESOURCE_PATH, resource.as_bytes());
    let result = edit_resource(dir.path(), |form| {
        form.address = Some("192.0.2.2".to_owned());
    });
    match result {
        Err(WriteError::SuspectedSecretFields(found)) => {
            assert_eq!(found.len(), 1, "{found:?}");
            assert_eq!(found[0].field, "/facts/banner");
            assert!(!found[0].in_form);
        }
        other => panic!("expected suspected secrets, got {other:?}"),
    }
    assert_eq!(read(dir.path(), RESOURCE_PATH), resource);
}

/// ADR 0023: a removed access entry takes its lines, a comment on a line of
/// its own between them too. A comment on a line of its own outside them,
/// such as one just above the entry or the next one, stays.
#[test]
fn a_removed_entry_takes_the_comments_inside_it_and_leaves_those_outside() {
    let dir = workspace_dir();
    let resource = RESOURCE
        .replace(
            "access:\n  - id: ssh\n",
            "access:\n  # The console.\n  - id: ssh\n",
        )
        .replace(
            "    protocol: ssh\n",
            "    protocol: ssh\n    # Port 22 is closed from the VPN.\n",
        );
    put(dir.path(), RESOURCE_PATH, resource.as_bytes());
    edit_resource(dir.path(), |form| {
        form.access.remove(0);
    })
    .expect("saved");
    let after = read(dir.path(), RESOURCE_PATH);
    assert!(
        after.contains("access:\n  # The console.\n  # The web panel.\n  - id: panel\n"),
        "{after}"
    );
    assert!(!after.contains("Port 22"), "{after}");
}

/// A file with mixed line breaks, mostly CR LF, keeps them, and added
/// lines take CR LF too.
#[test]
fn added_lines_follow_the_files_breaks_when_mixed() {
    let dir = workspace_dir();
    let resource = "schema: leyline/v0\r\nkind: resource\r\nid: dddddddd-0000-4000-8000-000000000010\r\n\
                    name: r\r\ntype: device\r\naddress: 192.0.2.1\r\ntags: [a]\n";
    put(dir.path(), RESOURCE_PATH, resource.as_bytes());
    edit_resource(dir.path(), |form| {
        form.platform = Some("routeros".to_owned());
    })
    .expect("saved");
    assert_eq!(
        read(dir.path(), RESOURCE_PATH),
        format!("{resource}platform: routeros\r\n")
    );
}

/// A new space makes its own folder. A folder under `spaces/` that is on
/// disk already is refused, even if it has no readable `space.yml`, so its
/// files never join the new space.
#[test]
fn a_new_space_refuses_a_folder_that_is_there() {
    let dir = workspace_dir();
    fs::create_dir_all(dir.path().join("spaces/empty")).expect("mkdir");
    put(
        dir.path(),
        "spaces/orphan/resources/r.yml",
        b"schema: leyline/v0\nkind: resource\nid: dddddddd-0000-4000-8000-000000000020\nname: r\ntype: device\n",
    );
    let form = SpaceForm {
        name: "x".to_owned(),
        ..SpaceForm::default()
    };
    for folder in ["empty", "orphan"] {
        let path = format!("spaces/{folder}/space.yml");
        let result = save(dir.path(), &path, ObjectForm::Space(&form), Base::New);
        match result {
            Err(WriteError::Conflict(conflict)) => {
                assert_eq!(conflict.kind, ConflictKind::Exists, "{folder}");
                assert_eq!(conflict.other_name.as_deref(), Some(folder));
                assert!(conflict.other_is_folder);
            }
            other => panic!("{folder}: expected a conflict, got {other:?}"),
        }
        assert!(!dir.path().join(&path).exists(), "{folder}");
    }
    assert!(dir.path().join("spaces/empty").is_dir());
    no_leftovers(dir.path());
}

const VM_PATH: &str = "spaces/lab/resources/vm01.yml";
const VM: &str = "\
schema: leyline/v0
kind: resource
id: dddddddd-0000-4000-8000-000000000020
name: vm01   # a guest
type: device
address: 192.0.2.20
";
const OTHER_SPACE: &str =
    "schema: leyline/v0\nkind: space\nid: dddddddd-0000-4000-8000-000000000030\nname: Office\n";
const OTHER_PATH: &str = "spaces/office/resources/host01.yml";
const OTHER: &str = "schema: leyline/v0\nkind: resource\nid: dddddddd-0000-4000-8000-000000000031\nname: host01\ntype: device\n";

/// The lab with a second resource, and a second space with one resource.
fn tree_dir() -> TempDir {
    let dir = workspace_dir();
    put(dir.path(), VM_PATH, VM.as_bytes());
    put(
        dir.path(),
        "spaces/office/space.yml",
        OTHER_SPACE.as_bytes(),
    );
    put(dir.path(), OTHER_PATH, OTHER.as_bytes());
    dir
}

fn edit_at(
    root: &Path,
    path: &str,
    change: impl FnOnce(&mut ResourceForm),
) -> Result<SavedObject, WriteError> {
    let (_, workspace) = open(root);
    let (mut form, version) = resource_form(&workspace, path);
    change(&mut form);
    save(root, path, ObjectForm::Resource(&form), Base::Read(version))
}

fn id(text: &str) -> Id {
    Id(text.to_owned())
}

/// A drop in the sidebar saves the form with only `parent` changed: one
/// line is added, and clearing it takes that line away again.
#[test]
fn a_parent_set_and_cleared_changes_only_its_line() {
    let dir = tree_dir();
    edit_at(dir.path(), VM_PATH, |form| {
        form.parent = Some(id("dddddddd-0000-4000-8000-000000000010"));
    })
    .expect("saved");
    let nested = format!("{VM}parent: dddddddd-0000-4000-8000-000000000010\n");
    assert_eq!(read(dir.path(), VM_PATH), nested);
    let (_, workspace) = open(dir.path());
    let (form, _) = resource_form(&workspace, VM_PATH);
    assert_eq!(
        form.parent,
        Some(id("dddddddd-0000-4000-8000-000000000010"))
    );

    edit_at(dir.path(), VM_PATH, |form| form.parent = None).expect("saved");
    assert_eq!(read(dir.path(), VM_PATH), VM);
    no_leftovers(dir.path());
}

/// A parent that would make a loop is refused, whichever file of the loop
/// the check reports it at: the save of either one writes nothing.
#[test]
fn a_parent_that_makes_a_cycle_is_refused_from_either_side() {
    let dir = tree_dir();
    edit_at(dir.path(), VM_PATH, |form| {
        form.parent = Some(id("dddddddd-0000-4000-8000-000000000010"));
    })
    .expect("saved");
    let nested = read(dir.path(), VM_PATH);
    let result = edit_resource(dir.path(), |form| {
        form.parent = Some(id("dddddddd-0000-4000-8000-000000000020"));
    });
    assert!(
        matches!(&result, Err(WriteError::Invalid(e)) if e.iter().any(|e| e.code == Code::ParentCycle)),
        "{result:?}"
    );
    assert_eq!(read(dir.path(), RESOURCE_PATH), RESOURCE);

    // The other way round: the router is the child, the guest closes the loop.
    edit_at(dir.path(), VM_PATH, |form| form.parent = None).expect("saved");
    edit_resource(dir.path(), |form| {
        form.parent = Some(id("dddddddd-0000-4000-8000-000000000020"));
    })
    .expect("saved");
    let result = edit_at(dir.path(), VM_PATH, |form| {
        form.parent = Some(id("dddddddd-0000-4000-8000-000000000010"));
    });
    assert!(
        matches!(&result, Err(WriteError::Invalid(e)) if e.iter().any(|e| e.code == Code::ParentCycle)),
        "{result:?}"
    );
    assert_eq!(read(dir.path(), VM_PATH), VM);
    assert_ne!(nested, VM);

    // A resource as its own parent.
    let result = edit_at(dir.path(), VM_PATH, |form| {
        form.parent = Some(id("dddddddd-0000-4000-8000-000000000020"));
    });
    assert!(matches!(&result, Err(WriteError::Invalid(_))), "{result:?}");
    assert_eq!(read(dir.path(), VM_PATH), VM);
    no_leftovers(dir.path());
}

#[test]
fn a_parent_in_another_space_is_refused() {
    let dir = tree_dir();
    let result = edit_at(dir.path(), VM_PATH, |form| {
        form.parent = Some(id("dddddddd-0000-4000-8000-000000000031"));
    });
    assert!(matches!(&result, Err(WriteError::Invalid(_))), "{result:?}");
    assert_eq!(read(dir.path(), VM_PATH), VM);
}

/// Links are in the form: added at the end, changed in place, removed, and
/// a flow list on one line stays one.
#[test]
fn links_are_added_changed_and_removed() {
    let dir = tree_dir();
    let link = |relation| Link {
        relation,
        space: id("dddddddd-0000-4000-8000-000000000030"),
        resource: id("dddddddd-0000-4000-8000-000000000031"),
    };
    edit_at(dir.path(), VM_PATH, |form| {
        assert_eq!(form.links, []);
        form.links.push(link(Relation::RunsOn));
    })
    .expect("saved");
    let linked = format!(
        "{VM}links:\n  - relation: runs-on\n    space: dddddddd-0000-4000-8000-000000000030\n    resource: dddddddd-0000-4000-8000-000000000031\n"
    );
    assert_eq!(read(dir.path(), VM_PATH), linked);

    edit_at(dir.path(), VM_PATH, |form| {
        assert_eq!(form.links, [link(Relation::RunsOn)]);
        form.links[0].relation = Relation::DependsOn;
    })
    .expect("saved");
    assert_eq!(
        read(dir.path(), VM_PATH),
        linked.replace("runs-on", "depends-on")
    );

    // A second link goes at the end, and the first can be removed.
    edit_at(dir.path(), VM_PATH, |form| {
        form.links.push(link(Relation::Related));
    })
    .expect("saved");
    let two = read(dir.path(), VM_PATH);
    assert_eq!(
        two,
        format!(
            "{}  - relation: related\n    space: dddddddd-0000-4000-8000-000000000030\n    resource: dddddddd-0000-4000-8000-000000000031\n",
            linked.replace("runs-on", "depends-on")
        )
    );
    // A new order is refused: the minimal edit keeps the order of the file.
    let result = edit_at(dir.path(), VM_PATH, |form| {
        form.links.swap(0, 1);
        form.links.push(link(Relation::RunsOn));
    });
    assert!(
        matches!(
            &result,
            Err(WriteError::NotEditable(NotEditable::Reorder(_)))
        ),
        "{result:?}"
    );
    assert_eq!(read(dir.path(), VM_PATH), two);
    edit_at(dir.path(), VM_PATH, |form| {
        form.links.remove(0);
    })
    .expect("saved");
    assert_eq!(
        read(dir.path(), VM_PATH),
        format!(
            "{VM}links:\n  - relation: related\n    space: dddddddd-0000-4000-8000-000000000030\n    resource: dddddddd-0000-4000-8000-000000000031\n"
        )
    );

    edit_at(dir.path(), VM_PATH, |form| form.links.clear()).expect("saved");
    assert_eq!(read(dir.path(), VM_PATH), VM);

    // One line in flow style stays one.
    let flow = format!(
        "{VM}links: [{{relation: related, space: dddddddd-0000-4000-8000-000000000030, resource: dddddddd-0000-4000-8000-000000000031}}]  # kept\n"
    );
    put(dir.path(), VM_PATH, flow.as_bytes());
    edit_at(dir.path(), VM_PATH, |form| {
        form.links[0].relation = Relation::RunsOn;
    })
    .expect("saved");
    assert_eq!(
        read(dir.path(), VM_PATH),
        flow.replace("relation: related", "relation: runs-on")
    );
    no_leftovers(dir.path());
}

/// A link stays out of its own space, and one link is not written twice.
#[test]
fn a_link_to_the_same_space_or_a_repeated_link_is_refused() {
    let dir = tree_dir();
    let result = edit_at(dir.path(), VM_PATH, |form| {
        form.links.push(Link {
            relation: Relation::Related,
            space: id("dddddddd-0000-4000-8000-000000000002"),
            resource: id("dddddddd-0000-4000-8000-000000000010"),
        });
    });
    assert!(matches!(&result, Err(WriteError::Invalid(_))), "{result:?}");
    let other = Link {
        relation: Relation::Related,
        space: id("dddddddd-0000-4000-8000-000000000030"),
        resource: id("dddddddd-0000-4000-8000-000000000031"),
    };
    let result = edit_at(dir.path(), VM_PATH, |form| {
        form.links = vec![other.clone(), other.clone()];
    });
    assert!(matches!(&result, Err(WriteError::Invalid(_))), "{result:?}");
    assert_eq!(read(dir.path(), VM_PATH), VM);
}
