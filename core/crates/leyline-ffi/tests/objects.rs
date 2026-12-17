//! Adding and changing spaces and resources through the adapter, on copies
//! of the macOS shell's example workspace made when a test runs. The core's
//! own tests cover every rule; these check that the adapter passes forms,
//! conflicts and refusals on, and returns a workspace read again.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use leyline_ffi::objects::{
    AccessForm, NotAnObjectReason, NotEditableReason, ObjectWriteError, ProtocolDefault,
    ResourceForm, ResourceLinkForm, SpaceForm,
};
use leyline_ffi::types::{
    AccessProtocol, ConflictKind, LoginSuggestion, Relation, ResourceStatus, ResourceType,
    SecretReference,
};
use leyline_ffi::{OpenWorkspace, default_limits, open_workspace};
use tempfile::TempDir;

const NAS: &str = "spaces/lab/resources/nas01.yml";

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

fn example_copy() -> (TempDir, Arc<OpenWorkspace>) {
    let dir = tempfile::tempdir().unwrap();
    copy(&example_path(), dir.path());
    let workspace =
        open_workspace(dir.path().to_str().unwrap().to_owned(), default_limits()).unwrap();
    (dir, workspace)
}

#[test]
fn a_resource_form_round_trips_and_keeps_the_file() {
    let (dir, workspace) = example_copy();
    let before = fs::read_to_string(dir.path().join(NAS)).unwrap();
    let edit = workspace.edit_resource(NAS.to_owned()).unwrap();
    assert_eq!(edit.form.name, "nas01");
    assert_eq!(edit.form.access.len(), 2);

    // Saving the form unchanged writes the same bytes.
    let saved = workspace
        .save_resource(
            NAS.to_owned(),
            edit.form.clone(),
            Some(edit.version.clone()),
            false,
        )
        .unwrap();
    assert_eq!(saved.version, edit.version);
    assert_eq!(fs::read_to_string(dir.path().join(NAS)).unwrap(), before);

    let mut form = edit.form;
    form.address = Some("192.0.2.41".to_owned());
    form.access.push(AccessForm {
        id: None,
        label: Some("Backup account".to_owned()),
        protocol: AccessProtocol::Ssh,
        host: None,
        port: None,
        url: None,
        login: Some(LoginSuggestion::Shared {
            user: Some("backup".to_owned()),
            secret: Some(SecretReference::Vaultwarden {
                item: "33333333-3333-4333-8333-333333333301".to_owned(),
                field: None,
            }),
            key: None,
        }),
        route: None,
        connector: None,
        emergency: false,
    });
    let saved = saved
        .workspace
        .save_resource(NAS.to_owned(), form.clone(), Some(saved.version), false)
        .unwrap();
    assert_eq!(saved.id, "eeeeeeee-0000-4000-8000-000000000024");
    assert_eq!(saved.access_ids, ["panel", "ssh", "ssh-2"]);
    let again = saved.workspace.edit_resource(NAS.to_owned()).unwrap();
    form.access[2].id = Some("ssh-2".to_owned());
    assert_eq!(again.form, form);
    assert_eq!(again.version, saved.version);
    assert_eq!(
        fs::read_to_string(dir.path().join(NAS)).unwrap(),
        before.replace("192.0.2.40", "192.0.2.41")
            + "  - id: ssh-2\n    label: Backup account\n    protocol: ssh\n    login:\n      \
               account: shared\n      user: backup\n      secret:\n        provider: vaultwarden\n        \
               item: 33333333-3333-4333-8333-333333333301\n"
    );
}

#[test]
fn a_new_space_and_resource_get_new_ids() {
    let (dir, workspace) = example_copy();
    let path = workspace
        .suggest_space_path("Branch office".to_owned())
        .unwrap();
    assert_eq!(path, "spaces/Branch office/space.yml");
    let space = SpaceForm {
        name: "Branch office".to_owned(),
        description: None,
        colour: None,
        tags: vec!["office".to_owned()],
        defaults: vec![ProtocolDefault {
            protocol: AccessProtocol::Ssh,
            login: Some(LoginSuggestion::Personal {
                slot: "admin".to_owned(),
                method: None,
            }),
            port: Some(2222),
            route: None,
        }],
    };
    let saved = workspace
        .save_space(path.clone(), space.clone(), None, false)
        .unwrap();
    assert_eq!(saved.id.len(), 36);
    let edit = saved
        .workspace
        .edit_space("Branch office".to_owned())
        .unwrap();
    assert_eq!(edit.form, space);

    let file = saved
        .workspace
        .suggest_resource_path("Branch office".to_owned(), "router".to_owned())
        .unwrap();
    let resource = ResourceForm {
        name: "router".to_owned(),
        resource_type: ResourceType::Device,
        description: None,
        colour: None,
        category: None,
        platform: None,
        version: None,
        model: None,
        serial: None,
        status: ResourceStatus::Active,
        location: None,
        parent: None,
        address: Some("198.51.100.1".to_owned()),
        tags: Vec::new(),
        access: Vec::new(),
        links: Vec::new(),
    };
    let created = saved
        .workspace
        .save_resource(file.clone(), resource, None, false)
        .unwrap();
    assert_ne!(created.id, saved.id);
    assert!(dir.path().join(&file).is_file());
    assert_eq!(
        created.workspace.report().summary.problems.errors,
        workspace.report().summary.problems.errors
    );
}

