//! Colour and a resource's description (ADR 0033): inheritance, refusal of
//! anything but the seven names, and writing them in a form with a minimal
//! edit. Folders are built when the test runs.

use std::fs;
use std::path::Path;

use leyline_core::model::{Colour, Object};
use leyline_core::{
    Base, Code, EffectiveColour, FolderSource, Level, Limits, LocationForm, ObjectChange,
    ObjectForm, ResourceForm, SecretCheck, SpaceForm, Workspace, WriteError,
};
use tempfile::TempDir;

const WORKSPACE: &str =
    "schema: leyline/v0\nkind: workspace\nid: dddddddd-0000-4000-8000-000000000001\nname: Look\n";
const SPACE: &str = "\
# The lab.
schema: leyline/v0
kind: space
id: dddddddd-0000-4000-8000-000000000002
name: Lab
colour: blue
";
const NORTH: &str = "\
schema: leyline/v0
kind: location
id: dddddddd-0000-4000-8000-000000000004
name: North
colour: orange
";
const PLAIN: &str = "\
schema: leyline/v0
kind: location
id: dddddddd-0000-4000-8000-000000000005
name: Plain
";
const RESOURCE_PATH: &str = "spaces/lab/resources/router01.yml";
const RESOURCE: &str = "\
# Edge router; see the notes.
schema: leyline/v0
kind: resource
id: dddddddd-0000-4000-8000-000000000010
name: router01   # short
type: device
platform: routeros  # 7.x
address: 192.0.2.1
tags: [edge]
";

fn resource_text(id: &str, name: &str, extra: &str) -> String {
    format!(
        "schema: leyline/v0\nkind: resource\nid: dddddddd-0000-4000-8000-0000000000{id}\nname: {name}\ntype: device\n{extra}"
    )
}

fn put(root: &Path, path: &str, text: &str) {
    let full = root.join(path);
    fs::create_dir_all(full.parent().expect("parent")).expect("mkdir");
    fs::write(full, text).expect("write");
}

fn workspace_dir() -> TempDir {
    let dir = tempfile::tempdir().expect("temp dir");
    let root = dir.path();
    put(root, "leyline.yml", WORKSPACE);
    put(root, "spaces/lab/space.yml", SPACE);
    put(root, "spaces/lab/locations/north.yml", NORTH);
    put(root, "spaces/lab/locations/plain.yml", PLAIN);
    put(root, RESOURCE_PATH, RESOURCE);
    put(
        root,
        "spaces/lab/resources/own.yml",
        &resource_text(
            "11",
            "own",
            "colour: red\nlocation: dddddddd-0000-4000-8000-000000000004\n",
        ),
    );
    put(
        root,
        "spaces/lab/resources/north.yml",
        &resource_text(
            "12",
            "in-north",
            "location: dddddddd-0000-4000-8000-000000000004\n",
        ),
    );
    put(
        root,
        "spaces/lab/resources/plain.yml",
        &resource_text(
            "13",
            "in-plain",
            "location: dddddddd-0000-4000-8000-000000000005\n",
        ),
    );
    put(
        root,
        "spaces/lab/resources/missing.yml",
        &resource_text(
            "14",
            "missing-location",
            "location: dddddddd-0000-4000-8000-0000000000ee\n",
        ),
    );
    dir
}

fn open(root: &Path) -> (FolderSource, Workspace) {
    let folder = FolderSource::open(root).expect("open");
    let workspace = Workspace::read(&folder, &Limits::default());
    (folder, workspace)
}

fn effective(workspace: &Workspace, name: &str) -> Option<EffectiveColour> {
    let id = workspace.find_resource(name).expect("find");
    workspace.resolve_resource(&id).expect("resolve").colour
}

#[test]
fn a_resource_takes_its_own_then_its_locations_then_its_spaces_colour() {
    let dir = workspace_dir();
    let (_, workspace) = open(dir.path());
    let of = |colour, from| Some(EffectiveColour { colour, from });
    assert_eq!(
        effective(&workspace, "own"),
        of(Colour::Red, Level::Resource)
    );
    assert_eq!(
        effective(&workspace, "in-north"),
        of(Colour::Orange, Level::Location)
    );
    assert_eq!(
        effective(&workspace, "in-plain"),
        of(Colour::Blue, Level::Space)
    );
    assert_eq!(
        effective(&workspace, "router01"),
        of(Colour::Blue, Level::Space)
    );
}

#[test]
fn a_location_that_cannot_be_read_gives_no_colour_instead_of_the_spaces() {
    let dir = workspace_dir();
    let (_, workspace) = open(dir.path());
    // The location does not exist: its colour is unknown, so it is not
    // guessed from the space.
    assert_eq!(effective(&workspace, "missing-location"), None);
}

#[test]
fn no_colour_anywhere_gives_none() {
    let dir = workspace_dir();
    put(
        dir.path(),
        "spaces/lab/space.yml",
        "schema: leyline/v0\nkind: space\nid: dddddddd-0000-4000-8000-000000000002\nname: Lab\n",
    );
    let (_, workspace) = open(dir.path());
    assert_eq!(effective(&workspace, "router01"), None);
    assert_eq!(
        effective(&workspace, "in-north").map(|c| c.colour),
        Some(Colour::Orange)
    );
}

#[test]
fn only_the_seven_names_parse() {
    for name in ["red", "orange", "yellow", "green", "blue", "purple", "grey"] {
        assert_eq!(Colour::parse(name).map(Colour::as_str), Some(name));
    }
    for bad in ["#ff0000", "ff0000", "Red", "gray", "teal", "", "red "] {
        assert_eq!(Colour::parse(bad), None, "{bad:?}");
    }
}

