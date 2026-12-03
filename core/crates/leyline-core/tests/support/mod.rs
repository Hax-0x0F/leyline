//! Shared test data for the login tests: the synthetic `logins` fixture
//! (prototype 5's workspace in schema v0), two people's local state, a fake
//! vault that counts every value it gives out, a fake agent, and a sink.
//!
//! Values are made at run time from a counter, never written in the tests.

#![allow(dead_code, reason = "each test file uses part of the shared support")]

use std::collections::{BTreeMap, BTreeSet};
use std::io;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};

use leyline_core::model::{Id, LoginMethod, SecretRef};
use leyline_core::{
    AgentView, Caller, ConnectionId, EmergencyUse, KeySlot, Limits, LocalLogin, LocalState,
    LoginChooser, LoginSlot, MemoryStore, MethodMapping, MethodsOn, Next, Observed, PersonAction,
    Purpose, RefState, Request, ResolvedResource, StoreKey, StoredVersion, Target, TargetIdentity,
    Vault, VaultError, VaultItem, VaultView, Workspace, WorkspaceMode, WorkspacePlace,
    open_for_logins, save_local_state,
};
use leyline_sealed::{Delivery, Permit, Sealed, TargetId, TargetSink};

pub const WORKSPACE: &str = "eeeeeeee-0005-4000-8000-000000000001";
pub const SPACE_LAB: &str = "eeeeeeee-0005-4000-8000-000000000010";
pub const SPACE_BARE: &str = "eeeeeeee-0005-4000-8000-000000000020";

pub const OPS: &str = "33333333-3333-4333-8333-3333333333a1";
pub const SERVICE: &str = "33333333-3333-4333-8333-3333333333a2";
pub const BACKUP: &str = "33333333-3333-4333-8333-3333333333a3";
pub const ROOT: &str = "33333333-3333-4333-8333-3333333333a4";
pub const BOB_PW: &str = "33333333-3333-4333-8333-3333333333b1";
pub const ALICE_PW: &str = "44444444-4444-4444-8444-4444444444a1";

pub const ALICE_KEY: &str = "SHA256:YWxpY2Uta2V5LXN5bnRoZXRpYy0wMDAwMDAwMDAwMDAwMDA";
pub const ALICE_OLD_KEY: &str = "SHA256:YWxpY2Utb2xkLWtleS1zeW50aGV0aWMtMDAwMDAwMDAwMDA";
/// Keys with fingerprints in the schema's form (`SHA256:` and 43 characters
/// of base64), for slots that a person writes through the core's checks.
pub const SLOT_KEY: &str = "SHA256:c2xvdC1rZXktc3ludGhldGljLTAwMDAwMDAwMDAwMDA";
pub const SLOT_OLD_KEY: &str = "SHA256:c2xvdC1vbGQta2V5LXN5bnRoZXRpYy0wMDAwMDAwMDA";
pub const BOB_KEY: &str = "SHA256:Ym9iLWtleS1zeW50aGV0aWMtMDAwMDAwMDAwMDAwMDAwMDA";

pub fn id(text: &str) -> Id {
    Id(text.to_owned())
}

pub fn workspace() -> Workspace {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/logins");
    Workspace::open(&path, &Limits::default()).expect("open the logins fixture")
}

pub fn resource(workspace: &Workspace, name: &str) -> ResolvedResource {
    let id = workspace.find_resource(name).expect("find");
    workspace.resolve_resource(&id).expect("resolve")
}

pub fn place() -> WorkspacePlace {
    WorkspacePlace {
        id: id(WORKSPACE),
        mode: WorkspaceMode::Folder,
        location: "/synthetic/workspaces/logins".to_owned(),
    }
}

pub fn vw(item: &str) -> VaultItem {
    VaultItem::new(SecretRef::Vaultwarden {
        item: id(item),
        field: None,
    })
    .expect("a vault item")
}

pub fn kdbx(database: &str, entry: &str) -> VaultItem {
    VaultItem::new(SecretRef::Keepass {
        database: database.to_owned(),
        entry: id(entry),
        field: None,
    })
    .expect("a vault item")
}

