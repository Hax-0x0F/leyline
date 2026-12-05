//! Links in notes on a workspace folder built when the test runs: resolving
//! object and note links, proposals for stale paths and broken links, and
//! renaming or moving a note with the links to it fixed (ADR 0018).

use std::fs;
use std::path::Path;

use leyline_core::{
    Broken, ConflictKind, FolderSource, Limits, LinkSaveError, LinkState, LinkTarget, NotANote,
    SecretCheck, Workspace, WriteError, markdown_link, model::Kind,
};
use tempfile::TempDir;

const WORKSPACE: &str =
    "schema: leyline/v0\nkind: workspace\nid: aaaaaaaa-0018-4000-8000-000000000001\nname: Links\n";
const LAB: &str =
    "schema: leyline/v0\nkind: space\nid: aaaaaaaa-0018-4000-8000-000000000002\nname: Lab\n";
const SITE: &str =
    "schema: leyline/v0\nkind: space\nid: aaaaaaaa-0018-4000-8000-000000000003\nname: Site\n";
const ROUTER_ID: &str = "aaaaaaaa-0018-4000-8000-000000000010";
const ROUTER: &str = "schema: leyline/v0
kind: resource
id: aaaaaaaa-0018-4000-8000-000000000010
name: router
type: device
address: 192.0.2.1
access:
  - id: ssh
    protocol: ssh
  - id: panel
    protocol: web
    url: https://router.example.com/
";
const PROCEDURE: &str = "---
schema: leyline/v0
kind: procedure
id: aaaaaaaa-0018-4000-8000-000000000020
title: Restore a backup
effect: change
---

# Restore a backup

See [the backups note](../notes/Backups%20old.md).

## When to use

## Steps

## Expected result

## Verification

## Rollback
";

const BACKUPS: &str = "spaces/lab/notes/Backups old.md";
const INDEX: &str = "spaces/lab/notes/README.md";
const DEEP: &str = "spaces/lab/notes/howto/restore.md";

fn put(root: &Path, path: &str, text: &str) {
    let full = root.join(path);
    fs::create_dir_all(full.parent().expect("parent")).expect("mkdir");
    fs::write(full, text).expect("write");
}

fn read(root: &Path, path: &str) -> String {
    fs::read_to_string(root.join(path)).expect("read")
}

/// The space `lab` with a router, a procedure and three notes that link to
/// each other, and the space `site`.
fn workspace_dir() -> TempDir {
    let dir = tempfile::tempdir().expect("temp dir");
    let root = dir.path();
    put(root, "leyline.yml", WORKSPACE);
    put(root, "spaces/lab/space.yml", LAB);
    put(root, "spaces/site/space.yml", SITE);
    put(root, "spaces/lab/resources/router.yml", ROUTER);
    put(root, "spaces/lab/procedures/restore.md", PROCEDURE);
    put(
        root,
        BACKUPS,
        &format!(
            "# Backups\n\nOn [the router](../resources/router.yml#id={ROUTER_ID}&access=ssh).\nSee [the index](README.md) and [restore](howto/restore.md#steps).\n"
        ),
    );
    put(
        root,
        INDEX,
        "# Lab\n\n- [Backups](Backups%20old.md)\n- [Again][b]\n\n```\n[in code](Backups%20old.md)\n```\n\n[b]: <Backups%20old.md> \"Backups\"\n",
    );
    put(
        root,
        DEEP,
        "# Restore\n\nFirst read [backups](../Backups%20old.md#nightly) and `[code](../Backups%20old.md)`.\n",
    );
    dir
}

fn open(root: &Path) -> (FolderSource, Workspace) {
    let folder = FolderSource::open(root).expect("open");
    let workspace = Workspace::read(&folder, &Limits::default());
    (folder, workspace)
}

fn states(workspace: &Workspace, note: &str) -> Vec<LinkState> {
    workspace
        .links(note)
        .expect("a note")
        .into_iter()
        .map(|l| l.state)
        .collect()
}

