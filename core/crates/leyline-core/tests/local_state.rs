//! Local state (ADR 0004, decided on 2026-12-02: kept in the platform's
//! keychain): its format, hostile stored bytes, and saving through a store
//! without overwriting a change.

use std::collections::BTreeMap;
use std::path::PathBuf;

use leyline_core::model::{Id, LoginMethod, Protocol, SecretRef};
use leyline_core::{
    AccessKey, Binding, CertificateIdentity, Credential, EmergencyAccount, GitAuthor, KdbxDatabase,
    KeySlot, LOCAL_STATE_FORMAT, Loaded, LocalLogin, LocalState, LocalStateError, LocalStateStore,
    LoginSlot, MAX_LOCAL_STATE, MemoryStore, MethodMapping, Purpose, SeparateLogin, StoreError,
    StoreKey, StoredVersion, TargetIdentity, VaultItem, VaultwardenAccount, WorkspaceMode,
    WorkspacePlace, load_local_state, save_local_state,
};
use serde_json::{Value, json};

fn id(text: &str) -> Id {
    Id(text.to_owned())
}

fn place() -> WorkspacePlace {
    WorkspacePlace {
        id: id("5e0c1d2a-7b3f-4c1e-9a55-0d2e4f6a8b01"),
        mode: WorkspaceMode::Git,
        location: "/synthetic/workspaces/team".to_owned(),
    }
}

fn item(provider: &str, uuid: &str) -> VaultItem {
    let reference = match provider {
        "keepass" => SecretRef::Keepass {
            database: "own".to_owned(),
            entry: id(uuid),
            field: None,
        },
        _ => SecretRef::Vaultwarden {
            item: id(uuid),
            field: None,
        },
    };
    VaultItem::new(reference).expect("item")
}

fn fingerprint(c: char) -> String {
    format!("SHA256:{}", c.to_string().repeat(43))
}

fn entry(resource: &str, access: &str) -> AccessKey {
    AccessKey {
        resource: id(resource),
        access: access.to_owned(),
    }
}

fn binding(place: &WorkspacePlace) -> Binding {
    Binding {
        workspace: place.clone(),
        resource: id("11111111-1111-4111-8111-111111111111"),
        access: "ssh".to_owned(),
        protocol: Protocol::Ssh,
        address: "192.0.2.11".to_owned(),
        port: 22,
        route: None,
        peer: None,
        identity: TargetIdentity::SshHostKey {
            fingerprint: fingerprint('H'),
        },
        account: "ops".to_owned(),
        method: LoginMethod::Password,
        credential: Credential::Vault {
            item: item("vaultwarden", "33333333-3333-4333-8333-3333333333a1"),
        },
        slot: None,
        purpose: Purpose::Login,
        emergency: false,
    }
}

/// Alice's own login for slot `admin` on one resource.
fn own_login_on_one_resource() -> BTreeMap<Id, SeparateLogin> {
    BTreeMap::from([(
        id("11111111-1111-4111-8111-111111111114"),
        SeparateLogin {
            user: "alice-adm".to_owned(),
            methods: vec![MethodMapping::Password {
                item: item("keepass", "44444444-4444-4444-8444-4444444444a3"),
            }],
            preferred: Some(LoginMethod::Password),
        },
    )])
}

/// Alice's slot `admin`, with every part set.
fn admin_slot() -> LoginSlot {
    LoginSlot {
        user: "alice".to_owned(),
        methods: vec![
            MethodMapping::Key {
                fingerprint: fingerprint('A'),
            },
            MethodMapping::Password {
                item: item("keepass", "44444444-4444-4444-8444-4444444444a1"),
            },
            MethodMapping::Certificate {
                identity: CertificateIdentity {
                    ca_fingerprint: fingerprint('C'),
                    key_id: "alice".to_owned(),
                    principals: vec!["alice".to_owned()],
                    critical_options: vec![],
                    extensions: vec!["permit-pty".to_owned()],
                },
            },
            MethodMapping::Kerberos {
                principal: "alice@EXAMPLE.COM".to_owned(),
                cache: "KCM:1000".to_owned(),
            },
        ],
        preferred: Some(LoginMethod::Key),
        per_resource: BTreeMap::from([(
            id("11111111-1111-4111-8111-111111111113"),
            LoginMethod::Password,
        )]),
        sudo: Some(item("keepass", "44444444-4444-4444-8444-4444444444a2")),
        resources: own_login_on_one_resource(),
    }
}