pub fn key(fingerprint: &str) -> MethodMapping {
    MethodMapping::Key {
        fingerprint: fingerprint.to_owned(),
    }
}

pub fn password(item: VaultItem) -> MethodMapping {
    MethodMapping::Password { item }
}

/// alice: slot `admin` with her key (preferred) and a KDBX password, the
/// password preferred on `srv-space`; `personal-key` is her key; her default
/// for the space `bare` is her key.
pub fn alice(workspace: &Workspace) -> LocalState {
    let mut local = LocalState::new(place());
    let srv_space = workspace.find_resource("srv-space").expect("srv-space");
    local.login_slots.insert(
        "admin".to_owned(),
        LoginSlot {
            user: "alice".to_owned(),
            methods: vec![key(ALICE_KEY), password(kdbx("own", ALICE_PW))],
            preferred: Some(LoginMethod::Key),
            per_resource: BTreeMap::from([(srv_space, LoginMethod::Password)]),
            sudo: None,
            resources: BTreeMap::new(),
        },
    );
    local.key_slots.insert(
        "personal-key".to_owned(),
        KeySlot::Key {
            fingerprint: ALICE_KEY.to_owned(),
        },
    );
    local.space_defaults.insert(
        id(SPACE_BARE),
        LocalLogin {
            user: "alice".to_owned(),
            mapping: key(ALICE_KEY),
            slot: None,
        },
    );
    local
}

/// bob: slot `admin` with only a Vaultwarden password; `personal-key` is his
/// key; no local defaults.
pub fn bob() -> LocalState {
    let mut local = LocalState::new(place());
    local.login_slots.insert(
        "admin".to_owned(),
        LoginSlot {
            user: "bob".to_owned(),
            methods: vec![password(vw(BOB_PW))],
            preferred: Some(LoginMethod::Password),
            per_resource: BTreeMap::new(),
            sudo: None,
            resources: BTreeMap::new(),
        },
    );
    local.key_slots.insert(
        "personal-key".to_owned(),
        KeySlot::Key {
            fingerprint: BOB_KEY.to_owned(),
        },
    );
    local
}

static NEXT_VALUE: AtomicU64 = AtomicU64::new(1);

/// A value made at run time, never written in a test.
pub fn made_value() -> Vec<u8> {
    let n = NEXT_VALUE.fetch_add(1, Ordering::Relaxed);
    format!("synthetic-{n:016x}-{}", std::process::id()).into_bytes()
}

/// One item in the fake vault.
#[derive(Clone, Debug)]
pub struct FakeItem {
    pub state: RefState,
    pub value: Vec<u8>,
}

/// A vault that gives metadata freely and counts every value it seals.
#[derive(Debug, Default)]
pub struct FakeVault {
    pub items: BTreeMap<VaultItem, FakeItem>,
    pub locked: BTreeSet<String>,
    pub reads: usize,
}

impl FakeVault {
    /// The items that the fixture's people and shared logins use.
    pub fn with_fixture_items() -> FakeVault {
        let mut vault = FakeVault::default();
        for (item, user) in [
            (vw(OPS), "ops"),
            (vw(SERVICE), "service"),
            (vw(BACKUP), "backup"),
            (vw(ROOT), "root"),
            (vw(BOB_PW), "bob"),
            (kdbx("own", ALICE_PW), "alice"),
        ] {
            vault.put(item, Some(user));
        }
        vault
    }

    pub fn put(&mut self, item: VaultItem, user: Option<&str>) {
        self.items.insert(
            item,
            FakeItem {
                state: RefState::Ok {
                    user: user.map(str::to_owned),
                },
                value: made_value(),
            },
        );
    }

    pub fn set_state(&mut self, item: &VaultItem, state: RefState) {
        self.items.get_mut(item).expect("a fixture item").state = state;
    }

    pub fn value(&self, item: &VaultItem) -> Vec<u8> {
        self.items[item].value.clone()
    }

    fn database(item: &VaultItem) -> String {
        match item.reference() {
            SecretRef::Keepass { database, .. } => format!("kdbx:{database}"),
            _ => "vaultwarden".to_owned(),
        }
    }
}

