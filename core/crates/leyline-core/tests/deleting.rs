//! Deleting a space, a location or a resource (ADR 0023, decided on
//! 2026-12-14): the plan, the references it clears, the move to the Trash,
//! which a rename stands in for, Undo, and the same in a `.leyline` file.

mod zipkit;

use std::fs;
use std::path::{Path, PathBuf};

use leyline_core::model::Kind;
use leyline_core::{
    ClearedField, Code, ConflictKind, DeleteTarget, DeletionCheck, DeletionPlan, FolderSource,
    Limits, NotEditable, RemovedBecause, SaveStore, SingleFile, Workspace, WriteError,
};
use tempfile::TempDir;
use zipkit::{Item, Zip};

const HOST: &str = "aaaaaaaa-0000-4000-8000-000000000010";
const VM: &str = "aaaaaaaa-0000-4000-8000-000000000011";
const RACK: &str = "aaaaaaaa-0000-4000-8000-000000000020";
const ROUTE: &str = "aaaaaaaa-0000-4000-8000-000000000040";
const E1: &str = "aaaaaaaa-0000-4000-8000-000000000050";

fn files() -> Vec<(&'static str, String)> {
    vec![
        (
            "leyline.yml",
            "schema: leyline/v0\nkind: workspace\nid: aaaaaaaa-0000-4000-8000-000000000001\nname: Delete\n".to_owned(),
        ),
        (
            "spaces/lab/space.yml",
            "schema: leyline/v0\nkind: space\nid: aaaaaaaa-0000-4000-8000-000000000002\nname: Lab\n".to_owned(),
        ),
        (
            "spaces/lab/locations/rack.yml",
            format!("schema: leyline/v0\nkind: location\nid: {RACK}\nname: Rack\n"),
        ),
        (
            "spaces/lab/networks/mgmt.yml",
            format!(
                "schema: leyline/v0\nkind: network\nid: aaaaaaaa-0000-4000-8000-000000000030\nname: Management\ncidr: 192.0.2.0/24\nlocation: {RACK}  # in the rack\n"
            ),
        ),
        (
            "spaces/lab/resources/host.yml",
            format!(
                "schema: leyline/v0\nkind: resource\nid: {HOST}\nname: host\ntype: device\nlocation: {RACK}\naddress: 192.0.2.10\naccess:\n  - id: ssh\n    protocol: ssh\n  - id: web\n    protocol: web\n    url: https://host.example.com/\n"
            ),
        ),
        (
            "spaces/lab/resources/vm.yml",
            format!(
                "# A virtual machine.\nschema: leyline/v0\nkind: resource\nid: {VM}\nname: vm\ntype: service\nlocation: {RACK}\nparent: {HOST}  # runs on host\naddress: 192.0.2.11\n"
            ),
        ),
        (
            "spaces/lab/resources/found.yml",
            format!(
                "schema: leyline/v0\nkind: resource\nid: aaaaaaaa-0000-4000-8000-000000000012\nname: found\ntype: device\nstatus: discovered\naddress: 192.0.2.50\nevidence:\n  - date: \"2026-12-01\"\n    source: DHCP leases of host\n    resource: {HOST}\n    finding: 192.0.2.50 leased\n"
            ),
        ),
        (
            "spaces/lab/routes/via-host.yml",
            format!(
                "schema: leyline/v0\nkind: route\nid: {ROUTE}\nname: Through host\ntype: jump\njump:\n  resource: {HOST}\n  access: ssh\n"
            ),
        ),
        (
            "spaces/lab/resources/behind.yml",
            format!(
                "schema: leyline/v0\nkind: resource\nid: aaaaaaaa-0000-4000-8000-000000000013\nname: behind\ntype: device\naddress: 192.0.2.60\naccess:\n  - id: ssh\n    protocol: ssh\n    route: {ROUTE}\n"
            ),
        ),
        (
            "spaces/lab/events/e1.yml",
            format!(
                "schema: leyline/v0\nkind: event\nid: {E1}\nresource: {HOST}\nnoticed: \"2026-12-01\"\ntype: update\nsource: person\nsummary: Updated\nchanges:\n  - {{field: version, from: \"1\", to: \"2\"}}\n"
            ),
        ),
        (
            "spaces/lab/events/e2.yml",
            format!(
                "schema: leyline/v0\nkind: event\nid: aaaaaaaa-0000-4000-8000-000000000051\nresource: {VM}\nnoticed: \"2026-12-02\"\ntype: undo\nsource: person\nsummary: Undone\nundoes: {E1}\nchanges:\n  - {{field: version, from: \"2\", to: \"1\"}}\n"
            ),
        ),
        (
            "spaces/lab/procedures/restart.md",
            format!(
                "---\nschema: leyline/v0\nkind: procedure\nid: aaaaaaaa-0000-4000-8000-000000000060\ntitle: Restart\neffect: change\nowner: Lab\napplies_to:\n  resources:\n    - {HOST}\n    - {VM}\n---\n\n# Restart\n\n## When to use\n\nx\n\n## Steps\n\nx\n\n## Expected result\n\nx\n\n## Verification\n\nx\n\n## Rollback\n\nx\n"
            ),
        ),
        (
            "spaces/lab/notes/README.md",
            format!("# Lab\n\nSee [host](../resources/host.yml#id={HOST}).\n"),
        ),
        (
            "spaces/office/space.yml",
            "schema: leyline/v0\nkind: space\nid: aaaaaaaa-0000-4000-8000-000000000003\nname: Office\n".to_owned(),
        ),
        (
            "spaces/office/resources/app.yml",
            format!(
                "schema: leyline/v0\nkind: resource\nid: aaaaaaaa-0000-4000-8000-000000000070\nname: app\ntype: service\nlinks:\n  - relation: runs-on\n    space: aaaaaaaa-0000-4000-8000-000000000002\n    resource: {VM}\n  # The host itself.\n  - relation: related\n    space: aaaaaaaa-0000-4000-8000-000000000002\n    resource: {HOST}\n"
            ),
        ),
        (
            "procedures/shared.md",
            format!(
                "---\nschema: leyline/v0\nkind: procedure\nid: aaaaaaaa-0000-4000-8000-000000000061\ntitle: Shared\neffect: read\nowner: Everyone\napplies_to:\n  resources:\n    - {HOST}\n---\n\n# Shared\n\n## When to use\n\nx\n\n## Steps\n\nx\n\n## Expected result\n\nx\n\n## Verification\n\nx\n\n## Rollback\n\nx\n"
            ),
        ),
    ]
}

