//! Every schema v0 example: valid ones pass, invalid ones fail with the
//! expected code.

use std::path::PathBuf;

use leyline_core::{Code, Limits, check_file};

fn examples(kind: &str) -> Vec<PathBuf> {
    let dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../../schema/v0/examples")
        .join(kind);
    let mut paths: Vec<PathBuf> = std::fs::read_dir(&dir)
        .unwrap_or_else(|e| panic!("{}: {e}", dir.display()))
        .map(|e| e.expect("entry").path())
        .filter(|p| p.extension().is_some_and(|e| e == "yml" || e == "md"))
        .collect();
    paths.sort();
    assert!(!paths.is_empty(), "no {kind} examples");
    paths
}

fn check(path: &PathBuf) -> leyline_core::Report {
    let name = path.file_name().and_then(|n| n.to_str()).expect("name");
    check_file(name, std::fs::read(path).expect("read"), &Limits::default())
}

#[test]
fn valid_examples_pass() {
    for path in examples("valid") {
        let report = check(&path);
        assert!(
            report.problems.is_empty(),
            "{}: {:#?}",
            path.display(),
            report.problems
        );
    }
}

/// The code each invalid example must produce. A new example needs a line
/// here, so its intent is written down.
const EXPECTED: &[(&str, Code)] = &[
    ("access-binding.yml", Code::UnknownField),
    ("colour-capitalised.yml", Code::InvalidValue),
    ("colour-hex.yml", Code::InvalidValue),
    ("colour-on-space-hex.yml", Code::InvalidValue),
    ("colour-unknown-name.yml", Code::InvalidValue),
    ("command-in-access.yml", Code::UnknownField),
    ("database-path.yml", Code::InvalidValue),
    ("discovered-but-verified.yml", Code::FieldNotAllowed),
    ("discovered-without-evidence.yml", Code::MissingField),
    ("duplicate-access-id.yml", Code::DuplicateAccessId),
    ("emergency-false.yml", Code::InvalidValue),
    ("emergency-in-defaults.yml", Code::FieldNotAllowed),
    ("emergency-on-mcp.yml", Code::FieldNotAllowed),
    ("emergency-without-login.yml", Code::MissingField),
    ("emergency-yes.yml", Code::InvalidValue),
    ("event-approves-itself.yml", Code::UnknownField),
    ("event-result-on-reading.yml", Code::InvalidValue),
    ("event-token-in-task-link.yml", Code::InvalidValue),
    ("event-undo-without-target.yml", Code::MissingField),
    ("event-unknown-field.yml", Code::InvalidValue),
    ("event-unknown-result.yml", Code::InvalidValue),
    ("event-update-without-changes.yml", Code::MissingField),
    ("evidence-without-source.yml", Code::MissingField),
    ("facts-and-intended-overlap.yml", Code::FactsIntendedOverlap),
    ("facts-nested-configuration.yml", Code::InvalidValue),
    ("identity-grants-trust.yml", Code::UnknownField),
    ("identity-on-vnc.yml", Code::InvalidValue),
    ("identity-on-winbox.yml", Code::InvalidValue),
    ("identity-over-http.yml", Code::InvalidValue),
    ("identity-tls-on-sftp.yml", Code::FieldNotAllowed),
    ("identity-wrong-kind.yml", Code::FieldNotAllowed),
    ("jump-space-by-name.yml", Code::InvalidValue),
    ("jump-with-command.yml", Code::UnknownField),
    ("jump-without-target.yml", Code::MissingField),
    ("key-agent-without-prefix.yml", Code::InvalidValue),
    ("link-empty-list.yml", Code::InvalidValue),
    ("link-grants-access.yml", Code::FieldNotAllowed),
    ("link-unknown-relation.yml", Code::InvalidValue),
    ("link-without-space.yml", Code::MissingField),
    ("login-approval.yml", Code::UnknownField),
    ("login-in-telnet-defaults.yml", Code::FieldNotAllowed),
    ("login-key-as-secret.yml", Code::InvalidValue),
    ("login-key-from-vault.yml", Code::InvalidValue),
    ("login-key-in-rdp-defaults.yml", Code::FieldNotAllowed),
    ("login-key-in-winbox-defaults.yml", Code::FieldNotAllowed),
    ("login-key-on-rdp.yml", Code::FieldNotAllowed),
    ("login-key-on-telnet.yml", Code::FieldNotAllowed),
    ("login-key-without-user.yml", Code::MissingField),
    ("login-method-in-rdp-defaults.yml", Code::FieldNotAllowed),
    ("login-method-in-winbox-defaults.yml", Code::FieldNotAllowed),
    ("login-method-list.yml", Code::InvalidValue),
    ("login-method-on-rdp.yml", Code::FieldNotAllowed),
    ("login-password-value.yml", Code::UnknownField),
    ("login-personal-with-secret.yml", Code::FieldNotAllowed),
    ("login-personal-with-user.yml", Code::FieldNotAllowed),
    ("login-personal-without-slot.yml", Code::MissingField),
    ("login-secret-on-telnet.yml", Code::FieldNotAllowed),
    ("login-shared-empty.yml", Code::MissingField),
    ("login-shared-with-method.yml", Code::FieldNotAllowed),
    ("login-shared-with-slot.yml", Code::FieldNotAllowed),
    ("login-unknown-account.yml", Code::InvalidValue),
    ("login-unknown-method.yml", Code::InvalidValue),
    ("mac-format.yml", Code::InvalidValue),
    ("mcp-without-connector.yml", Code::MissingField),
    ("network-range.yml", Code::InvalidCidr),
    ("option-as-host.yml", Code::InvalidValue),
    ("option-as-user.yml", Code::InvalidValue),
    ("password-in-url.yml", Code::InvalidValue),
    ("procedure-grants-approval.md", Code::UnknownField),
    ("resource-description-empty.yml", Code::InvalidValue),
    ("route-any-one-option.yml", Code::InvalidValue),
    ("route-expected-on-direct.yml", Code::FieldNotAllowed),
    ("route-netbird-peer-name.yml", Code::InvalidValue),
    ("route-private-key.yml", Code::UnknownField),
    ("secret-by-name.yml", Code::InvalidValue),
    ("secret-field-empty.yml", Code::InvalidValue),
    ("secret-keepass-uuid-no-dashes.yml", Code::InvalidValue),
    ("secret-outside-login.yml", Code::FieldNotAllowed),
    ("secret-value.yml", Code::UnknownField),
    ("user-outside-login.yml", Code::FieldNotAllowed),
    ("web-default-login.yml", Code::FieldNotAllowed),
    ("web-default-url.yml", Code::FieldNotAllowed),
    ("web-without-url.yml", Code::MissingField),
    ("yaml-alias.yml", Code::YamlAlias),
    ("yaml-duplicate-key.yml", Code::YamlDuplicateKey),
    ("yaml-tag.yml", Code::YamlTag),
];