#[test]
fn resolves_object_and_note_links_in_a_note() {
    let dir = workspace_dir();
    let (_, workspace) = open(dir.path());
    assert_eq!(
        states(&workspace, BACKUPS),
        vec![
            LinkState::Object {
                path: "spaces/lab/resources/router.yml".into(),
                kind: Some(Kind::Resource),
                stale: None,
                access_missing: false,
            },
            LinkState::Note { path: INDEX.into() },
            LinkState::Note { path: DEEP.into() },
        ]
    );
    assert_eq!(workspace.links_to_fix(), vec![]);
    assert!(workspace.links("spaces/lab/resources/router.yml").is_none());
}

#[test]
fn a_renamed_object_still_resolves_by_id_and_its_path_is_stale() {
    let dir = workspace_dir();
    fs::rename(
        dir.path().join("spaces/lab/resources/router.yml"),
        dir.path().join("spaces/lab/resources/core router.yml"),
    )
    .expect("rename");
    let (folder, workspace) = open(dir.path());
    let fixed = format!("../resources/core%20router.yml#id={ROUTER_ID}&access=ssh");
    assert_eq!(
        states(&workspace, BACKUPS)[0],
        LinkState::Object {
            path: "spaces/lab/resources/core router.yml".into(),
            kind: Some(Kind::Resource),
            stale: Some(fixed.clone()),
            access_missing: false,
        }
    );
    let to_fix = workspace.links_to_fix();
    assert_eq!(to_fix.len(), 1);
    assert_eq!(to_fix[0].0, BACKUPS);

    let edit = workspace.propose_stale_fixes(BACKUPS).expect("a proposal");
    assert_eq!(edit.changes.len(), 1);
    assert_eq!(edit.changes[0].line, 3);
    assert_eq!(edit.changes[0].after, fixed);
    // A proposal writes nothing.
    assert!(read(dir.path(), BACKUPS).contains("../resources/router.yml#id="));

    let saved = workspace
        .save_link_edits(&folder, &[edit], SecretCheck::Look, &Limits::default())
        .expect("saved");
    assert_eq!(saved.saved.len(), 1);
    assert!(saved.failed.is_empty());
    assert!(read(dir.path(), BACKUPS).contains(&fixed));
    assert_eq!(saved.workspace.links_to_fix(), vec![]);
}

#[test]
fn a_deleted_access_entry_resolves_to_the_resource_with_a_flag() {
    let dir = workspace_dir();
    put(
        dir.path(),
        "spaces/lab/resources/router.yml",
        &ROUTER.replace("  - id: ssh\n    protocol: ssh\n", ""),
    );
    let (_, workspace) = open(dir.path());
    assert!(matches!(
        &states(&workspace, BACKUPS)[0],
        LinkState::Object { path, access_missing: true, stale: None, .. }
            if path == "spaces/lab/resources/router.yml"
    ));
    // The resource still opens, so the link needs no fix.
    assert_eq!(workspace.links_to_fix(), vec![]);
}

#[test]
fn an_object_id_that_is_missing_or_shared_is_broken() {
    let dir = workspace_dir();
    put(
        dir.path(),
        "spaces/lab/notes/ids.md",
        "[gone](x.yml#id=aaaaaaaa-0018-4000-8000-0000000000ff)\n",
    );
    put(
        dir.path(),
        "spaces/lab/resources/copy.yml",
        &ROUTER.replace("name: router", "name: copy"),
    );
    let (_, workspace) = open(dir.path());
    assert!(matches!(
        &states(&workspace, "spaces/lab/notes/ids.md")[0],
        LinkState::Broken {
            reason: Broken::NoObject,
            ..
        }
    ));
    assert!(matches!(
        &states(&workspace, BACKUPS)[0],
        LinkState::Broken {
            reason: Broken::SeveralObjects,
            ..
        }
    ));
}

