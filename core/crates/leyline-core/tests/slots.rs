//! Personal login slots that a person sets up on this computer (ADR 0004):
//! checks, the choice of logins with a slot written through the core, a
//! resource's own login, and what a change drops, on the `logins` fixture.

mod support;

use leyline_core::model::LoginMethod;
use leyline_core::{
    AccessKey, AttemptResult, ConnectionId, LocalLogin, LocalState, LoginOrigin, MemoryStore, Next,
    PickerReason, Purpose, SlotChange, SlotLogin, SlotProblem, StoreKey, Target, TargetIdentity,
    load_local_state, named_login_slots, open_for_logins, save_local_state,
};
use leyline_sealed::{Outcome, TargetId};
use support::{
    ALICE_PW, FakeAgent, SLOT_KEY, SLOT_OLD_KEY, Sink, World, connect, id, kdbx, key, password,
    place, target_of,
};

fn ready(next: &Next) -> &leyline_core::ReadyAttempt {
    match next {
        Next::Ready(attempt) => attempt,
        other => panic!("expected a ready attempt, got {other:?}"),
    }
}

#[track_caller]
fn assert_picker(next: &Next, expected: &PickerReason) {
    match next {
        Next::Picker { reason, .. } => assert_eq!(reason, expected),
        other => panic!("expected the picker ({expected:?}), got {other:?}"),
    }
}

/// A person with no slots, no defaults and her keys in the agent.
fn nobody() -> World {
    World::with(
        support::workspace(),
        &LocalState::new(place()),
        FakeAgent::alice(),
    )
}

fn login(user: &str, methods: Vec<leyline_core::MethodMapping>) -> SlotLogin {
    SlotLogin {
        user: user.to_owned(),
        methods,
        preferred: None,
    }
}

fn entry(w: &World, name: &str) -> AccessKey {
    AccessKey {
        resource: w.workspace.find_resource(name).expect("resource"),
        access: "ssh".to_owned(),
    }
}

#[test]
fn a_slot_never_comes_from_shared_data() {
    let w = nobody();
    // The workspace names `admin` in many places; opening it maps nothing.
    assert!(w.local.login_slots.is_empty());
    assert_picker(
        &w.next("srv-personal", "ssh", connect()),
        &PickerReason::SlotNotMapped("admin".to_owned()),
    );
    // Only names, and where: never what the slot maps to.
    let named = named_login_slots(&w.workspace);
    assert_eq!(named.keys().collect::<Vec<_>>(), ["admin"]);
    let admin = &named["admin"];
    assert!(
        admin
            .resources
            .contains(&w.workspace.find_resource("srv-space").expect("r"))
    );
    assert_eq!(
        admin.methods.iter().copied().collect::<Vec<_>>(),
        [
            LoginMethod::Password,
            LoginMethod::Key,
            LoginMethod::Kerberos
        ]
    );
    assert!(!admin.emergency);
    // `personal-key` is a shared login's key slot, not a personal login.
    assert!(!named.contains_key("personal-key"));
}

#[test]
fn a_slot_set_up_here_logs_in_after_one_click() {
    let mut w = nobody();
    let change = w
        .local
        .set_login_slot("admin", login("alice", vec![key(SLOT_KEY)]))
        .expect("valid");
    assert!(change.changed);
    let first = w.next("srv-personal", "ssh", connect());
    assert!(matches!(first, Next::Confirm { .. }), "{first:?}");
    let next = w.next_confirmed("srv-personal", "ssh", connect());
    let attempt = ready(&next);
    assert_eq!(attempt.login().user, "alice");
    assert_eq!(attempt.login().mapping, Some(key(SLOT_KEY)));
    assert_eq!(attempt.login().slot.as_deref(), Some("admin"));
    w.attempt(next, AttemptResult::Accepted);
    assert_eq!(w.vault.reads, 0);
}

#[test]
fn a_shared_method_the_slot_lacks_opens_the_picker_and_sends_nothing() {
    let w = {
        let mut w = nobody();
        w.local
            .set_login_slot(
                "admin",
                login("alice", vec![password(kdbx("own", ALICE_PW))]),
            )
            .expect("valid");
        w
    };
    // `srv-personal` names the key; the slot has only a password.
    assert_picker(
        &w.next("srv-personal", "ssh", connect()),
        &PickerReason::MethodNotInSlot(LoginMethod::Key),
    );
    assert_eq!(w.vault.reads, 0);
}

