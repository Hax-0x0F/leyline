//! Emergency access in the choice of logins: prototype 5's rows E1, E2, E4
//! and E5 (E3 and E6 need an approved plan, which only the core's own tests
//! can make, so they are in `src/logins/tests.rs`).

mod support;

use leyline_core::{
    AttemptResult, Caller, LoginOrigin, Next, PersonAction, Picked, PickerReason, RefusedReason,
    UsableLogin,
};
use support::{OPS, ROOT, World, connect, kdbx, password, vw};

fn root() -> UsableLogin {
    UsableLogin::picked("root", password(vw(ROOT)), LoginOrigin::Picker)
}

fn pick(remember: bool, emergency_confirmed: bool) -> Caller {
    Caller::Person(PersonAction::Pick(Box::new(Picked {
        login: root(),
        remember,
        emergency_confirmed,
    })))
}

#[track_caller]
fn assert_never_automatic(next: &Next) {
    assert!(
        matches!(next, Next::Refused(RefusedReason::EmergencyNeverAutomatic)),
        "{next:?}"
    );
}

#[test]
fn auto_never_uses_emergency_access() {
    // E1
    let w = World::alice();
    assert_never_automatic(&w.next("srv-emerg", "break-glass", connect()));
    assert_never_automatic(&w.next(
        "srv-emerg",
        "break-glass",
        Caller::Person(PersonAction::TryAgain),
    ));
    assert_eq!(w.vault.reads, 0);
}

#[test]
fn other_callers_never_use_emergency_access() {
    // E2, also after a person confirmed the binding once.
    let mut w = World::alice();
    let next = w.next_confirmed("srv-emerg", "break-glass", pick(false, true));
    w.attempt(next, AttemptResult::Accepted);
    let reads = w.vault.reads;
    for caller in [
        Caller::Reconnect,
        Caller::BackgroundRead,
        Caller::Connector,
        Caller::Delegation,
        Caller::ReadGrant,
    ] {
        assert_never_automatic(&w.next("srv-emerg", "break-glass", caller));
    }
    assert_eq!(w.vault.reads, reads);
}

#[test]
fn picker_shows_the_emergency_screen() {
    // E4
    let w = World::alice();
    let next = w.next("srv-emerg", "break-glass", pick(true, false));
    let Next::ConfirmEmergency {
        login,
        screen,
        binding,
    } = next
    else {
        panic!("expected the emergency screen, got {next:?}");
    };
    assert_eq!(login.user, "root");
    assert_eq!(screen.target, "192.0.2.21");
    assert_eq!(screen.account.text, "root");
    assert_eq!(screen.access, "break-glass");
    let binding = binding.expect("the first use shows its binding");
    assert!(binding.emergency, "the binding carries the emergency mark");
    assert_eq!(binding.account, "root");
    assert_eq!(w.vault.reads, 0);
}

#[test]
fn the_first_use_confirms_emergency_access_and_its_binding_in_one_step() {
    // Issue #5: the emergency screen, the binding, then the emergency
    // screen again. Now one screen carries both; the shell confirms the
    // binding with that click and calls again with the confirmation.
    let mut w = World::alice();
    let Next::ConfirmEmergency {
        binding: Some(binding),
        ..
    } = w.next("srv-emerg", "break-glass", pick(false, false))
    else {
        panic!("expected the emergency screen with its binding");
    };
    w.local.confirm_binding(binding).expect("same workspace");
    let next = w.next("srv-emerg", "break-glass", pick(false, true));
    let Next::Ready(attempt) = &next else {
        panic!("expected a ready attempt, got {next:?}");
    };
    assert!(attempt.emergency());
    let (_, used) = w.attempt_logged(next, AttemptResult::Accepted);
    assert!(used.is_some(), "the use is recorded once");
    // The next connection asks again, without the binding, which is saved;
    // the binding check itself stays.
    let next = w.next("srv-emerg", "break-glass", pick(false, false));
    assert!(
        matches!(next, Next::ConfirmEmergency { binding: None, .. }),
        "{next:?}"
    );
}

#[test]
fn a_locked_vault_is_unlocked_before_the_emergency_screen() {
    // The screen is the last step before the attempt, so an unlock that
    // makes the shell call again never asks for it a second time.
    let mut w = World::alice();
    w.vault.locked.insert("vaultwarden".to_owned());
    let next = w.next("srv-emerg", "break-glass", pick(false, false));
    assert!(matches!(next, Next::Unlock { .. }), "{next:?}");
    assert_eq!(w.vault.reads, 0);
    w.vault.locked.clear();
    let next = w.next("srv-emerg", "break-glass", pick(false, false));
    assert!(
        matches!(
            next,
            Next::ConfirmEmergency {
                binding: Some(_),
                ..
            }
        ),
        "{next:?}"
    );
}

