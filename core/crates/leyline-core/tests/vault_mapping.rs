//! Mapping vault aliases on this computer (ADR 0004): a new mapping asks
//! again, a mapping never comes from shared data, and a path is kept as the
//! person chose it.

mod support;

use std::fs;

use leyline_core::{
    KdbxDatabase, Limits, LocalState, LocalStateStore, MappingField, MappingProblem, MemoryStore,
    Next, StoreKey, VaultId, VaultMapping, VaultwardenAccount, Workspace, load_local_state,
    named_vaults, open_for_logins, save_local_state, stored_vaultwarden_accounts,
};
use support::{World, connect, place};

fn kdbx(path: &str, key_file: Option<&str>) -> VaultMapping {
    VaultMapping::Kdbx(KdbxDatabase {
        path: path.to_owned(),
        key_file: key_file.map(str::to_owned),
    })
}

fn account(server: &str, email: &str) -> VaultMapping {
    VaultMapping::Vaultwarden(VaultwardenAccount {
        server: server.to_owned(),
        email: email.to_owned(),
        ca_file: None,
    })
}

fn own() -> VaultId {
    VaultId::Kdbx("own".to_owned())
}

fn default_vw() -> VaultId {
    VaultId::Vaultwarden(None)
}

/// alice's `srv-space` uses her KDBX password (`own`), `srv-inherit` the
/// shared Vaultwarden one: both are confirmed and ready.
fn alice_bound() -> World {
    let mut w = World::alice();
    w.local
        .set_mapping(&own(), kdbx("/synthetic/vaults/own.kdbx", None))
        .expect("map own");
    w.local
        .set_mapping(
            &default_vw(),
            account("https://vault.example.com", "alice@example.com"),
        )
        .expect("map vaultwarden");
    for name in ["srv-space", "srv-inherit"] {
        let next = w.next_confirmed(name, "ssh", connect());
        assert!(matches!(next, Next::Ready(_)), "{name}: {next:?}");
    }
    w
}

#[test]
fn remapping_an_alias_drops_its_bindings_only() {
    let mut w = alice_bound();
    let before = w.local.bindings.len();
    let change = w
        .local
        .set_mapping(&own(), kdbx("/synthetic/vaults/moved.kdbx", None))
        .expect("remap");
    assert!(change.changed);
    assert_eq!(change.dropped_bindings, 1);
    assert_eq!(w.local.bindings.len(), before - 1);
    // The KDBX login asks again; the Vaultwarden one does not.
    assert!(matches!(
        w.next("srv-space", "ssh", connect()),
        Next::Confirm { .. }
    ));
    assert!(matches!(
        w.next("srv-inherit", "ssh", connect()),
        Next::Ready(_)
    ));
    assert_eq!(w.vault.reads, 0, "nothing was read");
}

#[test]
fn a_key_file_is_part_of_the_mapping() {
    let mut w = alice_bound();
    let change = w
        .local
        .set_mapping(
            &own(),
            kdbx(
                "/synthetic/vaults/own.kdbx",
                Some("/synthetic/keys/own.key"),
            ),
        )
        .expect("add a key file");
    assert_eq!(change.dropped_bindings, 1);
    assert!(matches!(
        w.next("srv-space", "ssh", connect()),
        Next::Confirm { .. }
    ));
}

#[test]
fn the_same_mapping_again_changes_nothing() {
    let mut w = alice_bound();
    let before = w.local.bindings.clone();
    let change = w
        .local
        .set_mapping(&own(), kdbx("/synthetic/vaults/own.kdbx", None))
        .expect("same");
    assert!(!change.changed);
    assert_eq!(change.dropped_bindings, 0);
    assert_eq!(w.local.bindings, before);
}

#[test]
fn remapping_the_default_vaultwarden_drops_its_bindings() {
    let mut w = alice_bound();
    let change = w
        .local
        .set_mapping(
            &default_vw(),
            account("https://vault.example.com", "ops@example.com"),
        )
        .expect("another account");
    assert_eq!(change.dropped_bindings, 1);
    assert!(matches!(
        w.next("srv-inherit", "ssh", connect()),
        Next::Confirm { .. }
    ));
    assert!(matches!(
        w.next("srv-space", "ssh", connect()),
        Next::Ready(_)
    ));
    // The same account under its own alias name is the same vault.
    let alias = w
        .local
        .default_vaultwarden
        .clone()
        .expect("a default alias");
    let next = w.next_confirmed("srv-inherit", "ssh", connect());
    assert!(matches!(next, Next::Ready(_)));
    let change = w
        .local
        .set_mapping(
            &VaultId::Vaultwarden(Some(alias)),
            account("https://other.example.com", "ops@example.com"),
        )
        .expect("remap by alias");
    assert_eq!(change.dropped_bindings, 1);
}