const LAB: &str = "aaaaaaaa-0000-4000-8000-000000000002";
const VIA_LAB: &str = "aaaaaaaa-0000-4000-8000-000000000041";

/// A jump route in the office space through the lab's host, and an office
/// resource reached through it.
fn cross_space_route() -> Vec<(&'static str, String)> {
    vec![
        (
            "spaces/office/routes/via-lab.yml",
            format!(
                "schema: leyline/v0\nkind: route\nid: {VIA_LAB}\nname: Through the lab host\ntype: jump\njump:\n  space: {LAB}\n  resource: {HOST}\n  access: ssh\n"
            ),
        ),
        (
            "spaces/office/resources/db.yml",
            format!(
                "schema: leyline/v0\nkind: resource\nid: aaaaaaaa-0000-4000-8000-000000000071\nname: db\ntype: device\naddress: 192.0.2.70\naccess:\n  - id: ssh\n    protocol: ssh\n    route: {VIA_LAB}\n"
            ),
        ),
    ]
}

fn put(root: &Path, path: &str, bytes: &[u8]) {
    let full = root.join(path);
    fs::create_dir_all(full.parent().expect("parent")).expect("mkdir");
    fs::write(full, bytes).expect("write");
}

/// A workspace folder and a Trash folder next to it on one file system.
fn setup() -> (TempDir, PathBuf, PathBuf) {
    let dir = tempfile::tempdir().expect("temp dir");
    let root = dir.path().join("workspace");
    let trash = dir.path().join("Trash");
    fs::create_dir_all(&trash).expect("trash");
    for (path, text) in files() {
        put(&root, path, text.as_bytes());
    }
    (dir, root, trash)
}

fn limits() -> Limits {
    Limits::default()
}

fn open(root: &Path) -> (FolderSource, Workspace) {
    let folder = FolderSource::open(root).expect("open");
    let workspace = Workspace::read(&folder, &limits());
    (folder, workspace)
}

fn errors(workspace: &Workspace) -> Vec<String> {
    workspace
        .check()
        .problems
        .iter()
        .filter(|p| p.severity() == leyline_core::Severity::Error)
        .map(|p| format!("{:?} {:?} {:?}", p.code, p.file, p.pointer))
        .collect()
}

fn read(root: &Path, path: &str) -> String {
    fs::read_to_string(root.join(path)).expect("read")
}

/// What the shell does: moves each item to the Trash, and gives where
/// each landed.
fn shell_moves(check: &DeletionCheck, trash: &Path) -> Vec<(PathBuf, PathBuf)> {
    check
        .items
        .iter()
        .enumerate()
        .map(|(i, item)| {
            let target = trash.join(format!(
                "{i}-{}",
                item.location.file_name().expect("name").to_string_lossy()
            ));
            fs::rename(&item.location, &target).expect("move to the Trash");
            (item.location.clone(), target)
        })
        .collect()
}

/// Deletes `target` the way the shell does, and gives the plan, what
/// landed in the Trash and the workspace after.
fn delete(
    root: &Path,
    trash: &Path,
    target: DeleteTarget<'_>,
) -> (DeletionPlan, Vec<(PathBuf, PathBuf)>, Workspace) {
    let (folder, workspace) = open(root);
    let plan = workspace
        .plan_deletion(&folder, target, &limits())
        .expect("plan");
    let check = workspace
        .start_deletion(&folder, &plan, &limits())
        .expect("start");
    let landed = shell_moves(&check, trash);
    let after = workspace
        .finish_deletion(&folder, check, &limits())
        .expect("finish");
    (plan, landed, after)
}