#[test]
fn conflicts_and_refusals_reach_the_shell() {
    let (dir, workspace) = example_copy();
    let edit = workspace.edit_resource(NAS.to_owned()).unwrap();
    fs::write(dir.path().join(NAS), "changed elsewhere\n").unwrap();
    let result =
        workspace.save_resource(NAS.to_owned(), edit.form.clone(), Some(edit.version), false);
    assert!(
        matches!(
            &result,
            Err(ObjectWriteError::Conflict {
                kind: ConflictKind::Changed,
                ..
            })
        ),
        "{result:?}"
    );

    let (dir, _) = example_copy();
    fs::write(
        dir.path().join("spaces/lab/resources/vm02.yml"),
        "schema: leyline/v0\nkind: resource\nid: eeeeeeee-0000-4000-8000-0000000000f2\nname: vm02\n\
         type: device\nsource:\n  system: inventory\n  key: vm-02\n",
    )
    .unwrap();
    let workspace =
        open_workspace(dir.path().to_str().unwrap().to_owned(), default_limits()).unwrap();
    let result = workspace.edit_resource("spaces/lab/resources/vm02.yml".to_owned());
    assert!(matches!(
        result,
        Err(ObjectWriteError::NotEditable {
            reason: NotEditableReason::Generated,
            ..
        })
    ));
    let result = workspace.edit_resource("spaces/lab/resources/none.yml".to_owned());
    assert!(matches!(
        result,
        Err(ObjectWriteError::NotAnObject {
            reason: NotAnObjectReason::NoSuchFile
        })
    ));

    let edit = workspace.edit_resource(NAS.to_owned()).unwrap();
    let mut form = edit.form.clone();
    form.access[0].url = None;
    let result = workspace.save_resource(NAS.to_owned(), form, Some(edit.version.clone()), false);
    match result {
        Err(ObjectWriteError::Invalid { problems }) => {
            assert!(
                problems.iter().any(|p| p.code == "missing-field"),
                "{problems:?}"
            );
        }
        other => panic!("expected the problems, got {other:?}"),
    }

    let mut form = edit.form.clone();
    form.access[0].label = Some("token=ghp_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA".to_owned());
    let result = workspace.save_resource(NAS.to_owned(), form, Some(edit.version.clone()), false);
    match result {
        Err(ObjectWriteError::SuspectedSecrets { found }) => {
            assert_eq!(found[0].field, "/access/0/label");
            assert!(found[0].in_form);
        }
        other => panic!("expected suspected secrets, got {other:?}"),
    }

    let space = SpaceForm {
        name: "x".to_owned(),
        description: None,
        colour: None,
        tags: Vec::new(),
        defaults: vec![ProtocolDefault {
            protocol: AccessProtocol::Web,
            login: None,
            port: Some(8443),
            route: None,
        }],
    };
    let result = workspace.save_space("spaces/x/space.yml".to_owned(), space, None, false);
    assert!(
        matches!(result, Err(ObjectWriteError::BadForm { .. })),
        "{result:?}"
    );
    let result = workspace.save_resource(
        NAS.to_owned(),
        edit.form,
        Some("sha256:x".to_owned()),
        false,
    );
    assert!(matches!(result, Err(ObjectWriteError::BadVersion)));
}

/// The tree names each resource's parent, so the shell can nest it; a
/// link changed in the form is written in its own flow style.
#[test]
fn the_tree_names_parents_and_links_reach_the_form() {
    let (dir, workspace) = example_copy();
    let lab = workspace
        .tree()
        .spaces
        .into_iter()
        .find(|s| s.folder == "lab")
        .unwrap();
    let all: Vec<_> = lab
        .resources
        .iter()
        .chain(lab.locations.iter().flat_map(|l| l.resources.iter()))
        .collect();
    let vm = all.iter().find(|r| r.name == "vm01").unwrap();
    assert_eq!(
        vm.parent.as_deref(),
        Some("eeeeeeee-0000-4000-8000-000000000022")
    );
    assert!(
        all.iter()
            .find(|r| r.name == "nas01")
            .unwrap()
            .parent
            .is_none()
    );

    let web = "spaces/office/resources/web01.yml";
    let before = fs::read_to_string(dir.path().join(web)).unwrap();
    let edit = workspace.edit_resource(web.to_owned()).unwrap();
    assert_eq!(
        edit.form.links,
        [ResourceLinkForm {
            relation: Relation::DependsOn,
            space: "eeeeeeee-0000-4000-8000-000000000010".to_owned(),
            resource: "eeeeeeee-0000-4000-8000-000000000024".to_owned(),
        }]
    );
    let mut form = edit.form.clone();
    form.links[0].relation = Relation::RunsOn;
    workspace
        .save_resource(web.to_owned(), form, Some(edit.version), false)
        .unwrap();
    assert_eq!(
        fs::read_to_string(dir.path().join(web)).unwrap(),
        before.replace("{relation: depends-on,", "{relation: runs-on,")
    );
}