#[test]
fn confirmed_use_is_never_remembered_for_auto() {
    // E5
    let mut w = World::alice();
    let next = w.next("srv-emerg", "break-glass", pick(true, true));
    let Next::Confirm { binding, .. } = &next else {
        panic!("expected the binding confirmation, got {next:?}");
    };
    assert!(binding.emergency, "the binding carries the emergency mark");
    let next = w.next_confirmed("srv-emerg", "break-glass", pick(true, true));
    let got = w.attempt(next, AttemptResult::Accepted);
    assert_eq!(got.len(), 1);
    assert!(w.local.choices.is_empty(), "not remembered, although asked");
    assert_never_automatic(&w.next("srv-emerg", "break-glass", connect()));
    // The next connection needs the screen again.
    assert!(matches!(
        w.next("srv-emerg", "break-glass", pick(false, false)),
        Next::ConfirmEmergency { .. }
    ));
}

#[test]
fn a_mark_remembered_locally_keeps_the_limits() {
    // The entry is no longer marked in shared data, but this computer
    // remembers the mark (slice 6 adds the memory across reloads).
    let mut w = World::alice();
    let entry = leyline_core::AccessKey {
        resource: w.workspace.find_resource("srv-emerg").expect("srv-emerg"),
        access: "ssh".to_owned(),
    };
    w.local.emergency.entries.insert(entry);
    assert_never_automatic(&w.next("srv-emerg", "ssh", connect()));
    assert_never_automatic(&w.next("srv-emerg", "ssh", Caller::Reconnect));
}

#[test]
fn a_marked_entry_is_refused_before_its_vault_is_asked() {
    // Rule 3 comes before the login is mapped: a locked vault does not turn
    // emergency access into an offer to unlock.
    let mut w = World::alice();
    w.vault.locked.insert("vaultwarden".to_owned());
    assert_never_automatic(&w.next("srv-emerg", "break-glass", connect()));
    assert_never_automatic(&w.next("srv-emerg", "break-glass", Caller::Reconnect));
}

#[test]
fn log_in_as_opens_the_picker_for_an_emergency_entry() {
    // The person-initiated command: the picker opens, nothing is read, and
    // only the person's choice then goes through the emergency screen.
    let w = World::alice();
    let next = w.next(
        "srv-emerg",
        "break-glass",
        Caller::Person(PersonAction::LogInAs),
    );
    assert!(
        matches!(
            next,
            Next::Picker {
                reason: PickerReason::PersonAsked,
                ..
            }
        ),
        "{next:?}"
    );
    assert_eq!(w.vault.reads, 0);
    assert!(matches!(
        w.next("srv-emerg", "break-glass", pick(false, false)),
        Next::ConfirmEmergency { .. }
    ));
}

#[test]
fn log_in_as_opens_the_picker_for_any_entry() {
    // Also where auto has a login, and after a rejection stopped the entry.
    let mut w = World::alice();
    let log_in_as = || Caller::Person(PersonAction::LogInAs);
    assert!(matches!(
        w.next("srv-pw", "ssh", log_in_as()),
        Next::Picker {
            reason: PickerReason::PersonAsked,
            ..
        }
    ));
    let key = leyline_core::AccessKey {
        resource: w.workspace.find_resource("srv-pw").expect("srv-pw"),
        access: "ssh".to_owned(),
    };
    w.local.stop(key);
    assert!(matches!(
        w.next("srv-pw", "ssh", log_in_as()),
        Next::Picker {
            reason: PickerReason::PersonAsked,
            ..
        }
    ));
    assert_eq!(w.vault.reads, 0);
}

#[test]
fn log_in_as_is_still_refused_for_protocols_without_a_login() {
    let w = World::alice();
    let next = w.next("srv-web", "console", Caller::Person(PersonAction::LogInAs));
    assert!(
        matches!(next, Next::Refused(RefusedReason::PlainTextTypedOnly)),
        "{next:?}"
    );
}

fn emerg_id(w: &World) -> leyline_core::model::Id {
    w.resource("srv-emerg").id
}

fn pw_id(w: &World) -> leyline_core::model::Id {
    w.resource("srv-pw").id
}