#[test]
fn invalid_examples_fail_with_the_expected_code() {
    let paths = examples("invalid");
    let names: Vec<String> = paths
        .iter()
        .map(|p| {
            p.file_name()
                .and_then(|n| n.to_str())
                .expect("name")
                .to_owned()
        })
        .collect();
    let listed: Vec<&str> = EXPECTED.iter().map(|(name, _)| *name).collect();
    assert_eq!(
        names, listed,
        "every invalid example needs one line in EXPECTED"
    );
    for (path, (_, code)) in paths.iter().zip(EXPECTED) {
        let report = check(path);
        let codes: Vec<Code> = report.problems.iter().map(|p| p.code).collect();
        assert_eq!(
            codes,
            vec![*code],
            "{}: {:#?}",
            path.display(),
            report.problems
        );
        let problem = &report.problems[0];
        assert!(problem.line.is_some(), "{}: no line", path.display());
        assert!(!problem.message.is_empty() && !problem.hint.is_empty());
    }
}

#[test]
fn messages_never_repeat_a_url_with_a_password() {
    let path = examples("invalid")
        .into_iter()
        .find(|p| p.ends_with("password-in-url.yml"))
        .expect("example");
    let report = check(&path);
    for problem in &report.problems {
        assert!(!problem.message.contains("example@"), "{}", problem.message);
    }
}

#[test]
fn unknown_fields_are_kept_without_loss() {
    let text = "schema: leyline/v0\nkind: workspace\nid: 11111111-1111-4111-8111-111111111101\n\
                name: Example\nshade: blue\n";
    let report = check_file("leyline.yml", text.as_bytes().to_vec(), &Limits::default());
    assert_eq!(report.problems[0].code, Code::UnknownField);
    assert!(report.read_only());
}