#[test]
fn the_preferred_method_is_used_when_shared_data_names_none() {
    let mut w = nobody();
    let both = || vec![key(SLOT_KEY), password(kdbx("own", ALICE_PW))];
    // `srv-space` inherits `{account: personal, slot: admin}`, no method.
    let mut slot = login("alice", both());
    slot.preferred = Some(LoginMethod::Password);
    w.local
        .set_login_slot("admin", slot.clone())
        .expect("valid");
    let next = w.next_confirmed("srv-space", "ssh", connect());
    assert_eq!(ready(&next).login().method, LoginMethod::Password);
    slot.preferred = Some(LoginMethod::Key);
    w.local.set_login_slot("admin", slot).expect("valid");
    let next = w.next_confirmed("srv-space", "ssh", connect());
    assert_eq!(ready(&next).login().method, LoginMethod::Key);
    // Shared data's method wins over the preference.
    let next = w.next_confirmed("srv-pw", "ssh", connect());
    assert_eq!(ready(&next).login().method, LoginMethod::Password);
}

#[test]
fn invalid_slots_change_nothing() {
    let mut w = nobody();
    let cases: Vec<(&str, SlotLogin, SlotProblem)> = vec![
        (
            "Admin",
            login("alice", vec![key(SLOT_KEY)]),
            SlotProblem::BadName,
        ),
        (
            "admin",
            login("", vec![key(SLOT_KEY)]),
            SlotProblem::BadUser,
        ),
        (
            "admin",
            login("-oProxy", vec![key(SLOT_KEY)]),
            SlotProblem::BadUser,
        ),
        (
            "admin",
            login("al ice", vec![key(SLOT_KEY)]),
            SlotProblem::BadUser,
        ),
        ("admin", login("alice", vec![]), SlotProblem::NoMethod),
        (
            "admin",
            login("alice", vec![key(SLOT_KEY), key(SLOT_OLD_KEY)]),
            SlotProblem::TwoOfOneMethod(LoginMethod::Key),
        ),
        (
            "admin",
            SlotLogin {
                preferred: Some(LoginMethod::Password),
                ..login("alice", vec![key(SLOT_KEY)])
            },
            SlotProblem::PreferredMissing(LoginMethod::Password),
        ),
        (
            "admin",
            login("alice", vec![key("SHA256:short")]),
            SlotProblem::BadFingerprint,
        ),
        (
            "admin",
            login("alice", vec![password(kdbx("Own DB", ALICE_PW))]),
            SlotProblem::BadVaultAlias,
        ),
    ];
    let before = w.local.clone();
    for (name, slot, problem) in cases {
        assert_eq!(
            w.local.set_login_slot(name, slot.clone()),
            Err(problem),
            "{name} {slot:?}"
        );
        assert_eq!(w.local, before);
    }
    let resource = w.workspace.find_resource("srv-space").expect("r");
    assert_eq!(
        w.local
            .set_separate_login("admin", &resource, login("alice", vec![key(SLOT_KEY)])),
        Err(SlotProblem::NotSetUp),
        "a separate login needs the slot set up"
    );
    assert_eq!(w.local, before);
}