#[test]
fn an_emergency_item_picked_on_its_own_resource_takes_the_emergency_path() {
    // srv-emerg's emergency account `root` uses vw(ROOT). Picked for
    // srv-emerg's ordinary entry, it is still emergency access: the
    // screen, a binding with the mark, never remembered.
    let mut w = World::alice();
    assert!(w.local.emergency.names_item(&emerg_id(&w), &vw(ROOT)));
    let next = w.next("srv-emerg", "ssh", pick(true, false));
    let Next::ConfirmEmergency { screen, .. } = &next else {
        panic!("expected the emergency screen, got {next:?}");
    };
    assert_eq!(screen.account.text, "root");
    assert_eq!(screen.access, "ssh");
    assert_eq!(
        screen.port, 22,
        "every use shows the port, not only the first"
    );
    assert_eq!(w.vault.reads, 0);

    let next = w.next("srv-emerg", "ssh", pick(true, true));
    let Next::Confirm { binding, .. } = &next else {
        panic!("expected the binding confirmation, got {next:?}");
    };
    assert!(binding.emergency, "the binding carries the emergency mark");
    let next = w.next_confirmed("srv-emerg", "ssh", pick(true, true));
    let Next::Ready(attempt) = &next else {
        panic!("expected a ready attempt, got {next:?}");
    };
    assert!(attempt.emergency());
    let (_, used) = w.attempt_logged(next, AttemptResult::Accepted);
    assert!(used.is_some(), "the use is recorded for the reminder");
    assert!(
        w.local.choices.is_empty(),
        "never remembered, although asked"
    );
    // The next connection with it needs the screen again.
    assert!(matches!(
        w.next("srv-emerg", "ssh", pick(false, false)),
        Next::ConfirmEmergency { .. }
    ));
}

#[test]
fn an_emergency_item_of_another_resource_is_an_ordinary_login_here() {
    // ADR 0004 recognises an emergency account on its resource only. The
    // picker for srv-pw lists vw(ROOT) as an ordinary entry, and choosing
    // it there fills without the emergency path, as any other entry.
    let mut w = World::alice();
    assert!(!w.local.emergency.names_item(&pw_id(&w), &vw(ROOT)));
    let next = w.next("srv-pw", "ssh", pick(true, false));
    let Next::Confirm { binding, .. } = &next else {
        panic!("expected the ordinary binding confirmation, got {next:?}");
    };
    assert!(!binding.emergency, "no emergency mark on srv-pw");
    let next = w.next_confirmed("srv-pw", "ssh", pick(true, false));
    let Next::Ready(attempt) = &next else {
        panic!("expected a ready attempt, got {next:?}");
    };
    assert!(!attempt.emergency());
    let (_, used) = w.attempt_logged(next, AttemptResult::Accepted);
    assert!(used.is_none(), "not an emergency use");
    assert!(
        !w.local.choices.is_empty(),
        "remembered, as an ordinary choice"
    );
    // srv-emerg's own entry is still never automatic.
    assert_never_automatic(&w.next("srv-emerg", "break-glass", connect()));
}

#[test]
fn the_emergency_item_is_recognised_whatever_field_is_chosen() {
    let w = World::alice();
    let other_field = leyline_core::VaultItem::new(leyline_core::model::SecretRef::Vaultwarden {
        item: leyline_core::model::Id(ROOT.to_owned()),
        field: Some("password".to_owned()),
    })
    .expect("item");
    let emerg = emerg_id(&w);
    assert!(w.local.emergency.names_item(&emerg, &other_field));
    assert!(!w.local.emergency.names_item(&emerg, &vw(OPS)));
    assert!(!w.local.emergency.names_item(&emerg, &kdbx("own", ROOT)));
}

#[test]
fn the_emergency_item_is_recognised_on_its_own_resource_only() {
    let w = World::alice();
    assert!(w.local.emergency.names_item(&emerg_id(&w), &vw(ROOT)));
    assert!(!w.local.emergency.names_item(&pw_id(&w), &vw(ROOT)));
    // Without a resource, for a slot's everyday login: any resource.
    assert!(w.local.emergency.names_item_on_any_resource(&vw(ROOT)));
    assert!(!w.local.emergency.names_item_on_any_resource(&vw(OPS)));
}

#[test]
fn an_ordinary_item_picked_elsewhere_is_not_emergency_access() {
    let w = World::alice();
    let ops = UsableLogin::picked("ops", password(vw(OPS)), LoginOrigin::Picker);
    let next = w.next(
        "srv-pw",
        "ssh",
        Caller::Person(PersonAction::Pick(Box::new(Picked {
            login: ops,
            remember: false,
            emergency_confirmed: false,
        }))),
    );
    let Next::Confirm { binding, .. } = &next else {
        panic!("expected the binding confirmation, got {next:?}");
    };
    assert!(!binding.emergency);
}
