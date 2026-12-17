//! Colour and a resource's description through the adapter (ADR 0033): the
//! tree and the details show the colour a resource takes, and a form writes
//! the colour and the description. The core's own tests cover every rule.

use std::fs;
use std::path::Path;
use std::sync::Arc;

use leyline_ffi::objects::{ObjectWriteError, SpaceForm};
use leyline_ffi::types::Colour;
use leyline_ffi::{OpenWorkspace, default_limits, open_workspace};
use tempfile::TempDir;

const SPACE: &str = "schema: leyline/v0\nkind: space\nid: dddddddd-0000-4000-8000-000000000002\nname: Lab\ncolour: blue\n";
const NORTH: &str = "schema: leyline/v0\nkind: location\nid: dddddddd-0000-4000-8000-000000000004\nname: North\ncolour: orange\n";
const ROUTER: &str = "schema: leyline/v0\nkind: resource\nid: dddddddd-0000-4000-8000-000000000010\nname: router01\ntype: device\naddress: 192.0.2.1\n";
const IN_NORTH: &str = "schema: leyline/v0\nkind: resource\nid: dddddddd-0000-4000-8000-000000000011\nname: sw01\ntype: device\ncolour: green\ndescription: Core switch\nlocation: dddddddd-0000-4000-8000-000000000004\n";
const ROUTER_PATH: &str = "spaces/lab/resources/router01.yml";
const SW_PATH: &str = "spaces/lab/resources/sw01.yml";

fn put(root: &Path, path: &str, text: &str) {
    let full = root.join(path);
    fs::create_dir_all(full.parent().unwrap()).unwrap();
    fs::write(full, text).unwrap();
}

fn workspace() -> (TempDir, Arc<OpenWorkspace>) {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    put(
        root,
        "leyline.yml",
        "schema: leyline/v0\nkind: workspace\nid: dddddddd-0000-4000-8000-000000000001\nname: Look\n",
    );
    put(root, "spaces/lab/space.yml", SPACE);
    put(root, "spaces/lab/locations/north.yml", NORTH);
    put(root, ROUTER_PATH, ROUTER);
    put(root, SW_PATH, IN_NORTH);
    let open = open_workspace(root.to_str().unwrap().to_owned(), default_limits()).unwrap();
    (dir, open)
}

#[test]
fn the_tree_and_the_details_show_the_colour_a_resource_takes() {
    let (_dir, workspace) = workspace();
    let tree = workspace.tree();
    let space = &tree.spaces[0];
    assert_eq!(space.colour, Some(Colour::Blue));
    assert_eq!(space.locations[0].colour, Some(Colour::Orange));
    // Its own colour, then the space's for a resource without a location.
    let own = &space.locations[0].resources[0];
    assert_eq!(own.colour, Some(Colour::Green));
    assert_eq!(own.description.as_deref(), Some("Core switch"));
    let loose = &space.resources[0];
    assert_eq!(loose.colour, Some(Colour::Blue));
    assert_eq!(loose.description, None);

    let details = workspace.resource(ROUTER_PATH.to_owned()).unwrap();
    let fields = details.fields.unwrap();
    assert_eq!(fields.colour, None);
    assert_eq!(fields.effective_colour, Some(Colour::Blue));
    let sw = workspace
        .resource(SW_PATH.to_owned())
        .unwrap()
        .fields
        .unwrap();
    assert_eq!(sw.colour, Some(Colour::Green));
    assert_eq!(sw.description.as_deref(), Some("Core switch"));

    let overview = workspace.overview("lab".to_owned(), None, 5).unwrap();
    assert_eq!(overview.colour, Some(Colour::Blue));
    let narrowed = workspace
        .overview(
            "lab".to_owned(),
            Some("spaces/lab/locations/north.yml".to_owned()),
            5,
        )
        .unwrap();
    assert_eq!(narrowed.location.unwrap().colour, Some(Colour::Orange));
}

#[test]
fn a_form_writes_the_description_and_the_colour() {
    let (dir, workspace) = workspace();
    let edit = workspace.edit_resource(ROUTER_PATH.to_owned()).unwrap();
    assert_eq!(edit.form.colour, None);
    let mut form = edit.form;
    form.description = Some("Edge router".to_owned());
    form.colour = Some(Colour::Purple);
    let saved = workspace
        .save_resource(
            ROUTER_PATH.to_owned(),
            form.clone(),
            Some(edit.version),
            false,
        )
        .unwrap();
    assert_eq!(
        fs::read_to_string(dir.path().join(ROUTER_PATH)).unwrap(),
        format!("{ROUTER}description: Edge router\ncolour: purple\n")
    );
    let again = saved
        .workspace
        .edit_resource(ROUTER_PATH.to_owned())
        .unwrap();
    assert_eq!(again.form, form);

    // A space and a location write their colour, too.
    let space = workspace.edit_space("lab".to_owned()).unwrap();
    let mut form: SpaceForm = space.form;
    assert_eq!(form.colour, Some(Colour::Blue));
    form.colour = Some(Colour::Grey);
    workspace
        .save_space(
            "spaces/lab/space.yml".to_owned(),
            form,
            Some(space.version),
            false,
        )
        .unwrap();
    assert_eq!(
        fs::read_to_string(dir.path().join("spaces/lab/space.yml")).unwrap(),
        SPACE.replace("blue", "grey")
    );
}

#[test]
fn a_secret_in_a_description_is_held_back() {
    let (dir, workspace) = workspace();
    let edit = workspace.edit_resource(ROUTER_PATH.to_owned()).unwrap();
    let mut form = edit.form;
    form.description = Some("password: hunter2hunter2".to_owned());
    let result = workspace.save_resource(ROUTER_PATH.to_owned(), form, Some(edit.version), false);
    assert!(
        matches!(result, Err(ObjectWriteError::SuspectedSecrets { .. })),
        "{:?}",
        result.err()
    );
    assert_eq!(
        fs::read_to_string(dir.path().join(ROUTER_PATH)).unwrap(),
        ROUTER
    );
}