/// Alice's state from prototype 5, with every part of the format set.
fn alice() -> LocalState {
    let mut state = LocalState::new(place());
    state.login_slots.insert("admin".to_owned(), admin_slot());
    state.secret_slots.insert(
        "ops-password".to_owned(),
        item("vaultwarden", "33333333-3333-4333-8333-3333333333b1"),
    );
    state.key_slots.insert(
        "personal-key".to_owned(),
        KeySlot::Key {
            fingerprint: fingerprint('A'),
        },
    );
    let default = LocalLogin {
        user: "alice".to_owned(),
        mapping: MethodMapping::Key {
            fingerprint: fingerprint('A'),
        },
        slot: Some("admin".to_owned()),
    };
    state
        .space_defaults
        .insert(id("11111111-1111-4111-8111-1111111111b0"), default.clone());
    state
        .resource_defaults
        .insert(id("11111111-1111-4111-8111-111111111120"), default.clone());
    state.choices.insert(
        entry("11111111-1111-4111-8111-111111111111", "ssh"),
        default,
    );
    state
        .confirm_binding(binding(&place()))
        .expect("same place");
    state.stop(entry("11111111-1111-4111-8111-111111111116", "ssh"));
    assert!(state.set_last_access(id("11111111-1111-4111-8111-111111111111"), "web"));
    assert!(state.set_reachability_on(false));
    state
        .emergency
        .entries
        .insert(entry("11111111-1111-4111-8111-111111111121", "break-glass"));
    let account = EmergencyAccount {
        resource: id("11111111-1111-4111-8111-111111111121"),
        user: "alice".to_owned(),
        credential: Some(Credential::Vault {
            item: item("keepass", "44444444-4444-4444-8444-4444444444a1"),
        }),
        slot: Some("admin".to_owned()),
    };
    state.emergency.accounts.insert(account.clone());
    state.emergency.needs_rechoice.insert(EmergencyAccount {
        user: "root".to_owned(),
        slot: None,
        ..account
    });
    state.kdbx.insert(
        "own".to_owned(),
        KdbxDatabase {
            path: "/synthetic/vaults/own.kdbx".to_owned(),
            key_file: Some("/synthetic/vaults/own.keyx".to_owned()),
        },
    );
    state.vaultwarden.insert(
        "team".to_owned(),
        VaultwardenAccount {
            server: "https://vault.example.com".to_owned(),
            email: "alice@example.com".to_owned(),
            ca_file: Some("/synthetic/vaults/team-ca.pem".to_owned()),
        },
    );
    state.default_vaultwarden = Some("team".to_owned());
    state
        .git
        .set_author(GitAuthor {
            name: "Alice Example".to_owned(),
            email: "alice@example.com".to_owned(),
        })
        .expect("author");
    let remote = "git@git.example.com:team/infra.git";
    state
        .git
        .bind_key(remote, "/synthetic/keys/alice.pub")
        .expect("key");
    state
        .git
        .set_audience(remote, Some("The infrastructure team"))
        .expect("audience");
    state.git.record_push(remote);
    state
}

fn fixture() -> Vec<u8> {
    let path =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/local-state/alice.json");
    std::fs::read(path).expect("read the fixture")
}

fn json_of(bytes: &[u8]) -> Value {
    serde_json::from_slice(bytes).expect("json")
}

/// Alice's stored state with one change made to its JSON.
fn changed(edit: impl FnOnce(&mut Value)) -> Vec<u8> {
    let mut value = json_of(&alice().encode());
    edit(&mut value);
    serde_json::to_vec(&value).expect("json")
}

fn decode(bytes: &[u8]) -> Result<LocalState, LocalStateError> {
    LocalState::decode(bytes, &place())
}

#[test]
fn every_part_round_trips() {
    let state = alice();
    assert_eq!(decode(&state.encode()), Ok(state));
}

#[test]
fn the_fixture_is_the_format() {
    // The committed file shows the format, and this version reads and
    // writes it exactly.
    assert_eq!(decode(&fixture()), Ok(alice()));
    assert_eq!(json_of(&alice().encode()), json_of(&fixture()));
    assert_eq!(json_of(&fixture())["format"], LOCAL_STATE_FORMAT);
}

#[test]
fn an_empty_state_holds_only_its_workspace() {
    let state = LocalState::new(place());
    assert_eq!(
        json_of(&state.encode()),
        json!({
            "format": LOCAL_STATE_FORMAT,
            "workspace": {"id": "5e0c1d2a-7b3f-4c1e-9a55-0d2e4f6a8b01", "mode": "git", "location": "/synthetic/workspaces/team"},
        })
    );
}

