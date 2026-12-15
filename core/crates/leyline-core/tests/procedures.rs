//! Writing procedures (issue #98): a new procedure from a form, with the
//! sections that the check expects; its front matter changed by a minimal
//! edit and its text replaced; a rename or move; and a deletion, which
//! clears `extends` that names it. In a folder and in a `.leyline` file.

mod zipkit;

use std::fs;
use std::path::Path;

use leyline_core::model::{Effect, Id, Object};
use leyline_core::{
    Base, ClearedField, Code, ConflictKind, DeleteTarget, FolderSource, Limits, NotAnObject,
    ProcedureChange, ProcedureForm, SaveStore, SecretCheck, Severity, SingleFile, Version,
    Workspace, WriteError, new_procedure_text,
};
use tempfile::TempDir;
use zipkit::{Item, Zip};

const WORKSPACE: &str = "schema: leyline/v0\nkind: workspace\nid: cccccccc-0000-4000-8000-000000000001\nname: Procedures\n";
const LAB: &str = "cccccccc-0000-4000-8000-000000000002";
const OFFICE: &str = "cccccccc-0000-4000-8000-000000000003";
const ROUTER: &str = "cccccccc-0000-4000-8000-000000000010";
const SWITCH: &str = "cccccccc-0000-4000-8000-000000000011";
const SHARED_ID: &str = "cccccccc-0000-4000-8000-000000000020";
const LOCAL_ID: &str = "cccccccc-0000-4000-8000-000000000021";
const BACKUP: &str = "spaces/lab/procedures/backup.md";
const SHARED: &str = "procedures/shared.md";
const LOCAL: &str = "spaces/lab/procedures/local.md";

fn backup_text() -> String {
    String::from(
        "---\n# Written by hand.\nschema: leyline/v0\nkind: procedure\nid: cccccccc-0000-4000-8000-000000000022\ntitle: Back up the router  # nightly\neffect: read\nowner: Network team\napplies_to:\n  platforms: [routeros]\n  versions: 7.x\nchecked:\n  date: \"2026-12-01\"\n  environment: Lab\ntags: [backup]\n---\n\n# Back up\n\n## When to use\n\nNightly.\n\n## Steps\n\n1. Export.\n\n## Expected result\n\nA file.\n\n## Verification\n\nOpen it.\n\n## Rollback\n\nNone.\n",
    )
}

fn files() -> Vec<(&'static str, String)> {
    vec![
        ("leyline.yml", WORKSPACE.to_owned()),
        (
            "spaces/lab/space.yml",
            format!("schema: leyline/v0\nkind: space\nid: {LAB}\nname: Lab\n"),
        ),
        (
            "spaces/office/space.yml",
            format!("schema: leyline/v0\nkind: space\nid: {OFFICE}\nname: Office\n"),
        ),
        (
            "spaces/lab/resources/router.yml",
            format!(
                "schema: leyline/v0\nkind: resource\nid: {ROUTER}\nname: router\ntype: device\nplatform: routeros\naddress: 192.0.2.1\n"
            ),
        ),
        (
            "spaces/office/resources/switch.yml",
            format!(
                "schema: leyline/v0\nkind: resource\nid: {SWITCH}\nname: switch\ntype: device\nplatform: routeros\naddress: 192.0.2.2\n"
            ),
        ),
        (BACKUP, backup_text()),
        (
            SHARED,
            format!(
                "---\nschema: leyline/v0\nkind: procedure\nid: {SHARED_ID}\ntitle: Shared\neffect: read\nowner: Team\n---\n\n## When to use\n\nx\n\n## Steps\n\nx\n\n## Expected result\n\nx\n\n## Verification\n\nx\n\n## Rollback\n\nx\n"
            ),
        ),
        (
            LOCAL,
            format!(
                "---\nschema: leyline/v0\nkind: procedure\nid: {LOCAL_ID}\ntitle: Local\neffect: change\nowner: Team\nextends: {SHARED_ID}\n---\n\nOnly the differences.\n"
            ),
        ),
    ]
}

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
    for (path, text) in files() {
        put(dir.path(), path, text.as_bytes());
    }
    dir
}

