//! Emergency access in the choice of logins: prototype 5's rows E1, E2, E4
//! and E5 (E3 and E6 need an approved plan, which only the core's own tests
//! can make, so they are in `src/logins/tests.rs`).

mod support;

use leyline_core::{
    AttemptResult, Caller, LoginOrigin, Next, PersonAction, Picked, PickerReason, RefusedReason,
    UsableLogin,
};
use support::{ROOT, World, connect, password, vw};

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
    let Next::ConfirmEmergency { login, screen } = next else {
        panic!("expected the emergency screen, got {next:?}");
    };
    assert_eq!(login.user, "root");
    assert_eq!(screen.target, "192.0.2.21");
    assert_eq!(screen.account.text, "root");
    assert_eq!(screen.access, "break-glass");
    assert_eq!(w.vault.reads, 0);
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
    let next = w.next("srv-web", "panel", Caller::Person(PersonAction::LogInAs));
    assert!(
        matches!(next, Next::Refused(RefusedReason::WebNotYet)),
        "{next:?}"
    );
}
