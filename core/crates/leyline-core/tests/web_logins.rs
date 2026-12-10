//! Web logins in the choice of logins (ADR 0004, "Web logins"): a password
//! goes into a page only at an origin whose TLS identity was confirmed in
//! the same flow, the binding names that origin, only a person fills, and
//! emergency access keeps its own path. The shell's own checks (the frame,
//! the form, once per connection) are tested in the shell and the FFI.

mod support;

use leyline_core::model::{LoginMethod, Protocol};
use leyline_core::{
    AccessKey, AttemptResult, Caller, ConnectionId, LoginOrigin, Next, PersonAction, Picked,
    PickerReason, Purpose, RefusedReason, Target, TargetIdentity, UsableLogin,
};
use support::{ALICE_KEY, OPS, World, connect, key, password, vw};

const KEY_A: &str = "sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
const KEY_B: &str = "sha256/BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=";

/// The portal's origin, `https://srv-web.example.com:8443`, with `identity`.
fn origin(port: u16, identity: TargetIdentity) -> Target {
    Target {
        address: "srv-web.example.com".to_owned(),
        port,
        route: None,
        peer: None,
        identity,
    }
}

fn tls(hash: &str) -> TargetIdentity {
    TargetIdentity::TlsSpki {
        hash: hash.to_owned(),
    }
}

fn pick(login: UsableLogin, emergency_confirmed: bool) -> Caller {
    Caller::Person(PersonAction::Pick(Box::new(Picked {
        login,
        remember: false,
        emergency_confirmed,
    })))
}

fn ops() -> UsableLogin {
    UsableLogin::picked("ops", password(vw(OPS)), LoginOrigin::Picker)
}

fn next(w: &World, access: &str, target: &Target, caller: Caller) -> Next {
    let resource = w.resource("srv-web");
    w.next_to(
        &resource,
        access,
        target,
        caller,
        Purpose::Login,
        ConnectionId(1),
    )
}

/// Confirms the binding of a `Confirm` step and asks again.
fn confirmed(w: &mut World, access: &str, target: &Target, caller: Caller) -> Next {
    match next(w, access, target, caller.clone()) {
        Next::Confirm { binding, .. } => {
            w.local.confirm_binding(binding).expect("same workspace");
            next(w, access, target, caller)
        }
        other => other,
    }
}

#[track_caller]
fn assert_refused(next: &Next, expected: &RefusedReason) {
    match next {
        Next::Refused(reason) => assert_eq!(reason, expected),
        other => panic!("expected a refusal ({expected:?}), got {other:?}"),
    }
}

#[test]
fn a_web_password_needs_a_confirmed_tls_identity() {
    // Plain HTTP, or HTTPS whose certificate the shell has not confirmed in
    // this flow, reports no identity: nothing is read, for auto, a vault
    // entry from the picker or a typed password.
    let w = World::alice();
    for (access, port) in [("portal", 8443), ("plain", 80)] {
        let target = origin(port, TargetIdentity::NotVerifiable);
        for caller in [
            connect(),
            pick(ops(), false),
            pick(UsableLogin::typed("ops"), false),
        ] {
            assert_refused(
                &next(&w, access, &target, caller),
                &RefusedReason::WebIdentityNotConfirmed,
            );
        }
    }
    // An SSH host key is not a web identity.
    let target = origin(
        8443,
        TargetIdentity::SshHostKey {
            fingerprint: "SHA256:host".to_owned(),
        },
    );
    assert_refused(
        &next(&w, "portal", &target, connect()),
        &RefusedReason::WebIdentityNotConfirmed,
    );
    assert_eq!(w.vault.reads, 0);
}

#[test]
fn the_binding_names_the_exact_origin_and_key() {
    let mut w = World::alice();
    let target = origin(8443, tls(KEY_A));
    let first = next(&w, "portal", &target, connect());
    let Next::Confirm { binding, .. } = &first else {
        panic!("expected a confirmation, got {first:?}");
    };
    assert_eq!(binding.protocol, Protocol::Web);
    assert_eq!(binding.address, "srv-web.example.com");
    assert_eq!(binding.port, 8443);
    assert_eq!(binding.identity, tls(KEY_A));
    assert_eq!(binding.account, "ops");
    assert_eq!(binding.method, LoginMethod::Password);
    assert!(!binding.emergency);
    assert_eq!(w.vault.reads, 0, "nothing is read before the confirmation");

    let ready = confirmed(&mut w, "portal", &target, connect());
    assert!(matches!(ready, Next::Ready(_)), "{ready:?}");
    let got = w.attempt(ready, AttemptResult::Accepted);
    assert_eq!(got.len(), 1, "one value, into one sink for this binding");

    // Another port, host or key is another origin or identity: asked again.
    for other in [
        origin(443, tls(KEY_A)),
        origin(8443, tls(KEY_B)),
        Target {
            address: "srv-web2.example.com".to_owned(),
            ..origin(8443, tls(KEY_A))
        },
    ] {
        let step = next(&w, "portal", &other, connect());
        assert!(matches!(step, Next::Confirm { .. }), "{step:?}");
    }
}