#[test]
fn a_newer_format_is_never_read_or_overwritten() {
    let mut store = MemoryStore::new();
    let key = StoreKey::for_place(&place());
    let newer = changed(|v| v["format"] = json!("leyline.local/2"));
    store.put(&key, newer.clone());
    assert_eq!(
        load_local_state(&store, &place()),
        Loaded::Unreadable(LocalStateError::NewerFormat)
    );
    // A caller that had no version of it cannot save over it.
    let error = save_local_state(&mut store, &alice(), StoredVersion::Absent).expect_err("kept");
    assert_eq!(error, LocalStateError::Changed);
    assert_eq!(store.load(&key).expect("load"), Some(newer));
}

#[test]
fn damaged_states_are_refused() {
    let full = alice().encode();
    let cases: Vec<(&str, Vec<u8>)> = vec![
        ("empty", Vec::new()),
        ("not json", b"leyline".to_vec()),
        ("an array", b"[]".to_vec()),
        ("truncated", full[..full.len() / 2].to_vec()),
        (
            "no format",
            changed(|v| {
                v.as_object_mut().expect("object").remove("format");
            }),
        ),
        (
            "another format",
            changed(|v| v["format"] = json!("other/1")),
        ),
        (
            "no workspace",
            changed(|v| {
                v.as_object_mut().expect("object").remove("workspace");
            }),
        ),
        (
            "a local slot as an item",
            changed(|v| {
                v["secret_slots"]["ops-password"] = json!({"provider": "local", "slot": "x"});
            }),
        ),
        (
            "two key methods in one slot",
            changed(|v| {
                let methods = v["login_slots"]["admin"]["methods"]
                    .as_array_mut()
                    .expect("methods");
                let first = methods[0].clone();
                methods.push(first);
            }),
        ),
        ("an explicit empty map", changed(|v| v["kdbx"] = json!({}))),
        (
            "a last access entry that is not an id",
            changed(|v| {
                v["last_access"]["11111111-1111-4111-8111-111111111111"] = json!("ssh password");
            }),
        ),
        (
            "a vault item without its field",
            changed(|v| {
                v["secret_slots"]["ops-password"]
                    .as_object_mut()
                    .expect("item")
                    .remove("field");
            }),
        ),
        ("deeply nested", {
            let mut text = String::from("{\"format\":\"leyline.local/1\",\"x\":");
            text.push_str(&"[".repeat(10_000));
            text.push_str(&"]".repeat(10_000));
            text.push('}');
            text.into_bytes()
        }),
    ];
    for (name, bytes) in cases {
        assert_eq!(decode(&bytes), Err(LocalStateError::Damaged), "{name}");
    }
}

#[test]
fn a_value_anywhere_is_refused() {
    // The format has no place for a value. A field that would hold one,
    // at any depth, refuses the whole state.
    let cases: Vec<(&str, Vec<u8>)> = vec![
        ("top level", changed(|v| v["password"] = json!("synthetic"))),
        (
            "a login slot",
            changed(|v| {
                v["login_slots"]["admin"]["password"] = json!("synthetic");
            }),
        ),
        (
            "a method",
            changed(|v| {
                v["login_slots"]["admin"]["methods"][1]["password"] = json!("synthetic");
            }),
        ),
        (
            "a vault item",
            changed(|v| {
                v["secret_slots"]["ops-password"]["value"] = json!("synthetic");
            }),
        ),
        (
            "a binding",
            changed(|v| {
                v["bindings"][0]["secret"] = json!("synthetic");
            }),
        ),
        (
            "a binding's credential",
            changed(|v| {
                v["bindings"][0]["credential"]["item"]["password"] = json!("synthetic");
            }),
        ),
        (
            "an emergency account",
            changed(|v| {
                v["emergency"]["accounts"][0]["token"] = json!("synthetic");
            }),
        ),
        (
            "a Vaultwarden account",
            changed(|v| {
                v["vaultwarden"]["team"]["master_password"] = json!("synthetic");
            }),
        ),
        (
            "a KDBX alias",
            changed(|v| v["kdbx"]["own"]["password"] = json!("synthetic")),
        ),
    ];
    for (name, bytes) in cases {
        assert_eq!(decode(&bytes), Err(LocalStateError::Damaged), "{name}");
    }
}