#[test]
fn a_changed_slot_asks_again_and_drops_what_it_no_longer_gives() {
    let mut w = nobody();
    w.local
        .set_login_slot("admin", login("alice", vec![key(SLOT_KEY)]))
        .expect("valid");
    let next = w.next_confirmed("srv-personal", "ssh", connect());
    w.attempt(next, AttemptResult::Accepted);
    assert_eq!(w.local.bindings.len(), 1);
    // The same login again changes nothing.
    assert_eq!(
        w.local
            .set_login_slot("admin", login("alice", vec![key(SLOT_KEY)])),
        Ok(SlotChange::default())
    );
    // A preference that keeps every credential keeps the binding.
    let mut same = login("alice", vec![key(SLOT_KEY)]);
    same.preferred = Some(LoginMethod::Key);
    let change = w.local.set_login_slot("admin", same).expect("valid");
    assert_eq!((change.changed, change.dropped_bindings), (true, 0));
    assert!(matches!(
        w.next("srv-personal", "ssh", connect()),
        Next::Ready(_)
    ));
    // Another key: the binding goes, and the next use asks a person.
    let change = w
        .local
        .set_login_slot("admin", login("alice", vec![key(SLOT_OLD_KEY)]))
        .expect("valid");
    assert_eq!(change.dropped_bindings, 1);
    let next = w.next("srv-personal", "ssh", connect());
    let Next::Confirm { login: l, .. } = &next else {
        panic!("expected a confirmation, got {next:?}");
    };
    assert_eq!(l.mapping, Some(key(SLOT_OLD_KEY)));
    // Another user name with the same key asks again too.
    let next = w.next_confirmed("srv-personal", "ssh", connect());
    w.attempt(next, AttemptResult::Accepted);
    let change = w
        .local
        .set_login_slot("admin", login("alice2", vec![key(SLOT_OLD_KEY)]))
        .expect("valid");
    assert_eq!(change.dropped_bindings, 1);
}

#[test]
fn remembered_choices_and_defaults_from_a_slot_go_with_what_it_gave() {
    let mut w = nobody();
    w.local
        .set_login_slot("admin", login("alice", vec![key(SLOT_KEY)]))
        .expect("valid");
    let from_slot = LocalLogin {
        user: "alice".to_owned(),
        mapping: key(SLOT_KEY),
        slot: Some("admin".to_owned()),
    };
    let not_from_slot = LocalLogin {
        slot: None,
        ..from_slot.clone()
    };
    let personal = entry(&w, "srv-personal");
    let inherit = entry(&w, "srv-inherit");
    w.local.remember(personal.clone(), from_slot.clone());
    w.local.remember(inherit.clone(), not_from_slot);
    w.local
        .resource_defaults
        .insert(personal.resource.clone(), from_slot.clone());
    w.local
        .space_defaults
        .insert(id(support::SPACE_BARE), from_slot);
    w.local.stop(personal.clone());
    let change = w
        .local
        .set_login_slot("admin", login("alice", vec![key(SLOT_OLD_KEY)]))
        .expect("valid");
    assert_eq!(change.dropped_logins, 3);
    assert!(!w.local.choices.contains_key(&personal));
    assert!(w.local.choices.contains_key(&inherit), "not from the slot");
    assert!(w.local.resource_defaults.is_empty());
    assert!(w.local.space_defaults.is_empty());
    assert!(w.local.is_stopped(&personal), "stops stay");
}

#[test]
fn removing_a_slot_drops_its_bindings_and_opens_the_picker() {
    let mut w = nobody();
    w.local
        .set_login_slot("admin", login("alice", vec![key(SLOT_KEY)]))
        .expect("valid");
    let next = w.next_confirmed("srv-personal", "ssh", connect());
    w.attempt(next, AttemptResult::Accepted);
    let change = w.local.remove_login_slot("admin");
    assert_eq!((change.changed, change.dropped_bindings), (true, 1));
    assert!(w.local.bindings.is_empty());
    assert_picker(
        &w.next("srv-personal", "ssh", connect()),
        &PickerReason::SlotNotMapped("admin".to_owned()),
    );
    assert_eq!(w.local.remove_login_slot("admin"), SlotChange::default());
}