fn cleared(plan: &DeletionPlan) -> Vec<(String, ClearedField)> {
    let mut out: Vec<(String, ClearedField)> = plan
        .cleared
        .iter()
        .map(|c| (c.path.clone(), c.field))
        .collect();
    out.sort();
    out
}

#[test]
fn the_fixture_has_no_errors() {
    let (_dir, root, _) = setup();
    let (_, workspace) = open(&root);
    assert_eq!(errors(&workspace), Vec::<String>::new());
}

#[test]
fn deleting_a_resource_clears_every_reference_to_it_in_one_change() {
    let (_dir, root, trash) = setup();
    let (plan, landed, after) = delete(
        &root,
        &trash,
        DeleteTarget::Object("spaces/lab/resources/host.yml"),
    );
    assert_eq!(plan.kind, Kind::Resource);
    assert_eq!(plan.name, "host");
    let removed: Vec<(&str, RemovedBecause)> = plan
        .removed
        .iter()
        .map(|r| (r.path.as_str(), r.because))
        .collect();
    assert_eq!(
        removed,
        vec![
            ("spaces/lab/resources/host.yml", RemovedBecause::Target),
            ("spaces/lab/events/e1.yml", RemovedBecause::EventOfResource),
            ("spaces/lab/events/e2.yml", RemovedBecause::UndoOfEvent),
            ("spaces/lab/routes/via-host.yml", RemovedBecause::JumpRoute),
        ]
    );
    assert_eq!(plan.removed[0].access, 2);
    assert_eq!(
        cleared(&plan),
        vec![
            ("procedures/shared.md".to_owned(), ClearedField::AppliesTo),
            (
                "spaces/lab/procedures/restart.md".to_owned(),
                ClearedField::AppliesTo
            ),
            (
                "spaces/lab/resources/behind.yml".to_owned(),
                ClearedField::Route
            ),
            (
                "spaces/lab/resources/found.yml".to_owned(),
                ClearedField::Evidence
            ),
            (
                "spaces/lab/resources/vm.yml".to_owned(),
                ClearedField::Parent
            ),
            (
                "spaces/office/resources/app.yml".to_owned(),
                ClearedField::Link
            ),
        ]
    );
    assert_eq!(landed.len(), 4);
    for (from, to) in &landed {
        assert!(!from.exists());
        assert!(to.exists());
    }
    assert_eq!(errors(&after), Vec::<String>::new());
    // Minimal edits: comments and the other fields stay.
    assert_eq!(
        read(&root, "spaces/lab/resources/vm.yml"),
        format!(
            "# A virtual machine.\nschema: leyline/v0\nkind: resource\nid: {VM}\nname: vm\ntype: service\nlocation: {RACK}\naddress: 192.0.2.11\n"
        )
    );
    assert_eq!(
        read(&root, "spaces/office/resources/app.yml"),
        format!(
            "schema: leyline/v0\nkind: resource\nid: aaaaaaaa-0000-4000-8000-000000000070\nname: app\ntype: service\nlinks:\n  - relation: runs-on\n    space: aaaaaaaa-0000-4000-8000-000000000002\n    resource: {VM}\n  # The host itself.\n"
        )
    );
    let restart = read(&root, "spaces/lab/procedures/restart.md");
    assert!(
        restart.contains(&format!(
            "applies_to:\n  resources:\n    - {VM}\n---\n\n# Restart\n"
        )),
        "{restart}"
    );
    let shared = read(&root, "procedures/shared.md");
    assert!(!shared.contains("applies_to"), "{shared}");
    assert!(shared.ends_with("## Rollback\n\nx\n"));
    assert!(!read(&root, "spaces/lab/resources/behind.yml").contains("route"));
    assert!(!root.join("spaces/lab/events/e2.yml").exists());
    let found = read(&root, "spaces/lab/resources/found.yml");
    assert!(
        found.contains("    source: DHCP leases of host\n    finding: 192.0.2.50 leased\n"),
        "{found}"
    );
    // Note text is never changed; the link shows among the links to fix.
    assert_eq!(
        read(&root, "spaces/lab/notes/README.md"),
        format!("# Lab\n\nSee [host](../resources/host.yml#id={HOST}).\n")
    );
}

#[test]
fn deleting_a_location_clears_it_from_resources_and_networks() {
    let (_dir, root, trash) = setup();
    let (plan, _, after) = delete(
        &root,
        &trash,
        DeleteTarget::Object("spaces/lab/locations/rack.yml"),
    );
    assert_eq!(plan.kind, Kind::Location);
    assert_eq!(plan.removed.len(), 1);
    assert_eq!(
        cleared(&plan),
        vec![
            (
                "spaces/lab/networks/mgmt.yml".to_owned(),
                ClearedField::Location
            ),
            (
                "spaces/lab/resources/host.yml".to_owned(),
                ClearedField::Location
            ),
            (
                "spaces/lab/resources/vm.yml".to_owned(),
                ClearedField::Location
            ),
        ]
    );
    assert!(plan.cleared.iter().all(|c| c.target.as_str() == RACK));
    assert_eq!(errors(&after), Vec::<String>::new());
    assert_eq!(
        read(&root, "spaces/lab/networks/mgmt.yml"),
        "schema: leyline/v0\nkind: network\nid: aaaaaaaa-0000-4000-8000-000000000030\nname: Management\ncidr: 192.0.2.0/24\n"
    );
    assert!(!root.join("spaces/lab/locations/rack.yml").exists());
}

