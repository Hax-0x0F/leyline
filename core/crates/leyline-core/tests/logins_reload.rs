//! A reload of the workspace while logins are open (issue #79): a reload
//! that changes nothing keeps the generation, so an attempt chosen before
//! it goes on; a change to anything that decides what is sent, or where,
//! starts a new generation, and the attempt sends nothing.
//!
//! Permits and tickets need feature `vault`, as in `tests/logins.rs`.

#![cfg(feature = "vault")]

mod support;

use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::Instant;

use leyline_core::model::{Kind, Protocol};
use leyline_core::{
    AttemptResult, Caller, ConnectionId, Limits, LoginChooser, LoginSlot, Next, Opened,
    PersonAction, Picked, Purpose, ResolvedResource, Target, TargetIdentity, UsableLogin,
    VaultError, Workspace, save_local_state,
};
use leyline_sealed::Sealed;
use support::{FakeAgent, OPS, Sink, World, connect, password, vw};

/// A route that no entry uses yet, added to every copy.
const ROUTE: &str = "spaces/lab/routes/lab-direct.yml";
const ROUTE_ID: &str = "eeeeeeee-0005-4000-8000-000000000031";
const ROUTE_YAML: &str = "schema: leyline/v0\nkind: route\nid: eeeeeeee-0005-4000-8000-000000000031\nname: Lab direct\ntype: direct\n";
const PW: &str = "spaces/lab/resources/srv-pw.yml";
const DESK: &str = "spaces/lab/resources/srv-desk.yml";
const EMERG: &str = "spaces/lab/resources/srv-emerg.yml";
const RACK: &str = "spaces/lab/locations/rack-a.yml";
const PW_LOGIN: &str = "    login: {account: personal, slot: admin, method: password}\n";
const HOST_KEY: &str = "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";
const TLS_KEY: &str = "sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";

/// A copy of the `logins` fixture that a test may change.
struct Copy {
    dir: tempfile::TempDir,
}

impl Copy {
    fn new() -> Copy {
        let dir = tempfile::tempdir().expect("tempdir");
        let source = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/logins");
        copy_tree(&source, dir.path());
        let copy = Copy { dir };
        copy.write(ROUTE, ROUTE_YAML);
        copy
    }

    fn open(&self) -> Workspace {
        let workspace = Workspace::open(self.dir.path(), &Limits::default()).expect("open");
        let report = workspace.check();
        assert!(report.problems.is_empty(), "{:#?}", report.problems);
        workspace
    }

    fn write(&self, file: &str, text: &str) {
        let path = self.dir.path().join(file);
        fs::create_dir_all(path.parent().expect("parent")).expect("mkdir");
        fs::write(path, text).expect("write");
    }