fn open(root: &Path) -> (FolderSource, Workspace) {
    let folder = FolderSource::open(root).expect("open");
    let workspace = Workspace::read(&folder, &limits());
    (folder, workspace)
}

/// Every problem of the file at `path`, as code and severity.
fn problems(workspace: &Workspace, path: &str) -> Vec<(Code, Severity)> {
    workspace
        .check()
        .problems
        .iter()
        .filter(|p| p.file.as_deref() == Some(path))
        .map(|p| (p.code, p.severity()))
        .collect()
}

fn form_of(workspace: &Workspace, path: &str) -> (ProcedureForm, Version) {
    let document = workspace.document(path).expect("document");
    let Some(Object::Procedure(procedure)) = document.object() else {
        panic!("not a procedure");
    };
    (ProcedureForm::of(procedure), document.version)
}

fn new_form() -> ProcedureForm {
    ProcedureForm {
        title: "Restart the router".to_owned(),
        effect: Effect::Change,
        owner: "Network team".to_owned(),
        platforms: Vec::new(),
        resources: vec![Id(ROUTER.to_owned())],
    }
}

fn change<'a>(
    path: &'a str,
    form: Option<&'a ProcedureForm>,
    text: Option<&'a str>,
    base: Base,
) -> ProcedureChange<'a> {
    ProcedureChange {
        path,
        form,
        text,
        base,
        secrets: SecretCheck::Look,
    }
}

fn read(root: &Path, path: &str) -> String {
    fs::read_to_string(root.join(path)).expect("read")
}

#[test]
fn the_fixture_has_no_problems() {
    let dir = workspace_dir();
    let (_, workspace) = open(dir.path());
    assert!(
        workspace.check().problems.is_empty(),
        "{:?}",
        workspace.check().problems
    );
}

#[test]
fn a_new_procedure_in_a_folder_passes_the_checks_with_its_five_sections() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let path = workspace
        .suggest_procedure_path(Some("lab"), "Restart: the router?", &limits())
        .expect("path");
    assert_eq!(path, "spaces/lab/procedures/Restart- the router-.md");
    assert_eq!(
        workspace
            .suggest_procedure_path(Some("lab"), "backup", &limits())
            .as_deref(),
        Some("spaces/lab/procedures/backup 2.md")
    );
    assert_eq!(
        workspace
            .suggest_procedure_path(None, "Shared", &limits())
            .as_deref(),
        Some("procedures/Shared 2.md")
    );
    assert_eq!(
        workspace.suggest_procedure_path(Some("none"), "x", &limits()),
        None
    );
    let form = new_form();
    let saved = workspace
        .save_procedure(
            &folder,
            &change(&path, Some(&form), None, Base::New),
            &limits(),
        )
        .expect("saved");
    let id = saved.id.as_str().to_owned();
    assert_eq!(id.len(), 36);
    assert_eq!(
        read(dir.path(), &path),
        format!(
            "---\nschema: leyline/v0\nkind: procedure\nid: {id}\ntitle: Restart the router\neffect: change\nowner: Network team\napplies_to:\n  resources:\n    - {ROUTER}\n---\n{}",
            new_procedure_text("Restart the router")
        )
    );
    // No `procedure-missing-section`, and no other problem.
    assert_eq!(problems(&saved.workspace, &path), Vec::new());
    let (read_back, version) = form_of(&saved.workspace, &path);
    assert_eq!(read_back, form);
    assert_eq!(version, saved.version);
    // The procedure applies to the router (data model, procedures of a
    // resource).
    let document = saved.workspace.document(&path).expect("document");
    assert_eq!(document.version, saved.version);
}

