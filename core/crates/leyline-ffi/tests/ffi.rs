//! Tests of the adapter: the bundled example workspace of the macOS shell, the
//! core's fixtures, and folders built when a test runs.

use std::path::{Path, PathBuf};
use std::sync::Arc;

use leyline_core::model::Id;
use leyline_core::{Limits, Resolved, Workspace};
use leyline_ffi::types::{
    AccessProtocol, DocumentKind, Effect, EventType, FactValue, FoundKind, Inheritance,
    InheritanceUnavailable, Level, LoginMethod, LoginSuggestion, OpenError, OpenTarget,
    ProblemCounts, Relation, ResolvedHost, ResolvedLogin, ResolvedPort, ResolvedRoute,
    ResourceDetails, ResourceStatus, ResourceType, Unresolved,
};
use leyline_ffi::{OpenWorkspace, default_limits, open_workspace};

const ROUTER01: &str = "eeeeeeee-0000-4000-8000-000000000020";
const RACK: &str = "eeeeeeee-0000-4000-8000-000000000011";
const RACK_FILE: &str = "spaces/lab/locations/rack.yml";

fn manifest() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn example_path() -> PathBuf {
    manifest().join("../../../platform/macos/fixtures/example-workspace")
}

fn fixture_path(name: &str) -> PathBuf {
    manifest().join("../leyline-core/tests/fixtures").join(name)
}

fn open(path: &Path) -> Arc<OpenWorkspace> {
    open_workspace(path.to_str().unwrap().to_owned(), default_limits()).unwrap()
}

fn example() -> Arc<OpenWorkspace> {
    open(&example_path())
}

fn details(workspace: &OpenWorkspace, file: &str) -> ResourceDetails {
    workspace
        .resource(file.to_owned())
        .unwrap_or_else(|| panic!("no resource details for {file}"))
}

// --- Opening -------------------------------------------------------------

#[test]
fn default_limits_are_the_cores() {
    let limits = default_limits();
    assert_eq!(Limits::from(&limits), Limits::default());
    assert_eq!(limits.max_file_size, 1024 * 1024);
    assert_eq!(limits.max_note_depth, 16);
}

#[test]
fn limits_are_applied() {
    let mut limits = default_limits();
    limits.max_file_size = 64;
    let workspace = open_workspace(example_path().to_str().unwrap().to_owned(), limits).unwrap();
    let report = workspace.report();
    assert!(!report.summary.passed);
    assert!(report.problems.iter().any(|p| p.code == "file-too-large"));
}

#[test]
fn a_missing_folder_is_not_found() {
    let error = open_workspace("/nonexistent/leyline-ffi-test".into(), default_limits())
        .err()
        .unwrap();
    assert!(matches!(error, OpenError::NotFound { .. }), "{error:?}");
    assert_ne!(error.to_string(), "");
}

#[test]
fn a_file_is_not_a_folder() {
    let file = example_path().join("leyline.yml");
    let error = open_workspace(file.to_str().unwrap().into(), default_limits())
        .err()
        .unwrap();
    assert!(matches!(error, OpenError::NotAFolder { .. }), "{error:?}");
}

#[test]
fn info_names_the_workspace() {
    let info = example().info();
    assert_eq!(info.name.as_deref(), Some("Example workspace"));
    assert_eq!(
        info.id.as_deref(),
        Some("eeeeeeee-0000-4000-8000-000000000001")
    );
    assert!(info.path.ends_with("example-workspace"));
}

// --- The bundled example --------------------------------------------------

#[test]
fn the_example_passes_with_no_problem() {
    // A new person's first sight is a clean check: every procedure of the
    // example has its sections, the rollback included.
    let report = example().report();
    assert!(report.summary.passed);
    assert!(!report.summary.read_only);
    assert_eq!(
        report.summary.problems,
        ProblemCounts {
            errors: 0,
            warnings: 0
        }
    );
    assert_eq!(report.problems, Vec::new());
    assert_eq!(report.summary.notes, 6);
}