#[test]
fn too_large_is_refused_before_reading() {
    let mut bytes = alice().encode();
    bytes.resize(MAX_LOCAL_STATE + 1, b' ');
    assert_eq!(decode(&bytes), Err(LocalStateError::TooLarge));
}

#[test]
fn a_state_belongs_to_one_workspace_and_location() {
    let other = WorkspacePlace {
        location: "/synthetic/workspaces/copy".to_owned(),
        ..place()
    };
    assert_eq!(
        LocalState::decode(&alice().encode(), &other),
        Err(LocalStateError::OtherWorkspace)
    );
    // A binding for another place is never kept, and never read.
    let mut state = alice();
    assert!(state.confirm_binding(binding(&other)).is_err());
    let bytes = changed(|v| {
        v["bindings"][0]["workspace"]["location"] = json!("/synthetic/workspaces/copy");
    });
    assert_eq!(decode(&bytes), Err(LocalStateError::OtherWorkspace));
    state.forget_binding(&binding(&place()));
    assert!(!state.is_bound(&binding(&place())));
}

#[test]
fn each_location_has_its_own_item_named_without_shared_data() {
    let other_location = WorkspacePlace {
        location: "/synthetic/workspaces/copy".to_owned(),
        ..place()
    };
    let mut store = MemoryStore::new();
    for p in [place(), other_location.clone()] {
        let key = StoreKey::for_place(&p);
        assert_eq!(key.service, StoreKey::SERVICE);
        assert_eq!(key.account.len(), 64);
        assert!(key.account.bytes().all(|b| b.is_ascii_hexdigit()));
        assert!(key.label.contains(&p.location));
        // No path is used as the item's name.
        assert!(!key.account.contains('/'));
        let mut state = LocalState::new(p.clone());
        state.stop(entry("11111111-1111-4111-8111-111111111111", "ssh"));
        let version = match load_local_state(&store, &p) {
            Loaded::Ready { version, .. } | Loaded::CarriedOver { version, .. } => version,
            Loaded::Unreadable(e) => panic!("{e}"),
        };
        save_local_state(&mut store, &state, version).expect("saved");
    }
    // Two state items, and one item naming where the id was last opened.
    assert_eq!(store.len(), 3);
    assert_ne!(
        StoreKey::for_place(&place()),
        StoreKey::for_place(&other_location)
    );
    // Shared data cannot move the state to another item: the id and mode
    // do not name it (review B1).
    for changed in [
        WorkspacePlace {
            mode: WorkspaceMode::Folder,
            ..place()
        },
        WorkspacePlace {
            id: id("5e0c1d2a-7b3f-4c1e-9a55-0d2e4f6a8b02"),
            ..place()
        },
    ] {
        assert_eq!(StoreKey::for_place(&changed), StoreKey::for_place(&place()));
    }
    assert_ne!(
        StoreKey::for_workspace_id(&place().id).account,
        StoreKey::for_place(&place()).account
    );
}

#[test]
fn a_changed_id_or_mode_carries_the_state_over_without_bindings() {
    let mut store = MemoryStore::new();
    save_local_state(&mut store, &alice(), StoredVersion::Absent).expect("saved");
    for changed in [
        WorkspacePlace {
            mode: WorkspaceMode::Folder,
            ..place()
        },
        WorkspacePlace {
            id: id("5e0c1d2a-7b3f-4c1e-9a55-0d2e4f6a8b02"),
            ..place()
        },
    ] {
        let Loaded::CarriedOver {
            state,
            from,
            version,
        } = load_local_state(&store, &changed)
        else {
            panic!("carried over");
        };
        assert_eq!(from, place());
        assert_eq!(state.workspace, changed);
        assert!(state.bindings.is_empty());
        let before = alice();
        assert_eq!(state.emergency, before.emergency);
        assert_eq!(state.stopped, before.stopped);
        assert_eq!(state.login_slots, before.login_slots);
        assert_eq!(state.choices, before.choices);
        assert_eq!(state.last_access, before.last_access);
        assert_ne!(version, StoredVersion::Absent);
    }
}

