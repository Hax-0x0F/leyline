//! Writing locations (`ObjectForm::Location`, ADR 0023, issue #92): a new
//! location with a new id and a file name made from its name, a rename by a
//! minimal edit, and its defaults, which its resources inherit before the
//! space's. In a folder and in a `.leyline` file.

mod zipkit;

use std::fs;
use std::path::Path;

use leyline_core::model::{Defaults, Id, Login, Object, ProtocolDefaults, RouteDefaults};
use leyline_core::{
    Base, Code, Diagnostic, FolderSource, Limits, LocationForm, NotAnObject, ObjectChange,
    ObjectForm, SaveStore, SecretCheck, SingleFile, Version, Workspace, WriteError,
};
use tempfile::TempDir;
use zipkit::{Item, Zip};

const WORKSPACE: &str =
    "schema: leyline/v0\nkind: workspace\nid: bbbbbbbb-0000-4000-8000-000000000001\nname: Places\n";
const SPACE: &str =
    "schema: leyline/v0\nkind: space\nid: bbbbbbbb-0000-4000-8000-000000000002\nname: Lab\n";
const ROUTE_ID: &str = "bbbbbbbb-0000-4000-8000-000000000003";
const ROUTE: &str = "schema: leyline/v0\nkind: route\nid: bbbbbbbb-0000-4000-8000-000000000003\nname: Direct\ntype: direct\n";
const ROOM: &str = "spaces/lab/locations/room.yml";
const ROOM_TEXT: &str = "# The server room.\nschema: leyline/v0\nkind: location\nid: bbbbbbbb-0000-4000-8000-000000000020\nname: Room  # ground floor\ntags: [cold]\n";

fn put(root: &Path, path: &str, bytes: &[u8]) {
    let full = root.join(path);
    fs::create_dir_all(full.parent().expect("parent")).expect("mkdir");
    fs::write(full, bytes).expect("write");
}

fn limits() -> Limits {
    Limits::default()
}

fn workspace_dir() -> TempDir {
    let dir = tempfile::tempdir().expect("temp dir");
    put(dir.path(), "leyline.yml", WORKSPACE.as_bytes());
    put(dir.path(), "spaces/lab/space.yml", SPACE.as_bytes());
    put(dir.path(), "spaces/lab/routes/direct.yml", ROUTE.as_bytes());
    put(dir.path(), ROOM, ROOM_TEXT.as_bytes());
    dir
}

fn open(root: &Path) -> (FolderSource, Workspace) {
    let folder = FolderSource::open(root).expect("open");
    let workspace = Workspace::read(&folder, &limits());
    assert!(
        workspace.check().passed(),
        "{:?}",
        workspace.check().problems
    );
    (folder, workspace)
}

fn form_of(workspace: &Workspace, path: &str) -> (LocationForm, Version) {
    let document = workspace.document(path).expect("document");
    let Some(Object::Location(location)) = document.object() else {
        panic!("not a location");
    };
    (LocationForm::of(location), document.version)
}

fn change<'a>(path: &'a str, form: &'a LocationForm, base: Base) -> ObjectChange<'a> {
    ObjectChange {
        path,
        form: ObjectForm::Location(form),
        base,
        secrets: SecretCheck::Look,
    }
}

fn defaults() -> Defaults {
    Defaults {
        ssh: Some(ProtocolDefaults {
            login: Some(Login::Personal {
                slot: "admin".to_owned(),
                method: None,
            }),
            port: Some(2222),
            route: Some(Id(ROUTE_ID.to_owned())),
        }),
        web: Some(RouteDefaults {
            route: Some(Id(ROUTE_ID.to_owned())),
        }),
        ..Defaults::default()
    }
}

#[test]
fn a_new_location_gets_a_new_id_and_a_name_like_a_new_note() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let path = workspace
        .suggest_location_path("lab", "Rack: 2/3", &limits())
        .expect("path");
    assert_eq!(path, "spaces/lab/locations/Rack- 2-3.yml");
    assert_eq!(
        workspace
            .suggest_location_path("lab", "room", &limits())
            .as_deref(),
        Some("spaces/lab/locations/room 2.yml")
    );
    assert_eq!(
        workspace.suggest_location_path("none", "x", &limits()),
        None
    );
    let form = LocationForm {
        name: "Rack 2".to_owned(),
        description: Some("Second rack".to_owned()),
        colour: None,
        tags: Vec::new(),
        defaults: defaults(),
    };
    let saved = workspace
        .save_object(&folder, &change(&path, &form, Base::New), &limits())
        .expect("saved");
    let id = saved.id.as_str().to_owned();
    assert_eq!(id.len(), 36);
    assert_eq!(&id[14..15], "4");
    assert_eq!(
        fs::read_to_string(dir.path().join(&path)).expect("read"),
        format!(
            "schema: leyline/v0\nkind: location\nid: {id}\nname: Rack 2\ndescription: Second rack\ndefaults:\n  ssh:\n    port: 2222\n    route: {ROUTE_ID}\n    login:\n      account: personal\n      slot: admin\n  web:\n    route: {ROUTE_ID}\n"
        )
    );
    assert!(saved.workspace.check().passed());
    let (read, _) = form_of(&saved.workspace, &path);
    assert_eq!(read, form);
}