#[test]
fn a_new_shared_procedure_makes_the_top_level_folder() {
    let dir = tempfile::tempdir().expect("temp dir");
    for (path, text) in files() {
        if !path.starts_with("procedures/") && path != LOCAL {
            put(dir.path(), path, text.as_bytes());
        }
    }
    let (folder, workspace) = open(dir.path());
    let path = workspace
        .suggest_procedure_path(None, "Check a tunnel", &limits())
        .expect("path");
    assert_eq!(path, "procedures/Check a tunnel.md");
    let form = ProcedureForm {
        resources: vec![Id(ROUTER.to_owned()), Id(SWITCH.to_owned())],
        platforms: vec!["routeros".to_owned()],
        ..new_form()
    };
    let saved = workspace
        .save_procedure(
            &folder,
            &change(&path, Some(&form), None, Base::New),
            &limits(),
        )
        .expect("saved");
    assert_eq!(problems(&saved.workspace, &path), Vec::new());
    assert_eq!(form_of(&saved.workspace, &path).0, form);
}

#[test]
fn a_procedure_in_a_space_cannot_name_a_resource_of_another_space() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let form = ProcedureForm {
        resources: vec![Id(SWITCH.to_owned())],
        ..new_form()
    };
    let path = "spaces/lab/procedures/new.md";
    let error = workspace
        .save_procedure(
            &folder,
            &change(path, Some(&form), None, Base::New),
            &limits(),
        )
        .expect_err("refused");
    assert!(matches!(error, WriteError::Invalid(_)), "{error:?}");
    assert!(!dir.path().join(path).exists());
}

#[test]
fn the_form_changes_the_front_matter_by_a_minimal_edit_and_keeps_the_text() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let (mut form, version) = form_of(&workspace, BACKUP);
    assert_eq!(form.platforms, vec!["routeros".to_owned()]);
    form.effect = Effect::Destructive;
    form.resources = vec![Id(ROUTER.to_owned())];
    let saved = workspace
        .save_procedure(
            &folder,
            &change(BACKUP, Some(&form), None, Base::Read(version)),
            &limits(),
        )
        .expect("saved");
    let expected = backup_text()
        .replace("effect: read", "effect: destructive")
        .replace(
            "  versions: 7.x\n",
            &format!("  versions: 7.x\n  resources:\n    - {ROUTER}\n"),
        );
    assert_eq!(read(dir.path(), BACKUP), expected);
    assert_eq!(problems(&saved.workspace, BACKUP), Vec::new());
    // Removing the last item of `applies_to` that the form holds keeps
    // `versions`, which it does not hold.
    let (mut form, version) = form_of(&saved.workspace, BACKUP);
    form.platforms.clear();
    form.resources.clear();
    let again = saved
        .workspace
        .save_procedure(
            &folder,
            &change(BACKUP, Some(&form), None, Base::Read(version)),
            &limits(),
        )
        .expect("saved");
    let text = read(dir.path(), BACKUP);
    assert!(
        text.contains("applies_to:\n  versions: 7.x\nchecked:"),
        "{text}"
    );
    assert_eq!(form_of(&again.workspace, BACKUP).0, form);
}

#[test]
fn the_text_after_the_front_matter_is_replaced_and_the_front_matter_kept() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let version = workspace.document(BACKUP).expect("document").version;
    let body = "\n## When to use\n\nWeekly.\n";
    let saved = workspace
        .save_procedure(
            &folder,
            &change(BACKUP, None, Some(body), Base::Read(version)),
            &limits(),
        )
        .expect("saved");
    let old = backup_text();
    let front_end = old.find("---\n\n# Back up").expect("fence") + 4;
    assert_eq!(
        read(dir.path(), BACKUP),
        format!("{}{body}", &old[..front_end])
    );
    // Missing sections are a warning, never a refusal.
    assert!(
        problems(&saved.workspace, BACKUP)
            .iter()
            .all(|(code, severity)| *code == Code::ProcedureMissingSection
                && *severity == Severity::Warning)
    );
    assert_eq!(
        saved
            .workspace
            .document(BACKUP)
            .and_then(|d| d.object_file())
            .and_then(|f| f.body.as_ref())
            .map(|b| b.text.as_str()),
        Some(body)
    );
}