#[test]
fn the_tree_groups_resources_by_location() {
    let tree = example().tree();
    let names: Vec<&str> = tree.spaces.iter().map(|s| s.name.as_str()).collect();
    assert_eq!(names, ["Example office", "Home lab"]);

    let lab = &tree.spaces[1];
    assert_eq!(lab.folder, "lab");
    assert_eq!(
        lab.id.as_deref(),
        Some("eeeeeeee-0000-4000-8000-000000000010")
    );
    assert_eq!(lab.problems, ProblemCounts::default());
    let locations: Vec<&str> = lab.locations.iter().map(|l| l.name.as_str()).collect();
    assert_eq!(locations, ["Desk", "Rack"]);
    let rack: Vec<&str> = lab.locations[1]
        .resources
        .iter()
        .map(|r| r.name.as_str())
        .collect();
    assert_eq!(rack, ["router01", "server01", "switch01"]);
    let loose: Vec<&str> = lab.resources.iter().map(|r| r.name.as_str()).collect();
    assert_eq!(loose, ["unknown-192-0-2-50", "vm01"]);

    let router = &lab.locations[1].resources[0];
    assert_eq!(router.file, "spaces/lab/resources/router01.yml");
    assert_eq!(router.id.as_deref(), Some(ROUTER01));
    assert_eq!(router.resource_type, Some(ResourceType::Device));
    assert_eq!(router.platform.as_deref(), Some("routeros"));
    assert_eq!(router.address.as_deref(), Some("192.0.2.1"));
    assert_eq!(router.status, Some(ResourceStatus::Active));
    assert_eq!(lab.resources[0].status, Some(ResourceStatus::Discovered));

    let office = &tree.spaces[0];
    assert_eq!(office.problems.warnings, 0);
    let shared: Vec<&str> = tree
        .shared_procedures
        .iter()
        .map(|d| d.title.as_str())
        .collect();
    assert_eq!(
        shared,
        ["Check a failed VPN tunnel", "Restart a Linux service"]
    );
    assert!(tree.shared_procedures.iter().all(|d| d.space.is_none()));
    assert_eq!(tree.problems, ProblemCounts::default());
}

#[test]
fn a_space_overview_has_its_front_page_notes_procedures_and_events() {
    let overview = example().overview("lab".into(), None, 3).unwrap();
    assert_eq!(overview.name, "Home lab");
    assert_eq!(overview.file, "spaces/lab/space.yml");
    assert!(overview.description.unwrap().starts_with("A small lab"));
    assert_eq!(overview.tags, ["lab"]);
    assert!(overview.location.is_none());

    let front = overview.front_page.unwrap();
    assert_eq!(front.reference.kind, DocumentKind::FrontPage);
    assert_eq!(front.reference.title, "Home lab");
    assert!(front.markdown.contains("## Before you change something"));

    let notes: Vec<&str> = overview.notes.iter().map(|n| n.title.as_str()).collect();
    assert_eq!(notes, ["Backups", "Guest network", "router01"]);
    assert!(overview.notes.iter().all(|n| n.kind == DocumentKind::Note));

    let procedures: Vec<&str> = overview
        .procedures
        .iter()
        .map(|p| p.title.as_str())
        .collect();
    assert_eq!(
        procedures,
        [
            "Update RouterOS on router01",
            "Check a failed VPN tunnel",
            "Restart a Linux service"
        ]
    );

    let events: Vec<&str> = overview.events.iter().map(|e| e.noticed.as_str()).collect();
    assert_eq!(events, ["2026-12-01", "2026-11-30", "2026-11-28"]);
    assert!(overview.more_events);
    assert_eq!(overview.events[0].event_type, EventType::Drift);
    assert_eq!(
        overview.events[0].resource.name.as_deref(),
        Some("router01")
    );
    assert_eq!(
        overview.events[0].resource_file.as_deref(),
        Some("spaces/lab/resources/router01.yml")
    );
    assert_eq!(overview.problems.len(), 0);
    assert_eq!(overview.resource_count, 6);
    assert_eq!(overview.location_count, 2);
}

#[test]
fn a_location_narrows_the_overview() {
    let overview = example()
        .overview("lab".into(), Some(RACK_FILE.into()), 10)
        .unwrap();
    let location = overview.location.unwrap();
    assert_eq!(location.name, "Rack");
    assert_eq!(location.id.as_deref(), Some(RACK));
    assert_eq!(location.file, "spaces/lab/locations/rack.yml");
    assert!(location.description.is_some());
    assert!(overview.front_page.is_none());
    assert_eq!(overview.resource_count, 3);
    // vm01 has no location, so its event is left out.
    let events: Vec<&str> = overview.events.iter().map(|e| e.file.as_str()).collect();
    assert_eq!(
        events,
        [
            "spaces/lab/events/router01-drift.yml",
            "spaces/lab/events/server01-disk.yml",
            "spaces/lab/events/router01-update.yml"
        ]
    );
    assert!(!overview.more_events);
}

