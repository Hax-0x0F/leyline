//! Bindings (ADR 0004): every bound field, changed alone, makes a different
//! use, so Leyline asks again before it reads the secret or uses the key.
//! These are rows K1 to K4 of prototype 5 (`prototypes/05-logins`); K6, the
//! control, is in `src/binding/tests.rs`.

use leyline_core::model::{Id, LoginMethod, Protocol, SecretRef};
use leyline_core::{
    Binding, BindingField, CertificateIdentity, Credential, Peer, Purpose, TargetIdentity,
    VaultItem, WorkspaceMode, WorkspacePlace,
};

fn id(text: &str) -> Id {
    Id(text.to_owned())
}

fn vaultwarden(item: &str) -> Credential {
    Credential::Vault {
        item: VaultItem::new(SecretRef::Vaultwarden {
            item: id(item),
            field: None,
        })
        .expect("a vault item"),
    }
}

/// Like prototype 5's `srv-inherit`: a shared account with a shared password
/// from Vaultwarden, over SSH.
fn base() -> Binding {
    Binding {
        workspace: WorkspacePlace {
            id: id("5e0c1d2a-7b3f-4c1e-9a55-0d2e4f6a8b01"),
            mode: WorkspaceMode::Git,
            location: "/synthetic/workspaces/team".to_owned(),
        },
        resource: id("11111111-1111-4111-8111-111111111111"),
        access: "ssh".to_owned(),
        protocol: Protocol::Ssh,
        address: "192.0.2.11".to_owned(),
        port: 22,
        route: Some(id("11111111-1111-4111-8111-1111111111e0")),
        peer: Some(Peer::Wireguard {
            key: "synthetic-peer-key-1".to_owned(),
        }),
        identity: TargetIdentity::SshHostKey {
            fingerprint: format!("SHA256:{}", "A".repeat(43)),
        },
        account: "ops".to_owned(),
        method: LoginMethod::Password,
        credential: vaultwarden("33333333-3333-4333-8333-3333333333a1"),
        slot: None,
        purpose: Purpose::Login,
        emergency: false,
    }
}

/// `base` with one field changed.
fn changed(field: BindingField) -> Binding {
    let mut b = base();
    match field {
        BindingField::Workspace => b.workspace.id = id("5e0c1d2a-7b3f-4c1e-9a55-0d2e4f6a8b02"),
        BindingField::WorkspaceMode => b.workspace.mode = WorkspaceMode::Folder,
        BindingField::WorkspaceLocation => {
            "/synthetic/workspaces/other".clone_into(&mut b.workspace.location);
        }
        BindingField::Resource => b.resource = id("11111111-1111-4111-8111-111111111112"),
        BindingField::Access => "ssh-2".clone_into(&mut b.access),
        BindingField::Protocol => b.protocol = Protocol::Rdp,
        BindingField::Address => "192.0.2.111".clone_into(&mut b.address),
        BindingField::Port => b.port = 2222,
        BindingField::Route => b.route = Some(id("11111111-1111-4111-8111-1111111111e1")),
        BindingField::Peer => {
            b.peer = Some(Peer::Wireguard {
                key: "synthetic-peer-key-2".to_owned(),
            });
        }
        BindingField::Identity => {
            b.identity = TargetIdentity::SshHostKey {
                fingerprint: format!("SHA256:{}", "B".repeat(43)),
            };
        }
        BindingField::Account => "ops2".clone_into(&mut b.account),
        BindingField::Method => {
            b.method = LoginMethod::Key;
            b.credential = Credential::Key {
                fingerprint: format!("SHA256:{}", "C".repeat(43)),
            };
        }
        BindingField::Credential => {
            b.credential = vaultwarden("33333333-3333-4333-8333-3333333333a5");
        }
        BindingField::Slot => b.slot = Some("admin".to_owned()),
        BindingField::Purpose => b.purpose = Purpose::Sudo,
        BindingField::Emergency => b.emergency = true,
    }
    b
}

/// The 13 fields that prototype 5 changed one by one (K1).
const K1_FIELDS: [BindingField; 13] = [
    BindingField::Workspace,
    BindingField::WorkspaceMode,
    BindingField::WorkspaceLocation,
    BindingField::Resource,
    BindingField::Access,
    BindingField::Protocol,
    BindingField::Address,
    BindingField::Port,
    BindingField::Route,
    BindingField::Peer,
    BindingField::Identity,
    BindingField::Account,
    BindingField::Credential,
];

#[test]
fn the_same_use_is_the_same_binding() {
    assert_eq!(base(), base());
    assert_eq!(base().digest(), base().digest());
    assert_eq!(base().changed_fields(&base()), Vec::<BindingField>::new());
}