#[test]
fn a_crlf_procedure_keeps_its_line_breaks_and_byte_order_mark() {
    let dir = workspace_dir();
    let crlf = format!("\u{feff}{}", backup_text().replace('\n', "\r\n"));
    put(dir.path(), BACKUP, crlf.as_bytes());
    let (folder, workspace) = open(dir.path());
    let (mut form, version) = form_of(&workspace, BACKUP);
    form.owner = "Operations".to_owned();
    workspace
        .save_procedure(
            &folder,
            &change(
                BACKUP,
                Some(&form),
                Some("\n## Steps\n\nNone.\n"),
                Base::Read(version),
            ),
            &limits(),
        )
        .expect("saved");
    let text = read(dir.path(), BACKUP);
    assert!(text.starts_with("\u{feff}---\r\n# Written by hand.\r\n"));
    assert!(text.contains("owner: Operations\r\n"));
    assert!(
        text.ends_with("---\r\n\r\n## Steps\r\n\r\nNone.\r\n"),
        "{text:?}"
    );
}

#[test]
fn secrets_in_the_fields_and_in_the_text_are_refused_until_accepted() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let (mut form, version) = form_of(&workspace, BACKUP);
    form.owner = "password=hunter22".to_owned();
    let error = workspace
        .save_procedure(
            &folder,
            &change(BACKUP, Some(&form), None, Base::Read(version)),
            &limits(),
        )
        .expect_err("refused");
    let WriteError::SuspectedSecretFields(found) = error else {
        panic!("{error:?}");
    };
    assert_eq!(found[0].field, "/owner");
    assert!(found[0].in_form);
    let body = "\n## Steps\n\nLog in with DB_PASSWORD=hunter22.\n";
    let error = workspace
        .save_procedure(
            &folder,
            &change(BACKUP, None, Some(body), Base::Read(version)),
            &limits(),
        )
        .expect_err("refused");
    let WriteError::SuspectedSecrets(found) = error else {
        panic!("{error:?}");
    };
    // The line in the text after the front matter, as the editor shows it.
    assert_eq!(found[0].line, 4);
    assert_eq!(read(dir.path(), BACKUP), backup_text());
    let mut accepted = change(BACKUP, None, Some(body), Base::Read(version));
    accepted.secrets = SecretCheck::Accepted;
    workspace
        .save_procedure(&folder, &accepted, &limits())
        .expect("saved");
}

#[test]
fn a_save_based_on_another_version_is_a_conflict() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let version = workspace.document(BACKUP).expect("document").version;
    put(
        dir.path(),
        BACKUP,
        format!("{}\nMore.\n", backup_text()).as_bytes(),
    );
    let error = workspace
        .save_procedure(
            &folder,
            &change(BACKUP, None, Some("\nx\n"), Base::Read(version)),
            &limits(),
        )
        .expect_err("conflict");
    assert!(
        matches!(&error, WriteError::Conflict(c) if c.kind == ConflictKind::Changed),
        "{error:?}"
    );
    let form = new_form();
    let error = workspace
        .save_procedure(
            &folder,
            &change(BACKUP, Some(&form), None, Base::New),
            &limits(),
        )
        .expect_err("exists");
    assert!(
        matches!(&error, WriteError::Conflict(c) if c.kind == ConflictKind::Exists),
        "{error:?}"
    );
}

#[test]
fn only_procedure_paths_are_written_and_a_new_one_needs_its_form() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let form = new_form();
    for (path, reason) in [
        ("spaces/lab/notes/x.md", NotAnObject::OutsideLayout),
        ("spaces/lab/procedures/sub/x.md", NotAnObject::OutsideLayout),
        ("spaces/none/procedures/x.md", NotAnObject::NoSuchSpace),
        ("spaces/lab/procedures/.x.md", NotAnObject::BadName),
    ] {
        let error = workspace
            .save_procedure(
                &folder,
                &change(path, Some(&form), None, Base::New),
                &limits(),
            )
            .expect_err(path);
        assert!(
            matches!(error, WriteError::NotAnObject(r) if r == reason),
            "{path}: {error:?}"
        );
    }
    let error = workspace
        .save_procedure(
            &folder,
            &change("spaces/lab/procedures/x.md", None, Some("\n"), Base::New),
            &limits(),
        )
        .expect_err("no form");
    assert!(matches!(
        error,
        WriteError::NotAnObject(NotAnObject::WrongKind)
    ));
}