#[test]
fn a_renamed_location_keeps_its_comments_id_and_other_fields() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let (mut form, version) = form_of(&workspace, ROOM);
    form.name = "Server room".to_owned();
    form.defaults = Defaults {
        rdp: Some(ProtocolDefaults {
            login: None,
            port: Some(3390),
            route: None,
        }),
        ..Defaults::default()
    };
    let saved = workspace
        .save_object(
            &folder,
            &change(ROOM, &form, Base::Read(version)),
            &limits(),
        )
        .expect("saved");
    assert_eq!(saved.id.as_str(), "bbbbbbbb-0000-4000-8000-000000000020");
    assert_eq!(
        fs::read_to_string(dir.path().join(ROOM)).expect("read"),
        "# The server room.\nschema: leyline/v0\nkind: location\nid: bbbbbbbb-0000-4000-8000-000000000020\nname: Server room  # ground floor\ntags: [cold]\ndefaults:\n  rdp:\n    port: 3390\n"
    );
    // The file name stays: references use the id.
    assert!(saved.workspace.document(ROOM).is_some());
}

#[test]
fn a_location_default_must_name_a_route_of_its_space() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let (mut form, version) = form_of(&workspace, ROOM);
    form.defaults = Defaults {
        ssh: Some(ProtocolDefaults {
            login: None,
            port: None,
            route: Some(Id("bbbbbbbb-0000-4000-8000-0000000000ff".to_owned())),
        }),
        ..Defaults::default()
    };
    let error = workspace
        .save_object(
            &folder,
            &change(ROOM, &form, Base::Read(version)),
            &limits(),
        )
        .expect_err("refused");
    let WriteError::Invalid(problems) = error else {
        panic!("{error:?}");
    };
    let codes: Vec<Code> = problems.iter().map(|p: &Diagnostic| p.code).collect();
    assert_eq!(codes, vec![Code::MissingReference]);
    assert_eq!(
        fs::read_to_string(dir.path().join(ROOM)).expect("read"),
        ROOM_TEXT
    );
}

#[test]
fn a_location_form_fits_only_a_location_file() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let form = LocationForm {
        name: "X".to_owned(),
        ..LocationForm::default()
    };
    for path in ["spaces/lab/resources/x.yml", "spaces/lab/space.yml"] {
        let error = workspace
            .save_object(&folder, &change(path, &form, Base::New), &limits())
            .expect_err("refused");
        assert!(
            matches!(error, WriteError::NotAnObject(NotAnObject::WrongKind)),
            "{path}: {error:?}"
        );
    }
    let error = workspace
        .save_object(
            &folder,
            &change("spaces/lab/locations/ bad.yml", &form, Base::New),
            &limits(),
        )
        .expect_err("refused");
    assert!(
        matches!(error, WriteError::NotAnObject(NotAnObject::BadName)),
        "{error:?}"
    );
}

#[test]
fn a_location_is_added_and_renamed_in_a_leyline_file() {
    let dir = tempfile::tempdir().expect("temp dir");
    fs::create_dir(dir.path().join("files")).expect("mkdir");
    let path = dir.path().join("files/work.leyline");
    let items = vec![
        Item::file("leyline.yml", WORKSPACE.as_bytes()),
        Item::file("spaces/lab/space.yml", SPACE.as_bytes()),
        Item::file("spaces/lab/routes/direct.yml", ROUTE.as_bytes()),
        Item::file(ROOM, ROOM_TEXT.as_bytes()),
    ];
    fs::write(&path, Zip::new(items).build()).expect("write");
    let store = SaveStore::open(&dir.path().join("store"), 3).expect("store");
    let mut file = SingleFile::open(&path, &limits()).expect("opens");
    store
        .keep_base(file.path(), file.source().bytes())
        .expect("base");
    let form = LocationForm {
        name: "Hosting".to_owned(),
        defaults: defaults(),
        ..LocationForm::default()
    };
    let new_path = file
        .workspace(&limits())
        .suggest_location_path("lab", "Hosting", &limits())
        .expect("path");
    let added = file
        .object_change(&change(&new_path, &form, Base::New), &limits())
        .expect("checked");
    file.save(&added.edits(), &store, &limits()).expect("saved");
    let workspace = file.workspace(&limits());
    assert!(workspace.check().passed());
    let (mut read, version) = form_of(&workspace, &new_path);
    assert_eq!(read, form);
    read.name = "Hosting provider".to_owned();
    let renamed = file
        .object_change(&change(&new_path, &read, Base::Read(version)), &limits())
        .expect("checked");
    file.save(&renamed.edits(), &store, &limits())
        .expect("saved");
    let (again, _) = form_of(&file.workspace(&limits()), &new_path);
    assert_eq!(again.name, "Hosting provider");
    assert_eq!(again.defaults, defaults());
}