#[test]
fn every_bound_field_asks_again() {
    // K1: each of the prototype's 13 fields, changed alone.
    for field in K1_FIELDS {
        let other = changed(field);
        assert_ne!(base(), other, "{field}");
        assert_ne!(base().digest(), other.digest(), "{field}");
        assert_eq!(base().changed_fields(&other), vec![field], "{field}");
    }
}

#[test]
fn every_field_of_the_core_is_bound() {
    // Beyond K1: method, slot, purpose and the emergency mark too. The
    // method changes with its credential, as a login's method does.
    for field in BindingField::ALL {
        let other = changed(field);
        assert_ne!(base().digest(), other.digest(), "{field}");
        let fields = base().changed_fields(&other);
        assert!(fields.contains(&field), "{field}: {fields:?}");
        if field != BindingField::Method {
            assert_eq!(fields, vec![field], "{field}");
        }
    }
    // Every pair of changes gives a different use, too.
    let digests: std::collections::BTreeSet<_> = BindingField::ALL
        .into_iter()
        .map(|field| changed(field).digest())
        .chain([base().digest()])
        .collect();
    assert_eq!(digests.len(), BindingField::ALL.len() + 1);
}

#[test]
fn changed_method_asks_again() {
    // K2: the same account and target, a key instead of a password.
    let mut key = base();
    key.method = LoginMethod::Key;
    key.credential = Credential::Key {
        fingerprint: format!("SHA256:{}", "C".repeat(43)),
    };
    let mut same_credential = base();
    same_credential.method = LoginMethod::Key;
    assert_eq!(
        base().changed_fields(&same_credential),
        vec![BindingField::Method]
    );
    assert_eq!(
        base().changed_fields(&key),
        vec![BindingField::Method, BindingField::Credential]
    );
}

#[test]
fn remapped_slot_asks_again() {
    // K3: the local slot `personal-key` now points to another key.
    let mut before = base();
    before.method = LoginMethod::Key;
    before.slot = Some("personal-key".to_owned());
    before.credential = Credential::Key {
        fingerprint: format!("SHA256:{}", "D".repeat(43)),
    };
    let mut after = before.clone();
    after.credential = Credential::Key {
        fingerprint: format!("SHA256:{}", "E".repeat(43)),
    };
    assert_eq!(
        before.changed_fields(&after),
        vec![BindingField::Credential]
    );
    assert_ne!(before.digest(), after.digest());
}

#[test]
fn sudo_has_its_own_binding() {
    // K4: the account's password for `sudo` is bound apart from the login.
    let mut sudo = base();
    sudo.purpose = Purpose::Sudo;
    assert_eq!(base().changed_fields(&sudo), vec![BindingField::Purpose]);
    assert_ne!(base().digest(), sudo.digest());
}

#[test]
fn a_local_slot_is_never_bound_as_an_item() {
    let local = SecretRef::Local {
        slot: "admin".to_owned(),
    };
    assert!(VaultItem::new(local.clone()).is_err());
    // Also not through deserialization, for example of local state.
    let json = serde_json::json!({
        "kind": "vault",
        "item": serde_json::to_value(&local).expect("json"),
    });
    assert!(serde_json::from_value::<Credential>(json).is_err());
}

#[test]
fn a_default_field_is_the_same_item() {
    for (without, with) in [
        (
            SecretRef::Vaultwarden {
                item: id("33333333-3333-4333-8333-3333333333a1"),
                field: None,
            },
            SecretRef::Vaultwarden {
                item: id("33333333-3333-4333-8333-3333333333a1"),
                field: Some("password".to_owned()),
            },
        ),
        (
            SecretRef::Keepass {
                database: "lab".to_owned(),
                entry: id("22222222-2222-4222-8222-222222222201"),
                field: None,
            },
            SecretRef::Keepass {
                database: "lab".to_owned(),
                entry: id("22222222-2222-4222-8222-222222222201"),
                field: Some("Password".to_owned()),
            },
        ),
    ] {
        let a = VaultItem::new(without).expect("item");
        let b = VaultItem::new(with).expect("item");
        assert_eq!(a, b);
    }
    // Another field is another secret.
    let mut enable = base();
    enable.credential = Credential::Vault {
        item: VaultItem::new(SecretRef::Vaultwarden {
            item: id("33333333-3333-4333-8333-3333333333a1"),
            field: Some("enable".to_owned()),
        })
        .expect("item"),
    };
    assert_eq!(
        base().changed_fields(&enable),
        vec![BindingField::Credential]
    );
}

