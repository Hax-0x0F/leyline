//! Links in notes through the adapter, on copies of the macOS shell's
//! example workspace with linking notes added when a test runs. The core's
//! own tests cover every rule; these check that the adapter passes them on,
//! with UTF-16 positions, and returns a workspace read again.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use leyline_ffi::links::{
    BrokenLink, LinkForm, LinkSaveFailure, LinkState, LinkTarget, markdown_link,
    note_link_destination,
};
use leyline_ffi::types::{ConflictKind, NoteWriteError};
use leyline_ffi::{OpenWorkspace, default_limits, open_workspace};
use tempfile::TempDir;

const ROUTER: &str = "eeeeeeee-0000-4000-8000-000000000020";
const ROUTER_FILE: &str = "spaces/lab/resources/router01.yml";
const LINKS: &str = "spaces/lab/notes/Łącza sieci.md";
const BACKUPS: &str = "spaces/lab/notes/backups.md";

fn example_path() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../../platform/macos/fixtures/example-workspace")
}

fn copy(from: &Path, to: &Path) {
    fs::create_dir_all(to).unwrap();
    for entry in fs::read_dir(from).unwrap() {
        let entry = entry.unwrap();
        let target = to.join(entry.file_name());
        if entry.file_type().unwrap().is_dir() {
            copy(&entry.path(), &target);
        } else {
            fs::copy(entry.path(), target).unwrap();
        }
    }
}

/// A copy of the example workspace with a note that links to router01, its
/// SSH entry and the backups note, after Polish text.
fn example_copy() -> (TempDir, Arc<OpenWorkspace>) {
    let dir = tempfile::tempdir().unwrap();
    copy(&example_path(), dir.path());
    fs::write(
        dir.path().join(LINKS),
        format!(
            "# Łącza\n\nZażółć [router](../resources/router01.yml#id={ROUTER}) i \
             [SSH](../resources/router01.yml#id={ROUTER}&access=ssh), \
             potem [kopie](backups.md).\n"
        ),
    )
    .unwrap();
    let workspace = open(dir.path());
    (dir, workspace)
}

/// A byte position from the adapter, as an index.
fn at(position: u64) -> usize {
    usize::try_from(position).unwrap()
}

fn open(path: &Path) -> Arc<OpenWorkspace> {
    open_workspace(path.to_str().unwrap().to_owned(), default_limits()).unwrap()
}

#[test]
fn note_links_are_resolved_with_utf8_and_utf16_positions() {
    let (dir, workspace) = example_copy();
    let links = workspace.note_links(LINKS.to_owned()).unwrap();
    assert_eq!(links.len(), 3);
    let text = fs::read_to_string(dir.path().join(LINKS)).unwrap();
    let first = &links[0];
    assert_eq!(first.form, LinkForm::Inline);
    assert_eq!(first.line, 3);
    assert_eq!(
        &text[at(first.start)..at(first.end)],
        format!("[router](../resources/router01.yml#id={ROUTER})")
    );
    // Before the link: "# Łącza\n\nZażółć " — Polish letters are one UTF-16
    // unit but two UTF-8 bytes.
    let before: String = text[..at(first.start)].to_owned();
    assert_eq!(first.utf16_start, before.encode_utf16().count() as u64);
    assert!(first.utf16_start < first.start);
    assert_eq!(
        first.state,
        LinkState::Object {
            path: ROUTER_FILE.into(),
            kind: Some("resource".into()),
            stale_destination: None,
            access_missing: false,
        }
    );
    assert!(matches!(
        &links[1].target,
        LinkTarget::Object { access: Some(a), .. } if a == "ssh"
    ));
    assert_eq!(
        links[2].state,
        LinkState::Note {
            path: BACKUPS.into()
        }
    );
    assert_eq!(workspace.links_to_fix(), vec![]);
    assert!(workspace.note_links(ROUTER_FILE.to_owned()).is_none());
}

#[test]
fn unsaved_text_and_new_links_resolve() {
    let (_dir, workspace) = example_copy();
    let from = "spaces/lab/notes/wifi/new.md";
    let destination = workspace
        .link_to_object(from.into(), ROUTER.into(), Some("panel".into()))
        .unwrap();
    assert_eq!(
        destination,
        format!("../../resources/router01.yml#id={ROUTER}&access=panel")
    );
    assert!(
        workspace
            .link_to_object(from.into(), ROUTER.into(), Some("none".into()))
            .is_none()
    );
    let to_note = note_link_destination(from.into(), "spaces/lab/notes/Łącza sieci.md".into());
    assert_eq!(to_note, "../Łącza%20sieci.md");
    let text = format!(
        "{}\n{}\n[gone](missing.md)\n",
        markdown_link("Panel".into(), destination),
        markdown_link("Łącza".into(), to_note)
    );
    let links = workspace.links_in_text(from.into(), text);
    assert!(matches!(links[0].state, LinkState::Object { .. }));
    assert_eq!(links[1].state, LinkState::Note { path: LINKS.into() });
    assert!(matches!(
        links[2].state,
        LinkState::Broken {
            reason: BrokenLink::NoFile,
            ..
        }
    ));
    assert!(links[2].needs_fix);
}