#[test]
fn an_overview_of_nothing_is_none() {
    let workspace = example();
    assert!(workspace.overview("nowhere".into(), None, 5).is_none());
    assert!(
        workspace
            .overview("lab".into(), Some("not-a-location".into()), 5)
            .is_none()
    );
    // A location of another space does not narrow this one.
    assert!(
        workspace
            .overview("office".into(), Some(RACK_FILE.into()), 5)
            .is_none()
    );
}

#[test]
fn the_overview_shows_the_spaces_warnings() {
    // The example is clean, so a copy loses the rollback section of one
    // procedure to give the space a warning.
    fn copy(from: &Path, to: &Path) {
        std::fs::create_dir_all(to).unwrap();
        for entry in std::fs::read_dir(from).unwrap() {
            let entry = entry.unwrap();
            let target = to.join(entry.file_name());
            if entry.file_type().unwrap().is_dir() {
                copy(&entry.path(), &target);
            } else {
                std::fs::copy(entry.path(), target).unwrap();
            }
        }
    }
    let dir = tempfile::tempdir().unwrap();
    copy(&example_path(), dir.path());
    let file = dir
        .path()
        .join("spaces/office/procedures/rotate-backup-disk.md");
    let text = std::fs::read_to_string(&file).unwrap();
    let (kept, _) = text.split_once("## Rollback").unwrap();
    std::fs::write(&file, kept).unwrap();

    let overview = open(dir.path()).overview("office".into(), None, 5).unwrap();
    assert_eq!(overview.problems.len(), 1);
    assert_eq!(overview.problems[0].code, "procedure-missing-section");
    let clean = example().overview("office".into(), None, 5).unwrap();
    assert_eq!(clean.problems, Vec::new());
}

#[test]
fn details_show_inherited_values_and_where_they_come_from() {
    let web01 = details(&example(), "spaces/office/resources/web01.yml");
    assert_eq!(web01.name, "web01");
    assert_eq!(web01.space_folder, "office");
    let fields = web01.fields.unwrap();
    assert_eq!(fields.resource_type, ResourceType::Service);
    assert_eq!(fields.links.len(), 1);
    let link = &fields.links[0];
    assert_eq!(link.relation, Relation::DependsOn);
    assert_eq!(link.resource.name.as_deref(), Some("nas01"));
    assert_eq!(
        link.resource.file.as_deref(),
        Some("spaces/lab/resources/nas01.yml")
    );
    assert_eq!(link.space.name.as_deref(), Some("Home lab"));

    let Inheritance::Resolved {
        space,
        location,
        access,
        complete,
    } = web01.inheritance
    else {
        panic!("not resolved");
    };
    assert!(complete);
    assert_eq!(space.name.as_deref(), Some("Example office"));
    assert!(space.problem.is_none());
    assert_eq!(location.unwrap().name.as_deref(), Some("Hosting provider"));
    assert_eq!(access.len(), 2);

    let ssh = &access[0];
    assert_eq!(ssh.protocol, AccessProtocol::Ssh);
    match &ssh.host {
        ResolvedHost::Set { value, from } => {
            assert_eq!(value, "203.0.113.20");
            assert_eq!(from.level, Level::Resource);
            assert_eq!(from.field, "address");
        }
        other => panic!("{other:?}"),
    }
    match &ssh.port {
        ResolvedPort::Set { value, from } => {
            assert_eq!(*value, 2201);
            assert_eq!(from.level, Level::Location);
            assert_eq!(from.file, "spaces/office/locations/hosting.yml");
            assert_eq!(from.field, "defaults.ssh.port");
            assert_eq!(from.pointer, "/defaults/ssh/port");
            assert_eq!(from.line, Some(8));
            assert_eq!(from.object_id, "eeeeeeee-0000-4000-8000-000000000042");
        }
        other => panic!("{other:?}"),
    }
    match &ssh.route {
        ResolvedRoute::Set { value, from } => {
            assert_eq!(value.name.as_deref(), Some("Through the bastion"));
            assert!(value.problem.is_none());
            assert_eq!(from.level, Level::Location);
        }
        other => panic!("{other:?}"),
    }
    match &ssh.login {
        ResolvedLogin::Set { value, from } => {
            assert_eq!(
                value,
                &LoginSuggestion::Personal {
                    slot: "admin".into(),
                    method: Some(LoginMethod::Key)
                }
            );
            assert_eq!(from.level, Level::Space);
        }
        other => panic!("{other:?}"),
    }
    let site = &access[1];
    assert_eq!(site.protocol, AccessProtocol::Web);
    assert_eq!(site.url.as_deref(), Some("https://www.example.com/"));
    assert_eq!(site.label.as_deref(), Some("Website"));
    assert_eq!(site.host, ResolvedHost::NotSet);
    assert_eq!(site.login, ResolvedLogin::NotSet);
    assert_eq!(site.identity.as_ref().unwrap().tls_spki.len(), 1);

    let procedures: Vec<&str> = web01.procedures.iter().map(|p| p.title.as_str()).collect();
    assert_eq!(
        procedures,
        ["Rotate the backup disk", "Restart a Linux service"]
    );
    assert_eq!(web01.events.len(), 1);
    assert_eq!(web01.problems.len(), 0);
}

