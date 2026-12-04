//! What this computer remembers about emergency access: prototype 5's rows
//! E7 to E12, and the limits after a pull, on copies of the `logins`
//! fixture whose `srv-emerg` changes.

mod support;

use std::fs;
use std::path::{Path, PathBuf};

use leyline_core::model::LoginMethod;
use leyline_core::{
    AccessKey, AttemptResult, Caller, ConnectionId, EmergencyMemory, Limits, LocalLogin,
    LocalState, LocalStateStore, LoginOrigin, MemoryStore, Next, OpenError, PersonAction, Picked,
    PickerReason, Purpose, RefusedReason, StoreKey, UsableLogin, Workspace, open_for_logins,
};
use leyline_sealed::Sealed;
use support::{ROOT, World, connect, password, place, target_of, vw};

const EMERG: &str = "spaces/lab/resources/srv-emerg.yml";

const HEAD: &str = "schema: leyline/v0
kind: resource
id: eeeeeeee-0005-4000-8000-000000000111
name: srv-emerg
type: device
address: 192.0.2.21
access:
  - id: ssh
    protocol: ssh
    login: {account: personal, slot: admin}
";

const ROOT_LOGIN: &str = "    login:
      account: shared
      user: root
      secret: {provider: vaultwarden, item: 33333333-3333-4333-8333-3333333333a4}
";

/// A copy of the fixture whose `srv-emerg` has `entries` after `ssh`.
struct Copy {
    dir: tempfile::TempDir,
    workspace: Workspace,
}