#[test]
fn a_space_goes_with_its_contents_and_links_from_other_spaces_are_cleared() {
    let (_dir, root, trash) = setup();
    put(&root, "spaces/lab/README.txt", b"another tool's file\n");
    put(
        &root,
        "spaces/lab/backups/old.tar",
        b"another tool's folder\n",
    );
    // What the walk skips silently is no change of the folder.
    put(&root, "spaces/lab/.DS_Store", b"Finder\n");
    put(&root, "spaces/lab/resources/._host.yml", b"metadata\n");
    let (plan, landed, after) = delete(&root, &trash, DeleteTarget::Space("lab"));
    assert_eq!(plan.kind, Kind::Space);
    assert_eq!(plan.name, "Lab");
    assert_eq!(plan.removed[0].path, "spaces/lab/space.yml");
    assert_eq!(plan.removed.len(), 12);
    let count = |kind: Option<Kind>| plan.removed.iter().filter(|r| r.kind == kind).count();
    assert_eq!(count(Some(Kind::Resource)), 4);
    assert_eq!(count(Some(Kind::Location)), 1);
    assert_eq!(count(Some(Kind::Event)), 2);
    assert_eq!(count(Some(Kind::Procedure)), 1);
    assert_eq!(count(None), 1);
    assert_eq!(plan.removed.iter().map(|r| r.access).sum::<usize>(), 3);
    assert_eq!(
        plan.other_files,
        vec![
            "spaces/lab/README.txt".to_owned(),
            "spaces/lab/backups".to_owned()
        ]
    );
    assert_eq!(plan.leaves(), vec!["spaces/lab".to_owned()]);
    assert_eq!(
        cleared(&plan),
        vec![
            ("procedures/shared.md".to_owned(), ClearedField::AppliesTo),
            (
                "spaces/office/resources/app.yml".to_owned(),
                ClearedField::Link
            ),
            (
                "spaces/office/resources/app.yml".to_owned(),
                ClearedField::Link
            ),
        ]
    );
    // The whole folder went, with the file Leyline does not read.
    assert_eq!(landed.len(), 1);
    assert!(landed[0].1.join("README.txt").exists());
    assert!(landed[0].1.join("backups/old.tar").exists());
    assert!(!root.join("spaces/lab").exists());
    assert_eq!(errors(&after), Vec::<String>::new());
    assert!(!read(&root, "spaces/office/resources/app.yml").contains("links"));
}

#[test]
fn a_jump_route_in_another_space_goes_with_the_space_it_goes_through() {
    let (_dir, root, trash) = setup();
    for (path, text) in cross_space_route() {
        put(&root, path, text.as_bytes());
    }
    let (folder, workspace) = open(&root);
    assert_eq!(errors(&workspace), Vec::<String>::new());
    let plan = workspace
        .plan_deletion(&folder, DeleteTarget::Space("lab"), &limits())
        .expect("plan");
    let route = "spaces/office/routes/via-lab.yml";
    assert!(
        plan.removed
            .iter()
            .any(|r| r.path == route && r.because == RemovedBecause::JumpRoute)
    );
    assert!(
        plan.cleared
            .iter()
            .any(|c| c.path == "spaces/office/resources/db.yml" && c.field == ClearedField::Route)
    );
    assert_eq!(
        plan.leaves(),
        vec!["spaces/lab".to_owned(), route.to_owned()]
    );
    let check = workspace
        .start_deletion(&folder, &plan, &limits())
        .expect("start");
    let landed = shell_moves(&check, &trash);
    assert_eq!(landed.len(), 2);
    let after = workspace
        .finish_deletion(&folder, check, &limits())
        .expect("finish");
    assert_eq!(errors(&after), Vec::<String>::new());
    assert!(!root.join("spaces/lab").exists());
    assert!(!root.join(route).exists());
    assert!(!read(&root, "spaces/office/resources/db.yml").contains("route"));
    // Undo puts all of it back.
    for (from, to) in landed {
        fs::rename(to, from).expect("put back");
    }
    let restored = after
        .restore_references(&folder, &plan, &limits())
        .expect("restored");
    for (path, text) in files().into_iter().chain(cross_space_route()) {
        assert_eq!(read(&root, path), text, "{path}");
    }
    assert_eq!(errors(&restored), Vec::<String>::new());
}

#[test]
fn undo_puts_the_files_and_the_references_back() {
    let (_dir, root, trash) = setup();
    let before: Vec<(&str, String)> = files();
    let (plan, landed, after) = delete(&root, &trash, DeleteTarget::Space("lab"));
    // The shell puts the moved items back, then the core the references.
    for (from, to) in landed {
        fs::rename(to, from).expect("put back");
    }
    let folder = FolderSource::open(&root).expect("open");
    let restored = after
        .restore_references(&folder, &plan, &limits())
        .expect("restored");
    for (path, text) in before {
        assert_eq!(read(&root, path), text, "{path}");
    }
    assert_eq!(errors(&restored), Vec::<String>::new());
}