#[test]
fn a_stale_path_is_proposed_and_saved_after_confirmation() {
    let (dir, workspace) = example_copy();
    fs::rename(
        dir.path().join(ROUTER_FILE),
        dir.path().join("spaces/lab/resources/core router.yml"),
    )
    .unwrap();
    let workspace = {
        drop(workspace);
        open(dir.path())
    };
    let to_fix = workspace.links_to_fix();
    assert_eq!(to_fix.len(), 2);
    assert!(to_fix.iter().all(|l| l.note == LINKS));
    let edit = workspace.propose_stale_fixes(LINKS.into()).unwrap();
    assert_eq!(edit.changes.len(), 2);
    assert_eq!(
        edit.changes[1].after,
        format!("../resources/core%20router.yml#id={ROUTER}&access=ssh")
    );
    let saved = workspace.save_link_edits(vec![edit], false).unwrap();
    assert_eq!(saved.saved.len(), 1);
    assert_eq!(saved.failed, vec![]);
    assert_eq!(saved.workspace.links_to_fix(), vec![]);

    // A version that is not one is refused before anything is written.
    let mut bad = saved.workspace.propose_stale_fixes(LINKS.into());
    assert!(bad.is_none());
    bad = Some(leyline_ffi::links::LinkEdit {
        path: LINKS.into(),
        base_version: "nope".into(),
        text: String::new(),
        changes: vec![],
    });
    assert_eq!(
        saved
            .workspace
            .save_link_edits(bad.into_iter().collect(), false)
            .unwrap_err(),
        LinkSaveFailure::Write {
            error: NoteWriteError::BadVersion
        }
    );
}

#[test]
fn a_broken_link_offers_notes_with_the_same_name() {
    let (dir, workspace) = example_copy();
    drop(workspace);
    fs::rename(
        dir.path().join(BACKUPS),
        dir.path().join("spaces/lab/notes/wifi/backups.md"),
    )
    .unwrap();
    let workspace = open(dir.path());
    let to_fix = workspace.links_to_fix();
    let broken = to_fix.iter().find(|l| l.note == LINKS).unwrap();
    let LinkState::Broken { suggestions, .. } = &broken.link.state else {
        panic!("{:?}", broken.link.state);
    };
    assert_eq!(
        suggestions,
        &vec!["spaces/lab/notes/wifi/backups.md".to_owned()]
    );
    let edit = workspace
        .propose_link_fix(
            LINKS.into(),
            broken.link.destination_start,
            suggestions[0].clone(),
        )
        .unwrap();
    assert_eq!(edit.changes[0].after, "wifi/backups.md");
    let saved = workspace.save_link_edits(vec![edit], false).unwrap();
    assert!(
        saved
            .workspace
            .note_links(LINKS.into())
            .unwrap()
            .iter()
            .all(|l| !l.needs_fix)
    );
}

#[test]
fn a_note_move_is_proposed_then_saved_with_its_links() {
    let (dir, workspace) = example_copy();
    let to = "spaces/lab/notes/archive/Backups 2026.md";
    let proposal = workspace
        .propose_note_move(BACKUPS.into(), to.into())
        .unwrap();
    let paths: Vec<&str> = proposal.edits.iter().map(|e| e.path.as_str()).collect();
    assert!(paths.contains(&LINKS), "{paths:?}");
    assert!(dir.path().join(BACKUPS).exists());
    let saved = workspace.move_note(proposal, false).unwrap();
    assert!(saved.failed.is_empty(), "{:?}", saved.failed);
    assert!(!dir.path().join(BACKUPS).exists());
    assert!(dir.path().join(to).exists());
    assert!(
        fs::read_to_string(dir.path().join(LINKS))
            .unwrap()
            .contains("[kopie](archive/Backups%202026.md)")
    );
    assert_eq!(saved.workspace.links_to_fix(), vec![]);

    assert!(matches!(
        saved
            .workspace
            .propose_note_move(to.into(), LINKS.into())
            .unwrap_err(),
        NoteWriteError::Conflict {
            kind: ConflictKind::Exists,
            ..
        }
    ));
}

#[test]
fn suspected_secrets_stop_a_move_until_accepted() {
    let (dir, workspace) = example_copy();
    drop(workspace);
    fs::write(
        dir.path().join("spaces/lab/notes/creds.md"),
        "[b](backups.md)\npassword = hunter22\n",
    )
    .unwrap();
    let workspace = open(dir.path());
    let proposal = workspace
        .propose_note_move(BACKUPS.into(), "spaces/lab/notes/b.md".into())
        .unwrap();
    let LinkSaveFailure::SuspectedSecrets { notes } =
        workspace.move_note(proposal.clone(), false).unwrap_err()
    else {
        panic!("secrets expected");
    };
    assert_eq!(notes[0].path, "spaces/lab/notes/creds.md");
    assert!(dir.path().join(BACKUPS).exists());
    let saved = workspace.move_note(proposal, true).unwrap();
    assert_eq!(saved.failed, vec![]);
}