    /// Replaces `from` with `to` in `file`, which must have it.
    fn edit(&self, file: &str, from: &str, to: &str) {
        let path = self.dir.path().join(file);
        let text = fs::read_to_string(&path).expect("read");
        assert!(text.contains(from), "{file} has no {from:?}");
        fs::write(&path, text.replacen(from, to, 1)).expect("write");
    }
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

fn alice_in(copy: &Copy) -> World {
    let workspace = copy.open();
    let local = support::alice(&workspace);
    World::with(workspace, &local, FakeAgent::alice())
}

fn bob_in(copy: &Copy) -> World {
    World::with(copy.open(), &support::bob(), FakeAgent::bob())
}

/// Reloads `after` as the shell does after a write: local state is saved,
/// then `LoginChooser::reload_workspace` decides the generation. Returns
/// whether it was kept.
fn reload(w: &mut World, after: Workspace) -> bool {
    w.version = save_local_state(&mut w.store, &w.local, w.version).expect("save");
    let mut opened = Opened {
        local: w.local.clone(),
        version: w.version,
        observed: w.observed.clone(),
        carried_from: None,
    };
    let next = w.generation + 1;
    let kept =
        LoginChooser::reload_workspace(&mut w.store, &mut opened, &w.workspace, &after, || next)
            .expect("reload");
    w.workspace = after;
    w.local = opened.local;
    w.version = opened.version;
    w.observed = opened.observed;
    w.generation = w.observed.generation();
    kept
}

/// Every resource of `w`'s workspace and each of its access entries.
fn entries(w: &World) -> Vec<(ResolvedResource, String)> {
    let mut found = Vec::new();
    for document in w.workspace.documents() {
        let Some(file) = document.object_file() else {
            continue;
        };
        if file.kind != Some(Kind::Resource) {
            continue;
        }
        let id = leyline_core::model::Id(file.id().expect("id").to_owned());
        let resource = w.workspace.resolve_resource(&id).expect("resolve");
        for access in &resource.access {
            found.push((resource.clone(), access.id.clone()));
        }
    }
    assert!(found.len() > 20, "the fixture has many entries");
    found
}

/// The target the checks found for `access` of `resource`: its address,
/// and a host key for SSH or a TLS key for web and RDP.
fn checked_target(resource: &ResolvedResource, access: &str) -> Target {
    let mut target = support::target_of(resource);
    let entry = resource
        .access
        .iter()
        .find(|a| a.id == access)
        .expect("entry");
    target.identity = match entry.protocol {
        Protocol::Ssh | Protocol::Sftp => TargetIdentity::SshHostKey {
            fingerprint: HOST_KEY.to_owned(),
        },
        Protocol::Web | Protocol::Rdp => TargetIdentity::TlsSpki {
            hash: TLS_KEY.to_owned(),
        },
        _ => TargetIdentity::NotVerifiable,
    };
    target
}

fn callers() -> [Caller; 3] {
    [
        connect(),
        Caller::Person(PersonAction::TryAgain),
        Caller::Reconnect,
    ]
}

/// Every entry's next step for each caller, as text: a ready attempt
/// shows its generation.
fn steps(w: &World) -> Vec<String> {
    let mut seen = Vec::new();
    for (resource, access) in entries(w) {
        let target = checked_target(&resource, &access);
        for caller in callers() {
            let next = w.next_to(
                &resource,
                &access,
                &target,
                caller.clone(),
                Purpose::Login,
                ConnectionId(1),
            );
            seen.push(format!("{} {access} {caller:?}: {next:?}", resource.name));
        }
    }
    seen
}

/// Confirms each binding that an entry asks for, so that many steps are
/// ready attempts.
fn confirm_all(w: &mut World) {
    for (resource, access) in entries(w) {
        let target = checked_target(&resource, &access);
        let next = w.next_to(
            &resource,
            &access,
            &target,
            connect(),
            Purpose::Login,
            ConnectionId(1),
        );
        if let Next::Confirm { binding, .. } = next {
            w.local.confirm_binding(binding).expect("same workspace");
        }
    }
}

/// srv-inherit's shared `ops` password from the vault, confirmed and
/// ready: a ticket and its permit.
fn vault_attempt(w: &mut World) -> (leyline_sealed::Permit, leyline_core::AttemptTicket) {
    let next = w.next_confirmed("srv-inherit", "ssh", connect());
    let Next::Ready(attempt) = next else {
        panic!("expected a ready attempt, got {next:?}");
    };
    w.chooser.issue(attempt)
}

/// A password typed for srv-useronly on connection 7, ready.
fn typed_attempt(w: &mut World) -> (leyline_sealed::Permit, leyline_core::AttemptTicket) {
    let resource = w.resource("srv-useronly");
    let target = support::target_of(&resource);
    w.chooser.type_password(
        ConnectionId(7),
        "operator",
        Sealed::from_vec(support::made_value()),
        Instant::now(),
    );
    let next = w.next_to(
        &resource,
        "ssh",
        &target,
        Caller::Person(PersonAction::Pick(Box::new(Picked {
            login: UsableLogin::typed("operator"),
            remember: false,
            emergency_confirmed: false,
        }))),
        Purpose::Login,
        ConnectionId(7),
    );
    let Next::Ready(attempt) = next else {
        panic!("expected a ready attempt, got {next:?}");
    };
    w.chooser.issue(attempt)
}

/// Writes that change nothing a login reads: a note, and a fact before
/// srv-pw's entries, which moves every line of its access values.
fn unrelated_writes(copy: &Copy) {
    copy.write(
        "spaces/lab/notes/maintenance.md",
        "# Maintenance\n\nThe rack was cleaned.\n",
    );
    copy.edit(PW, "access:\n", "facts:\n  rack-unit: 4\naccess:\n");
}

#[test]
fn a_reload_that_changes_nothing_keeps_every_entrys_step() {
    let people: [fn(&Copy) -> World; 2] = [alice_in, bob_in];
    for person in people {
        let copy = Copy::new();
        let mut w = person(&copy);
        confirm_all(&mut w);
        let generation = w.generation;
        let before = steps(&w);
        assert!(
            before.iter().any(|s| s.contains("Ready(")),
            "some entries are ready: {before:#?}"
        );
        unrelated_writes(&copy);
        assert!(reload(&mut w, copy.open()), "nothing a login reads changed");
        assert_eq!(w.generation, generation);
        let after = steps(&w);
        assert_eq!(before.len(), after.len());
        for (before, after) in before.iter().zip(&after) {
            assert_eq!(before, after);
        }
    }
}

#[test]
fn an_attempt_chosen_before_an_unchanged_reload_sends_its_password() {
    let copy = Copy::new();
    let mut w = bob_in(&copy);
    let (vault_permit, vault_ticket) = vault_attempt(&mut w);
    let (typed_permit, typed_ticket) = typed_attempt(&mut w);
    unrelated_writes(&copy);
    assert!(reload(&mut w, copy.open()));

    let delivery = w
        .chooser
        .read(
            &mut w.vault,
            &w.local,
            vault_permit,
            &vault_ticket,
            w.generation,
        )
        .expect("the vault value goes");
    let mut sink = Sink::new(vault_ticket.target());
    let receipt = delivery.deliver(&mut sink);
    assert_eq!(sink.got, vec![w.vault.value(&vw(OPS))]);
    w.chooser
        .record_delivery(&mut w.local, vault_ticket, receipt, AttemptResult::Accepted)
        .expect("recorded");

    let delivery = w
        .chooser
        .typed_delivery(typed_permit, &typed_ticket, w.generation, Instant::now())
        .expect("the typed password goes");
    let mut sink = Sink::new(typed_ticket.target());
    let receipt = delivery.deliver(&mut sink);
    assert_eq!(sink.got.len(), 1);
    w.chooser
        .record_delivery(&mut w.local, typed_ticket, receipt, AttemptResult::Accepted)
        .expect("recorded");
    assert_eq!(w.chooser.outstanding(), 0);
}

/// One change for each kind of value that decides what is sent or where:
/// a file, the text it has, and what replaces it.
fn changes() -> Vec<(&'static str, &'static str, String, String)> {
    let entry_line = |extra: &str| format!("    protocol: ssh\n{extra}{PW_LOGIN}");
    vec![
        (
            "address",
            PW,
            "address: 192.0.2.16".to_owned(),
            "address: 192.0.2.17".to_owned(),
        ),
        (
            "host of the entry",
            PW,
            entry_line(""),
            entry_line("    host: 192.0.2.18\n"),
        ),
        ("port", PW, entry_line(""), entry_line("    port: 2222\n")),
        (
            "account of an inherited login",
            RACK,
            "user: ops".to_owned(),
            "user: operator".to_owned(),
        ),
        (
            "vault item of an inherited login",
            RACK,
            "item: 33333333-3333-4333-8333-3333333333a1".to_owned(),
            "item: 33333333-3333-4333-8333-3333333333a2".to_owned(),
        ),
        (
            "slot",
            PW,
            "slot: admin".to_owned(),
            "slot: oncall".to_owned(),
        ),
        (
            "method",
            PW,
            "method: password".to_owned(),
            "method: key".to_owned(),
        ),
        (
            "route of an entry",
            PW,
            entry_line(""),
            entry_line(&format!("    route: {ROUTE_ID}\n")),
        ),
        (
            "the route object",
            ROUTE,
            "name: Lab direct".to_owned(),
            "name: Lab direct, second".to_owned(),
        ),
        (
            "emergency mark added",
            EMERG,
            "  - id: ssh\n    protocol: ssh\n".to_owned(),
            "  - id: ssh\n    protocol: ssh\n    emergency: true\n".to_owned(),
        ),
        (
            "emergency mark dropped",
            EMERG,
            "    emergency: true\n".to_owned(),
            String::new(),
        ),
        (
            "expected host key",
            PW,
            entry_line(""),
            entry_line(&format!("    identity:\n      ssh: [\"{HOST_KEY}\"]\n")),
        ),
        (
            "expected certificate",
            DESK,
            "    protocol: rdp\n".to_owned(),
            format!("    protocol: rdp\n    identity:\n      tls_spki: [\"{TLS_KEY}\"]\n"),
        ),
        (
            "web address",
            DESK,
            "url: https://srv-desk.example.com/".to_owned(),
            "url: https://srv-desk.example.com:8443/".to_owned(),
        ),
        (
            "protocol",
            DESK,
            "protocol: rdp".to_owned(),
            "protocol: ssh".to_owned(),
        ),
    ]
}

#[test]
fn changing_one_value_starts_a_new_generation() {
    for (what, file, from, to) in changes() {
        let copy = Copy::new();
        let mut w = bob_in(&copy);
        let generation = w.generation;
        let (permit, ticket) = vault_attempt(&mut w);
        copy.edit(file, &from, &to);
        assert!(!reload(&mut w, copy.open()), "{what}: a new generation");
        assert_ne!(w.generation, generation, "{what}");
        let stale = w
            .chooser
            .read(&mut w.vault, &w.local, permit, &ticket, w.generation);
        assert_eq!(stale.err(), Some(VaultError::Stale), "{what}: nothing read");
        assert_eq!(
            w.chooser.outstanding(),
            0,
            "{what}: the permit is withdrawn"
        );
    }
}

#[test]
fn a_resource_that_no_longer_reads_starts_a_new_generation() {
    let copy = Copy::new();
    let mut w = bob_in(&copy);
    copy.write(PW, "schema: leyline/v0\nkind: resource\n");
    let after = Workspace::open(copy.dir.path(), &Limits::default()).expect("open");
    assert!(!reload(&mut w, after));
}

#[test]
fn a_slot_mapped_since_the_last_load_that_an_emergency_entry_uses_is_a_change() {
    // The workspace is the same, but the slot of an emergency entry was
    // mapped since: the new load remembers the accounts it gives, so the
    // marks differ and the generation is new.
    let copy = Copy::new();
    copy.edit(
        EMERG,
        "  - id: ssh\n    protocol: ssh\n",
        "  - id: ssh\n    protocol: ssh\n    emergency: true\n",
    );
    copy.edit(EMERG, "slot: admin", "slot: oncall");
    let mut w = bob_in(&copy);
    w.local.login_slots.insert(
        "oncall".to_owned(),
        LoginSlot {
            user: "ops".to_owned(),
            methods: vec![password(vw(OPS))],
            preferred: None,
            per_resource: BTreeMap::new(),
            sudo: None,
            resources: BTreeMap::new(),
        },
    );
    assert!(!reload(&mut w, copy.open()));

    // Read again with nothing new, the marks are the same.
    assert!(reload(&mut w, copy.open()));
}