#[test]
fn paths_that_try_to_leave_the_workspace_are_broken_and_never_read() {
    let outside = tempfile::tempdir().expect("outside");
    put(outside.path(), "secret.md", "outside");
    let dir = workspace_dir();
    let escape = "../".repeat(12);
    put(
        dir.path(),
        "spaces/lab/notes/escape.md",
        &format!(
            "[a]({escape}secret.md)\n[b]({}/secret.md)\n[c](../../../../x.md)\n[d](../../../leyline.yml#id=aaaaaaaa-0018-4000-8000-000000000001)\n",
            outside.path().display()
        ),
    );
    // A symbolic link inside the notes is never read, so a link through it
    // leads nowhere.
    std::os::unix::fs::symlink(outside.path(), dir.path().join("spaces/lab/notes/out"))
        .expect("symlink");
    put(
        dir.path(),
        "spaces/lab/notes/via.md",
        "[e](out/secret.md)\n",
    );
    let (_, workspace) = open(dir.path());
    let found = states(&workspace, "spaces/lab/notes/escape.md");
    assert!(found[..3].iter().all(|s| matches!(
        s,
        LinkState::Broken {
            reason: Broken::OutsideWorkspace,
            ..
        }
    )));
    // `..` up to the workspace's own top folder is inside it.
    assert!(matches!(&found[3], LinkState::Object { path, .. } if path == "leyline.yml"));
    assert!(matches!(
        &states(&workspace, "spaces/lab/notes/via.md")[0],
        LinkState::Broken {
            reason: Broken::NoFile,
            ..
        }
    ));
}

#[test]
fn broken_links_after_a_rename_outside_leyline_suggest_notes_with_the_same_name() {
    let dir = workspace_dir();
    let root = dir.path();
    fs::create_dir_all(root.join("spaces/lab/notes/archive")).expect("mkdir");
    fs::rename(
        root.join(BACKUPS),
        root.join("spaces/lab/notes/archive/Backups old.md"),
    )
    .expect("rename");
    put(root, "spaces/site/notes/backups OLD.md", "# Site\n");
    put(root, "spaces/lab/notes/other.md", "# Other\n");
    let (folder, workspace) = open(root);
    let to_fix = workspace.links_to_fix();
    let notes: Vec<&str> = to_fix.iter().map(|(n, _)| n.as_str()).collect();
    // The index's inline link, its reference and the reference's
    // definition; the moved note's own three relative links; the deep
    // note's link.
    assert_eq!(
        notes,
        vec![
            INDEX,
            INDEX,
            INDEX,
            "spaces/lab/notes/archive/Backups old.md",
            "spaces/lab/notes/archive/Backups old.md",
            "spaces/lab/notes/archive/Backups old.md",
            DEEP
        ]
    );
    let (_, deep) = to_fix.last().expect("deep");
    let LinkState::Broken {
        reason: Broken::NoFile,
        suggestions,
    } = &deep.state
    else {
        panic!("broken: {:?}", deep.state);
    };
    // The note's own space first, then a name in another case.
    assert_eq!(
        suggestions,
        &vec![
            "spaces/lab/notes/archive/Backups old.md".to_owned(),
            "spaces/site/notes/backups OLD.md".to_owned(),
        ]
    );

    let link = &deep.link;
    let edit = workspace
        .propose_link_fix(DEEP, link.destination.start, &suggestions[0])
        .expect("a proposal");
    // The fragment is kept; a link in a code span is left alone.
    assert_eq!(edit.changes[0].after, "../archive/Backups%20old.md#nightly");
    assert!(edit.text.contains("`[code](../Backups%20old.md)`"));
    // Only a note can be the new target.
    assert!(
        workspace
            .propose_link_fix(
                DEEP,
                link.destination.start,
                "spaces/lab/resources/router.yml"
            )
            .is_none()
    );
    assert!(
        workspace
            .propose_link_fix(DEEP, 0, &suggestions[0])
            .is_none()
    );

    let saved = workspace
        .save_link_edits(&folder, &[edit], SecretCheck::Look, &Limits::default())
        .expect("saved");
    assert_eq!(saved.saved.len(), 1);
    assert!(matches!(
        &states(&saved.workspace, DEEP)[0],
        LinkState::Note { path } if path == "spaces/lab/notes/archive/Backups old.md"
    ));
}