#[test]
fn certificates_and_tickets_are_bound_by_every_part() {
    let certificate = CertificateIdentity {
        ca_fingerprint: format!("SHA256:{}", "F".repeat(43)),
        key_id: "alice".to_owned(),
        principals: vec!["alice".to_owned(), "ops".to_owned()],
        critical_options: vec![("source-address".to_owned(), "192.0.2.0/24".to_owned())],
        extensions: vec!["permit-pty".to_owned()],
    };
    let with = |certificate: CertificateIdentity| {
        let mut b = base();
        b.method = LoginMethod::Certificate;
        b.credential = Credential::Certificate(certificate);
        b
    };
    let original = with(certificate.clone());
    let variants: Vec<CertificateIdentity> = vec![
        CertificateIdentity {
            ca_fingerprint: format!("SHA256:{}", "G".repeat(43)),
            ..certificate.clone()
        },
        CertificateIdentity {
            key_id: "alice-2".to_owned(),
            ..certificate.clone()
        },
        CertificateIdentity {
            principals: vec!["alice".to_owned()],
            ..certificate.clone()
        },
        CertificateIdentity {
            principals: vec!["ops".to_owned(), "alice".to_owned()],
            ..certificate.clone()
        },
        CertificateIdentity {
            critical_options: vec![],
            ..certificate.clone()
        },
        CertificateIdentity {
            extensions: vec![],
            ..certificate.clone()
        },
    ];
    for variant in variants {
        let other = with(variant);
        assert_eq!(
            original.changed_fields(&other),
            vec![BindingField::Credential]
        );
        assert_ne!(original.digest(), other.digest());
    }

    let ticket = |principal: &str, cache: &str, service: &str| {
        let mut b = base();
        b.method = LoginMethod::Kerberos;
        "server01.example.com".clone_into(&mut b.address);
        b.credential = Credential::Ticket {
            principal: principal.to_owned(),
            cache: cache.to_owned(),
            service: service.to_owned(),
        };
        b
    };
    let original = ticket("alice@EXAMPLE.COM", "KCM:1000", "host/server01.example.com");
    for other in [
        ticket(
            "alice@OTHER.EXAMPLE.COM",
            "KCM:1000",
            "host/server01.example.com",
        ),
        ticket(
            "alice@EXAMPLE.COM",
            "KCM:1000:2",
            "host/server01.example.com",
        ),
        ticket("alice@EXAMPLE.COM", "KCM:1000", "host/server02.example.com"),
    ] {
        assert_eq!(
            original.changed_fields(&other),
            vec![BindingField::Credential]
        );
    }
}

#[test]
fn identity_kinds_and_peers_differ() {
    let identities = [
        TargetIdentity::SshHostKey {
            fingerprint: "x".to_owned(),
        },
        TargetIdentity::TlsSpki {
            hash: "x".to_owned(),
        },
        TargetIdentity::NotVerifiable,
    ];
    let peers = [
        None,
        Some(Peer::Wireguard {
            key: "x".to_owned(),
        }),
        Some(Peer::Netbird {
            network: String::new(),
            key: "x".to_owned(),
        }),
    ];
    let mut digests = std::collections::BTreeSet::new();
    for identity in &identities {
        for peer in &peers {
            let mut b = base();
            b.identity = identity.clone();
            b.peer = peer.clone();
            digests.insert(b.digest());
        }
    }
    assert_eq!(digests.len(), identities.len() * peers.len());
}

#[test]
fn text_moved_between_fields_is_another_use() {
    // A naive concatenation of address and account would be equal here.
    let mut a = base();
    a.address = "192.0.2.1".to_owned();
    a.account = "1ops".to_owned();
    let mut b = base();
    "192.0.2.11".clone_into(&mut b.address);
    "ops".clone_into(&mut b.account);
    assert_ne!(a.digest(), b.digest());

    // The same within a list: ["ab"] and ["a", "b"].
    let principals = |list: &[&str]| {
        let mut b = base();
        b.credential = Credential::Certificate(CertificateIdentity {
            ca_fingerprint: String::new(),
            key_id: String::new(),
            principals: list.iter().map(|&p| p.to_owned()).collect(),
            critical_options: vec![],
            extensions: vec![],
        });
        b.digest()
    };
    assert_ne!(principals(&["ab"]), principals(&["a", "b"]));
    assert_ne!(principals(&["a", ""]), principals(&["a"]));

    // A slot that is not set, and a slot with an empty name.
    let mut empty = base();
    empty.slot = Some(String::new());
    assert_ne!(base().digest(), empty.digest());
}

#[test]
fn bindings_round_trip_through_json() {
    for field in BindingField::ALL {
        let binding = changed(field);
        let json = serde_json::to_string(&binding).expect("json");
        let back: Binding = serde_json::from_str(&json).expect("reads");
        assert_eq!(back, binding);
        assert_eq!(back.digest(), binding.digest());
    }
}