#[test]
fn emergency_access_keeps_its_own_login() {
    let server = details(&example(), "spaces/lab/resources/server01.yml");
    let Inheritance::Resolved { access, .. } = server.inheritance else {
        panic!("not resolved");
    };
    let emergency = access.iter().find(|a| a.emergency).unwrap();
    match &emergency.login {
        ResolvedLogin::Set { from, .. } => assert_eq!(from.level, Level::Access),
        other => panic!("{other:?}"),
    }
    let normal = access.iter().find(|a| !a.emergency).unwrap();
    assert!(matches!(
        &normal.port,
        ResolvedPort::Set { value: 2222, .. }
    ));
    assert!(matches!(&normal.login, ResolvedLogin::Set { from, .. } if from.level == Level::Space));
    let fields = server.fields.unwrap();
    assert!(
        fields
            .facts
            .iter()
            .any(|f| f.name == "cpu-cores" && f.value == FactValue::Number { value: "8".into() })
    );
}

#[test]
fn details_show_facts_evidence_and_secret_references() {
    let workspace = example();
    let router = details(&workspace, "spaces/lab/resources/router01.yml");
    let fields = router.fields.unwrap();
    assert_eq!(fields.version.as_deref(), Some("7.24.7"));
    assert_eq!(
        fields.facts[0],
        leyline_ffi::types::Fact {
            name: "interfaces".into(),
            value: FactValue::List {
                values: vec!["ether1".into(), "ether2".into(), "ether3".into()]
            }
        }
    );
    assert_eq!(fields.intended[0].name, "management-vlan");
    let events: Vec<EventType> = router.events.iter().map(|e| e.event_type).collect();
    assert_eq!(events, [EventType::Drift, EventType::Update]);
    assert_eq!(router.procedures.len(), 2);

    let found = details(&workspace, "spaces/lab/resources/unknown-192-0-2-50.yml");
    let fields = found.fields.unwrap();
    assert_eq!(fields.status, ResourceStatus::Discovered);
    assert_eq!(fields.evidence.len(), 1);
    assert_eq!(
        fields.evidence[0]
            .resource
            .as_ref()
            .unwrap()
            .name
            .as_deref(),
        Some("router01")
    );
    assert_eq!(fields.macs, ["00:00:5e:00:53:01"]);

    let switch = details(&workspace, "spaces/lab/resources/switch01.yml");
    assert_eq!(
        switch.fields.unwrap().parent.unwrap().name.as_deref(),
        Some("router01")
    );
}

#[test]
fn only_resource_files_have_details() {
    let workspace = example();
    assert!(workspace.resource("spaces/lab/space.yml".into()).is_none());
    assert!(
        workspace
            .resource("spaces/lab/notes/README.md".into())
            .is_none()
    );
    assert!(workspace.resource("../outside.yml".into()).is_none());
    assert_eq!(
        workspace.resource_file(ROUTER01.into()).as_deref(),
        Some("spaces/lab/resources/router01.yml")
    );
    assert!(workspace.resource_file(RACK.into()).is_none());
    assert!(workspace.resource_file("missing".into()).is_none());
}