#[test]
fn moving_a_note_lists_and_fixes_the_notes_that_link_to_it() {
    let dir = workspace_dir();
    let root = dir.path();
    let (folder, workspace) = open(root);
    let to = "spaces/lab/notes/archive/Backups 2026.md";
    let plan = workspace
        .propose_note_move(BACKUPS, to, &Limits::default())
        .expect("a plan");
    let paths: Vec<&str> = plan.edits.iter().map(|e| e.path.as_str()).collect();
    assert_eq!(paths, vec![INDEX, DEEP]);
    // The index links twice, once through a reference definition, which is
    // changed once; the link in code stays.
    let index = &plan.edits[0];
    let afters: Vec<&str> = index.changes.iter().map(|c| c.after.as_str()).collect();
    assert_eq!(
        afters,
        vec!["archive/Backups%202026.md", "archive/Backups%202026.md"]
    );
    assert!(index.text.contains("```\n[in code](Backups%20old.md)\n```"));
    assert!(
        index
            .text
            .contains("[b]: <archive/Backups%202026.md> \"Backups\"")
    );
    assert_eq!(
        plan.edits[1].changes[0].after,
        "../archive/Backups%202026.md#nightly"
    );
    // The moved note's own relative links are fixed for its new folder.
    let own = plan.own.as_ref().expect("own links");
    let own_afters: Vec<&str> = own.changes.iter().map(|c| c.after.as_str()).collect();
    assert_eq!(
        own_afters,
        vec![
            format!("../../resources/router.yml#id={ROUTER_ID}&access=ssh").as_str(),
            "../README.md",
            "../howto/restore.md#steps",
        ]
    );
    // A procedure links to it too, but Leyline does not write procedures.
    assert_eq!(
        plan.unfixed,
        vec!["spaces/lab/procedures/restore.md".to_owned()]
    );
    // Nothing is written by a proposal.
    assert!(root.join(BACKUPS).exists());

    let saved = workspace
        .move_note(&folder, &plan, SecretCheck::Look, &Limits::default())
        .expect("moved");
    assert!(saved.failed.is_empty(), "{:?}", saved.failed);
    assert_eq!(saved.saved.len(), 3);
    assert!(!root.join(BACKUPS).exists());
    assert!(read(root, to).contains("[the index](../README.md)"));
    let after = saved.workspace;
    assert!(after.document(to).is_some());
    for note in [INDEX, DEEP, to] {
        assert!(
            after
                .links(note)
                .expect("note")
                .iter()
                .all(|l| !l.needs_fix()),
            "{note}"
        );
    }
}

#[test]
fn a_rename_in_the_same_folder_leaves_other_relative_links_alone() {
    let dir = workspace_dir();
    put(
        dir.path(),
        "spaces/lab/notes/self.md",
        "[me](./self.md) [idx](./README.md)\n",
    );
    let (folder, workspace) = open(dir.path());
    let plan = workspace
        .propose_note_move(
            "spaces/lab/notes/self.md",
            "spaces/lab/notes/me.md",
            &Limits::default(),
        )
        .expect("plan");
    let own = plan.own.expect("own");
    assert_eq!(own.changes.len(), 1);
    assert_eq!(own.text, "[me](me.md) [idx](./README.md)\n");
    let plan = workspace
        .propose_note_move(
            "spaces/lab/notes/self.md",
            "spaces/lab/notes/me.md",
            &Limits::default(),
        )
        .expect("plan");
    workspace
        .move_note(&folder, &plan, SecretCheck::Look, &Limits::default())
        .expect("moved");
    assert_eq!(read(dir.path(), "spaces/lab/notes/me.md"), own.text);
}