impl VaultView for FakeVault {
    fn state(&self, item: &VaultItem) -> RefState {
        if self.locked.contains(&FakeVault::database(item)) {
            return RefState::Locked;
        }
        self.items
            .get(item)
            .map_or(RefState::Missing, |i| i.state.clone())
    }
}

impl Vault for FakeVault {
    fn read(&mut self, permit: Permit, item: &VaultItem) -> Result<Delivery, VaultError> {
        match self.state(item) {
            RefState::Ok { .. } => {}
            RefState::Locked => return Err(VaultError::Locked),
            RefState::Deleted => return Err(VaultError::Deleted),
            RefState::Ambiguous => return Err(VaultError::Ambiguous),
            RefState::Missing => return Err(VaultError::Missing),
            RefState::NotMapped | RefState::Unavailable => return Err(VaultError::Unavailable),
        }
        self.reads += 1;
        Ok(Delivery::seal(permit, Sealed::from_vec(self.value(item))))
    }
}

/// The keys in a fake agent.
#[derive(Debug, Default)]
pub struct FakeAgent(pub BTreeSet<String>);

impl FakeAgent {
    pub fn of(keys: &[&str]) -> FakeAgent {
        FakeAgent(keys.iter().map(|k| (*k).to_owned()).collect())
    }

    pub fn alice() -> FakeAgent {
        FakeAgent::of(&[ALICE_KEY, ALICE_OLD_KEY, SLOT_KEY, SLOT_OLD_KEY])
    }

    pub fn bob() -> FakeAgent {
        FakeAgent::of(&[BOB_KEY])
    }
}

impl AgentView for FakeAgent {
    fn has_key(&self, fingerprint: &str) -> bool {
        self.0.contains(fingerprint)
    }
}

/// A sink for one target that keeps what it got, so a test can compare it.
#[derive(Debug)]
pub struct Sink {
    pub target: TargetId,
    pub got: Vec<Vec<u8>>,
}

impl Sink {
    pub fn new(target: TargetId) -> Sink {
        Sink {
            target,
            got: Vec::new(),
        }
    }
}

impl TargetSink for Sink {
    fn target(&self) -> TargetId {
        self.target
    }

    fn accept(&mut self, value: &[u8]) -> io::Result<()> {
        self.got.push(value.to_vec());
        Ok(())
    }
}

/// The target as its checks found it: the resource's address, port 22 and
/// a host key named after the resource.
pub fn target_of(resource: &ResolvedResource) -> Target {
    let address = resource
        .access
        .iter()
        .find_map(|a| match &a.host {
            leyline_core::Resolved::Set { value, .. } => Some(value.clone()),
            _ => None,
        })
        .unwrap_or_default();
    Target {
        address,
        port: 22,
        route: None,
        peer: None,
        identity: TargetIdentity::SshHostKey {
            fingerprint: format!("SHA256:host-{}", resource.name),
        },
    }
}

pub fn connect() -> Caller {
    Caller::Person(PersonAction::Connect)
}

/// One person (or another caller) working in the fixture.
pub struct World {
    pub workspace: Workspace,
    pub local: LocalState,
    pub vault: FakeVault,
    pub agent: FakeAgent,
    pub chooser: LoginChooser,
    pub generation: u64,
    pub store: MemoryStore,
    pub version: StoredVersion,
    pub observed: Observed,
}

impl World {
    /// A person's world: their local state is stored, then opened for
    /// logins with the fixture, as the app does after loading a workspace.
    pub fn with(workspace: Workspace, local: &LocalState, agent: FakeAgent) -> World {
        let mut store = MemoryStore::new();
        store.put(&StoreKey::for_place(&place()), local.encode());
        let opened = open_for_logins(&mut store, &workspace, &place(), 1).expect("open");
        World {
            workspace,
            local: opened.local,
            vault: FakeVault::with_fixture_items(),
            agent,
            chooser: LoginChooser::new(MethodsOn::default()),
            generation: 1,
            store,
            version: opened.version,
            observed: opened.observed,
        }
    }

    pub fn alice() -> World {
        let workspace = workspace();
        let local = alice(&workspace);
        World::with(workspace, &local, FakeAgent::alice())
    }