#[test]
fn only_a_person_fills_a_web_login() {
    // Claude cannot fill in or submit this login (ADR 0004): every other
    // caller is refused, even after a person confirmed the binding.
    let mut w = World::alice();
    let target = origin(8443, tls(KEY_A));
    let ready = confirmed(&mut w, "portal", &target, connect());
    assert!(matches!(ready, Next::Ready(_)), "{ready:?}");
    for caller in [
        Caller::Reconnect,
        Caller::BackgroundRead,
        Caller::Connector,
        Caller::Delegation,
        Caller::ReadGrant,
    ] {
        assert_refused(
            &next(&w, "portal", &target, caller),
            &RefusedReason::WebOnlyForAPerson,
        );
    }
}

#[test]
fn a_web_page_takes_only_a_password() {
    let w = World::alice();
    let login = UsableLogin::picked("alice", key(ALICE_KEY), LoginOrigin::Manual);
    let step = next(&w, "portal", &origin(8443, tls(KEY_A)), pick(login, false));
    assert!(
        matches!(
            step,
            Next::Picker {
                reason: PickerReason::PasswordOnly(LoginMethod::Key),
                ..
            }
        ),
        "{step:?}"
    );
}

#[test]
fn a_typed_password_is_for_this_connection_and_needs_no_binding() {
    let mut w = World::alice();
    let target = origin(8443, tls(KEY_A));
    let step = next(
        &w,
        "portal",
        &target,
        pick(UsableLogin::typed("ops"), false),
    );
    assert!(matches!(step, Next::TypePassword { .. }), "{step:?}");
    w.chooser.type_password(
        ConnectionId(1),
        "ops",
        leyline_sealed::Sealed::from_vec(b"typed-synthetic".to_vec()),
        std::time::Instant::now(),
    );
    let step = next(
        &w,
        "portal",
        &target,
        pick(UsableLogin::typed("ops"), false),
    );
    let Next::Ready(attempt) = &step else {
        panic!("expected a ready attempt, got {step:?}");
    };
    assert!(attempt.binding().is_none());
}

#[test]
fn a_rejected_web_login_stops_the_entry() {
    let mut w = World::alice();
    let target = origin(8443, tls(KEY_A));
    let ready = confirmed(&mut w, "portal", &target, connect());
    w.attempt(ready, AttemptResult::Unknown);
    let step = next(&w, "portal", &target, connect());
    assert!(
        matches!(
            step,
            Next::Picker {
                reason: PickerReason::Stopped,
                ..
            }
        ),
        "{step:?}"
    );
}

#[test]
fn log_in_as_opens_the_picker_for_a_web_entry() {
    let w = World::alice();
    let step = next(
        &w,
        "portal",
        &origin(8443, TargetIdentity::NotVerifiable),
        Caller::Person(PersonAction::LogInAs),
    );
    assert!(
        matches!(
            step,
            Next::Picker {
                reason: PickerReason::PersonAsked,
                ..
            }
        ),
        "{step:?}"
    );
}

#[test]
fn web_emergency_access_has_its_own_path() {
    // A web entry marked on this computer: never auto, a person confirms the
    // emergency screen for this connection, the binding records the mark,
    // and the use is recorded for the reminder.
    let mut w = World::alice();
    let entry = AccessKey {
        resource: w.workspace.find_resource("srv-web").expect("srv-web"),
        access: "portal".to_owned(),
    };
    w.local.emergency.entries.insert(entry);
    let target = origin(8443, tls(KEY_A));
    assert_refused(
        &next(&w, "portal", &target, connect()),
        &RefusedReason::EmergencyNeverAutomatic,
    );
    let step = next(&w, "portal", &target, pick(ops(), false));
    assert!(matches!(step, Next::ConfirmEmergency { .. }), "{step:?}");
    let step = next(&w, "portal", &target, pick(ops(), true));
    let Next::Confirm { binding, .. } = &step else {
        panic!("expected a confirmation, got {step:?}");
    };
    assert!(binding.emergency);
    let ready = confirmed(&mut w, "portal", &target, pick(ops(), true));
    let (_, used) = w.attempt_logged(ready, AttemptResult::Accepted);
    let used = used.expect("an emergency use is recorded");
    assert_eq!(used.account, "ops");
    assert_eq!(used.address, "srv-web.example.com");
    // Still never automatic afterwards.
    assert_refused(
        &next(&w, "portal", &target, connect()),
        &RefusedReason::EmergencyNeverAutomatic,
    );
}