#[test]
fn a_move_without_fixes_only_moves_the_note() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let mut plan = workspace
        .propose_note_move(BACKUPS, "spaces/site/notes/Backups.md", &Limits::default())
        .expect("plan");
    plan.own = None;
    plan.edits.clear();
    let saved = workspace
        .move_note(&folder, &plan, SecretCheck::Look, &Limits::default())
        .expect("moved");
    assert_eq!(saved.saved, vec![]);
    assert_eq!(
        read(dir.path(), "spaces/site/notes/Backups.md"),
        read_text_of(&workspace, BACKUPS)
    );
    // The links to it (three in the index, one in the deep note) and its
    // own relative links are now broken: the move was made without fixes.
    assert_eq!(saved.workspace.links_to_fix().len(), 7);
}

fn read_text_of(workspace: &Workspace, path: &str) -> String {
    match &workspace.document(path).expect("doc").content {
        leyline_core::Content::Note(text) => text.clone(),
        _ => panic!("not a note"),
    }
}

#[test]
fn a_move_is_refused_for_bad_or_taken_paths() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let limits = Limits::default();
    assert!(matches!(
        workspace.propose_note_move(BACKUPS, INDEX, &limits),
        Err(WriteError::Conflict(c)) if c.kind == ConflictKind::Exists
    ));
    assert!(matches!(
        workspace.propose_note_move(BACKUPS, "spaces/lab/notes/a:b.md", &limits),
        Err(WriteError::NotANote(NotANote::BadName))
    ));
    assert!(matches!(
        workspace.propose_note_move(BACKUPS, "spaces/lab/resources/x.md", &limits),
        Err(WriteError::NotANote(NotANote::OutsideNotes))
    ));
    assert!(matches!(
        workspace.propose_note_move(
            "spaces/lab/procedures/restore.md",
            "spaces/lab/notes/r.md",
            &limits
        ),
        Err(WriteError::NotANote(_))
    ));
    // A file that appeared at the new path since the plan is never replaced.
    let plan = workspace
        .propose_note_move(BACKUPS, "spaces/lab/notes/new.md", &limits)
        .expect("plan");
    put(dir.path(), "spaces/lab/notes/new.md", "someone else's\n");
    assert!(matches!(
        workspace.move_note(&folder, &plan, SecretCheck::Look, &limits),
        Err(LinkSaveError::Write(WriteError::Conflict(c))) if c.kind == ConflictKind::Exists
    ));
    assert_eq!(
        read(dir.path(), "spaces/lab/notes/new.md"),
        "someone else's\n"
    );
    assert!(dir.path().join(BACKUPS).exists());
}

#[test]
fn a_note_changed_since_the_plan_is_not_moved() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let plan = workspace
        .propose_note_move(BACKUPS, "spaces/lab/notes/archive/b.md", &Limits::default())
        .expect("plan");
    put(dir.path(), BACKUPS, "changed elsewhere\n");
    assert!(matches!(
        workspace.move_note(&folder, &plan, SecretCheck::Look, &Limits::default()),
        Err(LinkSaveError::Write(WriteError::Conflict(c))) if c.kind == ConflictKind::Changed
    ));
    assert_eq!(read(dir.path(), BACKUPS), "changed elsewhere\n");
    // The folder made for the move is removed again.
    assert!(!dir.path().join("spaces/lab/notes/archive").exists());
}

#[test]
fn a_linking_note_changed_since_the_plan_is_reported_and_the_others_are_saved() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let to = "spaces/lab/notes/Backups.md";
    let plan = workspace
        .propose_note_move(BACKUPS, to, &Limits::default())
        .expect("plan");
    put(
        dir.path(),
        DEEP,
        "changed elsewhere [b](../Backups%20old.md)\n",
    );
    let saved = workspace
        .move_note(&folder, &plan, SecretCheck::Look, &Limits::default())
        .expect("moved");
    assert_eq!(saved.failed.len(), 1);
    assert_eq!(saved.failed[0].0, DEEP);
    assert!(matches!(
        &saved.failed[0].1,
        WriteError::Conflict(c) if c.kind == ConflictKind::Changed
    ));
    assert_eq!(
        read(dir.path(), DEEP),
        "changed elsewhere [b](../Backups%20old.md)\n"
    );
    assert!(read(dir.path(), INDEX).contains("(Backups.md)"));
    // The link left behind is listed again, with the moved note suggested
    // only if its name matches; here it does not.
    let left: Vec<String> = saved
        .workspace
        .links_to_fix()
        .into_iter()
        .map(|(n, _)| n)
        .collect();
    assert_eq!(left, vec![DEEP.to_owned()]);
}

