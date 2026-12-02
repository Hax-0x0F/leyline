//! The control of prototype 5's K6: with one field left out of the digest,
//! a change to that field goes unnoticed. So the tests in `tests/binding.rs`
//! that change each field really test that field.

use super::{Binding, BindingField, Credential, Purpose, TargetIdentity, VaultItem};
use crate::model::{Id, LoginMethod, Protocol, SecretRef};
use crate::{Peer, WorkspaceMode, WorkspacePlace};

fn id(text: &str) -> Id {
    Id(text.to_owned())
}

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
        route: None,
        peer: None,
        identity: TargetIdentity::NotVerifiable,
        account: "ops".to_owned(),
        method: LoginMethod::Password,
        credential: Credential::Vault {
            item: VaultItem::new(SecretRef::Vaultwarden {
                item: id("33333333-3333-4333-8333-3333333333a1"),
                field: None,
            })
            .expect("item"),
        },
        slot: None,
        purpose: Purpose::Login,
        emergency: false,
    }
}

fn changed(field: BindingField) -> Binding {
    let mut b = base();
    match field {
        BindingField::Workspace => b.workspace.id = id("5e0c1d2a-7b3f-4c1e-9a55-0d2e4f6a8b02"),
        BindingField::WorkspaceMode => b.workspace.mode = WorkspaceMode::Archive,
        BindingField::WorkspaceLocation => "/other".clone_into(&mut b.workspace.location),
        BindingField::Resource => b.resource = id("11111111-1111-4111-8111-111111111112"),
        BindingField::Access => "web".clone_into(&mut b.access),
        BindingField::Protocol => b.protocol = Protocol::Winbox,
        BindingField::Address => "192.0.2.12".clone_into(&mut b.address),
        BindingField::Port => b.port = 23,
        BindingField::Route => b.route = Some(id("11111111-1111-4111-8111-1111111111e1")),
        BindingField::Peer => {
            b.peer = Some(Peer::Netbird {
                network: "net".to_owned(),
                key: "key".to_owned(),
            });
        }
        BindingField::Identity => {
            b.identity = TargetIdentity::TlsSpki {
                hash: "hash".to_owned(),
            };
        }
        BindingField::Account => "root".clone_into(&mut b.account),
        BindingField::Method => b.method = LoginMethod::Key,
        BindingField::Credential => {
            b.credential = Credential::Key {
                fingerprint: "SHA256:x".to_owned(),
            };
        }
        BindingField::Slot => b.slot = Some("admin".to_owned()),
        BindingField::Purpose => b.purpose = Purpose::Sudo,
        BindingField::Emergency => b.emergency = true,
    }
    b
}

#[test]
fn control_each_field_is_compared() {
    // K6: leaving one field out of the digest hides a change to it, and
    // only to it.
    for field in BindingField::ALL {
        let other = changed(field);
        assert_ne!(base().digest(), other.digest(), "{field}");
        assert_eq!(
            base().digest_without(Some(field)),
            other.digest_without(Some(field)),
            "{field}: the control should not notice the change"
        );
        for kept in BindingField::ALL {
            if kept != field {
                assert_ne!(
                    base().digest_without(Some(kept)),
                    other.digest_without(Some(kept)),
                    "{field} with {kept} left out"
                );
            }
        }
    }
}

#[test]
fn every_field_has_a_distinct_tag_and_name() {
    let tags: std::collections::BTreeSet<u8> =
        BindingField::ALL.into_iter().map(|f| f as u8).collect();
    assert_eq!(tags.len(), BindingField::ALL.len());
    let names: std::collections::BTreeSet<&str> = BindingField::ALL
        .into_iter()
        .map(BindingField::as_str)
        .collect();
    assert_eq!(names.len(), BindingField::ALL.len());
}

#[test]
fn the_encoding_does_not_drift() {
    // A change to the encoding must change `ENCODING` and this value
    // together, on purpose. The value was also computed apart from Rust,
    // from the encoding that core/README.md describes.
    assert_eq!(
        format!("{:?}", base().digest()),
        "BindingDigest(17c7a238129bac7ee34d774362e09bf68a8831abc493f60190fd8c1db936842a)"
    );
}