#[test]
fn a_file_changed_after_the_plan_is_a_conflict_and_nothing_changes() {
    let (_dir, root, _) = setup();
    let (folder, workspace) = open(&root);
    let plan = workspace
        .plan_deletion(
            &folder,
            DeleteTarget::Object("spaces/lab/resources/host.yml"),
            &limits(),
        )
        .expect("plan");
    let app = "spaces/office/resources/app.yml";
    let changed = format!("{}# Changed by another person.\n", read(&root, app));
    put(&root, app, changed.as_bytes());
    let error = workspace
        .start_deletion(&folder, &plan, &limits())
        .expect_err("conflict");
    assert!(
        matches!(&error, WriteError::Conflict(c) if c.kind == ConflictKind::Changed),
        "{error:?}"
    );
    assert_eq!(read(&root, app), changed);
    for (path, text) in files() {
        if path != app {
            assert_eq!(read(&root, path), text, "{path}");
        }
    }
}

#[test]
fn a_failed_move_puts_the_references_back() {
    let (_dir, root, _) = setup();
    let (folder, workspace) = open(&root);
    let plan = workspace
        .plan_deletion(
            &folder,
            DeleteTarget::Object("spaces/lab/locations/rack.yml"),
            &limits(),
        )
        .expect("plan");
    let check = workspace
        .start_deletion(&folder, &plan, &limits())
        .expect("start");
    assert!(!read(&root, "spaces/lab/resources/vm.yml").contains("location"));
    // The move to the Trash failed: nothing left.
    let error = workspace
        .finish_deletion(&folder, check, &limits())
        .expect_err("not moved");
    assert!(matches!(error, WriteError::Io(_)), "{error:?}");
    workspace
        .restore_references(&folder, &plan, &limits())
        .expect("restored");
    for (path, text) in files() {
        assert_eq!(read(&root, path), text, "{path}");
    }
}

#[test]
fn a_file_changed_just_before_the_move_is_left_in_the_trash_and_said() {
    let (_dir, root, trash) = setup();
    let (folder, workspace) = open(&root);
    let plan = workspace
        .plan_deletion(&folder, DeleteTarget::Space("lab"), &limits())
        .expect("plan");
    let check = workspace
        .start_deletion(&folder, &plan, &limits())
        .expect("start");
    put(
        &root,
        "spaces/lab/notes/README.md",
        b"# Changed by another person\n",
    );
    let landed = shell_moves(&check, &trash);
    let error = workspace
        .finish_deletion(&folder, check, &limits())
        .expect_err("changed");
    assert!(matches!(error, WriteError::LeftInTrash { .. }), "{error:?}");
    assert!(landed[0].1.join("notes/README.md").exists());
}

#[test]
fn a_file_added_to_a_space_after_the_plan_is_a_conflict_and_nothing_changes() {
    for added in [
        "spaces/lab/resources/new.yml",
        "spaces/lab/notes/deeper/new.md",
        "spaces/lab/backups/new.tar",
    ] {
        let (_dir, root, _) = setup();
        put(
            &root,
            "spaces/lab/backups/old.tar",
            b"another tool's folder\n",
        );
        let (folder, workspace) = open(&root);
        let plan = workspace
            .plan_deletion(&folder, DeleteTarget::Space("lab"), &limits())
            .expect("plan");
        put(&root, added, b"schema: leyline/v0\n");
        let result = workspace.start_deletion(&folder, &plan, &limits());
        if added.starts_with("spaces/lab/backups/") {
            // A folder that Leyline does not read is bound to the plan only
            // by being there: what is in it goes with it.
            assert!(result.is_ok(), "{added}: {:?}", result.err());
            continue;
        }
        let error = result.expect_err("conflict");
        assert!(
            matches!(&error, WriteError::Conflict(c) if c.kind == ConflictKind::Changed),
            "{added}: {error:?}"
        );
        for (path, text) in files() {
            assert_eq!(read(&root, path), text, "{path}");
        }
    }
}

#[test]
fn a_file_added_to_a_space_just_before_the_move_is_left_in_the_trash_and_said() {
    let (_dir, root, trash) = setup();
    let (folder, workspace) = open(&root);
    let plan = workspace
        .plan_deletion(&folder, DeleteTarget::Space("lab"), &limits())
        .expect("plan");
    let check = workspace
        .start_deletion(&folder, &plan, &limits())
        .expect("start");
    put(
        &root,
        "spaces/lab/resources/new.yml",
        b"schema: leyline/v0\n",
    );
    let landed = shell_moves(&check, &trash);
    let error = workspace
        .finish_deletion(&folder, check, &limits())
        .expect_err("added");
    assert!(
        matches!(error, WriteError::LeftInTrash { current: None }),
        "{error:?}"
    );
    assert!(landed[0].1.join("resources/new.yml").exists());
}

