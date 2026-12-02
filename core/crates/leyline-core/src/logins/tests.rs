//! Rules that need an approved plan, which only the core can make: E3 and
//! E6 of prototype 5.

use std::path::PathBuf;

use super::*;
use crate::Workspace;
use crate::binding::WorkspaceMode;
use crate::limits::Limits;

struct Vaults;

impl VaultView for Vaults {
    fn state(&self, _: &VaultItem) -> RefState {
        RefState::Ok {
            user: Some("root".to_owned()),
        }
    }
}

struct NoKeys;

impl AgentView for NoKeys {
    fn has_key(&self, _: &str) -> bool {
        false
    }
}

fn setup() -> (ResolvedResource, Target, WorkspacePlace) {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/logins");
    let workspace = Workspace::open(&path, &Limits::default()).expect("open");
    let id = workspace.find_resource("srv-emerg").expect("find");
    let resource = workspace.resolve_resource(&id).expect("resolve");
    let target = Target {
        address: "192.0.2.21".to_owned(),
        port: 22,
        route: None,
        peer: None,
        identity: TargetIdentity::SshHostKey {
            fingerprint: "SHA256:host-srv-emerg".to_owned(),
        },
    };
    let place = WorkspacePlace {
        id: Id("eeeeeeee-0005-4000-8000-000000000001".to_owned()),
        mode: WorkspaceMode::Folder,
        location: "/synthetic/workspaces/logins".to_owned(),
    };
    (resource, target, place)
}

fn step(local: &LocalState, caller: Caller) -> Next {
    let (resource, target, place) = setup();
    let observed = Observed::for_tests(place.clone(), 1);
    let request = Request {
        resource: &resource,
        access: "break-glass",
        target: &target,
        place: &place,
        observed: &observed,
        caller,
        purpose: Purpose::Login,
        connection: ConnectionId(1),
    };
    LoginChooser::default().next(local, &request, &Vaults, &NoKeys)
}

/// The binding that a person confirmed when they used the account once.
fn confirmed_once() -> LocalState {
    let (_, _, place) = setup();
    let mut local = LocalState::new(place);
    let Next::Confirm { binding, .. } = step(
        &local,
        Caller::Person(PersonAction::Pick(Box::new(Picked {
            login: UsableLogin::picked(
                "root",
                MethodMapping::Password {
                    item: VaultItem::new(SecretRef::Vaultwarden {
                        item: Id("33333333-3333-4333-8333-3333333333a4".to_owned()),
                        field: None,
                    })
                    .expect("item"),
                },
                LoginOrigin::Picker,
            ),
            remember: false,
            emergency_confirmed: true,
        }))),
    ) else {
        panic!("expected a confirmation");
    };
    local.confirm_binding(binding).expect("same workspace");
    local
}

#[test]
fn plan_without_the_emergency_account_cannot_use_it() {
    // E3
    let local = confirmed_once();
    let next = step(&local, Caller::Plan(ApprovedPlan::approved(false)));
    assert!(
        matches!(next, Next::Refused(RefusedReason::EmergencyNeverAutomatic)),
        "{next:?}"
    );
}

#[test]
fn plan_that_shows_the_emergency_account_can_use_it() {
    // E6
    let local = confirmed_once();
    let next = step(&local, Caller::Plan(ApprovedPlan::approved(true)));
    let Next::Ready(attempt) = next else {
        panic!("expected a ready attempt, got {next:?}");
    };
    assert!(attempt.emergency());
    assert_eq!(attempt.login().user, "root");
}

#[test]
fn plan_still_needs_a_person_for_an_unbound_use() {
    let (_, _, place) = setup();
    let local = LocalState::new(place);
    let next = step(&local, Caller::Plan(ApprovedPlan::approved(true)));
    assert!(
        matches!(
            next,
            Next::Refused(RefusedReason::NeedsPerson(PersonStep::Confirm))
        ),
        "{next:?}"
    );
}