#[test]
fn a_resource_can_have_its_own_login_for_a_slot() {
    let mut w = nobody();
    let mut slot = login(
        "alice",
        vec![key(SLOT_KEY), password(kdbx("own", ALICE_PW))],
    );
    slot.preferred = Some(LoginMethod::Key);
    w.local.set_login_slot("admin", slot).expect("valid");
    let space = w.workspace.find_resource("srv-space").expect("r");
    let personal = w.workspace.find_resource("srv-personal").expect("r");
    w.local
        .set_separate_login(
            "admin",
            &space,
            login("alice-adm", vec![password(kdbx("own", ALICE_PW))]),
        )
        .expect("valid");
    // `srv-space` uses its own login, as a whole.
    let next = w.next_confirmed("srv-space", "ssh", connect());
    let l = ready(&next).login();
    assert_eq!(
        (l.user.as_str(), l.method),
        ("alice-adm", LoginMethod::Password)
    );
    assert_eq!(
        l.origin,
        LoginOrigin::Suggestion(leyline_core::Level::Space)
    );
    // Other resources still use the slot.
    let next = w.next_confirmed("srv-pw", "ssh", connect());
    assert_eq!(ready(&next).login().user, "alice");
    // Never combined: a separate login without a key does not borrow the slot's.
    w.local
        .set_separate_login(
            "admin",
            &personal,
            login("alice-adm", vec![password(kdbx("own", ALICE_PW))]),
        )
        .expect("valid");
    assert_picker(
        &w.next("srv-personal", "ssh", connect()),
        &PickerReason::MethodNotInSlot(LoginMethod::Key),
    );
    // Removing the separate login drops its binding; the slot is used again.
    let change = w.local.remove_separate_login("admin", &space);
    assert_eq!((change.changed, change.dropped_bindings), (true, 1));
    let next = w.next_confirmed("srv-space", "ssh", connect());
    assert_eq!(ready(&next).login().user, "alice");
    // Removing it twice changes nothing.
    assert_eq!(
        w.local.remove_separate_login("admin", &space),
        SlotChange::default()
    );
}

#[test]
fn a_slot_and_its_separate_logins_are_saved_and_read_again() {
    let w = nobody();
    let mut store = MemoryStore::new();
    let mut local = LocalState::new(place());
    let space = w.workspace.find_resource("srv-space").expect("r");
    local
        .set_login_slot("admin", login("alice", vec![key(SLOT_KEY)]))
        .expect("valid");
    local
        .set_separate_login(
            "admin",
            &space,
            login("alice-adm", vec![password(kdbx("own", ALICE_PW))]),
        )
        .expect("valid");
    save_local_state(&mut store, &local, leyline_core::StoredVersion::Absent).expect("save");
    let opened = open_for_logins(&mut store, &w.workspace, &place(), 2).expect("open");
    assert_eq!(opened.local.login_slots, local.login_slots);
    // The stored form has no place for a value.
    let leyline_core::Loaded::Ready { state, .. } = load_local_state(&store, &place()) else {
        panic!("ready");
    };
    let mut bytes = state.encode();
    let text = String::from_utf8(bytes.clone()).expect("utf-8");
    let with_value = text.replace(
        "\"user\":\"alice-adm\"",
        "\"user\":\"alice-adm\",\"password\":\"x\"",
    );
    assert_ne!(with_value, text);
    bytes.clone_from(&with_value.into_bytes());
    store.put(&StoreKey::for_place(&place()), bytes);
    assert!(matches!(
        load_local_state(&store, &place()),
        leyline_core::Loaded::Unreadable(leyline_core::LocalStateError::Damaged)
    ));
}

/// Another synthetic entry of the person's own KDBX database.
const ALICE_OTHER_PW: &str = "44444444-4444-4444-8444-4444444444a2";

/// A person whose `admin` slot maps to a password in their own database.
fn with_password_slot() -> World {
    let mut w = nobody();
    w.vault.put(kdbx("own", ALICE_OTHER_PW), Some("alice"));
    w.local
        .set_login_slot(
            "admin",
            login("alice", vec![password(kdbx("own", ALICE_PW))]),
        )
        .expect("valid");
    w
}

#[test]
fn a_slots_password_is_read_only_after_its_first_use_is_confirmed() {
    let mut w = with_password_slot();
    // `srv-pw` names `{account: personal, slot: admin, method: password}`.
    let first = w.next("srv-pw", "ssh", connect());
    let Next::Confirm { login: l, .. } = &first else {
        panic!("expected a confirmation, got {first:?}");
    };
    assert_eq!(l.user, "alice");
    assert_eq!(l.slot.as_deref(), Some("admin"));
    assert_eq!(w.vault.reads, 0, "nothing is read before a person confirms");
    let next = w.next_confirmed("srv-pw", "ssh", connect());
    let got = w.attempt(next, AttemptResult::Accepted);
    assert_eq!(got, [w.vault.value(&kdbx("own", ALICE_PW))]);
    assert_eq!(w.vault.reads, 1);
    // Bound now: the next use runs without asking.
    assert!(matches!(w.next("srv-pw", "ssh", connect()), Next::Ready(_)));
}