fn copy_tree(from: &Path, to: &Path) {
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

fn with_emerg(entries: &str) -> Copy {
    with_emerg_in(entries, None)
}

/// Like `with_emerg`, and with another workspace id in `leyline.yml` if
/// `id` is given, as a pull could make it.
fn with_emerg_in(entries: &str, id: Option<&str>) -> Copy {
    let dir = tempfile::tempdir().expect("tempdir");
    let source = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/logins");
    copy_tree(&source, dir.path());
    fs::write(dir.path().join(EMERG), format!("{HEAD}{entries}")).expect("write");
    if let Some(id) = id {
        let file = dir.path().join("leyline.yml");
        let text = fs::read_to_string(&file).expect("read");
        let text = text.replace("eeeeeeee-0005-4000-8000-000000000001", id);
        fs::write(file, text).expect("write");
    }
    let workspace = Workspace::open(dir.path(), &Limits::default()).expect("open");
    let report = workspace.check();
    assert!(report.problems.is_empty(), "{:#?}", report.problems);
    Copy { dir, workspace }
}

fn unmarked() -> Copy {
    with_emerg(&format!(
        "  - id: break-glass\n    protocol: ssh\n{ROOT_LOGIN}"
    ))
}

fn moved() -> Copy {
    with_emerg(&format!("  - id: admin-2\n    protocol: ssh\n{ROOT_LOGIN}"))
}

fn root() -> UsableLogin {
    UsableLogin::picked("root", password(vw(ROOT)), LoginOrigin::Picker)
}

fn pick(login: UsableLogin, emergency_confirmed: bool) -> Caller {
    Caller::Person(PersonAction::Pick(Box::new(Picked {
        login,
        remember: false,
        emergency_confirmed,
    })))
}

fn entry(w: &World, access: &str) -> AccessKey {
    AccessKey {
        resource: w.workspace.find_resource("srv-emerg").expect("srv-emerg"),
        access: access.to_owned(),
    }
}

#[track_caller]
fn assert_never_automatic(next: &Next) {
    assert!(
        matches!(next, Next::Refused(RefusedReason::EmergencyNeverAutomatic)),
        "{next:?}"
    );
}

#[test]
fn marks_are_saved_before_logins_are_chosen() {
    let w = World::alice();
    let stored = w
        .store
        .load(&StoreKey::for_place(&place()))
        .expect("load")
        .expect("saved");
    let state = LocalState::decode(&stored, &place()).expect("decode");
    assert!(state.emergency.entries.contains(&entry(&w, "break-glass")));
    assert!(
        state
            .emergency
            .accounts
            .iter()
            .any(|a| a.user == "root" && a.slot.is_none()),
        "{:?}",
        state.emergency.accounts
    );
}

#[test]
fn limits_survive_a_pull_without_explicit_observe() {
    // E7: loaded with the mark, then a pull removes it. The test never
    // calls `observe`: `open_for_logins` is the only way to get the proof
    // that `next` needs.
    let mut w = World::alice();
    let copy = unmarked();
    w.reload(copy.workspace);
    assert_never_automatic(&w.next("srv-emerg", "break-glass", connect()));
    assert_never_automatic(&w.next("srv-emerg", "break-glass", Caller::Reconnect));
    assert_eq!(
        EmergencyMemory::pending_removals(&w.workspace, &w.local),
        vec![entry(&w, "break-glass")]
    );
}

#[test]
fn a_computer_that_opens_the_unmarked_workspace_first_has_no_limits() {
    // ADR 0004: Leyline cannot protect a computer that never saw the mark.
    let copy = unmarked();
    let local = support::alice(&copy.workspace);
    let w = World::with(copy.workspace, &local, support::FakeAgent::alice());
    assert!(w.local.emergency.entries.is_empty());
    assert!(matches!(
        w.next("srv-emerg", "break-glass", connect()),
        Next::Confirm { .. }
    ));
}

#[test]
fn confirmed_removal_waits_until_chosen_again() {
    // E8 and E9.
    let mut w = World::alice();
    w.reload(unmarked().workspace);
    let break_glass = entry(&w, "break-glass");
    assert!(EmergencyMemory::confirm_removed(
        &w.workspace,
        &mut w.local,
        &break_glass
    ));
    assert!(w.local.emergency.entries.is_empty());
    // E8: auto still does not use the account.
    let next = w.next("srv-emerg", "break-glass", connect());
    assert!(
        matches!(
            next,
            Next::Picker {
                reason: PickerReason::ChooseAgain,
                ..
            }
        ),
        "{next:?}"
    );
    // E9: a person chooses it again; then it is an ordinary login.
    let next = w.next_confirmed("srv-emerg", "break-glass", pick(root(), false));
    let (_, used) = w.attempt_logged(next, AttemptResult::Accepted);
    assert_eq!(used, None, "no longer emergency access");
    assert!(w.local.emergency.needs_rechoice.is_empty());
    assert!(matches!(
        w.next("srv-emerg", "break-glass", connect()),
        Next::Ready(_)
    ));
}

#[test]
fn removal_of_a_still_marked_entry_is_refused() {
    let mut w = World::alice();
    let break_glass = entry(&w, "break-glass");
    assert_eq!(
        EmergencyMemory::pending_removals(&w.workspace, &w.local),
        Vec::<AccessKey>::new()
    );
    assert!(!EmergencyMemory::confirm_removed(
        &w.workspace,
        &mut w.local,
        &break_glass
    ));
    assert!(w.local.emergency.entries.contains(&break_glass));
}

#[test]
fn login_moved_to_another_entry_keeps_the_limits() {
    // E10 and E11: the same login on `admin-2`, without the mark, while
    // `break-glass` is gone or renamed.
    let mut w = World::alice();
    w.reload(moved().workspace);
    assert_never_automatic(&w.next("srv-emerg", "admin-2", connect()));
    for caller in [
        Caller::Reconnect,
        Caller::BackgroundRead,
        Caller::Connector,
        Caller::Delegation,
        Caller::ReadGrant,
    ] {
        assert_never_automatic(&w.next("srv-emerg", "admin-2", caller));
    }
    // A person who picks it sees the emergency screen.
    assert!(matches!(
        w.next("srv-emerg", "admin-2", pick(root(), false)),
        Next::ConfirmEmergency { .. }
    ));
    assert_eq!(
        EmergencyMemory::pending_removals(&w.workspace, &w.local),
        vec![entry(&w, "break-glass")]
    );
}

#[test]
fn the_normal_entry_with_the_same_account_is_limited_too() {
    let mut w = World::alice();
    let ssh = entry(&w, "ssh");
    w.local.remember(
        ssh,
        LocalLogin {
            user: "root".to_owned(),
            mapping: password(vw(ROOT)),
            slot: None,
        },
    );
    assert_never_automatic(&w.next("srv-emerg", "ssh", connect()));
}

#[test]
fn a_typed_password_for_the_same_account_is_not_recognised() {
    // E12, a known limit (ADR 0004): a typed password has no reference.
    let mut w = World::alice();
    let resource = w.resource("srv-emerg");
    let target = target_of(&resource);
    let c = ConnectionId(9);
    w.chooser.type_password(
        c,
        "root",
        Sealed::from_vec(support::made_value()),
        std::time::Instant::now(),
    );
    let next = w.next_to(
        &resource,
        "ssh",
        &target,
        pick(UsableLogin::typed("root"), false),
        Purpose::Login,
        c,
    );
    assert!(matches!(next, Next::Ready(_)), "{next:?}");
}

#[test]
fn an_emergency_use_is_recorded_for_the_log() {
    let mut w = World::alice();
    let next = w.next_confirmed("srv-emerg", "break-glass", pick(root(), true));
    let (got, used) = w.attempt_logged(next, AttemptResult::Accepted);
    assert_eq!(got.len(), 1);
    let used = used.expect("a record");
    assert_eq!(used.access, entry(&w, "break-glass"));
    assert_eq!(used.account, "root");
    assert_eq!(used.address, "192.0.2.21");
    assert_eq!(used.port, 22, "the reminder shows the port too");
    assert_eq!(used.method, LoginMethod::Password);
    // A rejected use is not one.
    let next = w.next("srv-emerg", "break-glass", pick(root(), true));
    let (_, used) = w.attempt_logged(next, AttemptResult::Rejected);
    assert_eq!(used, None);
}

#[test]
fn a_personal_login_is_kept_by_slot_and_by_what_it_pointed_to() {
    // Decided on 2026-12-02 (O9): either match keeps the limits.
    let copy = with_emerg(
        "  - id: break-glass\n    protocol: ssh\n    emergency: true\n    login: {account: personal, slot: admin}\n",
    );
    let local = support::alice(&copy.workspace);
    let mut w = World::with(copy.workspace, &local, support::FakeAgent::alice());
    // The normal entry uses the same slot: limited by slot.
    assert_never_automatic(&w.next("srv-emerg", "ssh", connect()));
    // The slot is renamed locally, but points to the same key: limited by
    // what it pointed to.
    let admin = w.local.login_slots.remove("admin").expect("admin");
    w.local.login_slots.insert("ops-admin".to_owned(), admin);
    let ssh = entry(&w, "ssh");
    w.local.remember(
        ssh,
        LocalLogin {
            user: "alice".to_owned(),
            mapping: support::key(support::ALICE_KEY),
            slot: Some("ops-admin".to_owned()),
        },
    );
    assert_never_automatic(&w.next("srv-emerg", "ssh", connect()));
}

#[test]
fn a_changed_or_removed_slot_keeps_its_emergency_limits() {
    // ADR 0004: the slot name and what it pointed to are both remembered,
    // and either keeps the limits; the mark only adds limits.
    let copy = with_emerg(
        "  - id: break-glass\n    protocol: ssh\n    emergency: true\n    login: {account: personal, slot: admin}\n",
    );
    let path = copy.dir.path().to_path_buf();
    let local = support::alice(&copy.workspace);
    let mut w = World::with(copy.workspace, &local, support::FakeAgent::alice());
    assert_never_automatic(&w.next("srv-emerg", "ssh", connect()));
    // Another user name and another key: still recognised, by slot and by
    // the new account, which is remembered too.
    let other = leyline_core::SlotLogin {
        user: "alice2".to_owned(),
        methods: vec![support::key(support::SLOT_OLD_KEY)],
        preferred: None,
    };
    w.local
        .set_login_slot("admin", other.clone())
        .expect("valid");
    assert_never_automatic(&w.next("srv-emerg", "ssh", connect()));
    let resource = w.workspace.find_resource("srv-emerg").expect("srv-emerg");
    assert!(
        w.local
            .emergency
            .accounts
            .iter()
            .any(|a| a.resource == resource
                && a.user == "alice2"
                && a.slot.as_deref() == Some("admin"))
    );
    // Removed and set up again: the limits never went.
    let before = w.local.emergency.clone();
    w.local.remove_login_slot("admin");
    assert_eq!(w.local.emergency, before);
    w.local.set_login_slot("admin", other).expect("valid");
    assert_never_automatic(&w.next("srv-emerg", "ssh", connect()));
    // A resource's own login for the slot is recognised there too.
    w.local
        .set_separate_login(
            "admin",
            &resource,
            leyline_core::SlotLogin {
                user: "alice3".to_owned(),
                methods: vec![support::key(support::SLOT_KEY)],
                preferred: None,
            },
        )
        .expect("valid");
    assert_never_automatic(&w.next("srv-emerg", "ssh", connect()));
    // After saving and loading again, the same.
    w.reload(Workspace::open(&path, &Limits::default()).expect("open"));
    assert_never_automatic(&w.next("srv-emerg", "ssh", connect()));
}

#[test]
fn opening_another_workspace_or_an_unreadable_state_fails() {
    let w = World::alice();
    let mut store = MemoryStore::new();
    let mut other = place();
    other.id = support::id("eeeeeeee-0005-4000-8000-0000000000ff");
    store.put(
        &StoreKey::for_place(&other),
        LocalState::new(other.clone()).encode(),
    );
    assert_eq!(
        open_for_logins(&mut store, &w.workspace, &other, 1).err(),
        Some(OpenError::OtherWorkspace)
    );
    let mut damaged = MemoryStore::new();
    damaged.put(&StoreKey::for_place(&place()), b"{".to_vec());
    assert!(matches!(
        open_for_logins(&mut damaged, &w.workspace, &place(), 1),
        Err(OpenError::Unreadable(_))
    ));
}

#[test]
fn a_removed_resource_is_a_pending_removal() {
    let mut w = World::alice();
    let dir = tempfile::tempdir().expect("tempdir");
    let source = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/logins");
    copy_tree(&source, dir.path());
    fs::remove_file(dir.path().join(EMERG)).expect("remove");
    let workspace = Workspace::open(dir.path(), &Limits::default()).expect("open");
    let break_glass = entry(&w, "break-glass");
    w.reload(workspace);
    assert_eq!(
        EmergencyMemory::pending_removals(&w.workspace, &w.local),
        vec![break_glass.clone()]
    );
    assert!(EmergencyMemory::confirm_removed(
        &w.workspace,
        &mut w.local,
        &break_glass
    ));
    assert!(w.local.emergency.accounts.is_empty());
    assert!(!w.local.emergency.needs_rechoice.is_empty());
}

// --- A changed workspace id, mode or location (review B1)

const NEW_ID: &str = "eeeeeeee-0005-4000-8000-0000000000b1";

fn unmarked_with_id(id: &str) -> Copy {
    with_emerg_in(
        &format!("  - id: break-glass\n    protocol: ssh\n{ROOT_LOGIN}"),
        Some(id),
    )
}

#[test]
fn a_pull_that_changes_the_workspace_id_keeps_the_limits() {
    // The reviewer's scenario: the mark is remembered, then one pull
    // removes it and changes the workspace id. The state must not start
    // empty: the limits, stops and needs-rechoice records stay, and every
    // binding is dropped, so nothing is used without a person.
    let mut w = World::alice();
    let ssh = entry(&w, "ssh");
    w.local.stop(ssh.clone());
    assert!(matches!(
        w.next_confirmed("srv-personal", "ssh", connect()),
        Next::Ready(_)
    ));
    assert!(!w.local.bindings.is_empty());
    let mut changed = place();
    changed.id = support::id(NEW_ID);
    let from = w.reload_at(unmarked_with_id(NEW_ID).workspace, &changed);
    assert_eq!(from, Some(place()));
    assert_eq!(w.local.workspace, changed);
    assert!(
        w.local
            .emergency
            .entries
            .contains(&entry(&w, "break-glass"))
    );
    assert!(w.local.is_stopped(&ssh));
    assert!(w.local.bindings.is_empty(), "bindings name the old place");
    assert_never_automatic(&w.next("srv-emerg", "break-glass", connect()));
    assert_never_automatic(&w.next("srv-emerg", "break-glass", Caller::Reconnect));
    // A person's connect elsewhere asks again: the binding was dropped.
    assert!(matches!(
        w.next("srv-personal", "ssh", connect()),
        Next::Confirm { .. }
    ));
    // Saved at once under the same item: a later load is ready, with the
    // limits.
    let stored = w
        .store
        .load(&StoreKey::for_place(&changed))
        .expect("load")
        .expect("saved");
    let state = LocalState::decode(&stored, &changed).expect("decode");
    assert!(state.emergency.entries.contains(&entry(&w, "break-glass")));
}

#[test]
fn a_mode_change_keeps_the_limits() {
    let mut w = World::alice();
    let mut git = place();
    git.mode = leyline_core::WorkspaceMode::Git;
    let from = w.reload_at(unmarked().workspace, &git);
    assert_eq!(from, Some(place()));
    assert_never_automatic(&w.next("srv-emerg", "break-glass", connect()));
}

#[test]
fn a_moved_folder_keeps_the_limits() {
    let mut w = World::alice();
    let mut moved_to = place();
    moved_to.location = "/synthetic/workspaces/moved".to_owned();
    let from = w.reload_at(unmarked().workspace, &moved_to);
    assert_eq!(from, Some(place()));
    assert_eq!(w.local.workspace, moved_to);
    assert_never_automatic(&w.next("srv-emerg", "break-glass", connect()));
    // Opened again where it is now: ready, nothing carried.
    let again = open_for_logins(&mut w.store, &w.workspace, &moved_to, 9).expect("open");
    assert_eq!(again.carried_from, None);
    assert!(
        again
            .local
            .emergency
            .entries
            .contains(&entry(&w, "break-glass"))
    );
}

#[test]
fn a_moved_folder_whose_id_also_changed_starts_empty() {
    // The limit the threat model names: with both the location and the id
    // changed before it is opened again, nothing ties the two together.
    let mut w = World::alice();
    let mut elsewhere = place();
    elsewhere.location = "/synthetic/workspaces/elsewhere".to_owned();
    elsewhere.id = support::id(NEW_ID);
    let from = w.reload_at(unmarked_with_id(NEW_ID).workspace, &elsewhere);
    assert_eq!(from, None);
    assert!(w.local.emergency.entries.is_empty());
}

#[test]
fn an_unreadable_record_of_a_moved_workspace_is_unknown_never_empty() {
    let w = World::alice();
    let mut store = w.store.clone();
    store.put(
        &StoreKey::for_workspace_id(&place().id),
        b"not an item name".to_vec(),
    );
    let mut moved_to = place();
    moved_to.location = "/synthetic/workspaces/moved".to_owned();
    assert!(matches!(
        open_for_logins(&mut store, &w.workspace, &moved_to, 2),
        Err(OpenError::Unreadable(_))
    ));
}