#[test]
fn a_hex_value_or_an_unknown_name_in_a_file_is_a_problem() {
    for bad in ["\"#ff0000\"", "teal", "Red"] {
        let dir = workspace_dir();
        put(
            dir.path(),
            "spaces/lab/resources/bad.yml",
            &resource_text("15", "bad", &format!("colour: {bad}\n")),
        );
        let (_, workspace) = open(dir.path());
        let problems = workspace.check().problems;
        assert!(
            problems.iter().any(|p| p.code == Code::InvalidValue),
            "{bad}: {problems:#?}"
        );
    }
}

fn save_resource(
    root: &Path,
    form: &ResourceForm,
    version: leyline_core::Version,
) -> Result<(), WriteError> {
    let (folder, workspace) = open(root);
    workspace
        .save_object(
            &folder,
            &ObjectChange {
                path: RESOURCE_PATH,
                form: ObjectForm::Resource(form),
                base: Base::Read(version),
                secrets: SecretCheck::Look,
            },
            &Limits::default(),
        )
        .map(|_| ())
}

fn router_form(workspace: &Workspace) -> (ResourceForm, leyline_core::Version) {
    let document = workspace.document(RESOURCE_PATH).expect("document");
    let Some(Object::Resource(resource)) = document.object() else {
        panic!("not a resource");
    };
    (ResourceForm::of(resource), document.version)
}

#[test]
fn a_description_and_colour_written_by_a_form_keep_comments_and_key_order() {
    let dir = workspace_dir();
    let (_, workspace) = open(dir.path());
    let (mut form, version) = router_form(&workspace);
    form.description = Some("Edge router of the north rack".to_owned());
    form.colour = Some(Colour::Green);
    save_resource(dir.path(), &form, version).expect("saved");
    let text = fs::read_to_string(dir.path().join(RESOURCE_PATH)).expect("read");
    // A minimal edit adds new fields after the last one (ADR 0023).
    assert_eq!(
        text,
        "\
# Edge router; see the notes.
schema: leyline/v0
kind: resource
id: dddddddd-0000-4000-8000-000000000010
name: router01   # short
type: device
platform: routeros  # 7.x
address: 192.0.2.1
tags: [edge]
description: Edge router of the north rack
colour: green
"
    );
    // It reads back, and a second form from it changes nothing.
    let (_, again) = open(dir.path());
    let (form2, _) = router_form(&again);
    assert_eq!(
        form2.description.as_deref(),
        Some("Edge router of the north rack")
    );
    assert_eq!(form2.colour, Some(Colour::Green));
    assert_eq!(
        effective(&again, "router01").map(|c| c.colour),
        Some(Colour::Green)
    );
}

#[test]
fn removing_a_description_and_colour_takes_only_their_lines() {
    let dir = workspace_dir();
    let (_, workspace) = open(dir.path());
    let (mut form, version) = router_form(&workspace);
    form.description = Some("Edge".to_owned());
    form.colour = Some(Colour::Grey);
    save_resource(dir.path(), &form, version).expect("saved");
    let (_, workspace) = open(dir.path());
    let (mut form, version) = router_form(&workspace);
    form.description = None;
    form.colour = None;
    save_resource(dir.path(), &form, version).expect("saved");
    assert_eq!(
        fs::read_to_string(dir.path().join(RESOURCE_PATH)).expect("read"),
        RESOURCE
    );
}

#[test]
fn a_space_and_a_location_write_their_colour() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let document = workspace.document("spaces/lab/space.yml").expect("space");
    let Some(Object::Space(space)) = document.object() else {
        panic!("space")
    };
    let mut form = SpaceForm::of(space);
    form.colour = Some(Colour::Purple);
    workspace
        .save_object(
            &folder,
            &ObjectChange {
                path: "spaces/lab/space.yml",
                form: ObjectForm::Space(&form),
                base: Base::Read(document.version),
                secrets: SecretCheck::Look,
            },
            &Limits::default(),
        )
        .expect("saved");
    assert_eq!(
        fs::read_to_string(dir.path().join("spaces/lab/space.yml")).expect("read"),
        SPACE.replace("colour: blue", "colour: purple")
    );
    // A new location gets the colour in its fixed order.
    let (folder, workspace) = open(dir.path());
    let form = LocationForm {
        name: "East".to_owned(),
        description: Some("East wing".to_owned()),
        colour: Some(Colour::Yellow),
        tags: Vec::new(),
        defaults: leyline_core::model::Defaults::default(),
    };
    let saved = workspace
        .save_object(
            &folder,
            &ObjectChange {
                path: "spaces/lab/locations/east.yml",
                form: ObjectForm::Location(&form),
                base: Base::New,
                secrets: SecretCheck::Look,
            },
            &Limits::default(),
        )
        .expect("saved");
    let text = fs::read_to_string(dir.path().join("spaces/lab/locations/east.yml")).expect("read");
    assert_eq!(
        text,
        format!(
            "schema: leyline/v0\nkind: location\nid: {}\nname: East\ndescription: East wing\ncolour: yellow\n",
            saved.id
        )
    );
}

#[test]
fn a_secret_in_a_description_waits_for_a_choice() {
    let dir = workspace_dir();
    let (_, workspace) = open(dir.path());
    let (mut form, version) = router_form(&workspace);
    form.description = Some("password: hunter2hunter2".to_owned());
    let err = save_resource(dir.path(), &form, version).expect_err("refused");
    assert!(
        matches!(err, WriteError::SuspectedSecretFields(_)),
        "{err:?}"
    );
    assert_eq!(
        fs::read_to_string(dir.path().join(RESOURCE_PATH)).expect("read"),
        RESOURCE
    );
}