#[test]
fn a_slots_password_goes_only_to_the_target_it_was_approved_for() {
    let mut w = with_password_slot();
    let next = w.next_confirmed("srv-pw", "ssh", connect());
    w.attempt(next, AttemptResult::Accepted);
    assert_eq!(w.vault.reads, 1);
    // The same access entry at another address or port, or with another
    // host key, is another target: a person is asked, and nothing is read.
    let resource = w.resource("srv-pw");
    let usual = target_of(&resource);
    let others = [
        Target {
            address: "192.0.2.99".to_owned(),
            ..usual.clone()
        },
        Target {
            port: 2222,
            ..usual.clone()
        },
        Target {
            identity: TargetIdentity::SshHostKey {
                fingerprint: "SHA256:host-elsewhere".to_owned(),
            },
            ..usual.clone()
        },
    ];
    for other in &others {
        let next = w.next_to(
            &resource,
            "ssh",
            other,
            connect(),
            Purpose::Login,
            ConnectionId(1),
        );
        assert!(matches!(next, Next::Confirm { .. }), "{other:?}: {next:?}");
    }
    // Another resource that names the same slot asks too.
    assert!(matches!(
        w.next("srv-space", "ssh", connect()),
        Next::Confirm { .. }
    ));
    assert_eq!(w.vault.reads, 1);
    // A value read for `srv-pw` never reaches a sink for another target.
    let Next::Ready(attempt) = w.next("srv-pw", "ssh", connect()) else {
        panic!("bound to srv-pw");
    };
    let (permit, ticket) = w.chooser.issue(attempt);
    let delivery = w
        .chooser
        .read(&mut w.vault, &w.local, permit, &ticket, w.generation)
        .expect("read");
    let mut elsewhere = Sink::new(TargetId::from_digest([0x55; 32]));
    let receipt = delivery.deliver(&mut elsewhere);
    assert_eq!(elsewhere.got, Vec::<Vec<u8>>::new());
    assert!(
        matches!(receipt.outcome(), Outcome::WrongTarget { .. }),
        "{:?}",
        receipt.outcome()
    );
}

#[test]
fn a_slot_mapped_to_another_vault_entry_asks_again_before_reading() {
    let mut w = with_password_slot();
    let next = w.next_confirmed("srv-pw", "ssh", connect());
    w.attempt(next, AttemptResult::Accepted);
    let change = w
        .local
        .set_login_slot(
            "admin",
            login("alice", vec![password(kdbx("own", ALICE_OTHER_PW))]),
        )
        .expect("valid");
    assert_eq!(change.dropped_bindings, 1);
    let next = w.next("srv-pw", "ssh", connect());
    let Next::Confirm { login: l, .. } = &next else {
        panic!("expected a confirmation, got {next:?}");
    };
    assert_eq!(l.mapping, Some(password(kdbx("own", ALICE_OTHER_PW))));
    assert_eq!(
        w.vault.reads, 1,
        "the new entry is not read before a person confirms"
    );
    // Once confirmed, the new entry's value goes, and only to this target.
    let next = w.next_confirmed("srv-pw", "ssh", connect());
    let got = w.attempt(next, AttemptResult::Accepted);
    assert_eq!(got, [w.vault.value(&kdbx("own", ALICE_OTHER_PW))]);
}

/// `srv-desk` names `{account: personal, slot: admin}` on an RDP and a
/// web entry, at a server whose TLS key was confirmed.
fn desk(w: &World, access: &str) -> Next {
    let resource = w.resource("srv-desk");
    let target = Target {
        address: "192.0.2.24".to_owned(),
        port: if access == "desktop" { 3389 } else { 443 },
        route: None,
        peer: None,
        identity: TargetIdentity::TlsSpki {
            hash: "sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=".to_owned(),
        },
    };
    w.next_to(
        &resource,
        access,
        &target,
        connect(),
        Purpose::Login,
        ConnectionId(1),
    )
}

