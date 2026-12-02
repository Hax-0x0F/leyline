//! Secret and key references: the defaults of `field`, and logins that
//! serialize back to the form of a workspace file (ADR 0004).

use leyline_core::model::{Id, KeyRef, Login, LoginMethod, SecretRef};
use leyline_core::{Limits, check_file};
use serde_json::{Value, json};

#[test]
fn field_defaults_follow_the_schema() {
    let keepass = |field: Option<&str>| SecretRef::Keepass {
        database: "lab".to_owned(),
        entry: Id("22222222-2222-4222-8222-222222222201".to_owned()),
        field: field.map(str::to_owned),
    };
    let vaultwarden = |field: Option<&str>| SecretRef::Vaultwarden {
        item: Id("33333333-3333-4333-8333-333333333301".to_owned()),
        field: field.map(str::to_owned),
    };
    assert_eq!(keepass(None).field(), Some("Password"));
    assert_eq!(keepass(Some("Enable")).field(), Some("Enable"));
    assert_eq!(vaultwarden(None).field(), Some("password"));
    assert_eq!(vaultwarden(Some("enable")).field(), Some("enable"));
    assert_eq!(
        SecretRef::Local {
            slot: "admin".to_owned()
        }
        .field(),
        None
    );

    // The defaults are the schema's own.
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../schema/v0/leyline.schema.json");
    let schema: Value =
        serde_json::from_slice(&std::fs::read(path).expect("read the schema")).expect("schema");
    let branches = schema["$defs"]["secretRef"]["oneOf"]
        .as_array()
        .expect("branches");
    let default_of = |provider: &str| {
        branches
            .iter()
            .find(|b| b["properties"]["provider"]["const"] == provider)
            .and_then(|b| b["properties"]["field"]["default"].as_str())
            .map(str::to_owned)
    };
    assert_eq!(
        default_of("keepass").as_deref(),
        Some(SecretRef::KEEPASS_DEFAULT_FIELD)
    );
    assert_eq!(
        default_of("vaultwarden").as_deref(),
        Some(SecretRef::VAULTWARDEN_DEFAULT_FIELD)
    );
}

#[test]
fn key_fingerprints() {
    let agent = KeyRef::SshAgent {
        fingerprint: format!("SHA256:{}", "A".repeat(43)),
    };
    assert_eq!(
        agent.fingerprint(),
        Some(format!("SHA256:{}", "A".repeat(43)).as_str())
    );
    let local = KeyRef::Local {
        slot: "personal-key".to_owned(),
    };
    assert_eq!(local.fingerprint(), None);
}

/// Logins as a workspace file writes them: every form the schema allows.
fn logins() -> Vec<Value> {
    vec![
        json!({"account": "personal", "slot": "admin"}),
        json!({"account": "personal", "slot": "admin", "method": "key"}),
        json!({"account": "personal", "slot": "admin", "method": "kerberos"}),
        json!({"account": "shared", "user": "operator"}),
        json!({"account": "shared", "secret": {"provider": "vaultwarden", "item": "33333333-3333-4333-8333-333333333301"}}),
        json!({"account": "shared", "user": "ops", "secret": {"provider": "vaultwarden", "item": "33333333-3333-4333-8333-333333333301", "field": "enable"}}),
        json!({"account": "shared", "user": "ops", "secret": {"provider": "keepass", "database": "lab", "entry": "22222222-2222-4222-8222-222222222201"}}),
        json!({"account": "shared", "user": "ops", "secret": {"provider": "keepass", "database": "lab", "entry": "22222222-2222-4222-8222-222222222201", "field": "Enable"}}),
        json!({"account": "shared", "user": "ops", "secret": {"provider": "local", "slot": "ops-password"}}),
        json!({"account": "shared", "user": "deploy", "key": {"provider": "local", "slot": "personal-key"}}),
        json!({"account": "shared", "user": "deploy", "key": {"provider": "ssh-agent", "fingerprint": format!("SHA256:{}", "A".repeat(43))}}),
        json!({"account": "shared", "user": "service", "key": {"provider": "local", "slot": "personal-key"}, "secret": {"provider": "vaultwarden", "item": "33333333-3333-4333-8333-333333333301"}}),
    ]
}

#[test]
fn logins_serialize_to_the_form_they_were_read_in() {
    for raw in logins() {
        let login: Login = serde_json::from_value(raw.clone()).expect("reads");
        let written = serde_json::to_value(&login).expect("writes");
        assert_eq!(written, raw, "{login:?}");
        let again: Login = serde_json::from_value(written).expect("reads again");
        assert_eq!(again, login);
    }
}

#[test]
fn serialized_logins_pass_the_schema() {
    for raw in logins() {
        let login: Login = serde_json::from_value(raw).expect("reads");
        let file = json!({
            "schema": "leyline/v0",
            "kind": "resource",
            "id": "11111111-1111-4111-8111-111111111120",
            "name": "server01",
            "type": "device",
            "address": "192.0.2.20",
            "access": [{"id": "ssh", "protocol": "ssh", "host": "server01.example.com", "login": login}],
        });
        // JSON is YAML, so the file can be checked as written.
        let report = check_file(
            "server01.yml",
            serde_json::to_vec(&file).expect("json"),
            &Limits::default(),
        );
        assert!(
            report.problems.is_empty(),
            "{login:?}: {:#?}",
            report.problems
        );
    }
}

#[test]
fn references_can_be_keys_of_a_map() {
    use std::collections::BTreeSet;
    let set: BTreeSet<Login> = logins()
        .into_iter()
        .map(|raw| serde_json::from_value(raw).expect("reads"))
        .collect();
    assert_eq!(set.len(), logins().len());
    assert!(LoginMethod::Password < LoginMethod::Kerberos);
}

#[test]
fn a_keepassxc_uuid_without_hyphens_gets_a_hint() {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../schema/v0/examples/invalid/secret-keepass-uuid-no-dashes.yml");
    let report = check_file(
        "secret-keepass-uuid-no-dashes.yml",
        std::fs::read(path).expect("read"),
        &Limits::default(),
    );
    let [problem] = report.problems.as_slice() else {
        panic!("{:#?}", report.problems);
    };
    assert_eq!(
        problem.pointer.as_deref(),
        Some("/access/0/login/secret/entry")
    );
    assert!(problem.hint.contains("32 hex digits"), "{}", problem.hint);
}