#[test]
fn a_file_deleted_outright_instead_of_trashed_is_not_said_to_be_in_the_trash() {
    let (_dir, root, _) = setup();
    let (folder, workspace) = open(&root);
    let plan = workspace
        .plan_deletion(
            &folder,
            DeleteTarget::Object("spaces/lab/locations/rack.yml"),
            &limits(),
        )
        .expect("plan");
    let check = workspace
        .start_deletion(&folder, &plan, &limits())
        .expect("start");
    fs::remove_file(&check.items[0].location).expect("deleted outright");
    let error = workspace
        .finish_deletion(&folder, check, &limits())
        .expect_err("gone");
    assert!(
        matches!(&error, WriteError::Io(e) if e.to_string().contains("deleted outright")),
        "{error:?}"
    );
}

#[test]
fn a_missing_reference_from_before_is_left_alone() {
    let (_dir, root, trash) = setup();
    let stale = "spaces/lab/resources/stale.yml";
    put(
        &root,
        stale,
        b"schema: leyline/v0\nkind: resource\nid: aaaaaaaa-0000-4000-8000-000000000014\nname: stale\ntype: device\nparent: aaaaaaaa-0000-4000-8000-0000000000ff\n",
    );
    let (plan, _, after) = delete(
        &root,
        &trash,
        DeleteTarget::Object("spaces/lab/locations/rack.yml"),
    );
    assert!(plan.cleared.iter().all(|c| c.path != stale));
    assert!(read(&root, stale).contains("parent:"));
    let codes: Vec<Code> = after
        .check()
        .problems
        .iter()
        .filter(|p| p.severity() == leyline_core::Severity::Error)
        .map(|p| p.code)
        .collect();
    assert_eq!(codes, vec![Code::MissingReference]);
}

#[test]
fn a_workspace_whose_reading_stopped_refuses_a_deletion() {
    let (_dir, root, _) = setup();
    let folder = FolderSource::open(&root).expect("open");
    let mut stopped = 0;
    for max_entries in 1..40 {
        let small = Limits {
            max_entries,
            ..Limits::default()
        };
        let workspace = Workspace::read(&folder, &small);
        let codes: Vec<Code> = workspace.check().problems.iter().map(|p| p.code).collect();
        if !codes.contains(&Code::TooManyFiles) {
            continue;
        }
        let result = workspace.plan_deletion(
            &folder,
            DeleteTarget::Object("spaces/lab/resources/host.yml"),
            &small,
        );
        let Err(WriteError::Invalid(problems)) = &result else {
            // The walk stopped before it read the target.
            assert!(
                matches!(result, Err(WriteError::NotAnObject(_))),
                "{max_entries}: {:?}",
                result.map(|p| p.cleared)
            );
            continue;
        };
        assert!(
            problems.iter().any(|p| p.code == Code::TooManyFiles),
            "{problems:?}"
        );
        stopped += 1;
    }
    assert!(stopped > 0, "no limit read the target and then stopped");
}

#[test]
fn an_object_file_that_was_not_read_refuses_a_deletion_unless_it_goes() {
    let (_dir, root, _) = setup();
    // It may name the host; nobody can tell.
    let broken = "spaces/office/resources/broken.yml";
    put(
        &root,
        broken,
        format!("parent: {HOST}\nname: [\n").as_bytes(),
    );
    // Neither of these can hold a reference that a deletion clears.
    put(&root, "spaces/office/README.txt", b"another tool's file\n");
    put(&root, "spaces/office/notes/bad.md", &[0xff, 0xfe, b'\n']);
    let (folder, workspace) = open(&root);
    let result = workspace.plan_deletion(
        &folder,
        DeleteTarget::Object("spaces/lab/resources/host.yml"),
        &limits(),
    );
    let Err(WriteError::Invalid(problems)) = &result else {
        panic!("{:?}", result.map(|p| p.cleared));
    };
    assert_eq!(
        problems.first().and_then(|p| p.file.as_deref()),
        Some(broken)
    );
    assert!(
        problems.iter().all(|p| p.file.as_deref() == Some(broken)),
        "{problems:?}"
    );
    // A link in an object folder is not read either.
    fs::remove_file(root.join(broken)).expect("remove");
    let linked = root.join("spaces/office/resources/linked.yml");
    std::os::unix::fs::symlink(root.join("spaces/office/resources/app.yml"), &linked)
        .expect("link");
    let (folder, workspace) = open(&root);
    let result = workspace.plan_deletion(
        &folder,
        DeleteTarget::Object("spaces/lab/resources/host.yml"),
        &limits(),
    );
    assert!(
        matches!(&result, Err(WriteError::Invalid(p)) if p.iter().all(|p| p.code == Code::LinkNotFollowed)),
        "{:?}",
        result.map(|p| p.cleared)
    );
    // The office space goes with what was not read in it.
    let (_dir, root, trash) = setup();
    put(
        &root,
        broken,
        format!("parent: {HOST}\nname: [\n").as_bytes(),
    );
    let (plan, _, _) = delete(&root, &trash, DeleteTarget::Space("office"));
    assert!(plan.removed.iter().any(|r| r.path == broken));
}