#[test]
fn on_rdp_and_web_a_slot_gives_its_password_whatever_it_prefers() {
    let mut w = nobody();
    let mut slot = login(
        "alice",
        vec![key(SLOT_KEY), password(kdbx("own", ALICE_PW))],
    );
    // For SSH this slot logs in with its key.
    slot.preferred = Some(LoginMethod::Key);
    w.local.set_login_slot("admin", slot).expect("valid");
    for access in ["desktop", "panel"] {
        let next = desk(&w, access);
        let Next::Confirm { login: l, .. } = &next else {
            panic!("{access}: expected a confirmation, got {next:?}");
        };
        assert_eq!(l.method, LoginMethod::Password, "{access}");
        assert_eq!(l.mapping, Some(password(kdbx("own", ALICE_PW))));
        assert_eq!(l.slot.as_deref(), Some("admin"));
    }
    assert_eq!(w.vault.reads, 0, "nothing is read before a person confirms");
}

#[test]
fn on_rdp_and_web_a_slot_without_a_password_opens_the_picker() {
    let mut w = nobody();
    w.local
        .set_login_slot("admin", login("alice", vec![key(SLOT_KEY)]))
        .expect("valid");
    for access in ["desktop", "panel"] {
        assert_picker(
            &desk(&w, access),
            &PickerReason::MethodNotInSlot(LoginMethod::Password),
        );
    }
    assert_eq!(w.vault.reads, 0);
}

/// The usual target of an `srv-desk` entry, as `desk` uses it.
fn desk_target(access: &str) -> Target {
    Target {
        address: "192.0.2.24".to_owned(),
        port: if access == "desktop" { 3389 } else { 443 },
        route: None,
        peer: None,
        identity: TargetIdentity::TlsSpki {
            hash: "sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=".to_owned(),
        },
    }
}

fn desk_to(w: &World, access: &str, target: &Target) -> Next {
    w.next_to(
        &w.resource("srv-desk"),
        access,
        target,
        connect(),
        Purpose::Login,
        ConnectionId(1),
    )
}

/// `admin` maps to a password in the person's own database, and its first
/// use on `access` is confirmed.
fn desk_bound(access: &str) -> World {
    let mut w = with_password_slot();
    let Next::Confirm { binding, .. } = desk(&w, access) else {
        panic!("{access}: expected a confirmation");
    };
    w.local.confirm_binding(binding).expect("same workspace");
    assert!(matches!(desk(&w, access), Next::Ready(_)), "{access}");
    w
}

#[test]
fn on_rdp_and_web_another_tls_key_or_origin_asks_again() {
    for access in ["desktop", "panel"] {
        let w = desk_bound(access);
        let usual = desk_target(access);
        let others = [
            // Another server's key at the same address: a wrong SPKI.
            Target {
                identity: TargetIdentity::TlsSpki {
                    hash: "sha256/BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=".to_owned(),
                },
                ..usual.clone()
            },
            // Another host or port: for the web entry, another origin.
            Target {
                address: "192.0.2.99".to_owned(),
                ..usual.clone()
            },
            Target {
                port: usual.port + 1,
                ..usual.clone()
            },
        ];
        for other in &others {
            let next = desk_to(&w, access, other);
            assert!(
                matches!(next, Next::Confirm { .. }),
                "{access} {other:?}: {next:?}"
            );
        }
        // Without a confirmed TLS key nothing is asked at all.
        let unverified = Target {
            identity: TargetIdentity::NotVerifiable,
            ..usual.clone()
        };
        assert!(
            matches!(desk_to(&w, access, &unverified), Next::Refused(_)),
            "{access}"
        );
        assert_eq!(w.vault.reads, 0, "{access}: nothing is read");
    }
}

#[test]
fn on_rdp_and_web_a_slot_mapped_to_another_entry_asks_again() {
    for access in ["desktop", "panel"] {
        let mut w = desk_bound(access);
        let change = w
            .local
            .set_login_slot(
                "admin",
                login("alice", vec![password(kdbx("own", ALICE_OTHER_PW))]),
            )
            .expect("valid");
        assert_eq!(change.dropped_bindings, 1, "{access}");
        let next = desk(&w, access);
        let Next::Confirm { login: l, .. } = &next else {
            panic!("{access}: expected a confirmation, got {next:?}");
        };
        assert_eq!(l.mapping, Some(password(kdbx("own", ALICE_OTHER_PW))));
        assert_eq!(w.vault.reads, 0, "{access}: nothing is read");
    }
}