#[test]
fn a_moved_location_finds_the_state_of_its_workspace_id() {
    let mut store = MemoryStore::new();
    save_local_state(&mut store, &alice(), StoredVersion::Absent).expect("saved");
    let moved = WorkspacePlace {
        location: "/synthetic/workspaces/moved".to_owned(),
        ..place()
    };
    let Loaded::CarriedOver {
        state,
        from,
        version,
    } = load_local_state(&store, &moved)
    else {
        panic!("carried over");
    };
    assert_eq!(from, place());
    assert_eq!(version, StoredVersion::Absent);
    assert_eq!(state.workspace, moved);
    assert_eq!(state.emergency, alice().emergency);
    // Another workspace id at a new location starts empty.
    let other = WorkspacePlace {
        id: id("5e0c1d2a-7b3f-4c1e-9a55-0d2e4f6a8b02"),
        ..moved
    };
    assert!(matches!(
        load_local_state(&store, &other),
        Loaded::Ready {
            version: StoredVersion::Absent,
            ..
        }
    ));
}

#[test]
fn a_save_never_overwrites_a_change() {
    let mut store = MemoryStore::new();
    let key = StoreKey::for_place(&place());
    let Loaded::Ready { mut state, version } = load_local_state(&store, &place()) else {
        panic!("a new place is ready");
    };
    assert_eq!(version, StoredVersion::Absent);
    state.stop(entry("11111111-1111-4111-8111-111111111111", "ssh"));
    let first = save_local_state(&mut store, &state, version).expect("saved");

    // Another writer changes the item.
    let other = alice().encode();
    store.put(&key, other.clone());
    state.clear_stop(&entry("11111111-1111-4111-8111-111111111111", "ssh"));
    assert_eq!(
        save_local_state(&mut store, &state, first),
        Err(LocalStateError::Changed)
    );
    assert_eq!(store.load(&key).expect("load"), Some(other));

    // Loading again gives the new version, which can be saved.
    let Loaded::Ready { state, version } = load_local_state(&store, &place()) else {
        panic!("readable");
    };
    assert_eq!(*state, alice());
    save_local_state(&mut store, &state, version).expect("saved");
}

#[test]
fn the_reachability_switch_is_local_per_workspace_and_stored_only_when_off() {
    let mut store = MemoryStore::new();
    let mut state = LocalState::new(place());
    assert!(state.reachability_on(), "on by default");
    assert!(
        !String::from_utf8(state.encode())
            .expect("text")
            .contains("reachability")
    );
    assert!(!state.set_reachability_on(true), "no change");
    assert!(state.set_reachability_on(false));
    assert!(!state.set_reachability_on(false));
    save_local_state(&mut store, &state, StoredVersion::Absent).expect("saved");
    let Loaded::Ready { state, .. } = load_local_state(&store, &place()) else {
        panic!("readable");
    };
    assert!(!state.reachability_on(), "off survives a restart");
    assert!(
        String::from_utf8(state.encode())
            .expect("text")
            .contains("\"reachability_off\":true")
    );
    // Another workspace's state is separate.
    let other = LocalState::new(place());
    assert!(other.reachability_on());
}

#[test]
fn the_last_access_entry_opened_survives_a_restart() {
    let mut store = MemoryStore::new();
    let resource = id("11111111-1111-4111-8111-111111111111");
    let mut state = LocalState::new(place());
    assert_eq!(state.last_access(&resource), None);
    assert!(state.set_last_access(resource.clone(), "ssh"));
    assert!(
        !state.set_last_access(resource.clone(), "ssh"),
        "the same entry again changes nothing"
    );
    assert!(state.set_last_access(resource.clone(), "panel"));
    assert!(
        !state.set_last_access(resource.clone(), "Panel/2"),
        "not an id"
    );
    save_local_state(&mut store, &state, StoredVersion::Absent).expect("saved");
    let Loaded::Ready { state, .. } = load_local_state(&store, &place()) else {
        panic!("readable");
    };
    assert_eq!(state.last_access(&resource), Some("panel"));
    assert_eq!(
        state.last_access(&id("11111111-1111-4111-8111-111111111112")),
        None
    );
}

#[test]
fn stops_survive_a_restart_until_a_person_clears_them() {
    let mut store = MemoryStore::new();
    let stopped = entry("11111111-1111-4111-8111-111111111116", "ssh");
    let mut state = LocalState::new(place());
    state.stop(stopped.clone());
    save_local_state(&mut store, &state, StoredVersion::Absent).expect("saved");
    let Loaded::Ready { mut state, version } = load_local_state(&store, &place()) else {
        panic!("readable");
    };
    assert!(state.is_stopped(&stopped));
    state.clear_stop(&stopped);
    save_local_state(&mut store, &state, version).expect("saved");
    let Loaded::Ready { state, .. } = load_local_state(&store, &place()) else {
        panic!("readable");
    };
    assert!(!state.is_stopped(&stopped));
}