#[test]
fn suspected_secrets_in_a_linking_note_stop_the_whole_move_until_accepted() {
    let dir = workspace_dir();
    put(
        dir.path(),
        "spaces/lab/notes/creds.md",
        "[b](Backups%20old.md)\npassword = hunter22\n",
    );
    let (folder, workspace) = open(dir.path());
    let to = "spaces/lab/notes/Backups.md";
    let plan = workspace
        .propose_note_move(BACKUPS, to, &Limits::default())
        .expect("plan");
    let Err(LinkSaveError::SuspectedSecrets(found)) =
        workspace.move_note(&folder, &plan, SecretCheck::Look, &Limits::default())
    else {
        panic!("secrets expected");
    };
    assert_eq!(found.len(), 1);
    assert_eq!(found[0].path, "spaces/lab/notes/creds.md");
    assert_eq!(found[0].found[0].line, 2);
    assert!(dir.path().join(BACKUPS).exists(), "nothing was moved");
    let saved = workspace
        .move_note(&folder, &plan, SecretCheck::Accepted, &Limits::default())
        .expect("moved");
    assert!(saved.failed.is_empty());
    assert!(read(dir.path(), "spaces/lab/notes/creds.md").starts_with("[b](Backups.md)"));
}

#[test]
fn nothing_is_moved_or_fixed_during_a_git_merge() {
    let dir = workspace_dir();
    fs::create_dir_all(dir.path().join(".git")).expect("git");
    fs::write(dir.path().join(".git/MERGE_HEAD"), "0\n").expect("merge");
    let (folder, workspace) = open(dir.path());
    let plan = workspace
        .propose_note_move(BACKUPS, "spaces/lab/notes/b.md", &Limits::default())
        .expect("a proposal reads only memory");
    assert!(matches!(
        workspace.move_note(&folder, &plan, SecretCheck::Look, &Limits::default()),
        Err(LinkSaveError::Write(WriteError::GitOperation(_)))
    ));
    assert!(matches!(
        workspace.save_link_edits(&folder, &plan.edits, SecretCheck::Look, &Limits::default()),
        Err(LinkSaveError::Write(WriteError::GitOperation(_)))
    ));
    assert!(dir.path().join(BACKUPS).exists());
}

#[test]
fn a_link_written_for_an_object_and_a_note_resolves() {
    let dir = workspace_dir();
    let (_, workspace) = open(dir.path());
    let from = "spaces/site/notes/new.md";
    let to_router = workspace
        .link_to_object(from, ROUTER_ID, Some("panel"))
        .expect("a link");
    assert_eq!(
        to_router,
        format!("../../lab/resources/router.yml#id={ROUTER_ID}&access=panel")
    );
    assert!(
        workspace
            .link_to_object(from, ROUTER_ID, Some("gone"))
            .is_none()
    );
    assert!(
        workspace
            .link_to_object(from, "aaaaaaaa-0018-4000-8000-0000000000ff", None)
            .is_none()
    );
    let text = format!(
        "{} {}",
        markdown_link("Router [panel]", &to_router),
        markdown_link("Backups", &leyline_core::note_link(from, BACKUPS))
    );
    let links = leyline_core::note_links(&text);
    let states: Vec<LinkState> = links
        .iter()
        .map(|l| workspace.resolve_link(from, &l.target))
        .collect();
    assert!(matches!(
        &states[0],
        LinkState::Object {
            stale: None,
            access_missing: false,
            ..
        }
    ));
    assert_eq!(
        states[1],
        LinkState::Note {
            path: BACKUPS.into()
        }
    );
    assert!(
        matches!(&links[1].target, LinkTarget::Note { path, .. } if path == "../../lab/notes/Backups old.md")
    );
}
