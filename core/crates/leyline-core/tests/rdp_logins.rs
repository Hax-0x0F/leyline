//! RDP logins in the choice of logins (rule 8c): a password goes to an RDP
//! server only when its TLS key was confirmed for the connection, and the
//! binding names that key. The session's check of the key in each attempt
//! is tested in the FFI and the shell.

mod support;

use leyline_core::model::{LoginMethod, Protocol};
use leyline_core::{
    Caller, ConnectionId, LoginOrigin, Next, PersonAction, Picked, Purpose, RefusedReason, Target,
    TargetIdentity, UsableLogin,
};
use support::{OPS, World, connect, password, vw};

const KEY_A: &str = "sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";

fn server(identity: TargetIdentity) -> Target {
    Target {
        address: "192.0.2.23".to_owned(),
        port: 3389,
        route: None,
        peer: None,
        identity,
    }
}

fn next(w: &World, target: &Target, caller: Caller) -> Next {
    let resource = w.resource("srv-web");
    w.next_to(
        &resource,
        "desktop",
        target,
        caller,
        Purpose::Login,
        ConnectionId(1),
    )
}

fn pick(login: UsableLogin) -> Caller {
    Caller::Person(PersonAction::Pick(Box::new(Picked {
        login,
        remember: false,
        emergency_confirmed: false,
    })))
}

#[test]
fn an_rdp_password_needs_a_confirmed_tls_key() {
    let w = World::alice();
    let ssh_key = TargetIdentity::SshHostKey {
        fingerprint: "SHA256:host".to_owned(),
    };
    for identity in [TargetIdentity::NotVerifiable, ssh_key] {
        let target = server(identity);
        for caller in [
            connect(),
            pick(UsableLogin::picked(
                "ops",
                password(vw(OPS)),
                LoginOrigin::Picker,
            )),
            pick(UsableLogin::typed("ops")),
        ] {
            match next(&w, &target, caller) {
                Next::Refused(reason) => {
                    assert_eq!(reason, RefusedReason::RdpIdentityNotConfirmed);
                }
                other => panic!("expected a refusal, got {other:?}"),
            }
        }
    }
    assert_eq!(w.vault.reads, 0);
}

#[test]
fn the_binding_names_the_rdp_server_and_its_key() {
    let w = World::alice();
    let target = server(TargetIdentity::TlsSpki {
        hash: KEY_A.to_owned(),
    });
    let first = next(&w, &target, connect());
    let Next::Confirm { binding, .. } = &first else {
        panic!("expected a confirmation, got {first:?}");
    };
    assert_eq!(binding.protocol, Protocol::Rdp);
    assert_eq!(binding.port, 3389);
    assert_eq!(
        binding.identity,
        TargetIdentity::TlsSpki {
            hash: KEY_A.to_owned()
        }
    );
    assert_eq!(binding.method, LoginMethod::Password);
    assert_eq!(w.vault.reads, 0);
}