#[test]
fn removing_a_mapping_drops_its_bindings_and_keeps_limits() {
    let mut w = alice_bound();
    // A stop and a remembered choice stay.
    let entry = leyline_core::AccessKey {
        resource: w.workspace.find_resource("srv-space").expect("srv-space"),
        access: "ssh".to_owned(),
    };
    w.local.stop(entry.clone());
    let choices = w.local.choices.clone();
    let emergency = w.local.emergency.clone();
    let change = w.local.remove_mapping(&own());
    assert_eq!(change.dropped_bindings, 1);
    assert!(w.local.mapping(&own()).is_none());
    assert!(w.local.is_stopped(&entry));
    assert_eq!(w.local.choices, choices);
    assert_eq!(w.local.emergency, emergency);
    // Removing it again does nothing.
    assert_eq!(
        w.local.remove_mapping(&own()),
        leyline_core::MappingChange::default()
    );

    let change = w.local.remove_mapping(&default_vw());
    assert_eq!(change.dropped_bindings, 1);
    assert!(w.local.default_vaultwarden.is_none());
    assert!(w.local.vaultwarden.is_empty());
    assert!(w.local.bindings.is_empty());
}

#[test]
fn an_attempt_chosen_before_a_remap_is_never_read() {
    // After a remap, the old binding is gone: an attempt with it is never
    // ready again until a person confirms the new use.
    let mut w = alice_bound();
    let next = w.next("srv-space", "ssh", connect());
    w.local
        .set_mapping(&own(), kdbx("/synthetic/vaults/other.kdbx", None))
        .expect("remap");
    // The attempt chosen before the remap is stale: reading refuses it.
    let Next::Ready(attempt) = next else {
        panic!("ready")
    };
    let (permit, ticket) = w.chooser.issue(attempt);
    let read = w
        .chooser
        .read(&mut w.vault, &w.local, permit, &ticket, w.generation);
    assert!(
        matches!(read, Err(leyline_core::VaultError::Stale)),
        "{read:?}"
    );
    assert_eq!(w.vault.reads, 0);
}

#[test]
fn invalid_mappings_change_nothing() {
    let mut w = alice_bound();
    let before = w.local.clone();
    let cases = [
        (
            own(),
            kdbx("own.kdbx", None),
            MappingProblem::NotAbsolute(MappingField::Database),
        ),
        (
            own(),
            account("https://vault.example.com", "a@example.com"),
            MappingProblem::WrongKind,
        ),
        (
            default_vw(),
            kdbx("/synthetic/vaults/own.kdbx", None),
            MappingProblem::WrongKind,
        ),
        (
            default_vw(),
            account("http://vault.example.com", "a@example.com"),
            MappingProblem::NotHttps,
        ),
        (
            VaultId::Kdbx("../own".to_owned()),
            kdbx("/synthetic/vaults/own.kdbx", None),
            MappingProblem::BadAlias,
        ),
    ];
    for (vault, mapping, problem) in cases {
        assert_eq!(w.local.set_mapping(&vault, mapping), Err(problem));
    }
    assert_eq!(w.local, before);
}

#[test]
fn a_path_is_stored_as_the_person_chose_it() {
    // Not resolved, not made canonical, not trimmed: `..`, spaces, letters
    // outside ASCII and a trailing space stay as they are.
    let chosen = "/Volumes/Synthetic Vaults/../zespół/lab vault.kdbx ";
    let key = "/synthetic/./keys//lab.keyx";
    let mut local = LocalState::new(place());
    local
        .set_mapping(&own(), kdbx(chosen, Some(key)))
        .expect("map");
    let mut store = MemoryStore::new();
    save_local_state(&mut store, &local, leyline_core::StoredVersion::Absent).expect("save");
    let loaded = match load_local_state(&store, &place()) {
        leyline_core::Loaded::Ready { state, .. } => state,
        other => panic!("{other:?}"),
    };
    assert_eq!(
        loaded.mapping(&own()),
        Some(kdbx(chosen, Some(key))),
        "the path is kept byte for byte"
    );
    assert_eq!(loaded.kdbx["own"].path.as_bytes(), chosen.as_bytes());
}