#[test]
fn a_generated_resource_is_not_deleted_or_changed() {
    let (_dir, root, _) = setup();
    let generated = "spaces/lab/resources/gen.yml";
    put(
        &root,
        generated,
        format!(
            "schema: leyline/v0\nkind: resource\nid: aaaaaaaa-0000-4000-8000-000000000015\nname: gen\ntype: service\nparent: {HOST}\nsource: {{system: inventory, key: gen}}\n"
        )
        .as_bytes(),
    );
    let (folder, workspace) = open(&root);
    let error = workspace
        .plan_deletion(&folder, DeleteTarget::Object(generated), &limits())
        .expect_err("generated");
    assert!(
        matches!(error, WriteError::NotEditable(NotEditable::Generated)),
        "{error:?}"
    );
    let error = workspace
        .plan_deletion(
            &folder,
            DeleteTarget::Object("spaces/lab/resources/host.yml"),
            &limits(),
        )
        .expect_err("names it");
    assert!(
        matches!(&error, WriteError::NotCleared { path, reason: NotEditable::Generated } if path == generated),
        "{error:?}"
    );
}

#[test]
fn a_reference_that_cannot_be_edited_refuses_with_its_file() {
    let (_dir, root, _) = setup();
    // The links are a flow list over several lines, which the minimal
    // edit refuses to change.
    let app = "spaces/office/resources/app.yml";
    put(
        &root,
        app,
        format!(
            "schema: leyline/v0\nkind: resource\nid: aaaaaaaa-0000-4000-8000-000000000070\nname: app\ntype: service\nlinks: [{{relation: related, space: aaaaaaaa-0000-4000-8000-000000000002, resource: {VM}}},\n  {{relation: related, space: aaaaaaaa-0000-4000-8000-000000000002, resource: {HOST}}}]\n"
        )
        .as_bytes(),
    );
    let (folder, workspace) = open(&root);
    let result = workspace.plan_deletion(
        &folder,
        DeleteTarget::Object("spaces/lab/resources/host.yml"),
        &limits(),
    );
    assert!(
        matches!(&result, Err(WriteError::NotCleared { path, reason: NotEditable::FlowOverLines(_) }) if path == app),
        "{:?}",
        result.err()
    );
}

#[test]
fn only_spaces_locations_and_resources_are_deleted_here() {
    let (_dir, root, _) = setup();
    let (folder, workspace) = open(&root);
    for target in [
        DeleteTarget::Object("spaces/lab/routes/via-host.yml"),
        DeleteTarget::Object("spaces/lab/notes/README.md"),
        DeleteTarget::Object("spaces/lab/space.yml"),
        DeleteTarget::Object("spaces/lab/resources/none.yml"),
        DeleteTarget::Space("none"),
    ] {
        assert!(
            matches!(
                workspace.plan_deletion(&folder, target, &limits()),
                Err(WriteError::NotAnObject(_))
            ),
            "{target:?}"
        );
    }
}

// ---------------------------------------------------------------------------
// A `.leyline` file
// ---------------------------------------------------------------------------

struct FileSetup {
    _dir: TempDir,
    path: PathBuf,
    store: SaveStore,
}

fn file_setup() -> FileSetup {
    file_setup_with(&files())
}

fn file_setup_with(files: &[(&str, String)]) -> FileSetup {
    let dir = tempfile::tempdir().expect("temp dir");
    fs::create_dir(dir.path().join("files")).expect("mkdir");
    let path = dir.path().join("files/work.leyline");
    let items: Vec<Item> = files
        .iter()
        .map(|(path, text)| Item::file(path, text.as_bytes()))
        .collect();
    fs::write(&path, Zip::new(items).build()).expect("write");
    let store = SaveStore::open(&dir.path().join("store"), 3).expect("store");
    FileSetup {
        _dir: dir,
        path,
        store,
    }
}

fn open_file(setup: &FileSetup) -> SingleFile {
    let file = SingleFile::open(&setup.path, &limits()).expect("opens");
    setup
        .store
        .keep_base(file.path(), file.source().bytes())
        .expect("base");
    file
}

fn text_in(file: &SingleFile, path: &str) -> Option<String> {
    leyline_core::Source::read(file.source(), path, u64::MAX)
        .ok()
        .map(|b| String::from_utf8(b).expect("utf-8"))
}

fn save_all(file: &mut SingleFile, changes: &[leyline_core::FileChange], setup: &FileSetup) {
    let edits: Vec<_> = changes
        .iter()
        .flat_map(leyline_core::FileChange::edits)
        .collect();
    file.save(&edits, &setup.store, &limits()).expect("saved");
}