#[test]
fn documents_are_markdown_with_their_fields() {
    let workspace = example();
    let note = workspace
        .document("spaces/lab/notes/wifi/guest-network.md".into())
        .unwrap();
    assert_eq!(note.reference.kind, DocumentKind::Note);
    assert_eq!(note.reference.title, "Guest network");
    assert_eq!(note.reference.space.as_deref(), Some("lab"));
    assert_eq!(note.first_line, 1);
    assert!(note.procedure.is_none());

    let procedure = workspace
        .document("spaces/lab/procedures/update-routeros.md".into())
        .unwrap();
    assert_eq!(procedure.reference.kind, DocumentKind::Procedure);
    assert_eq!(procedure.reference.title, "Update RouterOS on router01");
    assert!(procedure.markdown.starts_with("\n# Update RouterOS"));
    assert!(!procedure.markdown.contains("schema: leyline/v0"));
    assert!(procedure.first_line > 1);
    let info = procedure.procedure.unwrap();
    assert_eq!(info.effect, Effect::Change);
    assert_eq!(info.owner, "Lab");
    assert_eq!(info.resources[0].name.as_deref(), Some("router01"));

    let shared = workspace
        .document("procedures/check-vpn-tunnel.md".into())
        .unwrap();
    assert!(shared.reference.space.is_none());
    let info = shared.procedure.unwrap();
    assert_eq!(info.platforms, ["routeros"]);
    assert_eq!(info.versions.as_deref(), Some("7.x"));
    assert_eq!(info.checked.unwrap().environment, "Example lab");

    let rotated = workspace
        .document("spaces/office/procedures/rotate-backup-disk.md".into())
        .unwrap();
    assert_eq!(rotated.problems, Vec::new());

    assert!(workspace.document("leyline.yml".into()).is_none());
    assert!(workspace.document("spaces/lab/space.yml".into()).is_none());
    assert!(workspace.document("missing.md".into()).is_none());
}

#[test]
fn recent_events_cover_every_space() {
    let events = example().recent_events(3);
    let files: Vec<&str> = events.iter().map(|e| e.file.as_str()).collect();
    assert_eq!(
        files,
        [
            "spaces/lab/events/router01-drift.yml",
            "spaces/lab/events/vm01-memory.yml",
            "spaces/lab/events/server01-disk.yml"
        ]
    );
    let all = example().recent_events(100);
    assert_eq!(all.len(), 6);
    assert_eq!(all.last().unwrap().noticed, "2026-10-02");
    let changed = &all[1];
    assert_eq!(changed.result, Some(leyline_ffi::types::PlanResult::Done));
    assert_eq!(changed.changes[0].field, "facts.memory-mib");
    let disk = &all[2];
    assert_eq!(
        disk.task.as_deref(),
        Some("https://tasks.example.com/items/123")
    );
}

// --- Search ----------------------------------------------------------------

#[test]
fn search_says_what_opens() {
    let workspace = example();
    let found = workspace.search("router01".into(), 200);
    assert!(!found.truncated);
    assert_eq!(found.query, "router01");
    let resource = found
        .hits
        .iter()
        .find(|h| h.kind == FoundKind::Resource && h.field == "name")
        .unwrap();
    assert_eq!(
        resource.target,
        OpenTarget::Resource {
            file: "spaces/lab/resources/router01.yml".into()
        }
    );
    let note = found
        .hits
        .iter()
        .find(|h| h.file == "spaces/lab/notes/router01.md")
        .unwrap();
    assert_eq!(note.kind, FoundKind::Note);
    assert_eq!(note.name.as_deref(), Some("router01"));
    assert_eq!(
        note.target,
        OpenTarget::Document {
            path: "spaces/lab/notes/router01.md".into()
        }
    );

    let rack = workspace.search("Rack".into(), 50);
    let location = rack
        .hits
        .iter()
        .find(|h| h.kind == FoundKind::Location)
        .unwrap();
    assert_eq!(
        location.target,
        OpenTarget::Overview {
            space: "lab".into(),
            location_file: Some(RACK_FILE.into())
        }
    );

    let space = workspace.search("Example office".into(), 50);
    let hit = space
        .hits
        .iter()
        .find(|h| h.kind == FoundKind::Space)
        .unwrap();
    assert_eq!(
        hit.target,
        OpenTarget::Overview {
            space: "office".into(),
            location_file: None
        }
    );

    let route = workspace.search("Through the bastion".into(), 50);
    let hit = route
        .hits
        .iter()
        .find(|h| h.kind == FoundKind::Route)
        .unwrap();
    assert_eq!(
        hit.target,
        OpenTarget::Overview {
            space: "office".into(),
            location_file: None
        }
    );

    let event = workspace.search("eeeeeeee-0000-4000-8000-000000000029".into(), 50);
    let hit = event
        .hits
        .iter()
        .find(|h| h.kind == FoundKind::Event)
        .unwrap();
    assert_eq!(
        hit.target,
        OpenTarget::Resource {
            file: "spaces/lab/resources/router01.yml".into()
        }
    );

    let top = workspace.search("Example workspace".into(), 50);
    assert_eq!(top.hits[0].kind, FoundKind::Workspace);
    assert_eq!(top.hits[0].target, OpenTarget::Workspace);

    assert_eq!(workspace.search("   ".into(), 50).hits.len(), 0);
    // A query of too many different words is told apart from no match.
    let max = leyline_ffi::max_search_words();
    assert_eq!(max, 32);
    let words = |n: u32| {
        (0..n)
            .map(|i| format!("w{i}"))
            .collect::<Vec<_>>()
            .join(" ")
    };
    let over = workspace.search(words(max + 1), 50);
    assert!(over.too_many_words && over.hits.is_empty());
    let at_limit = workspace.search(words(max), 50);
    assert!(!at_limit.too_many_words);
}