#[test]
fn a_procedure_is_renamed_and_moved_to_another_space_with_its_id() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let version = workspace.document(BACKUP).expect("document").version;
    let renamed = "spaces/lab/procedures/Nightly backup.md";
    let after = workspace
        .move_procedure(&folder, BACKUP, renamed, version, &limits())
        .expect("renamed");
    assert!(!dir.path().join(BACKUP).exists());
    assert_eq!(read(dir.path(), renamed), backup_text());
    let moved = "spaces/office/procedures/Nightly backup.md";
    let after = after
        .move_procedure(&folder, renamed, moved, version, &limits())
        .expect("moved");
    assert_eq!(problems(&after, moved), Vec::new());
    // To the shared procedures, which make their folder if needed.
    let shared = "procedures/Nightly backup.md";
    let after = after
        .move_procedure(&folder, moved, shared, version, &limits())
        .expect("shared");
    assert_eq!(read(dir.path(), shared), backup_text());
    assert_eq!(problems(&after, shared), Vec::new());
}

#[test]
fn a_procedure_that_names_resources_of_its_space_does_not_move_to_another() {
    let dir = workspace_dir();
    let (folder, workspace) = open(dir.path());
    let (mut form, version) = form_of(&workspace, BACKUP);
    form.resources = vec![Id(ROUTER.to_owned())];
    let saved = workspace
        .save_procedure(
            &folder,
            &change(BACKUP, Some(&form), None, Base::Read(version)),
            &limits(),
        )
        .expect("saved");
    let to = "spaces/office/procedures/backup.md";
    let error = saved
        .workspace
        .move_procedure(&folder, BACKUP, to, saved.version, &limits())
        .expect_err("refused");
    assert!(matches!(error, WriteError::Invalid(_)), "{error:?}");
    assert!(dir.path().join(BACKUP).exists());
    assert!(!dir.path().join(to).exists());
    // The old version is a conflict, and a taken name is refused.
    let error = saved
        .workspace
        .move_procedure(
            &folder,
            BACKUP,
            "spaces/lab/procedures/other.md",
            version,
            &limits(),
        )
        .expect_err("conflict");
    assert!(
        matches!(&error, WriteError::Conflict(c) if c.kind == ConflictKind::Changed),
        "{error:?}"
    );
    let error = saved
        .workspace
        .move_procedure(&folder, BACKUP, LOCAL, saved.version, &limits())
        .expect_err("taken");
    assert!(
        matches!(&error, WriteError::Conflict(c) if c.kind == ConflictKind::Exists),
        "{error:?}"
    );
}

#[test]
fn deleting_a_procedure_of_a_space_goes_to_the_trash_with_nothing_to_clear() {
    let dir = workspace_dir();
    let trash = tempfile::tempdir_in(dir.path().parent().expect("parent")).expect("trash");
    let (folder, workspace) = open(dir.path());
    let plan = workspace
        .plan_deletion(&folder, DeleteTarget::Object(BACKUP), &limits())
        .expect("plan");
    assert_eq!(plan.name, "Back up the router");
    assert_eq!(plan.space, "lab");
    assert_eq!(plan.removed.len(), 1);
    assert_eq!(plan.cleared, Vec::new());
    let check = workspace
        .start_deletion(&folder, &plan, &limits())
        .expect("start");
    for item in &check.items {
        fs::rename(&item.location, trash.path().join("backup.md")).expect("move");
    }
    let after = workspace
        .finish_deletion(&folder, check, &limits())
        .expect("finish");
    assert!(after.document(BACKUP).is_none());
    assert_eq!(read(trash.path(), "backup.md"), backup_text());
}