#[test]
fn a_space_is_deleted_from_a_file_in_one_save_and_undo_brings_it_back() {
    let setup = file_setup();
    let mut file = open_file(&setup);
    let plan = file
        .plan_deletion(DeleteTarget::Space("lab"), &limits())
        .expect("plan");
    assert_eq!(plan.other_files, Vec::<String>::new());
    let changes = file.deletion_change(&plan, &limits()).expect("change");
    save_all(&mut file, &changes, &setup);
    let after = file.workspace(&limits());
    assert_eq!(errors(&after), Vec::<String>::new());
    assert!(text_in(&file, "spaces/lab/space.yml").is_none());
    assert!(text_in(&file, "spaces/lab/notes/README.md").is_none());
    assert!(
        !text_in(&file, "spaces/office/resources/app.yml")
            .expect("app")
            .contains("links")
    );
    let undo = file.restore_change(&plan, &limits()).expect("undo");
    save_all(&mut file, &undo, &setup);
    for (path, text) in files() {
        assert_eq!(
            text_in(&file, path).as_deref(),
            Some(text.as_str()),
            "{path}"
        );
    }
}

#[test]
fn a_resource_is_deleted_from_a_file_with_its_references_cleared() {
    let setup = file_setup();
    let mut file = open_file(&setup);
    let plan = file
        .plan_deletion(
            DeleteTarget::Object("spaces/lab/resources/host.yml"),
            &limits(),
        )
        .expect("plan");
    assert_eq!(plan.removed.len(), 4);
    assert_eq!(plan.cleared.len(), 6);
    let changes = file.deletion_change(&plan, &limits()).expect("change");
    save_all(&mut file, &changes, &setup);
    assert_eq!(errors(&file.workspace(&limits())), Vec::<String>::new());
    assert!(text_in(&file, "spaces/lab/events/e1.yml").is_none());
    assert!(
        !text_in(&file, "spaces/lab/resources/vm.yml")
            .expect("vm")
            .contains("parent")
    );
}

#[test]
fn a_file_changed_since_the_plan_refuses_the_deletion() {
    let setup = file_setup();
    let mut file = open_file(&setup);
    let plan = file
        .plan_deletion(
            DeleteTarget::Object("spaces/lab/locations/rack.yml"),
            &limits(),
        )
        .expect("plan");
    let vm = "spaces/lab/resources/vm.yml";
    let other = file
        .plan_deletion(
            DeleteTarget::Object("spaces/lab/resources/host.yml"),
            &limits(),
        )
        .expect("other plan");
    let changes = file.deletion_change(&other, &limits()).expect("change");
    save_all(&mut file, &changes, &setup);
    assert!(text_in(&file, vm).is_some());
    let error = file
        .deletion_change(&plan, &limits())
        .expect_err("conflict");
    assert!(matches!(error, WriteError::Conflict(_)), "{error:?}");
}

#[test]
fn a_jump_route_in_another_space_goes_from_a_file_with_the_space() {
    let all: Vec<(&str, String)> = files().into_iter().chain(cross_space_route()).collect();
    let setup = file_setup_with(&all);
    let mut file = open_file(&setup);
    let plan = file
        .plan_deletion(DeleteTarget::Space("lab"), &limits())
        .expect("plan");
    let route = "spaces/office/routes/via-lab.yml";
    assert!(
        plan.removed
            .iter()
            .any(|r| r.path == route && r.because == RemovedBecause::JumpRoute)
    );
    let changes = file.deletion_change(&plan, &limits()).expect("change");
    save_all(&mut file, &changes, &setup);
    assert_eq!(errors(&file.workspace(&limits())), Vec::<String>::new());
    assert!(text_in(&file, route).is_none());
    assert!(text_in(&file, "spaces/lab/space.yml").is_none());
    assert!(
        !text_in(&file, "spaces/office/resources/db.yml")
            .expect("db")
            .contains("route")
    );
    let undo = file.restore_change(&plan, &limits()).expect("undo");
    save_all(&mut file, &undo, &setup);
    for (path, text) in &all {
        assert_eq!(
            text_in(&file, path).as_deref(),
            Some(text.as_str()),
            "{path}"
        );
    }
}

#[test]
fn a_file_in_the_space_that_the_plan_did_not_see_refuses_the_deletion_from_a_file() {
    let setup = file_setup();
    let file = open_file(&setup);
    let plan = file
        .plan_deletion(DeleteTarget::Space("lab"), &limits())
        .expect("plan");
    // The archive on disk was read again and holds one more file there.
    let mut more = files();
    more.push(("spaces/lab/notes/later.md", "# Written later\n".to_owned()));
    let later = file_setup_with(&more);
    let error = open_file(&later)
        .deletion_change(&plan, &limits())
        .expect_err("conflict");
    assert!(
        matches!(&error, WriteError::Conflict(c) if c.kind == ConflictKind::Changed),
        "{error:?}"
    );
}

#[test]
fn a_file_whose_reading_stopped_refuses_a_deletion() {
    let setup = file_setup();
    let file = open_file(&setup);
    let small = Limits {
        max_entries: 10,
        ..Limits::default()
    };
    let error = file
        .plan_deletion(DeleteTarget::Space("office"), &small)
        .expect_err("not read whole");
    assert!(
        matches!(error, WriteError::NotWritable(_) | WriteError::Invalid(_)),
        "{error:?}"
    );
}