#[test]
fn search_reports_truncation() {
    let found = example().search("e".into(), 3);
    assert_eq!(found.hits.len(), 3);
    assert!(found.truncated);
}

// --- Broken workspaces -----------------------------------------------------

#[test]
fn a_broken_workspace_opens_and_shows_its_problems() {
    let workspace = open(&fixture_path("broken-workspace"));
    let report = workspace.report();
    assert!(!report.summary.passed);
    assert!(report.summary.read_only);
    assert!(report.summary.problems.errors > 10);

    let tree = workspace.tree();
    let c = tree.spaces.iter().find(|s| s.folder == "c").unwrap();
    // No space.yml, so the folder is the name, and its problem is counted.
    assert_eq!(c.name, "c");
    assert!(c.id.is_none());
    assert!(c.problems.errors >= 1);
    assert_eq!(c.resources.len(), 1);
    // Problems in shared procedures are outside every space.
    assert!(tree.problems.errors >= 1);

    let a = tree.spaces.iter().find(|s| s.folder == "a").unwrap();
    let extra = a
        .resources
        .iter()
        .find(|r| r.file.ends_with("extra-field.yml"))
        .unwrap();
    assert_eq!(extra.problems.errors, 1);
    assert!(extra.resource_type.is_none());
    assert!(extra.status.is_none());
    // A file of the wrong kind is still listed where it is.
    assert!(
        a.resources
            .iter()
            .any(|r| r.file.ends_with("actually-network.yml"))
    );

    let extra = details(&workspace, "spaces/a/resources/extra-field.yml");
    assert!(extra.fields.is_none());
    assert_eq!(
        extra.inheritance,
        Inheritance::Unavailable {
            reason: InheritanceUnavailable::FileHasErrors
        }
    );
    assert_eq!(extra.problems[0].code, "unknown-field");
    assert_eq!(extra.problems[0].field.as_deref(), Some("colour"));

    let duplicate = details(&workspace, "spaces/a/resources/dup-1.yml");
    match duplicate.inheritance {
        Inheritance::Unavailable {
            reason: InheritanceUnavailable::DuplicateId { files },
        } => assert_eq!(files.len(), 2),
        other => panic!("{other:?}"),
    }
}

#[test]
fn details_report_values_that_cannot_be_known() {
    let workspace = open(&fixture_path("inheritance-broken"));
    let missing = details(&workspace, "spaces/a/resources/missing-location.yml");
    let Inheritance::Resolved {
        location,
        access,
        complete,
        ..
    } = missing.inheritance
    else {
        panic!("not resolved");
    };
    assert!(!complete);
    assert_eq!(location.unwrap().problem, Some(Unresolved::NotFound));
    assert!(access.iter().any(|a| matches!(
        a.port,
        ResolvedPort::Unknown {
            level: Level::Location
        }
    )));

    let no_id = details(&workspace, "spaces/a/resources/no-id.yml");
    assert!(no_id.fields.is_none());
    assert!(matches!(no_id.inheritance, Inheritance::Unavailable { .. }));

    let tree = workspace.tree();
    let a = tree.spaces.iter().find(|s| s.folder == "a").unwrap();
    // Two location files share an id, so neither holds the resource that
    // names it.
    assert!(
        a.resources
            .iter()
            .any(|r| r.file.ends_with("dup-location.yml"))
    );
}