    pub fn bob() -> World {
        World::with(workspace(), &bob(), FakeAgent::bob())
    }

    /// Saves local state, then loads `workspace` as a new generation, as
    /// after a pull.
    pub fn reload(&mut self, workspace: Workspace) {
        self.version = save_local_state(&mut self.store, &self.local, self.version).expect("save");
        self.generation += 1;
        let opened =
            open_for_logins(&mut self.store, &workspace, &place(), self.generation).expect("open");
        self.workspace = workspace;
        self.local = opened.local;
        self.version = opened.version;
        self.observed = opened.observed;
    }

    /// Like `reload`, with the workspace at `place`: its id or mode
    /// changed, or it moved. Returns where the state was carried from.
    pub fn reload_at(
        &mut self,
        workspace: Workspace,
        place: &WorkspacePlace,
    ) -> Option<WorkspacePlace> {
        self.version = save_local_state(&mut self.store, &self.local, self.version).expect("save");
        self.generation += 1;
        let opened =
            open_for_logins(&mut self.store, &workspace, place, self.generation).expect("open");
        self.workspace = workspace;
        self.local = opened.local;
        self.version = opened.version;
        self.observed = opened.observed;
        opened.carried_from
    }

    pub fn resource(&self, name: &str) -> ResolvedResource {
        resource(&self.workspace, name)
    }

    /// The next step for `name`/`access`, with `caller`, to the resource's
    /// usual target.
    pub fn next(&self, name: &str, access: &str, caller: Caller) -> Next {
        let resource = self.resource(name);
        let target = target_of(&resource);
        self.next_to(
            &resource,
            access,
            &target,
            caller,
            Purpose::Login,
            ConnectionId(1),
        )
    }

    pub fn next_to(
        &self,
        resource: &ResolvedResource,
        access: &str,
        target: &Target,
        caller: Caller,
        purpose: Purpose,
        connection: ConnectionId,
    ) -> Next {
        let place = self.local.workspace.clone();
        let request = Request {
            resource,
            access,
            target,
            place: &place,
            observed: &self.observed,
            caller,
            purpose,
            connection,
        };
        self.chooser
            .next(&self.local, &request, &self.vault, &self.agent)
    }

    /// Like `next`, and when a person is asked to confirm a binding, they
    /// confirm it once and the step is asked again.
    pub fn next_confirmed(&mut self, name: &str, access: &str, caller: Caller) -> Next {
        match self.next(name, access, caller.clone()) {
            Next::Confirm { binding, .. } => {
                self.local.confirm_binding(binding).expect("same workspace");
                self.next(name, access, caller)
            }
            other => other,
        }
    }

    /// Sends a ready attempt: a vault value through a delivery into a sink
    /// for its target, or a key with no value. Records `result`, and returns
    /// what the sink got.
    pub fn attempt(&mut self, next: Next, result: leyline_core::AttemptResult) -> Vec<Vec<u8>> {
        self.attempt_logged(next, result).0
    }

    /// Like `attempt`, with the record of an emergency use.
    pub fn attempt_logged(
        &mut self,
        next: Next,
        result: leyline_core::AttemptResult,
    ) -> (Vec<Vec<u8>>, Option<EmergencyUse>) {
        let Next::Ready(attempt) = next else {
            panic!("expected a ready attempt, got {next:?}");
        };
        let (permit, ticket) = self.chooser.issue(attempt);
        let mut sink = Sink::new(ticket.target());
        match ticket.attempt().login().mapping {
            Some(MethodMapping::Password { .. }) => {
                let delivery = self
                    .chooser
                    .read(
                        &mut self.vault,
                        &self.local,
                        permit,
                        &ticket,
                        self.generation,
                    )
                    .expect("read");
                let receipt = delivery.deliver(&mut sink);
                let used = self
                    .chooser
                    .record_delivery(&mut self.local, ticket, receipt, result)
                    .expect("this chooser's receipt");
                (sink.got, used)
            }
            Some(_) => {
                let used = self
                    .chooser
                    .record_without_value(&mut self.local, permit, ticket, result)
                    .expect("no value to send");
                (sink.got, used)
            }
            None => panic!("a typed password goes through typed_delivery"),
        }
    }
}