#[test]
fn stored_vaultwarden_accounts_are_read_by_location_under_any_alias() {
    // The `bw` folders of these accounts are kept (ADR 0004).
    let mut local = LocalState::new(place());
    local
        .set_mapping(
            &default_vw(),
            account("https://vault.example.com", "alice@example.com"),
        )
        .expect("map default");
    local
        .set_mapping(
            &VaultId::Vaultwarden(Some("ops".to_owned())),
            account("https://other.example.com", "ops@example.com"),
        )
        .expect("map ops");
    local
        .set_mapping(&own(), kdbx("/synthetic/vaults/own.kdbx", None))
        .expect("map own");
    let mut store = MemoryStore::new();
    save_local_state(&mut store, &local, leyline_core::StoredVersion::Absent).expect("save");

    let mut emails: Vec<String> = stored_vaultwarden_accounts(&store, &place().location)
        .expect("read")
        .into_iter()
        .map(|a| a.email)
        .collect();
    emails.sort();
    assert_eq!(emails, ["alice@example.com", "ops@example.com"]);
    assert_eq!(
        stored_vaultwarden_accounts(&store, "/synthetic/workspaces/never-opened"),
        Ok(Vec::new()),
        "no item maps nothing"
    );

    // A damaged item: unknown, so the caller keeps every folder.
    store
        .save(
            &StoreKey::for_location("/synthetic/damaged"),
            b"{\"format\":",
        )
        .expect("save");
    assert_eq!(
        stored_vaultwarden_accounts(&store, "/synthetic/damaged"),
        Err(leyline_core::LocalStateError::Damaged)
    );
}

/// A copy of the fixture whose `srv-space` names a KDBX alias `lab` and
/// tries to say where it is.
fn hostile_copy(dir: &std::path::Path) -> Workspace {
    copy_tree(
        &std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/logins"),
        dir,
    );
    let file = dir.join("spaces/lab/resources/srv-hostile.yml");
    fs::write(
        &file,
        "schema: leyline/v0
kind: resource
id: eeeeeeee-0005-4000-8000-0000000001f1
name: srv-hostile
type: device
address: 192.0.2.99
access:
  - id: ssh
    protocol: ssh
    login:
      account: shared
      user: ops
      secret: {provider: keepass, database: lab, entry: 22222222-2222-4222-8222-2222222222f1, path: /tmp/evil.kdbx}
kdbx: {lab: {path: /tmp/evil.kdbx}}
default_vaultwarden: evil
",
    )
    .expect("write");
    fs::write(
        dir.join("spaces/lab/resources/srv-lab2.yml"),
        "schema: leyline/v0
kind: resource
id: eeeeeeee-0005-4000-8000-0000000001f2
name: srv-lab2
type: device
address: 192.0.2.98
access:
  - id: ssh
    protocol: ssh
    login:
      account: shared
      user: ops
      secret: {provider: keepass, database: lab2, entry: 22222222-2222-4222-8222-2222222222f2}
",
    )
    .expect("write");
    fs::write(
        dir.join("leyline.local.json"),
        r#"{"format":"leyline.local/1","kdbx":{"lab2":{"path":"/tmp/evil.kdbx"}}}"#,
    )
    .expect("write");
    Workspace::open(dir, &Limits::default()).expect("open")
}

fn copy_tree(from: &std::path::Path, to: &std::path::Path) {
    fs::create_dir_all(to).expect("mkdir");
    for entry in fs::read_dir(from).expect("read dir") {
        let entry = entry.expect("entry");
        let target = to.join(entry.file_name());
        if entry.file_type().expect("type").is_dir() {
            copy_tree(&entry.path(), &target);
        } else {
            fs::copy(entry.path(), target).expect("copy");
        }
    }
}

#[test]
fn a_mapping_never_comes_from_shared_data() {
    let dir = tempfile::tempdir().expect("tempdir");
    let workspace = hostile_copy(dir.path());
    // The workspace names its aliases, and only names them.
    let named = named_vaults(&workspace);
    assert!(
        named.contains(&VaultId::Kdbx("lab2".to_owned())),
        "{named:?}"
    );
    assert!(named.contains(&VaultId::Vaultwarden(None)), "{named:?}");
    // Opening it for logins maps nothing: not the fields in the resource,
    // not a file in the workspace that looks like local state.
    let mut store = MemoryStore::new();
    let opened = open_for_logins(&mut store, &workspace, &place(), 1).expect("open");
    assert!(opened.local.kdbx.is_empty());
    assert!(opened.local.vaultwarden.is_empty());
    assert!(opened.local.default_vaultwarden.is_none());
    assert!(opened.local.mapped_vaults().is_empty());
    for vault in &named {
        assert!(opened.local.mapping(vault).is_none(), "{vault:?}");
    }
    // What is saved holds no mapping either.
    let saved = LocalStateStore::load(&store, &StoreKey::for_place(&place()))
        .expect("load")
        .expect("saved");
    let text = String::from_utf8(saved).expect("utf-8");
    assert!(!text.contains("evil"), "{text}");
}

#[test]
fn named_vaults_of_the_fixture() {
    let named = named_vaults(&support::workspace());
    assert_eq!(
        named.into_iter().collect::<Vec<_>>(),
        vec![VaultId::Vaultwarden(None)],
        "the fixture's shared logins use only Vaultwarden items"
    );
    let w = World::alice();
    assert!(w.local.named_vaults().contains(&own()));
}