/// Every resource of the inheritance fixtures maps to the same values that
/// the core resolves: the adapter copies, it never decides.
#[test]
fn every_inherited_value_matches_the_core() {
    for name in [
        "inheritance",
        "inheritance-broken",
        "inheritance-check",
        "valid-workspace",
    ] {
        let path = fixture_path(name);
        let core = Workspace::open(&path, &Limits::default()).unwrap();
        let ffi = open(&path);
        let mut compared = 0;
        for document in core.documents() {
            let Some(leyline_core::model::Object::Resource(resource)) = document.object() else {
                continue;
            };
            let Ok(resolved) = core.resolve_resource(&Id(resource.id.to_string())) else {
                continue;
            };
            let Some(details) = ffi.resource(document.path.clone()) else {
                panic!("{name}: no details for {}", document.path);
            };
            let Inheritance::Resolved {
                access, complete, ..
            } = details.inheritance
            else {
                panic!("{name}: {} not resolved", document.path);
            };
            assert_eq!(complete, resolved.complete(), "{}", document.path);
            assert_eq!(access.len(), resolved.access.len());
            for (mine, theirs) in access.iter().zip(&resolved.access) {
                assert_eq!(mine.id, theirs.id);
                assert_eq!(mine.complete, theirs.complete());
                assert!(same_host(&mine.host, &theirs.host), "{}", document.path);
                assert!(same_port(&mine.port, &theirs.port), "{}", document.path);
                assert_eq!(
                    matches!(mine.route, ResolvedRoute::Set { .. }),
                    matches!(theirs.route, Resolved::Set { .. })
                );
                assert_eq!(
                    matches!(mine.login, ResolvedLogin::Set { .. }),
                    matches!(theirs.login, Resolved::Set { .. })
                );
                compared += 1;
            }
        }
        assert!(compared > 0, "{name}: nothing compared");
    }
}

fn same_host(mine: &ResolvedHost, theirs: &Resolved<String>) -> bool {
    match (mine, theirs) {
        (ResolvedHost::Set { value, from }, Resolved::Set { value: v, from: f }) => {
            value == v && from.file == f.file && from.line == f.line
        }
        (ResolvedHost::NotSet, Resolved::NotSet)
        | (ResolvedHost::Unknown { .. }, Resolved::Unknown { .. }) => true,
        _ => false,
    }
}

fn same_port(mine: &ResolvedPort, theirs: &Resolved<u16>) -> bool {
    match (mine, theirs) {
        (ResolvedPort::Set { value, from }, Resolved::Set { value: v, from: f }) => {
            value == v && from.file == f.file && from.pointer == f.pointer
        }
        (ResolvedPort::NotSet, Resolved::NotSet)
        | (ResolvedPort::Unknown { .. }, Resolved::Unknown { .. }) => true,
        _ => false,
    }
}

// --- Hostile folders ----------------------------------------------------

#[cfg(unix)]
#[test]
fn links_are_reported_and_never_followed() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    std::fs::write(
        root.join("leyline.yml"),
        "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0000-4000-8000-0000000000f1\nname: Links\n",
    )
    .unwrap();
    let notes = root.join("spaces/x/notes");
    std::fs::create_dir_all(&notes).unwrap();
    std::fs::write(
        root.join("spaces/x/space.yml"),
        "schema: leyline/v0\nkind: space\nid: eeeeeeee-0000-4000-8000-0000000000f2\nname: X\n",
    )
    .unwrap();
    let secret = dir.path().join("outside.txt");
    std::fs::write(&secret, "outside the workspace").unwrap();
    std::os::unix::fs::symlink(&secret, notes.join("README.md")).unwrap();

    let workspace = open(root);
    let report = workspace.report();
    assert!(
        report
            .problems
            .iter()
            .any(|p| p.code == "link-not-followed")
    );
    let overview = workspace.overview("x".into(), None, 5).unwrap();
    assert!(overview.front_page.is_none());
    assert!(
        overview
            .problems
            .iter()
            .any(|p| p.code == "link-not-followed")
    );
    assert_eq!(workspace.search("outside".into(), 10).hits.len(), 0);
}

#[test]
fn an_empty_folder_opens_with_a_problem() {
    let dir = tempfile::tempdir().unwrap();
    let workspace = open(dir.path());
    let report = workspace.report();
    assert!(!report.summary.passed);
    assert!(
        report
            .problems
            .iter()
            .any(|p| p.code == "workspace-file-missing" && p.file.is_none())
    );
    let tree = workspace.tree();
    assert_eq!(tree.spaces.len(), 0);
    assert!(tree.workspace.name.is_none());
    assert_eq!(tree.problems.errors, 1);
}

// --- Locations are named by their file ----------------------------------------

fn write(root: &Path, path: &str, text: &str) {
    let full = root.join(path);
    std::fs::create_dir_all(full.parent().unwrap()).unwrap();
    std::fs::write(full, text).unwrap();
}

fn object(kind: &str, id: &str, name: &str, extra: &str) -> String {
    format!("schema: leyline/v0\nkind: {kind}\nid: {id}\nname: {name}\n{extra}")
}

