//! The choice of logins against prototype 5's rows (M, W and K in context)
//! and the caller rules, on the synthetic `logins` fixture.

mod support;

use std::time::{Duration, Instant};

use leyline_core::model::{LoginMethod, Protocol};
use leyline_core::{
    AttemptResult, AttemptTicket, AutoLockIdle, Caller, CertificateIdentity, ConnectionId, KeySlot,
    Level, LocalState, LoginChooser, LoginOrigin, MetadataText, MethodsOn, Next, PersonAction,
    PersonStep, Picked, PickerReason, Purpose, RefState, RefusedReason, Resolved, Target,
    TargetIdentity, UsableLogin, VaultError, VaultId,
};
use leyline_sealed::Sealed;
use support::{
    ALICE_KEY, ALICE_PW, BACKUP, BOB_KEY, OPS, ROOT, SERVICE, Sink, World, connect, id, kdbx, key,
    password, place, target_of, vw,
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

#[track_caller]
fn assert_refused(next: &Next, expected: &RefusedReason) {
    match next {
        Next::Refused(reason) => assert_eq!(reason, expected),
        other => panic!("expected a refusal ({expected:?}), got {other:?}"),
    }
}

fn pick(login: UsableLogin, remember: bool) -> Caller {
    Caller::Person(PersonAction::Pick(Box::new(Picked {
        login,
        remember,
        emergency_confirmed: false,
    })))
}

fn non_person_callers() -> [Caller; 5] {
    [
        Caller::Reconnect,
        Caller::BackgroundRead,
        Caller::Connector,
        Caller::Delegation,
        Caller::ReadGrant,
    ]
}

#[test]
fn the_fixture_is_valid() {
    let report = support::workspace().check();
    assert!(report.problems.is_empty(), "{:#?}", report.problems);
}

// --- Accounts and inheritance, for two people

#[test]
fn first_use_asks_before_reading_or_sending() {
    // M1
    let w = World::alice();
    let next = w.next("srv-personal", "ssh", connect());
    let Next::Confirm {
        login,
        binding,
        account,
    } = &next
    else {
        panic!("expected a confirmation, got {next:?}");
    };
    assert_eq!(login.user, "alice");
    assert_eq!(binding.method, LoginMethod::Key);
    assert_eq!(account.text, "alice");
    assert_eq!(w.vault.reads, 0);
}

#[test]
fn personal_key_one_attempt_with_own_key() {
    // M2
    let mut w = World::alice();
    let next = w.next_confirmed("srv-personal", "ssh", connect());
    let attempt = ready(&next);
    assert_eq!(attempt.login().user, "alice");
    assert_eq!(attempt.login().mapping, Some(key(ALICE_KEY)));
    let got = w.attempt(next, AttemptResult::Accepted);
    assert!(got.is_empty(), "a key sends no value from Leyline");
    assert_eq!(w.vault.reads, 0);
    assert_eq!(w.chooser.outstanding(), 0);
}

#[test]
fn method_missing_from_slot_opens_picker() {
    // M3
    let w = World::bob();
    let next = w.next("srv-personal", "ssh", connect());
    assert_picker(&next, &PickerReason::MethodNotInSlot(LoginMethod::Key));
    assert_eq!(w.vault.reads, 0);
}

#[test]
fn shared_password_from_location_for_each_person() {
    // M4, M5
    for mut w in [World::alice(), World::bob()] {
        let first = w.next("srv-inherit", "ssh", connect());
        assert!(matches!(first, Next::Confirm { .. }), "{first:?}");
        let next = w.next_confirmed("srv-inherit", "ssh", connect());
        let attempt = ready(&next);
        assert_eq!(attempt.login().user, "ops");
        assert_eq!(
            attempt.login().origin,
            LoginOrigin::Suggestion(Level::Location)
        );
        assert_eq!(w.vault.reads, 0, "nothing is read before the binding");
        let got = w.attempt(next, AttemptResult::Accepted);
        assert_eq!(got, vec![w.vault.value(&vw(OPS))]);
        assert_eq!(w.vault.reads, 1);
    }
}

#[test]
fn shared_account_with_own_key_for_each_person() {
    // M6, M7
    for (mut w, own) in [(World::alice(), ALICE_KEY), (World::bob(), BOB_KEY)] {
        let next = w.next_confirmed("srv-deploy", "ssh", connect());
        let attempt = ready(&next);
        assert_eq!(attempt.login().user, "deploy");
        assert_eq!(attempt.login().mapping, Some(key(own)));
        w.attempt(next, AttemptResult::Accepted);
        assert_eq!(w.vault.reads, 0);
    }
}

#[test]
fn entry_login_replaces_location_login_whole() {
    // M8
    let mut w = World::alice();
    let next = w.next_confirmed("srv-deploy", "ssh", connect());
    let login = ready(&next).login();
    assert_eq!(login.origin, LoginOrigin::Suggestion(Level::Access));
    assert_eq!(
        login.sudo, None,
        "the location's shared password is not added"
    );
}

#[test]
fn shared_key_and_password_uses_key_keeps_password_for_sudo() {
    // M9
    let mut w = World::alice();
    let next = w.next_confirmed("srv-service", "ssh", connect());
    let login = ready(&next).login().clone();
    assert_eq!(login.method, LoginMethod::Key);
    assert_eq!(login.sudo, Some(vw(SERVICE)));
    w.attempt(next, AttemptResult::Accepted);
    assert_eq!(w.vault.reads, 0, "the password is kept for sudo, not read");
}

#[test]
fn per_resource_preferred_method() {
    // M10
    let mut w = World::alice();
    let next = w.next_confirmed("srv-space", "ssh", connect());
    let login = ready(&next).login();
    assert_eq!(
        (login.user.as_str(), login.method),
        ("alice", LoginMethod::Password)
    );
    let got = w.attempt(next, AttemptResult::Accepted);
    assert_eq!(got, vec![w.vault.value(&kdbx("own", ALICE_PW))]);
}

#[test]
fn local_space_default_after_one_click() {
    // M11
    let mut w = World::alice();
    let first = w.next("srv-bare", "ssh", connect());
    assert!(matches!(first, Next::Confirm { .. }), "{first:?}");
    let next = w.next_confirmed("srv-bare", "ssh", connect());
    let login = ready(&next).login();
    assert_eq!(login.origin, LoginOrigin::SpaceDefault);
    assert_eq!(login.mapping, Some(key(ALICE_KEY)));
}

#[test]
fn resource_default_replaces_space_default() {
    let mut w = World::alice();
    let bare = w.workspace.find_resource("srv-bare").expect("srv-bare");
    w.local.resource_defaults.insert(
        bare,
        leyline_core::LocalLogin {
            user: "alice-admin".to_owned(),
            mapping: key(ALICE_KEY),
            slot: None,
        },
    );
    let next = w.next_confirmed("srv-bare", "ssh", connect());
    let login = ready(&next).login();
    assert_eq!(login.origin, LoginOrigin::ResourceDefault);
    assert_eq!(login.user, "alice-admin");
}

#[test]
fn no_suggestion_no_default_opens_picker() {
    // M12
    let w = World::bob();
    assert_picker(
        &w.next("srv-bare", "ssh", connect()),
        &PickerReason::NothingToUse,
    );
}

#[test]
fn own_choice_replaces_inherited_shared_login() {
    // M13
    let mut w = World::alice();
    let entry = access_key(&w, "srv-inherit", "ssh");
    w.local.remember(
        entry,
        leyline_core::LocalLogin {
            user: "alice".to_owned(),
            mapping: key(ALICE_KEY),
            slot: None,
        },
    );
    let next = w.next_confirmed("srv-inherit", "ssh", connect());
    let login = ready(&next).login();
    assert_eq!(login.origin, LoginOrigin::Remembered);
    assert_eq!(login.user, "alice");
    assert_eq!(login.sudo, None);
    w.attempt(next, AttemptResult::Accepted);
    assert_eq!(w.vault.reads, 0, "no shared password");
}

#[test]
fn shared_user_only_is_never_completed() {
    // M14
    let w = World::alice();
    let next = w.next("srv-useronly", "ssh", connect());
    let Next::Picker {
        reason,
        prefill_user,
    } = next
    else {
        panic!("expected the picker, got {next:?}");
    };
    assert_eq!(reason, PickerReason::UserOnly);
    assert_eq!(prefill_user.as_deref(), Some("operator"));
}

#[test]
fn shared_without_user_takes_item_user() {
    // M15
    let mut w = World::alice();
    let next = w.next_confirmed("srv-itemuser", "ssh", connect());
    assert_eq!(ready(&next).login().user, "backup");
    let got = w.attempt(next, AttemptResult::Accepted);
    assert_eq!(got, vec![w.vault.value(&vw(BACKUP))]);
}

#[test]
fn shared_without_any_user_name_opens_picker() {
    let mut w = World::alice();
    w.vault.put(vw(BACKUP), None);
    assert_picker(
        &w.next("srv-itemuser", "ssh", connect()),
        &PickerReason::NoUserName,
    );
}

#[test]
fn item_user_differs_stops() {
    // M16
    let w = World::alice();
    assert_picker(
        &w.next("srv-mismatch", "ssh", connect()),
        &PickerReason::ItemUserDiffers,
    );
    assert_eq!(w.vault.reads, 0);
}

#[test]
fn item_user_differs_by_case() {
    let mut w = World::alice();
    w.vault.put(vw(BACKUP), Some("Ops"));
    assert_picker(
        &w.next("srv-mismatch", "ssh", connect()),
        &PickerReason::ItemUserDiffers,
    );
    w.vault.put(vw(BACKUP), Some("ops"));
    assert!(matches!(
        w.next("srv-mismatch", "ssh", connect()),
        Next::Confirm { .. }
    ));
}

// --- Auto never goes on to the next candidate

#[test]
fn remembered_choice_locked_never_falls_through() {
    // M17
    let mut w = World::alice();
    let entry = access_key(&w, "srv-inherit", "ssh");
    w.local.remember(
        entry,
        leyline_core::LocalLogin {
            user: "alice".to_owned(),
            mapping: password(kdbx("own", ALICE_PW)),
            slot: None,
        },
    );
    w.vault.locked.insert("kdbx:own".to_owned());
    let next = w.next("srv-inherit", "ssh", connect());
    let Next::Unlock { vault } = next else {
        panic!("expected unlocking, got {next:?}");
    };
    assert_eq!(vault, VaultId::Kdbx("own".to_owned()));
    assert_eq!(w.vault.reads, 0);
}

#[test]
fn unknown_inherited_login_never_falls_through() {
    let mut w = World::alice();
    // Even with a local default for the space, an unreadable level stops.
    let lab = support::id(support::SPACE_LAB);
    w.local.space_defaults.insert(
        lab,
        leyline_core::LocalLogin {
            user: "alice".to_owned(),
            mapping: key(ALICE_KEY),
            slot: None,
        },
    );
    let mut resource = w.resource("srv-inherit");
    resource.access[0].login = Resolved::Unknown {
        level: Level::Location,
    };
    let target = target_of(&resource);
    let next = w.next_to(
        &resource,
        "ssh",
        &target,
        connect(),
        Purpose::Login,
        ConnectionId(1),
    );
    assert_picker(&next, &PickerReason::SuggestionUnknown);
}

#[test]
fn remembered_choice_with_removed_slot_stops() {
    let mut w = World::alice();
    let entry = access_key(&w, "srv-inherit", "ssh");
    w.local.remember(
        entry,
        leyline_core::LocalLogin {
            user: "alice".to_owned(),
            mapping: key(ALICE_KEY),
            slot: Some("gone".to_owned()),
        },
    );
    assert_picker(
        &w.next("srv-inherit", "ssh", connect()),
        &PickerReason::SlotNotMapped("gone".to_owned()),
    );
}

#[test]
fn unmapped_kdbx_alias_opens_picker() {
    let mut w = World::alice();
    w.vault
        .set_state(&kdbx("own", ALICE_PW), RefState::NotMapped);
    assert_picker(
        &w.next("srv-pw", "ssh", connect()),
        &PickerReason::VaultNotMapped,
    );
}

#[test]
fn missing_item_opens_picker() {
    // M18
    let mut w = World::alice();
    w.vault.items.remove(&vw(OPS));
    assert_picker(
        &w.next("srv-inherit", "ssh", connect()),
        &PickerReason::ItemMissing,
    );
}

#[test]
fn binned_item_is_deleted_and_never_read() {
    // M19
    let mut w = World::alice();
    w.vault.set_state(&vw(OPS), RefState::Deleted);
    assert_picker(
        &w.next("srv-inherit", "ssh", connect()),
        &PickerReason::ItemDeleted,
    );
    assert_eq!(w.vault.reads, 0);
}

#[test]
fn ambiguous_item_is_never_read() {
    let mut w = World::alice();
    w.vault.set_state(&vw(OPS), RefState::Ambiguous);
    assert_picker(
        &w.next("srv-inherit", "ssh", connect()),
        &PickerReason::ItemAmbiguous,
    );
}

#[test]
fn key_not_in_agent_never_tries_password() {
    // M20
    let mut w = World::alice();
    w.agent.0.remove(ALICE_KEY);
    assert_picker(
        &w.next("srv-personal", "ssh", connect()),
        &PickerReason::KeyNotInAgent,
    );
    assert_eq!(w.vault.reads, 0);
}

#[test]
fn kerberos_off_nothing_else_tried() {
    // M21: alice's slot has no ticket, and with one, Kerberos is still off.
    let mut w = World::alice();
    assert_picker(
        &w.next("srv-kerberos", "ssh", connect()),
        &PickerReason::MethodNotInSlot(LoginMethod::Kerberos),
    );
    w.local
        .login_slots
        .get_mut("admin")
        .expect("admin")
        .methods
        .push(leyline_core::MethodMapping::Kerberos {
            principal: "alice@EXAMPLE.COM".to_owned(),
            cache: "/synthetic/krb5cc".to_owned(),
        });
    assert_picker(
        &w.next("srv-kerberos", "ssh", connect()),
        &PickerReason::MethodOff(LoginMethod::Kerberos),
    );
    assert_eq!(w.vault.reads, 0);
}

#[test]
fn certificate_off_nothing_else_tried() {
    let mut w = World::alice();
    w.local.key_slots.insert(
        "personal-key".to_owned(),
        KeySlot::Certificate {
            identity: CertificateIdentity {
                ca_fingerprint: "SHA256:Y2Etc3ludGhldGljLTAwMDAwMDAwMDAwMDAwMDAwMDAwMDA".to_owned(),
                key_id: "alice".to_owned(),
                principals: vec!["deploy".to_owned()],
                critical_options: Vec::new(),
                extensions: Vec::new(),
            },
        },
    );
    assert_picker(
        &w.next("srv-deploy", "ssh", connect()),
        &PickerReason::MethodOff(LoginMethod::Certificate),
    );
    // With certificates on, it is used, and still no other method.
    let mut on = World::alice();
    on.local = w.local.clone();
    on.chooser = LoginChooser::new(MethodsOn::only(&[
        LoginMethod::Password,
        LoginMethod::Key,
        LoginMethod::Certificate,
    ]));
    let next = on.next_confirmed("srv-deploy", "ssh", connect());
    assert_eq!(ready(&next).login().method, LoginMethod::Certificate);
}

// --- One attempt, then stop

#[test]
fn rejected_key_stops_auto() {
    // M22
    let mut w = World::alice();
    let next = w.next_confirmed("srv-personal", "ssh", connect());
    w.attempt(next, AttemptResult::Rejected);
    assert_picker(
        &w.next("srv-personal", "ssh", connect()),
        &PickerReason::Stopped,
    );
    assert_eq!(w.vault.reads, 0, "no password after a rejected key");
}

#[test]
fn rejected_password_one_attempt_no_key() {
    // M23
    let mut w = World::alice();
    let next = w.next_confirmed("srv-pw", "ssh", connect());
    assert_eq!(ready(&next).login().method, LoginMethod::Password);
    let got = w.attempt(next, AttemptResult::Rejected);
    assert_eq!(got.len(), 1);
    assert_eq!(w.vault.reads, 1);
    assert_picker(&w.next("srv-pw", "ssh", connect()), &PickerReason::Stopped);
}

#[test]
fn unknown_result_stops_like_a_rejection() {
    let mut w = World::alice();
    let next = w.next_confirmed("srv-personal", "ssh", connect());
    w.attempt(next, AttemptResult::Unknown);
    assert_picker(
        &w.next("srv-personal", "ssh", connect()),
        &PickerReason::Stopped,
    );
}

#[test]
fn try_again_clears_the_stop_after_it_works() {
    let mut w = World::alice();
    let next = w.next_confirmed("srv-personal", "ssh", connect());
    w.attempt(next, AttemptResult::Rejected);
    let again = w.next(
        "srv-personal",
        "ssh",
        Caller::Person(PersonAction::TryAgain),
    );
    w.attempt(again, AttemptResult::Accepted);
    assert!(matches!(
        w.next("srv-personal", "ssh", connect()),
        Next::Ready(_)
    ));
}

#[test]
fn stopped_entry_blocks_every_caller() {
    let mut w = World::alice();
    let next = w.next_confirmed("srv-personal", "ssh", connect());
    w.attempt(next, AttemptResult::Rejected);
    // The stop survives saving and loading local state (a restart).
    let bytes = w.local.encode();
    w.local = LocalState::decode(&bytes, &place()).expect("decode");
    for caller in non_person_callers() {
        assert_refused(
            &w.next("srv-personal", "ssh", caller),
            &RefusedReason::Stopped,
        );
    }
    assert_picker(
        &w.next("srv-personal", "ssh", connect()),
        &PickerReason::Stopped,
    );
}

// --- Picker and manual entry

fn ops_from_picker() -> UsableLogin {
    UsableLogin::picked("ops", password(vw(OPS)), LoginOrigin::Picker)
}

#[test]
fn picker_once_is_not_remembered() {
    // M24
    let mut w = World::alice();
    let next = w.next_confirmed("srv-inherit", "ssh", pick(ops_from_picker(), false));
    w.attempt(next, AttemptResult::Accepted);
    assert!(w.local.choices.is_empty());
}

#[test]
fn picker_remembered_only_for_its_entry() {
    // M25
    let mut w = World::alice();
    let next = w.next_confirmed("srv-inherit", "ssh", pick(ops_from_picker(), true));
    w.attempt(next, AttemptResult::Accepted);
    let entry = access_key(&w, "srv-inherit", "ssh");
    assert_eq!(w.local.choices.len(), 1);
    assert!(w.local.choices.contains_key(&entry));
    let next = w.next("srv-inherit", "ssh", connect());
    assert_eq!(ready(&next).login().origin, LoginOrigin::Remembered);
    // Another entry still uses its own suggestion and asks first.
    assert!(matches!(
        w.next("srv-deploy", "ssh", connect()),
        Next::Confirm { .. }
    ));
}

#[test]
fn remembered_choice_asks_again_after_binding_change() {
    // M26
    let mut w = World::alice();
    let next = w.next_confirmed("srv-inherit", "ssh", pick(ops_from_picker(), true));
    w.attempt(next, AttemptResult::Accepted);
    let resource = w.resource("srv-inherit");
    let mut moved = target_of(&resource);
    moved.address = "192.0.2.99".to_owned();
    let next = w.next_to(
        &resource,
        "ssh",
        &moved,
        connect(),
        Purpose::Login,
        ConnectionId(1),
    );
    assert!(matches!(next, Next::Confirm { .. }), "{next:?}");
}

#[test]
fn manual_password_only_for_its_connection() {
    // M27
    let mut w = World::bob();
    let typed = pick(UsableLogin::typed("operator"), true);
    let now = Instant::now();
    let c1 = ConnectionId(1);
    let resource = w.resource("srv-useronly");
    let target = target_of(&resource);
    let step = |w: &World, caller: Caller, c| {
        w.next_to(&resource, "ssh", &target, caller, Purpose::Login, c)
    };
    let next = step(&w, typed.clone(), c1);
    assert!(matches!(next, Next::TypePassword { connection, .. } if connection == c1));

    let value = support::made_value();
    w.chooser
        .type_password(c1, "operator", Sealed::from_vec(value.clone()), now);
    // Another connection does not get it.
    assert!(matches!(
        step(&w, typed.clone(), ConnectionId(2)),
        Next::TypePassword { .. }
    ));
    let next = step(&w, typed.clone(), c1);
    let Next::Ready(attempt) = next else {
        panic!("expected a ready attempt, got {next:?}");
    };
    assert!(attempt.binding().is_none(), "a typed password is not bound");
    let (permit, ticket) = w.chooser.issue(attempt);
    let delivery = w
        .chooser
        .typed_delivery(permit, &ticket, w.generation, now)
        .expect("the typed password");
    let mut sink = Sink::new(ticket.target());
    let receipt = delivery.deliver(&mut sink);
    w.chooser
        .record_delivery(&mut w.local, ticket, receipt, AttemptResult::Accepted)
        .expect("this chooser's receipt");
    assert_eq!(sink.got, vec![value]);
    assert_eq!(w.vault.reads, 0);
    assert!(w.local.bindings.is_empty() && w.local.choices.is_empty());

    // Typed again, then the connection ends: it is asked again.
    w.chooser
        .type_password(c1, "operator", Sealed::from_vec(support::made_value()), now);
    w.chooser.disconnect(c1);
    assert!(matches!(step(&w, typed, c1), Next::TypePassword { .. }));
}

/// A ready attempt with a password typed for `user` on connection `c`,
/// issued: its permit and ticket, and the value typed.
fn typed_ticket(
    w: &mut World,
    c: ConnectionId,
    user: &str,
    now: Instant,
) -> (leyline_sealed::Permit, AttemptTicket, Vec<u8>) {
    let resource = w.resource("srv-useronly");
    let target = target_of(&resource);
    let value = support::made_value();
    w.chooser
        .type_password(c, user, Sealed::from_vec(value.clone()), now);
    let next = w.next_to(
        &resource,
        "ssh",
        &target,
        pick(UsableLogin::typed(user), false),
        Purpose::Login,
        c,
    );
    let Next::Ready(attempt) = next else {
        panic!("expected a ready attempt, got {next:?}");
    };
    let (permit, ticket) = w.chooser.issue(attempt);
    (permit, ticket, value)
}

/// Delivers to a sink for the ticket's target and returns what it got.
fn deliver_to(
    ticket: &AttemptTicket,
    delivery: leyline_sealed::Delivery,
) -> (Vec<Vec<u8>>, leyline_sealed::Receipt) {
    let mut sink = Sink::new(ticket.target());
    let receipt = delivery.deliver(&mut sink);
    (sink.got, receipt)
}

#[test]
fn a_kept_typed_password_goes_again_to_the_same_ticket_once_per_delivery() {
    // Decided on 2026-12-09: an RDP reconnection reuses the typed password.
    let mut w = World::bob();
    let now = Instant::now();
    let c = ConnectionId(7);
    let (permit, mut ticket, value) = typed_ticket(&mut w, c, "operator", now);
    let first = w
        .chooser
        .typed_copy(permit, &ticket, w.generation, now)
        .expect("the typed password");
    let (got, receipt) = deliver_to(&ticket, first);
    assert_eq!(got, vec![value.clone()]);
    // Kept for its connection.
    assert_eq!(w.chooser.typed_passwords().len(), 1);
    let again = w
        .chooser
        .typed_again(&mut ticket, receipt, w.generation, now)
        .expect("kept");
    let (got, receipt) = deliver_to(&ticket, again);
    assert_eq!(got, vec![value.clone()]);
    // One permit outstanding: the earlier one was settled.
    assert_eq!(w.chooser.outstanding(), 1);
    // A receipt that was not delivered gets nothing.
    let third = w
        .chooser
        .typed_again(&mut ticket, receipt, w.generation, now)
        .expect("kept");
    let receipt = third.cancel();
    let (receipt, error) = w
        .chooser
        .typed_again(&mut ticket, receipt, w.generation, now)
        .expect_err("not delivered");
    assert_eq!(error, VaultError::Stale);
    // The result is recorded once, with the last receipt.
    w.chooser
        .record_delivery(&mut w.local, ticket, receipt, AttemptResult::Accepted)
        .expect("this chooser's receipt");
    assert_eq!(w.chooser.outstanding(), 0);
    assert_eq!(w.vault.reads, 0);
}

#[test]
fn a_kept_typed_password_stops_on_disconnect_lock_expiry_and_reload() {
    type Clear = fn(&mut World, ConnectionId, Instant) -> (Instant, u64);
    // Each with the error the shell shows: after a reload `Stale` says
    // what happened.
    let cases: [(&str, Clear, VaultError); 4] = [
        (
            "disconnect",
            |w, c, now| {
                w.chooser.disconnect(c);
                (now, w.generation)
            },
            VaultError::Unavailable,
        ),
        (
            "lock_all",
            |w, _, now| {
                w.chooser.lock_all();
                (now, w.generation)
            },
            VaultError::Unavailable,
        ),
        (
            "expire",
            |_, _, now| {
                (
                    now + AutoLockIdle::default().duration() + Duration::from_secs(1),
                    1,
                )
            },
            VaultError::Unavailable,
        ),
        (
            "reload",
            |w, _, now| (now, w.generation + 1),
            VaultError::Stale,
        ),
    ];
    for (name, clear, expected) in cases {
        let mut w = World::bob();
        let now = Instant::now();
        let c = ConnectionId(8);
        let (permit, mut ticket, _) = typed_ticket(&mut w, c, "operator", now);
        let first = w
            .chooser
            .typed_copy(permit, &ticket, w.generation, now)
            .expect("typed");
        let (_, receipt) = deliver_to(&ticket, first);
        let (later, generation) = clear(&mut w, c, now);
        let (receipt, error) = w
            .chooser
            .typed_again(&mut ticket, receipt, generation, later)
            .expect_err(name);
        assert_eq!(error, expected, "{name}");
        assert_eq!(receipt.outcome(), leyline_sealed::Outcome::Delivered);
        assert_eq!(w.chooser.outstanding(), 1, "{name}: no new permit");
    }
}

#[test]
fn a_typed_password_chosen_before_a_reload_is_not_sent() {
    // As a vault value: a permit of an earlier generation gets nothing,
    // and the permit is withdrawn. The password stays for its connection,
    // so the person connects again without typing it.
    type Deliver = fn(
        &mut World,
        leyline_sealed::Permit,
        &AttemptTicket,
        u64,
        Instant,
    ) -> Result<leyline_sealed::Delivery, VaultError>;
    let cases: [(&str, Deliver); 2] = [
        ("typed_delivery", |w, p, t, g, now| {
            w.chooser.typed_delivery(p, t, g, now)
        }),
        ("typed_copy", |w, p, t, g, now| {
            w.chooser.typed_copy(p, t, g, now)
        }),
    ];
    for (name, deliver) in cases {
        let mut w = World::bob();
        let now = Instant::now();
        let (permit, ticket, _) = typed_ticket(&mut w, ConnectionId(10), "operator", now);
        w.reload(support::workspace());
        let generation = w.generation;
        let stale = deliver(&mut w, permit, &ticket, generation, now);
        assert_eq!(stale.err(), Some(VaultError::Stale), "{name}");
        assert_eq!(
            w.chooser.outstanding(),
            0,
            "{name}: the permit is withdrawn"
        );
        assert_eq!(w.chooser.typed_passwords().len(), 1, "{name}: still kept");
    }
}

#[test]
fn a_typed_copy_needs_the_password_of_its_connection_and_account() {
    let mut w = World::bob();
    let now = Instant::now();
    let (permit, ticket, _) = typed_ticket(&mut w, ConnectionId(9), "operator", now);
    // Another account typed for the same connection since.
    w.chooser.type_password(
        ConnectionId(9),
        "root",
        Sealed::from_vec(support::made_value()),
        now,
    );
    assert_eq!(
        w.chooser
            .typed_copy(permit, &ticket, w.generation, now)
            .err(),
        Some(leyline_core::VaultError::Unavailable)
    );
    assert_eq!(w.chooser.outstanding(), 0, "the permit is withdrawn");
}

#[test]
fn typed_password_is_for_its_account_only() {
    let mut w = World::bob();
    let resource = w.resource("srv-useronly");
    let target = target_of(&resource);
    w.chooser.type_password(
        ConnectionId(1),
        "operator",
        Sealed::from_vec(support::made_value()),
        Instant::now(),
    );
    let next = w.next_to(
        &resource,
        "ssh",
        &target,
        pick(UsableLogin::typed("root"), false),
        Purpose::Login,
        ConnectionId(1),
    );
    assert!(matches!(next, Next::TypePassword { ref user, .. } if user == "root"));
}

#[test]
fn lock_clears_typed_passwords() {
    // M28
    let mut w = World::bob();
    let resource = w.resource("srv-useronly");
    let target = target_of(&resource);
    w.chooser.type_password(
        ConnectionId(2),
        "operator",
        Sealed::from_vec(support::made_value()),
        Instant::now(),
    );
    w.chooser.lock_all();
    let next = w.next_to(
        &resource,
        "ssh",
        &target,
        pick(UsableLogin::typed("operator"), false),
        Purpose::Login,
        ConnectionId(2),
    );
    assert!(matches!(next, Next::TypePassword { .. }));
}

#[test]
fn idle_timeout_clears_typed_password() {
    // M29. Whether the memory itself is cleared stays NOT TESTED.
    let mut w = World::bob();
    let resource = w.resource("srv-useronly");
    let target = target_of(&resource);
    let start = Instant::now();
    let c = ConnectionId(3);
    w.chooser.type_password(
        c,
        "operator",
        Sealed::from_vec(support::made_value()),
        start,
    );
    let caller = pick(UsableLogin::typed("operator"), false);
    let next = w.next_to(&resource, "ssh", &target, caller.clone(), Purpose::Login, c);
    let Next::Ready(attempt) = next else {
        panic!("expected a ready attempt, got {next:?}");
    };
    let (permit, ticket) = w.chooser.issue(attempt);
    let late = start + AutoLockIdle::default().duration() + Duration::from_secs(1);
    assert_eq!(
        w.chooser
            .typed_delivery(permit, &ticket, w.generation, late)
            .err(),
        Some(leyline_core::VaultError::Unavailable)
    );
    assert_eq!(w.chooser.outstanding(), 0, "the permit is withdrawn");

    w.chooser.type_password(
        c,
        "operator",
        Sealed::from_vec(support::made_value()),
        start,
    );
    w.chooser.expire(late);
    let next = w.next_to(&resource, "ssh", &target, caller, Purpose::Login, c);
    assert!(matches!(next, Next::TypePassword { .. }));
}

#[test]
fn typed_passwords_use_the_automatic_lock_time() {
    // Review S6: the same 1 to 240 minute setting as the vaults, not a
    // fixed 15 minutes.
    let mut w = World::bob();
    let resource = w.resource("srv-useronly");
    let target = target_of(&resource);
    let c = ConnectionId(4);
    let caller = pick(UsableLogin::typed("operator"), false);
    let start = Instant::now();
    w.chooser
        .set_typed_idle(AutoLockIdle::from_minutes(5).expect("5"));
    w.chooser.type_password(
        c,
        "operator",
        Sealed::from_vec(support::made_value()),
        start,
    );
    w.chooser.expire(start + Duration::from_secs(299));
    assert_eq!(w.chooser.typed_passwords().len(), 1);
    w.chooser.expire(start + Duration::from_mins(5));
    assert!(w.chooser.typed_passwords().is_empty());
    let next = w.next_to(&resource, "ssh", &target, caller, Purpose::Login, c);
    assert!(matches!(next, Next::TypePassword { .. }));
    // A longer setting keeps it longer.
    w.chooser
        .set_typed_idle(AutoLockIdle::from_minutes(240).expect("240"));
    w.chooser.type_password(
        c,
        "operator",
        Sealed::from_vec(support::made_value()),
        start,
    );
    w.chooser.expire(start + Duration::from_mins(200));
    assert_eq!(w.chooser.typed_passwords().len(), 1);
}

#[test]
fn a_typed_password_expires_after_its_last_use_not_its_typing() {
    let mut w = World::bob();
    let resource = w.resource("srv-useronly");
    let target = target_of(&resource);
    let c = ConnectionId(5);
    let caller = pick(UsableLogin::typed("operator"), false);
    w.chooser
        .set_typed_idle(AutoLockIdle::from_minutes(5).expect("5"));
    let now = Instant::now();
    let typed_at = now.checked_sub(Duration::from_mins(4)).expect("uptime");
    w.chooser.type_password(
        c,
        "operator",
        Sealed::from_vec(support::made_value()),
        typed_at,
    );
    // Used now: a connect that finds it.
    let next = w.next_to(&resource, "ssh", &target, caller, Purpose::Login, c);
    assert!(matches!(next, Next::Ready(_)), "{next:?}");
    // Six minutes after typing, but two after its use: kept.
    w.chooser.expire(now + Duration::from_mins(2));
    assert_eq!(w.chooser.typed_passwords().len(), 1);
    w.chooser.expire(now + Duration::from_mins(6));
    assert!(w.chooser.typed_passwords().is_empty());
}

#[test]
fn a_handle_clears_typed_passwords_from_another_thread() {
    let mut w = World::bob();
    w.chooser.type_password(
        ConnectionId(6),
        "operator",
        Sealed::from_vec(support::made_value()),
        Instant::now(),
    );
    let handle = w.chooser.typed_passwords();
    std::thread::spawn(move || handle.clear())
        .join()
        .expect("join");
    assert!(w.chooser.typed_passwords().is_empty());
}

#[test]
fn manual_key_login_needs_binding() {
    let mut w = World::alice();
    let manual = UsableLogin::picked("alice", key(ALICE_KEY), LoginOrigin::Manual);
    let next = w.next("srv-useronly", "ssh", pick(manual.clone(), false));
    assert!(matches!(next, Next::Confirm { .. }), "{next:?}");
    let next = w.next_confirmed("srv-useronly", "ssh", pick(manual, false));
    assert!(ready(&next).binding().is_some());
}

// --- Web, WinBox, sudo

#[test]
fn web_entry_never_inherits_a_login() {
    // W1
    let w = World::alice();
    let resource = w.resource("srv-web");
    let panel = &resource.access[0];
    assert_eq!(panel.protocol, Protocol::Web);
    assert_eq!(panel.login, Resolved::NotSet);
}

#[test]
fn web_entry_without_a_tls_identity_is_refused() {
    // The usual target here has an SSH host key, which is not a web
    // identity; tests/web_logins.rs covers web logins.
    let w = World::alice();
    assert_refused(
        &w.next("srv-web", "portal", connect()),
        &RefusedReason::WebIdentityNotConfirmed,
    );
    for caller in non_person_callers() {
        assert_refused(
            &w.next("srv-web", "portal", caller),
            &RefusedReason::WebOnlyForAPerson,
        );
    }
}

#[test]
fn winbox_never_gets_a_password() {
    let w = World::alice();
    assert_refused(
        &w.next("srv-web", "winbox", connect()),
        &RefusedReason::ProgramTakesNoPassword,
    );
    assert_refused(
        &w.next("srv-web", "winbox", pick(ops_from_picker(), false)),
        &RefusedReason::ProgramTakesNoPassword,
    );
    assert_refused(
        &w.next("srv-web", "winbox", pick(UsableLogin::typed("ops"), false)),
        &RefusedReason::ProgramTakesNoPassword,
    );
}

/// Every caller, including a person who picked a vault login or typed one.
fn all_callers() -> Vec<Caller> {
    let mut callers = vec![
        connect(),
        pick(ops_from_picker(), false),
        pick(UsableLogin::typed("ops"), false),
    ];
    callers.extend(non_person_callers());
    callers
}

/// The key that the fixture's SFTP entry names.
const SFTP_KEY: &str = "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";

#[test]
fn sftp_follows_ssh_rules() {
    // SFTP runs over SSH, so it gets exactly SSH's rules: a binding for its
    // own protocol, confirmed once, then one attempt with the one key.
    let workspace = support::workspace();
    let local = support::alice(&workspace);
    let mut w = World::with(workspace, &local, support::FakeAgent::of(&[SFTP_KEY]));
    let first = w.next("srv-web", "files", connect());
    let Next::Confirm { binding, .. } = &first else {
        panic!("expected a confirmation, got {first:?}");
    };
    assert_eq!(binding.protocol, Protocol::Sftp);
    assert_eq!(binding.method, LoginMethod::Key);
    let next = w.next_confirmed("srv-web", "files", connect());
    assert_eq!(ready(&next).login().mapping, Some(key(SFTP_KEY)));
    w.attempt(next, AttemptResult::Accepted);
    // Every other caller can use only what a person bound.
    for caller in non_person_callers() {
        let next = w.next("srv-web", "files", caller);
        assert!(
            matches!(next, Next::Ready(_) | Next::Refused(_)),
            "{next:?}"
        );
        assert!(
            !matches!(next, Next::Refused(RefusedReason::WebOnlyForAPerson)),
            "{next:?}"
        );
    }
    // A key that is not in the agent opens the picker, as for SSH.
    let w = World::alice();
    assert_picker(
        &w.next("srv-web", "files", connect()),
        &PickerReason::KeyNotInAgent,
    );
}

#[test]
fn an_sftp_password_needs_a_confirmed_host_key() {
    // As for SSH (decided on 2026-12-02): nothing is read before the host
    // key is confirmed for this connection.
    let mut w = World::bob();
    let resource = w.resource("srv-web");
    let mut target = target_of(&resource);
    target.identity = TargetIdentity::NotVerifiable;
    let c = ConnectionId(7);
    w.chooser.type_password(
        c,
        "operator",
        Sealed::from_vec(support::made_value()),
        Instant::now(),
    );
    for login in [
        UsableLogin::typed("operator"),
        UsableLogin::picked("ops", password(vw(OPS)), LoginOrigin::Picker),
    ] {
        let next = w.next_to(
            &resource,
            "files",
            &target,
            pick(login, false),
            Purpose::Login,
            c,
        );
        assert_refused(&next, &RefusedReason::HostKeyNotConfirmed);
    }
    assert_eq!(w.vault.reads, 0);
    let next = w.next_to(
        &resource,
        "files",
        &target_of(&resource),
        pick(UsableLogin::typed("operator"), false),
        Purpose::Login,
        c,
    );
    assert!(matches!(next, Next::Ready(_)), "{next:?}");
}

#[test]
fn telnet_never_gets_a_login() {
    let w = World::alice();
    for caller in all_callers() {
        assert_refused(
            &w.next("srv-web", "console", caller),
            &RefusedReason::PlainTextTypedOnly,
        );
    }
}

#[test]
fn vnc_never_gets_a_login() {
    let w = World::alice();
    for caller in all_callers() {
        assert_refused(
            &w.next("srv-web", "screen", caller),
            &RefusedReason::OpensOutsideLeyline,
        );
    }
}

#[test]
fn sudo_purpose_always_refused() {
    let mut w = World::alice();
    // Even with a confirmed login binding.
    let next = w.next_confirmed("srv-inherit", "ssh", connect());
    assert!(matches!(next, Next::Ready(_)));
    let resource = w.resource("srv-inherit");
    let target = target_of(&resource);
    let mut callers = vec![
        connect(),
        Caller::Person(PersonAction::TryAgain),
        pick(ops_from_picker(), false),
    ];
    callers.extend(non_person_callers());
    for caller in callers {
        let next = w.next_to(
            &resource,
            "ssh",
            &target,
            caller,
            Purpose::Sudo,
            ConnectionId(1),
        );
        assert_refused(&next, &RefusedReason::SudoOff);
    }
}

#[test]
fn sudo_and_login_permits_never_share_a_sink() {
    let mut w = World::alice();
    let next = w.next_confirmed("srv-inherit", "ssh", connect());
    let Next::Ready(attempt) = next else {
        panic!("expected a ready attempt");
    };
    let mut sudo = attempt.binding().expect("bound").clone();
    sudo.purpose = Purpose::Sudo;
    let (permit, ticket) = w.chooser.issue(attempt);
    assert_ne!(sudo.target_id(w.generation), ticket.target());
    let delivery = w
        .chooser
        .read(&mut w.vault, &w.local, permit, &ticket, w.generation)
        .expect("read");
    let mut sink = Sink::new(sudo.target_id(w.generation));
    let receipt = delivery.deliver(&mut sink);
    assert!(sink.got.is_empty(), "a sudo sink never sees a login value");
    w.chooser
        .record_delivery(&mut w.local, ticket, receipt, AttemptResult::Accepted)
        .expect("settled");
    // A delivery that did not arrive counts as rejected: auto stops.
    assert_picker(
        &w.next("srv-inherit", "ssh", connect()),
        &PickerReason::Stopped,
    );
}

// --- Callers other than a person

#[test]
fn non_person_callers_never_get_confirm() {
    let w = World::alice();
    for caller in non_person_callers() {
        // Unbound suggestion: needs a person's confirmation.
        assert_refused(
            &w.next("srv-personal", "ssh", caller.clone()),
            &RefusedReason::NeedsPerson(PersonStep::Confirm),
        );
        // Never a local default.
        assert_refused(
            &w.next("srv-bare", "ssh", caller.clone()),
            &RefusedReason::NeedsPerson(PersonStep::Picker(PickerReason::NothingToUse)),
        );
    }
}

#[test]
fn non_person_callers_use_what_a_person_bound() {
    let mut w = World::alice();
    let next = w.next_confirmed("srv-inherit", "ssh", connect());
    assert!(matches!(next, Next::Ready(_)));
    for caller in non_person_callers() {
        assert!(
            matches!(w.next("srv-inherit", "ssh", caller.clone()), Next::Ready(_)),
            "{caller:?}"
        );
    }
    // But never to unlock a vault.
    w.vault.locked.insert("vaultwarden".to_owned());
    assert_refused(
        &w.next("srv-inherit", "ssh", Caller::Reconnect),
        &RefusedReason::NeedsPerson(PersonStep::Unlock(VaultId::Vaultwarden(None))),
    );
}

// --- Permits

#[test]
fn permit_is_single_use_and_fresh() {
    // A reload of the workspace: the permit of the older generation is
    // refused and withdrawn.
    let mut w = World::alice();
    let next = w.next_confirmed("srv-inherit", "ssh", connect());
    let Next::Ready(attempt) = next else {
        panic!("expected a ready attempt");
    };
    let (permit, ticket) = w.chooser.issue(attempt);
    assert_eq!(w.chooser.outstanding(), 1);
    let stale = w
        .chooser
        .read(&mut w.vault, &w.local, permit, &ticket, w.generation + 1);
    assert_eq!(stale.err(), Some(VaultError::Stale));
    assert_eq!(w.chooser.outstanding(), 0);
    assert_eq!(w.vault.reads, 0);

    // The binding was removed in between.
    let next = w.next("srv-inherit", "ssh", connect());
    let Next::Ready(attempt) = next else {
        panic!("expected a ready attempt");
    };
    let binding = attempt.binding().expect("bound").clone();
    let (permit, ticket) = w.chooser.issue(attempt);
    w.local.forget_binding(&binding);
    let stale = w
        .chooser
        .read(&mut w.vault, &w.local, permit, &ticket, w.generation);
    assert_eq!(stale.err(), Some(VaultError::Stale));
    assert_eq!(w.vault.reads, 0);

    // A receipt from another chooser is refused.
    w.local.confirm_binding(binding).expect("same workspace");
    let next = w.next("srv-inherit", "ssh", connect());
    let Next::Ready(attempt) = next else {
        panic!("expected a ready attempt");
    };
    let (permit, ticket) = w.chooser.issue(attempt);
    let mut other = World::alice();
    other.local = w.local.clone();
    let next = other.next("srv-inherit", "ssh", connect());
    let Next::Ready(other_attempt) = next else {
        panic!("expected a ready attempt");
    };
    let (other_permit, other_ticket) = other.chooser.issue(other_attempt);
    let delivery = other
        .chooser
        .read(
            &mut other.vault,
            &other.local,
            other_permit,
            &other_ticket,
            1,
        )
        .expect("read");
    let receipt = delivery.cancel();
    let refused = w
        .chooser
        .record_delivery(&mut w.local, ticket, receipt, AttemptResult::Accepted);
    assert!(refused.is_err());
    drop(permit);
}

#[test]
fn a_permit_for_one_ticket_reads_nothing_for_another() {
    let mut w = World::alice();
    let first = w.next_confirmed("srv-inherit", "ssh", connect());
    let second = w.next("srv-inherit", "ssh", connect());
    let (Next::Ready(a), Next::Ready(b)) = (first, second) else {
        panic!("expected two ready attempts");
    };
    let (permit_a, _ticket_a) = w.chooser.issue(a);
    let (_permit_b, ticket_b) = w.chooser.issue(b);
    let wrong = w
        .chooser
        .read(&mut w.vault, &w.local, permit_a, &ticket_b, w.generation);
    assert_eq!(wrong.err(), Some(VaultError::Stale));
    assert_eq!(w.vault.reads, 0);
}

#[test]
fn nothing_read_before_ready() {
    let mut w = World::alice();
    for (name, access) in [
        ("srv-inherit", "ssh"),
        ("srv-pw", "ssh"),
        ("srv-itemuser", "ssh"),
        ("srv-mismatch", "ssh"),
        ("srv-emerg", "break-glass"),
    ] {
        let _ = w.next(name, access, connect());
        let _ = w.next(name, access, Caller::Reconnect);
    }
    w.vault.locked.insert("vaultwarden".to_owned());
    let _ = w.next("srv-inherit", "ssh", connect());
    assert_eq!(w.vault.reads, 0);
}

// --- Binding in context

#[test]
fn every_bound_field_asks_again() {
    // K1 in context: each part of the target and the place.
    let mut w = World::alice();
    let next = w.next_confirmed("srv-inherit", "ssh", connect());
    assert!(matches!(next, Next::Ready(_)));
    let resource = w.resource("srv-inherit");
    let base = target_of(&resource);
    let changes: Vec<(&str, Target)> = vec![
        (
            "address",
            Target {
                address: "192.0.2.111".to_owned(),
                ..base.clone()
            },
        ),
        (
            "port",
            Target {
                port: 2222,
                ..base.clone()
            },
        ),
        (
            "route",
            Target {
                route: Some(id("eeeeeeee-0005-4000-8000-0000000000e1")),
                ..base.clone()
            },
        ),
        (
            "peer",
            Target {
                peer: Some(leyline_core::Peer::Wireguard {
                    key: format!("peer-{}", String::from_utf8_lossy(&support::made_value())),
                }),
                ..base.clone()
            },
        ),
        (
            "identity",
            Target {
                identity: TargetIdentity::SshHostKey {
                    fingerprint: "SHA256:other".to_owned(),
                },
                ..base.clone()
            },
        ),
    ];
    for (field, target) in changes {
        let next = w.next_to(
            &resource,
            "ssh",
            &target,
            connect(),
            Purpose::Login,
            ConnectionId(1),
        );
        assert!(matches!(next, Next::Confirm { .. }), "{field}: {next:?}");
    }
    // The same workspace opened in another location has its own local
    // state, so the marks observed here do not cover it, and nothing is
    // chosen until that location's state is opened.
    let mut moved = place();
    moved.location = "/synthetic/workspaces/other".to_owned();
    let request = leyline_core::Request {
        resource: &resource,
        access: "ssh",
        target: &base,
        place: &moved,
        observed: &w.observed,
        caller: connect(),
        purpose: Purpose::Login,
        connection: ConnectionId(1),
    };
    let next = w.chooser.next(&w.local, &request, &w.vault, &w.agent);
    assert_refused(&next, &RefusedReason::NotObserved);
    // A slot mapped to another key (K3 in context).
    let mut w = World::alice();
    let next = w.next_confirmed("srv-personal", "ssh", connect());
    assert!(matches!(next, Next::Ready(_)));
    let slot = w.local.login_slots.get_mut("admin").expect("admin");
    slot.methods[0] = key(BOB_KEY);
    w.agent.0.insert(BOB_KEY.to_owned());
    assert!(matches!(
        w.next("srv-personal", "ssh", connect()),
        Next::Confirm { .. }
    ));
}

#[test]
fn metadata_text_flags_and_cuts() {
    let long_user = format!("\u{202E}op\u{200B}s{}", "x".repeat(10_000));
    let mut w = World::alice();
    w.vault.put(vw(BACKUP), Some(&long_user));
    let next = w.next("srv-itemuser", "ssh", connect());
    let Next::Confirm {
        account, binding, ..
    } = next
    else {
        panic!("expected a confirmation, got {next:?}");
    };
    assert!(account.cut && account.suspicious);
    assert_eq!(account.text.chars().count(), MetadataText::MAX_CHARS);
    // The binding keeps the exact name, for comparison.
    assert_eq!(binding.account, long_user);
    let plain = MetadataText::new("ops");
    assert!(!plain.cut && !plain.suspicious);
}

#[test]
fn emergency_account_on_unmarked_entry_is_never_automatic() {
    // S1: the account of `break-glass`, remembered for the normal entry.
    let mut w = World::alice();
    let resource_id = w.workspace.find_resource("srv-emerg").expect("srv-emerg");
    w.local
        .emergency
        .accounts
        .insert(leyline_core::EmergencyAccount {
            resource: resource_id,
            user: "root".to_owned(),
            credential: Some(leyline_core::Credential::Vault { item: vw(ROOT) }),
            slot: None,
        });
    let entry = access_key(&w, "srv-emerg", "ssh");
    w.local.remember(
        entry,
        leyline_core::LocalLogin {
            user: "root".to_owned(),
            mapping: password(vw(ROOT)),
            slot: None,
        },
    );
    assert_refused(
        &w.next("srv-emerg", "ssh", connect()),
        &RefusedReason::EmergencyNeverAutomatic,
    );
    for caller in non_person_callers() {
        assert_refused(
            &w.next("srv-emerg", "ssh", caller),
            &RefusedReason::EmergencyNeverAutomatic,
        );
    }
    // A person who picks it sees the emergency screen.
    let picked = UsableLogin::picked("root", password(vw(ROOT)), LoginOrigin::Picker);
    assert!(matches!(
        w.next("srv-emerg", "ssh", pick(picked, false)),
        Next::ConfirmEmergency { .. }
    ));
    assert_eq!(w.vault.reads, 0);
}

fn access_key(w: &World, name: &str, access: &str) -> leyline_core::AccessKey {
    leyline_core::AccessKey {
        resource: w.workspace.find_resource(name).expect("resource"),
        access: access.to_owned(),
    }
}

// --- Decided on 2026-12-02, after the review of the core's secrets

#[test]
fn an_ssh_password_needs_a_confirmed_host_key() {
    // A password reaches an SSH target only after its host key was
    // confirmed in the same flow. Nothing is read before.
    let mut w = World::bob();
    let resource = w.resource("srv-useronly");
    let mut target = target_of(&resource);
    target.identity = TargetIdentity::NotVerifiable;
    let c = ConnectionId(1);
    w.chooser.type_password(
        c,
        "operator",
        Sealed::from_vec(support::made_value()),
        Instant::now(),
    );
    let refused = |w: &World, login: UsableLogin| {
        let next = w.next_to(
            &resource,
            "ssh",
            &target,
            pick(login, false),
            Purpose::Login,
            c,
        );
        assert!(
            matches!(next, Next::Refused(RefusedReason::HostKeyNotConfirmed)),
            "{next:?}"
        );
    };
    refused(&w, UsableLogin::typed("operator"));
    refused(
        &w,
        UsableLogin::picked("ops", password(vw(OPS)), LoginOrigin::Picker),
    );
    assert_eq!(w.vault.reads, 0);
    // With the host key, the same typed password is ready.
    let next = w.next_to(
        &resource,
        "ssh",
        &target_of(&resource),
        pick(UsableLogin::typed("operator"), false),
        Purpose::Login,
        c,
    );
    assert!(matches!(next, Next::Ready(_)), "{next:?}");
    // A key sends no password: the rule is for passwords.
    let w = World::alice();
    let resource = w.resource("srv-personal");
    let mut target = target_of(&resource);
    target.identity = TargetIdentity::NotVerifiable;
    let next = w.next_to(&resource, "ssh", &target, connect(), Purpose::Login, c);
    assert!(matches!(next, Next::Confirm { .. }), "{next:?}");
}

#[test]
fn a_picked_vault_item_is_used_only_with_its_own_user_name() {
    // The picker never combines one account's user name with another
    // item's password; manual entry is for that.
    let mut w = World::bob();
    let other_name = UsableLogin::picked("root", password(vw(OPS)), LoginOrigin::Picker);
    let next = w.next("srv-useronly", "ssh", pick(other_name, false));
    assert!(
        matches!(
            next,
            Next::Picker {
                reason: PickerReason::ItemUserDiffers,
                ..
            }
        ),
        "{next:?}"
    );
    w.vault.put(vw(BACKUP), None);
    let no_name = UsableLogin::picked("backup", password(vw(BACKUP)), LoginOrigin::Picker);
    let next = w.next("srv-useronly", "ssh", pick(no_name, false));
    assert!(
        matches!(
            next,
            Next::Picker {
                reason: PickerReason::NoUserName,
                ..
            }
        ),
        "{next:?}"
    );
    let own = UsableLogin::picked("ops", password(vw(OPS)), LoginOrigin::Picker);
    let next = w.next("srv-useronly", "ssh", pick(own, false));
    assert!(matches!(next, Next::Confirm { .. }), "{next:?}");
    // A remembered choice whose item now names another user stops too.
    let entry = leyline_core::AccessKey {
        resource: w.workspace.find_resource("srv-useronly").expect("resource"),
        access: "ssh".to_owned(),
    };
    w.local.remember(
        entry,
        leyline_core::LocalLogin {
            user: "root".to_owned(),
            mapping: password(vw(OPS)),
            slot: None,
        },
    );
    let next = w.next("srv-useronly", "ssh", connect());
    assert!(
        matches!(
            next,
            Next::Picker {
                reason: PickerReason::ItemUserDiffers,
                ..
            }
        ),
        "{next:?}"
    );
    assert_eq!(w.vault.reads, 0);
}