#[test]
fn an_emergency_account_keeps_slot_and_item() {
    let state = decode(&fixture()).expect("fixture");
    let account = state.emergency.accounts.iter().next().expect("account");
    assert_eq!(account.slot.as_deref(), Some("admin"));
    assert!(matches!(account.credential, Some(Credential::Vault { .. })));
}

/// A keychain that is locked.
struct Locked;

impl LocalStateStore for Locked {
    fn load(&self, _: &StoreKey) -> Result<Option<Vec<u8>>, StoreError> {
        Err(StoreError("the keychain is locked".to_owned()))
    }
    fn save(&mut self, _: &StoreKey, _: &[u8]) -> Result<(), StoreError> {
        Err(StoreError("the keychain is locked".to_owned()))
    }
}

#[test]
fn a_locked_keychain_is_unreadable_never_empty() {
    assert_eq!(
        load_local_state(&Locked, &place()),
        Loaded::Unreadable(LocalStateError::Store(StoreError(
            "the keychain is locked".to_owned()
        )))
    );
    assert!(matches!(
        save_local_state(&mut Locked, &alice(), StoredVersion::Absent),
        Err(LocalStateError::Store(_))
    ));
}

#[test]
fn slots_name_their_methods() {
    let state = alice();
    let slot = &state.login_slots["admin"];
    assert!(matches!(
        slot.method(LoginMethod::Password),
        Some(MethodMapping::Password { .. })
    ));
    assert_eq!(
        slot.method(LoginMethod::Key).map(MethodMapping::method),
        Some(LoginMethod::Key)
    );
    let mut no_kerberos = slot.clone();
    no_kerberos
        .methods
        .retain(|m| m.method() != LoginMethod::Kerberos);
    assert_eq!(no_kerberos.method(LoginMethod::Kerberos), None);
}

#[test]
fn git_settings_are_checked_and_carried_without_keys() {
    let mut state = alice();
    let remote = "git@git.example.com:team/infra.git";
    assert_eq!(
        state.git.key_file(remote),
        Some("/synthetic/keys/alice.pub")
    );
    assert!(state.git.pushed_before(remote));
    assert!(!state.git.pushed_before("git@git.example.com:other.git"));
    // Refused values change nothing.
    let before = state.git.clone();
    for author in [
        GitAuthor {
            name: String::new(),
            email: "a@example.com".to_owned(),
        },
        GitAuthor {
            name: "A".to_owned(),
            email: "no-at".to_owned(),
        },
        GitAuthor {
            name: "A <x>".to_owned(),
            email: "a@example.com".to_owned(),
        },
        GitAuthor {
            name: "A\n".to_owned(),
            email: "a@example.com".to_owned(),
        },
    ] {
        assert!(state.git.set_author(author).is_err());
    }
    for key in [
        "relative.pub",
        "/synthetic/keys/id_ed25519",
        "/x/\"q.pub",
        "",
    ] {
        assert!(state.git.bind_key(remote, key).is_err(), "{key}");
    }
    assert!(
        state
            .git
            .set_audience(remote, Some(&"x".repeat(3000)))
            .is_err()
    );
    assert_eq!(state.git, before);
    // A carried state keeps the author, descriptions and pushes, and drops
    // every key binding, so each is confirmed again.
    let other = WorkspacePlace {
        location: "/synthetic/workspaces/copy".to_owned(),
        ..place()
    };
    let carried = state.clone().carried_to(&other);
    assert_eq!(carried.git.author, state.git.author);
    assert_eq!(carried.git.key_file(remote), None);
    assert_eq!(
        carried.git.audience(remote),
        Some("The infrastructure team")
    );
    assert!(carried.git.pushed_before(remote));
    // A stored key path that the setter would refuse is damaged.
    let bad = changed(|v| {
        v["git"]["remotes"][remote]["key_file"] = json!("/synthetic/keys/private");
    });
    assert_eq!(decode(&bad), Err(LocalStateError::Damaged));
    let unknown = changed(|v| {
        v["git"]["remotes"][remote]["token"] = json!("x");
    });
    assert_eq!(decode(&unknown), Err(LocalStateError::Damaged));
    state.git.unbind_key(remote);
    state.git.set_audience(remote, None).expect("clear");
    assert!(state.git.pushed_before(remote));
}