const DUP: &str = "eeeeeeee-0000-4000-8000-0000000000d1";

/// Two spaces, each with a location file that has the id `DUP`, and a
/// resource in the first that names it.
fn duplicate_locations() -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    write(
        root,
        "leyline.yml",
        &object(
            "workspace",
            "eeeeeeee-0000-4000-8000-0000000000d0",
            "Dup",
            "",
        ),
    );
    write(
        root,
        "spaces/a/space.yml",
        &object("space", "eeeeeeee-0000-4000-8000-0000000000da", "A", ""),
    );
    write(
        root,
        "spaces/b/space.yml",
        &object("space", "eeeeeeee-0000-4000-8000-0000000000db", "B", ""),
    );
    write(
        root,
        "spaces/a/locations/rack.yml",
        &object("location", DUP, "Rack A", ""),
    );
    write(
        root,
        "spaces/b/locations/rack.yml",
        &object("location", DUP, "Rack B", ""),
    );
    write(
        root,
        "spaces/a/resources/r1.yml",
        &object(
            "resource",
            "eeeeeeee-0000-4000-8000-0000000000d2",
            "r1",
            &format!("type: device\nlocation: {DUP}\n"),
        ),
    );
    dir
}

#[test]
fn a_location_id_that_another_file_has_places_nothing_as_the_core_says() {
    let dir = duplicate_locations();
    let workspace = open(dir.path());
    let a = workspace
        .tree()
        .spaces
        .into_iter()
        .find(|s| s.folder == "a")
        .unwrap();
    // The id is unique among the locations of space A, but not in the
    // workspace, so the core cannot resolve it, and the tree agrees.
    assert_eq!(a.locations.len(), 1);
    assert_eq!(a.locations[0].resources.len(), 0);
    assert_eq!(a.resources.len(), 1);
    let details = details(&workspace, "spaces/a/resources/r1.yml");
    let Inheritance::Resolved { location, .. } = details.inheritance else {
        panic!("not resolved");
    };
    assert_eq!(location.unwrap().problem, Some(Unresolved::DuplicateId));
}

#[test]
fn search_opens_a_location_by_its_file() {
    let dir = duplicate_locations();
    let workspace = open(dir.path());
    let found = workspace.search("Rack B".into(), 10);
    let hit = found
        .hits
        .iter()
        .find(|h| h.kind == FoundKind::Location)
        .unwrap();
    assert_eq!(
        hit.target,
        OpenTarget::Overview {
            space: "b".into(),
            location_file: Some("spaces/b/locations/rack.yml".into())
        }
    );
}

#[test]
fn two_locations_with_one_id_each_open_their_own_overview() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    write(
        root,
        "leyline.yml",
        &object("workspace", "eeeeeeee-0000-4000-8000-0000000000e0", "W", ""),
    );
    write(
        root,
        "spaces/a/space.yml",
        &object("space", "eeeeeeee-0000-4000-8000-0000000000ea", "A", ""),
    );
    write(
        root,
        "spaces/a/locations/one.yml",
        &object("location", DUP, "One", "description: first\n"),
    );
    write(
        root,
        "spaces/a/locations/two.yml",
        &object("location", DUP, "Two", "description: second\n"),
    );
    write(
        root,
        "spaces/a/locations/no-id.yml",
        "schema: leyline/v0\nkind: location\nname: Nameless\n",
    );
    let workspace = open(root);
    for (file, name) in [
        ("spaces/a/locations/one.yml", "One"),
        ("spaces/a/locations/two.yml", "Two"),
        ("spaces/a/locations/no-id.yml", "Nameless"),
    ] {
        let overview = workspace
            .overview("a".into(), Some(file.into()), 5)
            .unwrap();
        let location = overview.location.unwrap();
        assert_eq!(location.file, file);
        assert_eq!(location.name, name);
    }
    let nameless = workspace
        .overview("a".into(), Some("spaces/a/locations/no-id.yml".into()), 5)
        .unwrap();
    assert!(nameless.location.unwrap().id.is_none());
    assert!(
        workspace
            .overview("a".into(), Some("spaces/a/space.yml".into()), 5)
            .is_none()
    );
}

#[test]
fn has_document_names_notes_and_procedures_only() {
    let workspace = example();
    assert!(workspace.has_document("spaces/lab/notes/backups.md".into()));
    assert!(workspace.has_document("procedures/check-vpn-tunnel.md".into()));
    assert!(!workspace.has_document("spaces/lab/resources/router01.yml".into()));
    assert!(!workspace.has_document("missing.md".into()));
}