#[test]
fn deleting_a_shared_procedure_clears_extends_that_names_it() {
    let dir = workspace_dir();
    let trash = tempfile::tempdir_in(dir.path().parent().expect("parent")).expect("trash");
    let (folder, workspace) = open(dir.path());
    let plan = workspace
        .plan_deletion(&folder, DeleteTarget::Object(SHARED), &limits())
        .expect("plan");
    assert_eq!(plan.space, "");
    let cleared: Vec<(&str, ClearedField)> = plan
        .cleared
        .iter()
        .map(|c| (c.path.as_str(), c.field))
        .collect();
    assert_eq!(cleared, vec![(LOCAL, ClearedField::Extends)]);
    let check = workspace
        .start_deletion(&folder, &plan, &limits())
        .expect("start");
    for item in &check.items {
        fs::rename(&item.location, trash.path().join("shared.md")).expect("move");
    }
    let after = workspace
        .finish_deletion(&folder, check, &limits())
        .expect("finish");
    let local = read(dir.path(), LOCAL);
    assert!(!local.contains("extends"), "{local}");
    assert!(local.ends_with("---\n\nOnly the differences.\n"));
    // It stands on its own now, so its missing sections are warnings.
    assert!(
        problems(&after, LOCAL)
            .iter()
            .all(|(_, severity)| *severity == Severity::Warning)
    );
}

#[test]
fn a_procedure_is_added_edited_and_deleted_in_a_leyline_file() {
    let dir = tempfile::tempdir().expect("temp dir");
    fs::create_dir(dir.path().join("files")).expect("mkdir");
    let path = dir.path().join("files/work.leyline");
    let all = files();
    let items: Vec<Item> = all
        .iter()
        .map(|(p, t)| Item::file(p, t.as_bytes()))
        .collect();
    fs::write(&path, Zip::new(items).build()).expect("write");
    let store = SaveStore::open(&dir.path().join("store"), 3).expect("store");
    let mut file = SingleFile::open(&path, &limits()).expect("opens");
    store
        .keep_base(file.path(), file.source().bytes())
        .expect("base");
    let new_path = file
        .workspace(&limits())
        .suggest_procedure_path(Some("lab"), "Restart", &limits())
        .expect("path");
    let form = new_form();
    let added = file
        .procedure_change(&change(&new_path, Some(&form), None, Base::New), &limits())
        .expect("checked");
    assert!(added.id.is_some());
    file.save(&added.edits(), &store, &limits()).expect("saved");
    let workspace = file.workspace(&limits());
    assert_eq!(problems(&workspace, &new_path), Vec::new());
    let (mut read_back, version) = form_of(&workspace, &new_path);
    assert_eq!(read_back, form);
    read_back.title = "Restart the router safely".to_owned();
    let body = "\n## When to use\n\nAfter an update.\n";
    let edited = file
        .procedure_change(
            &change(&new_path, Some(&read_back), Some(body), Base::Read(version)),
            &limits(),
        )
        .expect("checked");
    file.save(&edited.edits(), &store, &limits())
        .expect("saved");
    let workspace = file.workspace(&limits());
    let document = workspace.document(&new_path).expect("document");
    assert_eq!(
        document
            .object_file()
            .and_then(|f| f.body.as_ref())
            .map(|b| b.text.as_str()),
        Some(body)
    );
    assert_eq!(
        form_of(&workspace, &new_path).0.title,
        "Restart the router safely"
    );
    // Deleted for good in one save; Undo puts it back while the app runs.
    let plan = file
        .plan_deletion(DeleteTarget::Object(SHARED), &limits())
        .expect("plan");
    let changes = file.deletion_change(&plan, &limits()).expect("change");
    let edits: Vec<_> = changes
        .iter()
        .flat_map(leyline_core::FileChange::edits)
        .collect();
    file.save(&edits, &store, &limits()).expect("saved");
    let workspace = file.workspace(&limits());
    assert!(workspace.document(SHARED).is_none());
    let local = workspace.document(LOCAL).expect("local");
    let Some(Object::Procedure(local)) = local.object() else {
        panic!("not a procedure");
    };
    assert_eq!(local.extends, None);
    let undo = file.restore_change(&plan, &limits()).expect("undo");
    let edits: Vec<_> = undo
        .iter()
        .flat_map(leyline_core::FileChange::edits)
        .collect();
    file.save(&edits, &store, &limits()).expect("saved");
    assert!(file.workspace(&limits()).document(SHARED).is_some());
}
